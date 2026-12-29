import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../core/commands/slash_commands.dart';
import '../../../core/db/database.dart';
import '../../../core/network/llm/llm_provider.dart';
import '../../../core/network/llm/provider_config.dart';
import '../../../core/network/llm/provider_factory.dart';
import '../../../core/providers/db_providers.dart';
import '../../../core/providers/llm_providers.dart';
import '../../../core/utils/app_exception.dart';
import '../../chat/data/memory_service.dart';
import '../data/group_memory_service.dart';
import '../data/group_service.dart';
import '../data/auto_speak_rules.dart';
import '../data/group_speaker.dart';

class GroupChatUiState {
  const GroupChatUiState({
    this.streamingSegments = const [],
    this.streamingGroupId,
    this.isGenerating = false,
  });

  final List<({String? speakerId, String content})> streamingSegments;
  final String? streamingGroupId;
  final bool isGenerating;
}

final groupChatControllerProvider =
    NotifierProvider<GroupChatController, GroupChatUiState>(
        GroupChatController.new);

/// Orchestrates a group-chat turn: persist the user message, pick a speaker
/// per the mode, stream the reply, attribute it to a character, then trigger
/// pair-relation extraction.
class GroupChatController extends Notifier<GroupChatUiState> {
  static final _uuid = const Uuid();
  static const int _maxAutoSpeakDepth = 3;
  var _cancelling = false;
  String? _activeGroupId;
  LlmProvider? _currentProvider;
  final Map<(String, String), Timer> _autoTimers = {};
  final Map<String, Object> _memoryJobs = {};
  final Map<String, Object> _pairJobs = {};

  bool get isBusy => _activeGroupId != null;

  @override
  GroupChatUiState build() {
    ref.onDispose(() {
      _cancelling = true;
      _currentProvider?.cancel();
      for (final timer in _autoTimers.values) {
        timer.cancel();
      }
      _autoTimers.clear();
      _memoryJobs.clear();
      _pairJobs.clear();
    });
    return const GroupChatUiState();
  }

  Future<void> sendMessage(String groupId, String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    if (isBusy) throw AppException('群聊正在处理上一条消息');
    _cancelAutoSpeakTimers(groupId);
    final isCommand = trimmed.startsWith('/');
    await _runTurn(
      groupId,
      (db, revision) => _sendMessage(db, groupId, trimmed, revision),
      showGenerating: !isCommand,
    );
  }

  Future<void> _sendMessage(
    AppDatabase db,
    String groupId,
    String trimmed,
    int revision,
  ) async {
    // Slash commands run locally and never touch the LLM.
    if (trimmed.startsWith('/')) {
      await db.transaction(() async {
        if (revision == db.dataRevision) await _runGroupCommand(groupId, trimmed);
      });
      return;
    }

    // 1. Load the group first — check it still exists before persisting so a
    // concurrently-deleted group fails cleanly instead of hitting the FK.
    final group = await db.getGroup(groupId);
    if (group == null) throw AppException('群聊不存在');

    // 2. Persist the user message.
    final now = DateTime.now().millisecondsSinceEpoch;
    final saved = await db.transaction(() async {
      if (revision != db.dataRevision) return false;
      final userIdx = await db.nextGroupOrderIndex(groupId);
      await db.insertGroupMessage(GroupMessagesCompanion.insert(
        id: _uuid.v4(),
        groupId: groupId,
        role: 'user',
        content: trimmed,
        orderIndex: userIdx,
        timestamp: now,
      ));
      await db.touchGroup(groupId, now);
      return true;
    });
    if (!saved || _cancelling || revision != db.dataRevision) return;
    final members = await db.watchMembersFor(groupId).first;
    if (_cancelling || revision != db.dataRevision) return;

    // 3. Resolve provider (per-group override, else default).
    final config = await resolveProvider(db, ref.read(secureKeyStoreProvider),
        providerId: group.providerId);
    if (config == null) {
      throw AppException('请先在「我」中配置 API Provider');
    }
    if (members.isEmpty) {
      throw AppException('群聊没有成员，请先邀请角色');
    }

    // 3. Pick a speaker per the mode.
    final memberInfos = members
        .map((m) => (
              id: m.member.characterId,
              name: m.character.name,
              joinOrder: m.member.joinOrder,
            ))
        .toList();
    final history = await db.getGroupMessages(groupId);
    String? lastSpeakerId;
    for (final m in history.reversed) {
      if (m.role == 'assistant') {
        lastSpeakerId = m.speakerCharacterId;
        break;
      }
    }
    final forcedSpeakerId = GroupSpeaker.determine(
      mode: group.speakMode,
      members: memberInfos,
      lastSpeakerId: lastSpeakerId,
      userText: trimmed,
    );

    // 4. Run the assistant turn (stream → attribute → persist).
    final replied = await _runAssistantTurn(
      db, groupId, members, config, forcedSpeakerId, revision,
    );

    // 5. Characters may auto-speak per the group's rules.
    if (replied && !_cancelling) {
      await _evaluateAutoSpeak(db, groupId, depth: 1, revision: revision);
    }
  }

  Future<void> _runTurn(
    String groupId,
    Future<void> Function(AppDatabase, int) action, {
    bool showGenerating = true,
  }) async {
    final db = ref.read(dbProvider);
    _activeGroupId = groupId;
    _cancelling = false;
    if (showGenerating) {
      state = GroupChatUiState(isGenerating: true, streamingGroupId: groupId);
    }
    try {
      await action(db, db.dataRevision);
    } finally {
      _activeGroupId = null;
      _currentProvider = null;
      if (showGenerating && ref.mounted) state = const GroupChatUiState();
    }
  }

  Future<bool> _runAssistantTurn(
    AppDatabase db,
    String groupId,
    List<GroupMemberWithCharacter> members,
    LlmProviderConfig config,
    String? forcedSpeakerId,
    int revision,
  ) async {
    if (_cancelling || revision != db.dataRevision) return false;
    final request = await GroupService(db).buildRequest(
      groupId,
      forcedSpeakerId: forcedSpeakerId,
      contextWindowLimit: config.contextWindowLimit,
    );
    if (_cancelling || revision != db.dataRevision) return false;
    final provider = buildLlmProvider(config);
    _currentProvider = provider;
    final buffer = StringBuffer();
    String? finishReason;
    try {
      await for (final chunk in provider.streamChat(request)) {
        if (_cancelling || revision != db.dataRevision) return false;
        if (chunk.finishReason != null) finishReason = chunk.finishReason;
        final delta = chunk.textDelta;
        if (delta != null && delta.isNotEmpty) {
          buffer.write(delta);
          state = GroupChatUiState(
            isGenerating: true,
            // Split on the fly so each character gets its own streaming bubble
            // (auto mode emits multiple `名字：` replies in one response).
            streamingSegments:
                _parseReplies(buffer.toString(), forcedSpeakerId, members),
            streamingGroupId: groupId,
          );
        }
      }
    } catch (_) {
      if (_cancelling || revision != db.dataRevision) return false;
      final reply = buffer.toString().trim();
      if (reply.isNotEmpty) {
        await _commitReplies(db, groupId, revision,
            _parseReplies(reply, forcedSpeakerId, members));
        return false;
      }
      rethrow;
    } finally {
      await provider.cancel();
    }

    if (_cancelling || revision != db.dataRevision) return false;

    final reply = buffer.toString().trim();
    if (reply.isEmpty) {
      throw AppException(
        finishReason == 'length' || finishReason == 'max_tokens'
            ? '回复未生成：已达最大 token 数限制。请调高最大 token（思考型模型建议 8192+）。'
            : '未收到模型回复，请重试。',
      );
    }

    // Persist before clearing the streaming state so the replies land in the
    // list before the streaming bubble is dropped — avoids a one-frame flicker.
    final saved = await _commitReplies(db, groupId, revision,
        _parseReplies(reply, forcedSpeakerId, members));
    if (saved) {
      unawaited(_runPairExtraction(db, groupId, revision));
      unawaited(_runGroupMemoryUpdate(db, groupId, revision));
    }
    return saved;
  }

  Future<bool> _commitReplies(
    AppDatabase db,
    String groupId,
    int revision,
    List<({String? speakerId, String content})> replies,
  ) => db.transaction(() async {
    final group = await db.getGroup(groupId);
    if (group == null || _cancelling || revision != db.dataRevision) return false;
    for (final reply in replies) {
      await _persistAssistant(db, groupId, reply.speakerId, reply.content);
    }
    return replies.isNotEmpty;
  });

  void _cancelAutoSpeakTimers(String groupId) {
    final keys = _autoTimers.keys.where((key) => key.$1 == groupId).toList();
    for (final key in keys) {
      _autoTimers.remove(key)?.cancel();
    }
  }

  Future<void> _evaluateAutoSpeak(
    AppDatabase db,
    String groupId, {
    required int depth,
    required int revision,
  }) async {
    final group = await db.getGroup(groupId);
    if (group == null) return;
    final raw = group.autoSpeakJson;
    if (raw == null || raw.isEmpty) return;
    List<Map<String, dynamic>> rules;
    try {
      final decoded = jsonDecode(raw);
      rules = decoded is List
          ? [
              for (final r in decoded)
                if (r is Map) Map<String, dynamic>.from(r),
            ]
          : const [];
    } catch (_) {
      return;
    }
    if (rules.isEmpty) return;

    final messages = await db.getGroupMessages(groupId);
    if (_cancelling || revision != db.dataRevision) return;
    const window = 6;
    final recent = messages.length <= window
        ? messages
        : messages.sublist(messages.length - window);
    final context = recent.map((m) => m.content).join('\n');

    final hits = AutoSpeakRules.evaluate(rules, context, Random());
    for (final r in hits) {
      final id = r['id']?.toString() ?? '';
      final key = (groupId, id);
      if (id.isEmpty || _autoTimers.containsKey(key)) continue;
      final characterId = r['characterId']?.toString() ?? '';
      if (characterId.isEmpty) continue;
      final delay = _toDouble(r['delay'], 0);
      final timer = Timer(Duration(milliseconds: (delay * 1000).round()), () {
        _autoTimers.remove(key);
        unawaited(_autoSpeak(groupId, characterId, depth, revision));
      });
      _autoTimers[key] = timer;
    }
  }

  Future<void> _autoSpeak(
    String groupId,
    String characterId,
    int depth,
    int scheduledRevision,
  ) async {
    if (isBusy) return;
    try {
      await _runTurn(groupId, (db, revision) async {
        if (revision != scheduledRevision) return;
        final group = await db.getGroup(groupId);
        if (group == null) return;
        final members = await db.watchMembersFor(groupId).first;
        if (!members.any((m) => m.member.characterId == characterId)) return;
        final config = await resolveProvider(
            db, ref.read(secureKeyStoreProvider),
            providerId: group.providerId);
        if (config == null) return;
        final replied = await _runAssistantTurn(
          db, groupId, members, config, characterId, revision,
        );
        if (replied && !_cancelling && depth < _maxAutoSpeakDepth) {
          await _evaluateAutoSpeak(db, groupId, depth: depth + 1, revision: revision);
        }
      });
    } catch (_) {
      // Auto-speak is best-effort; never surface errors to the user.
    }
  }

  static double _toDouble(dynamic v, double fallback) {
    if (v is num) return v.toDouble();
    return double.tryParse(v?.toString() ?? '') ?? fallback;
  }

  List<({String? speakerId, String content})> _parseReplies(
    String reply,
    String? forcedSpeakerId,
    List<GroupMemberWithCharacter> members,
  ) =>
      parseGroupReplies(
        reply,
        forcedSpeakerId,
        [
          for (final m in members)
            (id: m.member.characterId, name: m.character.name),
        ],
      );

  /// Splits an auto-mode multi-character reply into per-speaker segments.
  /// Only matches `角色名：` / `角色名:` at the start of a line (ignoring leading
  /// whitespace) so mid-sentence mentions like "他转头对莉莉：别走" never split
  /// a character's dialogue in half.
  static List<({String? speakerId, String content})> parseGroupReplies(
    String reply,
    String? forcedSpeakerId,
    List<({String id, String name})> members,
  ) {
    if (forcedSpeakerId != null) {
      return [(speakerId: forcedSpeakerId, content: reply)];
    }

    // Strip reasoning tags before speaker splitting in auto mode so thinking
    // text is not misattributed as a character's line.
    final cleaned = reply
        .replaceAll(
          RegExp(r'<(think|thought|reasoning)>[\s\S]*?</\1>',
              caseSensitive: false),
          '',
        )
        .replaceFirst(
          RegExp(r'<(think|thought|reasoning)>[\s\S]*$', caseSensitive: false),
          '',
        )
        .trim();
    if (cleaned.isEmpty) return const [];

    final sorted = members.where((m) => m.name.isNotEmpty).toList()
      ..sort((a, b) => b.name.length.compareTo(a.name.length));

    final results = <({String? speakerId, String content})>[];
    String? currentSpeakerId;
    final buffer = StringBuffer();

    void flush() {
      final content = buffer.toString().trim();
      if (currentSpeakerId != null && content.isNotEmpty) {
        results.add((speakerId: currentSpeakerId, content: content));
      }
      buffer.clear();
    }

    for (final rawLine in cleaned.split('\n')) {
      final trimmedLine = rawLine.trimLeft();
      String? matchedId;
      String? rest;
      for (final m in sorted) {
        final name = m.name;
        if (trimmedLine.startsWith(name) &&
            trimmedLine.length > name.length &&
            (trimmedLine[name.length] == '：' ||
                trimmedLine[name.length] == ':')) {
          matchedId = m.id;
          rest = trimmedLine.substring(name.length + 1).trimLeft();
          break;
        }
      }
      if (matchedId != null) {
        flush();
        currentSpeakerId = matchedId;
        if (rest != null && rest.isNotEmpty) buffer.write(rest);
      } else {
        if (buffer.isNotEmpty) buffer.write('\n');
        buffer.write(rawLine);
      }
    }
    flush();

    // Fallback: nothing matched — attribute the whole reply to the first member.
    if (results.isEmpty) {
      return [
        (
          speakerId: members.isNotEmpty ? members.first.id : null,
          content: cleaned,
        )
      ];
    }
    return results;
  }

  Future<void> _persistAssistant(
    AppDatabase db,
    String groupId,
    String? speakerId,
    String content,
  ) async {
    if (content.isEmpty) return;
    final ts = DateTime.now().millisecondsSinceEpoch;
    final idx = await db.nextGroupOrderIndex(groupId);
    await db.insertGroupMessage(GroupMessagesCompanion.insert(
      id: _uuid.v4(),
      groupId: groupId,
      speakerCharacterId: Value(speakerId),
      role: 'assistant',
      content: content,
      orderIndex: idx,
      timestamp: ts,
    ));
    await db.touchGroup(groupId, ts);
  }

  Future<void> _runPairExtraction(AppDatabase db, String groupId, int revision) async {
    final job = Object();
    bool isLatest() =>
        revision == db.dataRevision && identical(_pairJobs[groupId], job);
    try {
      final group = await db.getGroup(groupId);
      if (group == null || !ref.mounted || revision != db.dataRevision) return;
      // Relations evolve slowly, so re-extract every third assistant message.
      final messages = await db.getGroupMessages(groupId);
      final assistantCount = messages.where((m) => m.role == 'assistant').length;
      if (assistantCount == 0 || assistantCount % 3 != 0 ||
          !ref.mounted || revision != db.dataRevision) {
        return;
      }
      _pairJobs[groupId] = job;
      final config = await resolveProvider(db, ref.read(secureKeyStoreProvider),
          providerId: group.providerId);
      if (config == null || !isLatest()) return;
      await GroupService(db).extractPairRelations(
        groupId, buildLlmProvider(config), isLatest: isLatest,
      );
    } catch (_) {
      // Pair extraction is best-effort.
    } finally {
      if (identical(_pairJobs[groupId], job)) _pairJobs.remove(groupId);
    }
  }

  Future<void> _runGroupMemoryUpdate(AppDatabase db, String groupId, int revision) async {
    final job = Object();
    _memoryJobs[groupId] = job;
    bool isLatest() =>
        revision == db.dataRevision && identical(_memoryJobs[groupId], job);
    try {
      final group = await db.getGroup(groupId);
      if (group == null || !isLatest()) return;
      final config = await resolveProvider(db, ref.read(secureKeyStoreProvider),
          providerId: group.providerId);
      if (config == null || !isLatest()) return;
      await GroupMemoryService(db).updateAfterTurn(
        groupId, MemoryService.buildProvider(config), isLatest: isLatest,
      );
    } catch (_) {
      // Group memory update is best-effort.
    } finally {
      if (identical(_memoryJobs[groupId], job)) _memoryJobs.remove(groupId);
    }
  }

  void cancel(String groupId) {
    _cancelAutoSpeakTimers(groupId);
    if (_activeGroupId != groupId) return;
    _cancelling = true;
    _currentProvider?.cancel();
  }

  /// Executes a slash command locally in the group: persists the user command +
  /// the app's reply as non-AI-visible messages, without calling the LLM.
  Future<void> _runGroupCommand(String groupId, String text) async {
    final db = ref.read(dbProvider);
    final now = DateTime.now().millisecondsSinceEpoch;

    final userIdx = await db.nextGroupOrderIndex(groupId);
    await db.insertGroupMessage(GroupMessagesCompanion.insert(
      id: _uuid.v4(),
      groupId: groupId,
      role: 'user',
      content: text,
      orderIndex: userIdx,
      timestamp: now,
      type: const Value('command'),
      visibleToAi: const Value(false),
    ));
    await db.touchGroup(groupId, now);

    String reply;
    try {
      final group = await db.getGroup(groupId);
      reply = group == null
          ? '群聊不存在'
          : await executeGroupCommand(db, group, text);
    } catch (e) {
      reply = '指令执行失败：$e';
    }

    final replyIdx = await db.nextGroupOrderIndex(groupId);
    await db.insertGroupMessage(GroupMessagesCompanion.insert(
      id: _uuid.v4(),
      groupId: groupId,
      role: 'system',
      content: reply,
      orderIndex: replyIdx,
      timestamp: DateTime.now().millisecondsSinceEpoch,
      type: const Value('command_reply'),
      visibleToAi: const Value(false),
    ));
    await db.touchGroup(groupId, DateTime.now().millisecondsSinceEpoch);
  }
}
