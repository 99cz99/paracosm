import 'dart:convert';

import 'package:drift/drift.dart';

import '../../../core/db/database.dart';
import '../../../core/network/llm/llm_provider.dart';
import '../../chat/data/memory_service.dart';

/// Group-scoped memory: per-group structured state + rolling summary, fully
/// isolated from single-chat memory (`CharacterMemories` / `CharacterRelations`
/// / `CharacterAffinities`). A group is a shared scene, so state and summary
/// are one row per group; per-character differences live in pair relations.
class GroupMemoryService {
  GroupMemoryService(this._db);

  final AppDatabase _db;

  /// Runs after a group turn. Best-effort — never throws to the caller.
  Future<void> updateAfterTurn(
    String groupId,
    LlmProvider provider, {
    bool Function()? isLatest,
  }) async {
    final revision = _db.dataRevision;
    Future<bool> canWrite() async {
      final live = await _db.getGroup(groupId);
      return live != null &&
          _db.dataRevision == revision &&
          (isLatest?.call() ?? true);
    }
    final group = await _db.getGroup(groupId);
    if (group == null) return;

    final messages = (await _db.getGroupMessages(groupId))
        .where((m) => m.visibleToAi)
        .toList();
    if (messages.isEmpty) return;

    final members = await _db.watchMembersFor(groupId).first;
    final nameOf = <String, String>{
      for (final m in members) m.member.characterId: m.character.name,
    };
    final ageContext = _ageContext(members);

    try {
      await _maybeSummarize(
        groupId, provider, messages, nameOf, ageContext, canWrite,
      );
      if (!await canWrite()) return;
      await _extractState(
        groupId, provider, messages, nameOf, ageContext, canWrite,
      );
    } finally {
      await provider.cancel();
    }
  }

  String _ageContext(List<GroupMemberWithCharacter> members) {
    final parts = <String>[];
    var hasAdult = false;
    for (final m in members) {
      final realAge = m.character.realAge?.trim() ?? '';
      final virtualAge = m.character.virtualAge?.trim() ?? '';
      if (realAge.isNotEmpty) {
        hasAdult = true;
        parts.add('${m.character.name}实际年龄为 $realAge');
      } else if (virtualAge.isNotEmpty) {
        parts.add('${m.character.name}对外年龄为 $virtualAge');
      }
    }
    if (parts.isEmpty) return '';
    if (hasAdult) parts.add('对话中出现的其他角色（NPC）同样为成年设定');
    return '背景：${parts.join('，')}。';
  }

  // --- internal ----------------------------------------------------------

  Future<void> _maybeSummarize(
    String groupId,
    LlmProvider provider,
    List<GroupMessage> messages,
    Map<String, String> nameOf,
    String ageContext,
    Future<bool> Function() canWrite,
  ) async {
    final memory = await _db.getGroupMemory(groupId);
    final summaryIndex = memory?.summaryIndex ?? 0;
    final unsummarized = messages.where((m) => m.orderIndex >= summaryIndex).length;
    if (unsummarized <= MemoryService.summaryWindow) return;

    final cutoff = messages[messages.length - MemoryService.keepRecent].orderIndex;
    if (cutoff <= summaryIndex) return;
    final toSummarize = messages
        .where((m) => m.orderIndex >= summaryIndex && m.orderIndex < cutoff)
        .toList();
    if (toSummarize.isEmpty) return;

    var existing = memory?.summaryText ?? '';
    if (MemoryService.looksLikeRefusal(existing)) existing = '';
    final transcript =
        toSummarize.map((m) => '${_label(m, nameOf)}：${m.content}').join('\n');
    var summary = await _summarize(provider, existing, transcript, ageContext);
    if (summary.isEmpty) {
      summary = await _summarize(provider, existing, transcript, ageContext);
    }
    if (summary.isEmpty) return;

    await _db.transaction(() async {
      final current = await _db.getGroupMemory(groupId);
      if ((current?.summaryIndex ?? 0) != summaryIndex ||
          !await canWrite()) {
        return;
      }
      await _db.upsertGroupMemory(GroupMemoriesCompanion.insert(
        groupId: groupId,
        summaryText: Value(summary),
        summaryIndex: Value(cutoff),
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ));
    });
  }

  Future<String> _summarize(
    LlmProvider provider,
    String existing,
    String transcript,
    String ageContext,
  ) async {
    final prompt = existing.isEmpty
        ? '把以下对话压缩成简短摘要（保留关键事实、人物状态、未完成的事）：\n\n$transcript\n\n摘要：'
        : '已有摘要：\n$existing\n\n新增对话：\n$transcript\n\n把两者合并成一份更完整但仍简短的摘要：';
    final systemPrompt = '你是对话摘要器，输出简洁中文，不要任何标记。'
        '${ageContext.isEmpty ? '' : '\n$ageContext'}';
    final text = await _complete(
      provider,
      prompt,
      systemPrompt: systemPrompt,
      maxTokens: 2048,
      temperature: 0.3,
    );
    final summary = text.trim();
    if (MemoryService.looksLikeRefusal(summary)) return '';
    return summary;
  }

  Future<void> _extractState(
    String groupId,
    LlmProvider provider,
    List<GroupMessage> messages,
    Map<String, String> nameOf,
    String ageContext,
    Future<bool> Function() canWrite,
  ) async {
    final transcript = _recentTranscript(messages, nameOf);
    if (transcript.isEmpty) return;
    final memory = await _db.getGroupMemory(groupId);
    final currentState = memory?.stateJson ?? '{}';
    final newState = await _extractJson(
      provider,
      _statePrompt(currentState, transcript),
      ageContext: ageContext,
      fallback: currentState,
    );
    if (newState == currentState) return;
    await _db.transaction(() async {
      final current = await _db.getGroupMemory(groupId);
      if ((current?.stateJson ?? '{}') != currentState ||
          !await canWrite()) {
        return;
      }
      final merged = _mergeStateJson(currentState, newState);
      await _db.upsertGroupMemory(GroupMemoriesCompanion.insert(
        groupId: groupId,
        stateJson: Value(merged),
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ));
    });
  }

  String _mergeStateJson(String existingRaw, String incomingRaw) {
    try {
      final existing = jsonDecode(existingRaw);
      final incoming = jsonDecode(incomingRaw);
      if (existing is Map && incoming is Map) {
        return jsonEncode(<String, dynamic>{
          for (final e in existing.entries) e.key.toString(): e.value,
          for (final e in incoming.entries) e.key.toString(): e.value,
        });
      }
    } catch (_) {}
    return incomingRaw;
  }

  String _statePrompt(String state, String transcript) {
    final seed =
        state == '{}' ? '{"scene":"","facts":[],"items":[],"npcs":{}}' : state;
    return '当前状态 JSON：\n$seed\n\n最近对话：\n$transcript\n\n根据对话更新状态 JSON（保持结构，只改变化的部分），只输出 JSON。';
  }

  /// Recent visible messages (up to [MemoryService.stateExtractWindow]) with
  /// speaker labels so multi-character auto turns aren't truncated.
  String _recentTranscript(
    List<GroupMessage> messages,
    Map<String, String> nameOf,
  ) {
    final visible = messages
        .where((m) =>
            (m.role == 'user' || m.role == 'assistant') && m.visibleToAi)
        .toList();
    if (!visible.any((m) => m.role == 'assistant')) return '';
    final recent = visible.length <= MemoryService.stateExtractWindow
        ? visible
        : visible.sublist(visible.length - MemoryService.stateExtractWindow);
    return recent.map((m) => '${_label(m, nameOf)}：${m.content}').join('\n');
  }

  String _label(GroupMessage m, Map<String, String> nameOf) =>
      m.role == 'user' ? '用户' : (nameOf[m.speakerCharacterId] ?? '角色');

  Future<String> _extractJson(
    LlmProvider provider,
    String prompt, {
    String ageContext = '',
    required String fallback,
  }) async {
    try {
      final text = await _complete(
        provider,
        prompt,
        systemPrompt: '你是结构化信息提取器。只输出 JSON，不要解释、不要代码块。'
            '${ageContext.isEmpty ? '' : '\n$ageContext'}',
        maxTokens: 16384,
      );
      return _parseJsonObject(text) ?? fallback;
    } catch (_) {
      return fallback;
    }
  }

  Future<String> _complete(
    LlmProvider provider,
    String prompt, {
    String? systemPrompt,
    int maxTokens = 1024,
    double temperature = 0.2,
  }) async {
    final buffer = StringBuffer();
    await for (final chunk in provider.streamChat(ChatRequest(
      messages: [ChatMessage(role: 'user', content: prompt)],
      systemPrompt: systemPrompt,
      maxTokens: maxTokens,
      temperature: temperature,
    ))) {
      if (chunk.textDelta != null) buffer.write(chunk.textDelta);
    }
    return buffer.toString();
  }

  String? _parseJsonObject(String text) {
    final start = text.indexOf('{');
    final end = text.lastIndexOf('}');
    if (start < 0 || end <= start) return null;
    final candidate = text.substring(start, end + 1);
    try {
      jsonDecode(candidate);
      return candidate;
    } catch (_) {
      return null;
    }
  }
}
