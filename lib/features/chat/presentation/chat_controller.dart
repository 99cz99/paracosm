import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../core/background/reply_background.dart';
import '../../../core/commands/slash_commands.dart';
import '../../../core/commands/script_variables.dart';
import '../../../core/db/database.dart';
import '../../../core/memory/vector_store.dart';
import '../../../core/network/llm/llm_provider.dart';
import '../../../core/network/llm/provider_config.dart';
import '../../../core/network/llm/provider_factory.dart';
import '../../../core/network/llm/token_estimator.dart';
import '../../../core/providers/db_providers.dart';
import '../../../core/providers/llm_providers.dart';
import '../../../core/utils/app_exception.dart';
import '../../../core/utils/prompt_template.dart';
import '../../../core/utils/regex_scripts.dart';
import '../../../core/world/world_context.dart';
import '../../assistant/data/assistant_tools.dart';
import '../data/memory_service.dart';

/// A built system-prompt section; [text] already includes its `【label】` header.
typedef PromptSection = ({String label, String text});

/// Fallback instruction for how the character should read user messages, used
/// when the character card carries no `post_history_instructions`.
const String _defaultMessageHandling =
    '【用户消息处理】\n'
    '- 用户用 (()) 或 【】 包裹的内容是场外（OOC）说明，供你参考，不要当作剧情内言行复述。\n'
    '- 其余内容按剧情内的言行与叙述理解，始终以角色身份在剧情内回应，不要跳出角色解释设定。\n'
    '- {{user}} 指代用户本人，{{char}} 指代你自己。\n'
    '- 用户一句话若含多个意图，请按顺序逐一回应。\n'
    '- 延续上文的人称、视角与文风。';

/// Estimated token usage for one would-be request (approximation).
class TokenUsage {
  const TokenUsage({
    required this.sections,
    required this.historyTokens,
    required this.contextLimit,
    required this.outputReserve,
    this.worldbookHits = const [],
  });

  final List<({String label, int tokens})> sections;
  final int historyTokens;
  final int contextLimit;
  final int outputReserve;
  final List<WorldbookHit> worldbookHits;

  int get baseTokens =>
      sections.fold(0, (sum, e) => sum + e.tokens) + historyTokens;
  int get available =>
      contextLimit - outputReserve < 0 ? 0 : contextLimit - outputReserve;
  int totalWith(int userInputTokens) => baseTokens + userInputTokens;
}

/// Per-session streaming state, so multiple single chats can generate in
/// parallel. Immutable — `select` on one session only rebuilds that chat.
class StreamSessionState {
  const StreamSessionState({required this.text, required this.isGenerating});

  final String text;
  final bool isGenerating;
}

class ChatUiState {
  const ChatUiState({this.streams = const {}});

  final Map<String, StreamSessionState> streams;

  bool isGenerating(String sessionId) =>
      streams[sessionId]?.isGenerating ?? false;

  bool get anyGenerating => streams.values.any((s) => s.isGenerating);
}

final chatControllerProvider =
    NotifierProvider<ChatController, ChatUiState>(ChatController.new);

/// Orchestrates a single turn: persist the user message, stream the assistant
/// reply, render it as a typing effect, then persist the completed reply.
class ChatController extends Notifier<ChatUiState> with WidgetsBindingObserver {
  static final _uuid = const Uuid();

  /// Per-session in-flight streams. Keyed by sessionId so any number of single
  /// chats can generate concurrently without stepping on each other.
  final Map<String, _SessionStream> _streams = {};
  final Map<String, Object> _memoryJobs = {};

  bool isBusy(String sessionId) => _streams.containsKey(sessionId);

  @override
  ChatUiState build() {
    WidgetsBinding.instance.addObserver(this);
    ref.onDispose(() {
      WidgetsBinding.instance.removeObserver(this);
      for (final s in _streams.values) {
        s.provider?.cancel();
      }
      _streams.clear();
      _memoryJobs.clear();
    });
    return const ChatUiState();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Only spin up the foreground service when the app actually goes to the
    // background mid-reply; starting it in the foreground causes a UI hitch
    // (spawning the background engine) right when the user sends.
    if (state == AppLifecycleState.paused) {
      if (this.state.anyGenerating) unawaited(startReplyForeground());
    } else if (state == AppLifecycleState.resumed) {
      unawaited(stopReplyForeground());
    }
  }

  Future<void> sendMessage(String sessionId, String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    await _runTurn(sessionId, (stream) => _sendMessage(sessionId, trimmed, stream),
        showGenerating: !trimmed.startsWith('/'));
  }

  Future<void> _sendMessage(String sessionId, String trimmed, _SessionStream stream) async {
    // Slash commands run locally and never touch the LLM.
    if (trimmed.startsWith('/')) {
      final db = ref.read(dbProvider);
      await db.transaction(() async {
        if (stream.revision == db.dataRevision) {
          await _runCommand(sessionId, trimmed);
        }
      });
      return;
    }

    final db = ref.read(dbProvider);

    // 1. Persist the user message immediately.
    final now = DateTime.now().millisecondsSinceEpoch;
    final saved = await db.transaction(() async {
      if (stream.revision != db.dataRevision) return false;
      final userIdx = await db.nextOrderIndex(sessionId);
      await db.insertMessage(MessagesCompanion.insert(
        id: _uuid.v4(),
        sessionId: sessionId,
        role: 'user',
        content: trimmed,
        orderIndex: userIdx,
        timestamp: now,
      ));
      await db.touchSession(sessionId, now);
      return true;
    });
    if (saved) await _runReply(sessionId, stream);
  }

  /// Persists uploaded attachments (images → shown + sent to the model
  /// multimodally; files → shown only) plus an optional text caption, then
  /// triggers one reply turn if there's anything for the model to respond to.
  Future<void> sendAttachments(
    String sessionId, {
    List<String> images = const [],
    List<({String path, String name})> files = const [],
    String? caption,
  }) async {
    final cap = caption?.trim();
    if (images.isEmpty && files.isEmpty && (cap == null || cap.isEmpty)) {
      return;
    }
    await _runTurn(sessionId, (stream) =>
        _sendAttachments(sessionId, images, files, cap, stream));
  }

  Future<void> _sendAttachments(
    String sessionId,
    List<String> images,
    List<({String path, String name})> files,
    String? cap,
    _SessionStream stream,
  ) async {
    final db = ref.read(dbProvider);
    final fileTexts = <String>[];
    final fileNotes = <String>[];
    for (final file in files) {
      final text = await _readTextFile(file.path);
      if (text == null) {
        fileNotes.add(file.name);
      } else {
        fileTexts.add('（用户上传了文件：${file.name}）\n\n$text');
      }
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final saved = await db.transaction(() async {
      if (stream.revision != db.dataRevision) return false;
      var index = await db.nextOrderIndex(sessionId);
      for (final img in images) {
        await db.insertMessage(MessagesCompanion.insert(
          id: _uuid.v4(),
          sessionId: sessionId,
          role: 'user',
          content: img,
          orderIndex: index++,
          timestamp: now,
          type: const Value('image'),
        ));
      }
      for (final file in files) {
        await db.insertMessage(MessagesCompanion.insert(
          id: _uuid.v4(),
          sessionId: sessionId,
          role: 'user',
          content: file.path,
          orderIndex: index++,
          timestamp: now,
          type: const Value('file'),
          visibleToAi: const Value(false),
          metadata: Value(jsonEncode({'filename': file.name})),
        ));
      }
      for (final text in [
        if (fileTexts.isNotEmpty) fileTexts.join('\n\n'),
        if (fileNotes.isNotEmpty) '（用户上传了文件：${fileNotes.join('、')}）',
        if (cap != null && cap.isNotEmpty) cap,
      ]) {
        await db.insertMessage(MessagesCompanion.insert(
          id: _uuid.v4(),
          sessionId: sessionId,
          role: 'user',
          content: text,
          orderIndex: index++,
          timestamp: now,
        ));
      }
      await db.touchSession(sessionId, now);
      return true;
    });
    if (saved) await _runReply(sessionId, stream);
  }

  Future<void> _runTurn(
    String sessionId,
    Future<void> Function(_SessionStream) send, {
    bool showGenerating = true,
  }) async {
    if (_streams.containsKey(sessionId)) {
      throw AppException('当前会话正在处理上一条消息');
    }
    final stream = _SessionStream(ref.read(dbProvider).dataRevision);
    _streams[sessionId] = stream;
    if (showGenerating) _setStream(sessionId, text: '', isGenerating: true);
    try {
      await send(stream);
    } finally {
      if (identical(_streams[sessionId], stream)) {
        _streams.remove(sessionId);
        if (showGenerating) {
          _clearStream(sessionId);
          if (!state.anyGenerating) await stopReplyForeground();
        }
      }
    }
  }

  /// Regenerates the latest assistant reply and appends the new output to its
  /// `metadata['swipes']` candidate list so the user can swipe between versions.
  Future<void> regenerateLastReply(String sessionId) async {
    await _runTurn(sessionId, (stream) async {
      final db = ref.read(dbProvider);
      final messages = await db.getMessages(sessionId);
      final visible = messages.where((m) => m.visibleToAi).toList();
      final hasUserReply = visible.any((m) => m.role == 'user');
      if (!hasUserReply || visible.isEmpty) {
        throw AppException('当前没有可重新生成的回复');
      }
      final last = visible.last;
      if (last.role != 'assistant' || last.type != null) {
        throw AppException('只能重新生成最新一条角色回复');
      }
      await _runReply(sessionId, stream, replaceMessageId: last.id);
    });
  }

  /// Resolves the provider and streams the reply for a freshly-persisted user
  /// turn (text or image), or regenerates [replaceMessageId] as a new swipe.
  Future<void> _runReply(
    String sessionId,
    _SessionStream stream, {
    String? replaceMessageId,
  }) async {
    final db = ref.read(dbProvider);
    if (stream.cancelling || stream.revision != db.dataRevision) return;

    // 1. Load the session to pick its API + sampling params.
    final session = await db.getSession(sessionId);
    if (session == null) {
      throw AppException('会话不存在');
    }

    // 2. Resolve the provider (per-session override, else default).
    final config = await resolveProvider(db, ref.read(secureKeyStoreProvider),
        providerId: session.providerId);
    if (config == null) {
      throw AppException('请先在「我」中配置 API Provider');
    }

    // 3. Build the request from the session's character + history.
    if (stream.cancelling || stream.revision != db.dataRevision) return;
    final character = await db.getCharacter(session.characterId);
    final isBuiltInAssistant = character?.builtInKey != null;
    final request = await _buildRequest(
      db,
      session,
      config,
      excludeMessageId: replaceMessageId,
    );
    if (stream.cancelling || stream.revision != db.dataRevision) return;

    // 4. Stream and accumulate in a per-session slot so other single chats can
    // keep generating concurrently.
    final provider = stream.provider = buildLlmProvider(config);
    String? finishReason;
    int? promptTokens;
    int? completionTokens;
    // Auto-continue: when the model stops because it hit maxTokens
    // (finishReason == 'length'), feed the partial reply back + a "continue"
    // nudge and keep generating, so long replies aren't truncated.
    var messages = request.messages;
    const maxContinues = 5;
    const maxReadToolLoops = 4;
    var continues = 0;
    var readToolLoops = 0;
    try {
      while (true) {
        final req = ChatRequest(
          messages: messages,
          systemPrompt: request.systemPrompt,
          temperature: request.temperature,
          topP: request.topP,
          maxTokens: request.maxTokens,
          presencePenalty: request.presencePenalty,
          frequencyPenalty: request.frequencyPenalty,
        );
        final segmentStart = stream.buffer.length;
        finishReason = null;
        try {
          await for (final chunk in provider.streamChat(req)) {
            if (stream.cancelling || stream.revision != db.dataRevision) return;
            if (chunk.finishReason != null) finishReason = chunk.finishReason;
            if (chunk.promptTokens != null) {
              promptTokens = (promptTokens ?? 0) + chunk.promptTokens!;
            }
            if (chunk.completionTokens != null) {
              completionTokens = (completionTokens ?? 0) + chunk.completionTokens!;
            }
            final delta = chunk.textDelta;
            if (delta != null && delta.isNotEmpty) {
              stream.buffer.write(delta);
              _setStream(sessionId,
                  text: stream.buffer.toString(), isGenerating: true);
            }
          }
        } catch (e) {
          if (stream.cancelling || stream.revision != db.dataRevision) return;
          if (stream.buffer.isNotEmpty) {
            // Stream interrupted mid-reply (e.g. network dropped) — persist the
            // partial text so it isn't lost, then stop quietly.
            try {
              await _commitReply(db, sessionId, stream, config,
                  promptTokens, completionTokens,
                  replaceMessageId: replaceMessageId);
            } catch (_) {}
            return;
          }
          rethrow;
        }

        if (stream.cancelling || stream.revision != db.dataRevision) return;

        final truncated =
            finishReason == 'length' || finishReason == 'max_tokens';
        final segment = stream.buffer.toString().substring(segmentStart);
        if (truncated && segment.isNotEmpty && continues < maxContinues) {
          messages = [
            ...messages,
            ChatMessage(role: 'assistant', content: segment),
            ChatMessage(role: 'user', content: '（继续输出，直接接上文，不要重复）'),
          ];
          continues++;
          continue;
        }

        // Built-in assistant read-only tool loop: auto-execute read actions
        // against the local database and feed real results back so the final
        // reply is grounded in actual user data.
        if (isBuiltInAssistant && readToolLoops < maxReadToolLoops) {
          final fullText = stream.buffer.toString();
          final readActions =
              parseAssistantActions(fullText).where((a) => a.isRead).toList();
          if (readActions.isNotEmpty) {
            _setStream(sessionId, text: '正在读取本地数据…', isGenerating: true);
            final results = <String>[];
            for (final action in readActions) {
              final data = await AssistantTools.executeRead(db, action);
              results.add('【${action.tool}】\n$data');
            }
            if (stream.cancelling || stream.revision != db.dataRevision) return;
            messages = [
              ...messages,
              ChatMessage(role: 'assistant', content: fullText),
              ChatMessage(
                role: 'user',
                content: '【工具返回结果】\n${results.join('\n\n')}\n\n'
                    '请基于以上真实数据直接回答用户；若还需读取其他对象可继续输出读取工具标签，'
                    '若要修改或删除数据请在说明后输出写入工具标签（用户将在确认卡片中点击应用）。',
              ),
            ];
            stream.buffer.clear();
            _setStream(sessionId, text: '', isGenerating: true);
            readToolLoops++;
            continues = 0;
            continue;
          }
        }
        break;
      }

      // Normal completion. Persist before clearing the streaming state so the
      // reply lands in the list before the streaming bubble is dropped — avoids
      // a one-frame flicker.
      if (stream.buffer.isEmpty) {
        throw AppException(
          finishReason == 'length' || finishReason == 'max_tokens'
              ? '回复未生成：已达最大 token 数限制。请调高「会话设置」里的最大 token（思考型模型建议 8192+）。'
              : '未收到模型回复，请重试。',
        );
      }
      final saved = await _commitReply(
        db, sessionId, stream, config, promptTokens, completionTokens,
        replaceMessageId: replaceMessageId,
      );
      if (saved) unawaited(_runMemoryUpdate(db, sessionId, stream.revision));
    } finally {
      await provider.cancel();
    }
  }

  Future<bool> _commitReply(
    AppDatabase db,
    String sessionId,
    _SessionStream stream,
    LlmProviderConfig config,
    int? promptTokens,
    int? completionTokens, {
    String? replaceMessageId,
  }) => db.transaction(() async {
    final live = await db.getSession(sessionId);
    if (live == null || stream.cancelling || stream.revision != db.dataRevision) {
      return false;
    }
    if (replaceMessageId != null) {
      final target = await db.getMessage(replaceMessageId);
      if (target == null) return false;
      final newContent = stream.buffer.toString();
      if (newContent.isEmpty) return false;
      Map<String, dynamic> metadata;
      try {
        final decoded = jsonDecode(target.metadata);
        metadata = decoded is Map<String, dynamic>
            ? Map<String, dynamic>.from(decoded)
            : <String, dynamic>{};
      } catch (_) {
        metadata = <String, dynamic>{};
      }
      final existingSwipes = metadata['swipes'];
      final swipes = existingSwipes is List
          ? existingSwipes.map((e) => e.toString()).toList()
          : <String>[target.content];
      swipes.add(newContent);
      metadata['swipes'] = swipes;
      metadata['swipe_id'] = swipes.length - 1;
      final prevSpentPrompt = (metadata['spentPromptTokens'] as num?)?.toInt() ??
          (metadata['promptTokens'] as num?)?.toInt() ??
          0;
      final prevSpentCompletion =
          (metadata['spentCompletionTokens'] as num?)?.toInt() ??
              (metadata['completionTokens'] as num?)?.toInt() ??
              0;
      if (promptTokens != null) {
        metadata['promptTokens'] = promptTokens;
        metadata['spentPromptTokens'] = prevSpentPrompt + promptTokens;
      }
      if (completionTokens != null) {
        metadata['completionTokens'] = completionTokens;
        metadata['spentCompletionTokens'] =
            prevSpentCompletion + completionTokens;
      }
      metadata['model'] = config.model;
      final ts = DateTime.now().millisecondsSinceEpoch;
      await (db.update(db.messages)..where((t) => t.id.equals(replaceMessageId)))
          .write(MessagesCompanion(
        content: Value(newContent),
        metadata: Value(jsonEncode(metadata)),
        timestamp: Value(ts),
      ));
      await db.deleteMemoryVectorsByIds([replaceMessageId]);
      await db.touchSession(sessionId, ts);
    } else {
      await _persistAssistant(
        db, sessionId, stream.buffer.toString(),
        promptTokens: promptTokens,
        completionTokens: completionTokens,
        model: config.model,
      );
    }
    await db.addSessionTokens(sessionId, promptTokens ?? 0, completionTokens ?? 0);
    return true;
  });

  void cancel(String sessionId) {
    final stream = _streams[sessionId];
    if (stream == null) return;
    stream.cancelling = true;
    stream.provider?.cancel();
  }

  void _setStream(
    String sessionId, {
    required String text,
    required bool isGenerating,
  }) {
    final next = Map<String, StreamSessionState>.from(state.streams);
    next[sessionId] =
        StreamSessionState(text: text, isGenerating: isGenerating);
    state = ChatUiState(streams: next);
  }

  void _clearStream(String sessionId) {
    final next = Map<String, StreamSessionState>.from(state.streams);
    next.remove(sessionId);
    state = ChatUiState(streams: next);
  }

  /// Executes a slash command locally: persists the user command + the app's
  /// reply as non-AI-visible messages, without calling the LLM or memory.
  Future<void> _runCommand(String sessionId, String text) async {
    final db = ref.read(dbProvider);
    final now = DateTime.now().millisecondsSinceEpoch;

    final userIdx = await db.nextOrderIndex(sessionId);
    await db.insertMessage(MessagesCompanion.insert(
      id: _uuid.v4(),
      sessionId: sessionId,
      role: 'user',
      content: text,
      orderIndex: userIdx,
      timestamp: now,
      type: const Value('command'),
      visibleToAi: const Value(false),
    ));
    await db.touchSession(sessionId, now);

    String reply;
    try {
      final session = await db.getSession(sessionId);
      reply = session == null
          ? '会话不存在'
          : await executeCommand(db, session, text);
    } catch (e) {
      reply = '指令执行失败：$e';
    }

    final replyIdx = await db.nextOrderIndex(sessionId);
    await db.insertMessage(MessagesCompanion.insert(
      id: _uuid.v4(),
      sessionId: sessionId,
      role: 'system',
      content: reply,
      orderIndex: replyIdx,
      timestamp: DateTime.now().millisecondsSinceEpoch,
      type: const Value('command_reply'),
      visibleToAi: const Value(false),
    ));
    await db.touchSession(sessionId, DateTime.now().millisecondsSinceEpoch);
  }

  Future<void> _persistAssistant(
    AppDatabase db,
    String sessionId,
    String content, {
    int? promptTokens,
    int? completionTokens,
    String? model,
  }) async {
    if (content.isEmpty) return;
    final ts = DateTime.now().millisecondsSinceEpoch;
    final idx = await db.nextOrderIndex(sessionId);
    final metadata = <String, dynamic>{
      'promptTokens': ?promptTokens,
      'completionTokens': ?completionTokens,
      'model': ?model,
    };
    await db.insertMessage(MessagesCompanion.insert(
      id: _uuid.v4(),
      sessionId: sessionId,
      role: 'assistant',
      content: content,
      orderIndex: idx,
      timestamp: ts,
      metadata: Value(jsonEncode(metadata)),
    ));
    await db.touchSession(sessionId, ts);
  }

  Future<ChatRequest> _buildRequest(
    AppDatabase db,
    Session session,
    LlmProviderConfig config, {
    String? excludeMessageId,
  }) async {
    final built = await _buildSections(db, session);
    final joined = _joinSections(built.sections);
    var systemPrompt = joined == null ? null : await ScriptVariables(db, session.id).expandReads(joined);

    // Hard-cap the context: if the assembled request exceeds the model's
    // window (minus the output reserve), drop the oldest history messages
    // first — they're already folded into the rolling summary, so trimming
    // them is safe. Always keep the most recent two turns.
    final history = excludeMessageId == null
        ? built.history
        : built.history.where((m) => m.id != excludeMessageId).toList();

    // Prompt-side regex cleanup (e.g. strip `<TTL>` status/WeChat panels from
    // old AI replies) before the history reaches the model. Depth is counted
    // from the newest message (0 = last) so `minDepth` gates older messages.
    final character = await db.getCharacter(session.characterId);
    final userName = await db.getSetting('user_name') ?? '我';
    final scripts = _parseRegexScripts(character);
    final prepared = <({String id, ChatMessage message})>[];
    final variables = ScriptVariables(db, session.id);
    for (var i = 0; i < history.length; i++) {
      final m = history[i];
      final depth = history.length - 1 - i;
      if (m.type == 'image') {
        final dataUrl = await _imageDataUrl(m.content);
        if (dataUrl != null) {
          prepared.add((id: m.id, message: ChatMessage(
            role: 'user',
            content: '（用户发送了一张图片）',
            images: [dataUrl],
          )));
        }
        continue;
      }
      // File contents are separate user text rows; never send a local path.
      if (m.type == 'file') continue;
      final content = (m.role == 'user' || m.role == 'assistant')
          ? applyPromptRegexScripts(
              scripts,
              m.content,
              role: m.role,
              depth: depth,
              charName: character?.name,
              userName: userName,
            )
          : m.content;
      prepared.add((id: m.id, message: ChatMessage(
        role: m.role, content: await variables.expandReads(content),
      )));
    }

    final limit = await _resolveContextLimit(db, session);
    final outputReserve = session.maxTokens ?? 4096;
    final budget = limit - outputReserve;
    int cost(ChatMessage m) => estimateTokens(m.content) + 4;
    var tokens = estimateTokens(systemPrompt ?? '') + 4;
    for (final row in prepared) { tokens += cost(row.message); }
    var start = 0;
    while (tokens > budget && prepared.length - start > 2) {
      tokens -= cost(prepared[start].message);
      start++;
    }
    if (outputReserve <= 0 || tokens > budget) {
      throw AppException('角色设定和最近消息超出可用上下文，请调整模型上下文窗口或最大回复 token。');
    }
    if (session.memoryEnabled && tokens < budget) {
      final recall = await _vectorRecallSection(
        db,
        session,
        config,
        built.allMessages,
        inContext: prepared.skip(start).map((row) => row.id).toSet(),
        tokenBudget: budget - tokens,
        regexScripts: scripts,
        charName: character?.name,
        userName: userName,
      );
      if (recall != null && estimateTokens('\n\n$recall') <= budget - tokens) {
        systemPrompt = [?systemPrompt, recall].join('\n\n');
      }
    }
    final messages = prepared.skip(start).map((row) => row.message).toList();

    return ChatRequest(
      messages: messages,
      systemPrompt: systemPrompt,
      temperature: session.temperature ?? 1.2,
      topP: session.topP ?? 1.0,
      maxTokens: session.maxTokens ?? 4096,
      presencePenalty: session.presencePenalty,
      frequencyPenalty: session.frequencyPenalty,
    );
  }

  /// Reads the session's data and builds the prompt sections + filtered history.
  Future<({
    List<PromptSection> sections,
    List<Message> history,
    List<Message> allMessages,
  })> _buildSections(
    AppDatabase db,
    Session session, {
    String? pendingUserInput,
  }) async {
    final character = await db.getCharacter(session.characterId);
    final worldId = session.worldId ?? '';
    final adaptation = await db.getAdaptation(session.characterId, worldId);
    final allMessages = await db.getMessages(session.id);
    // The opening example is only useful before the user's first real reply.
    final hasUserReply =
        allMessages.any((m) => m.role == 'user' && m.type != 'command');

    // summaryIndex is session-scoped; state + summary are world-scoped memory.
    final state = session.memoryEnabled
        ? await db.getSessionState(session.id)
        : null;
    final memory = !session.memoryEnabled || character == null
        ? null
        : await db.getCharacterMemory(character.id, worldId);
    final relation = !session.memoryEnabled || character == null
        ? null
        : await db.getCharacterRelation(character.id, worldId);

    // Only unsummarized messages are sent; summarized ones live in the prompt.
    final summaryIndex = state?.summaryIndex ?? 0;
    final history = allMessages
        .where((m) => m.orderIndex >= summaryIndex && m.visibleToAi)
        .toList();

    final affinity = !session.memoryEnabled || character == null
        ? null
        : await _loadAffinity(db, character, worldId);

    final world = await _worldSections(
      db,
      session,
      character,
      history,
      depth: allMessages.length,
      pendingUserInput: pendingUserInput,
    );

    final sections = <PromptSection>[
      if (world.beforeChar != null) world.beforeChar!,
      if (character != null)
        ..._systemPromptSections(
          character,
          adaptation,
          affinity,
          includeExample: !hasUserReply,
        ),
      if (character != null)
        ...await _systemPromptPresetSections(db, character),
      ..._memorySections(
        memory,
        relation,
        skipRelation:
            character != null && MemoryService.hasSkillGrowth(character),
      ),
      if (world.world != null) world.world!,
      if (world.afterChar != null) world.afterChar!,
      if (character != null) ..._trailingInstructionSections(character),
    ];

    // Replace {{char}}/{{user}} placeholders across all injected text.
    final userName = await db.getSetting('user_name') ?? '我';
    final charName = character?.name ?? '';
    final templated = <PromptSection>[
      for (final s in sections)
        (label: s.label, text: applyPlaceholders(s.text, charName, userName)),
    ];

    return (sections: templated, history: history, allMessages: allMessages);
  }

  String? _joinSections(List<PromptSection> sections) {
    if (sections.isEmpty) return null;
    // Expand {{setvar}}/{{getvar}} across the WHOLE assembled prompt, so a
    // variable defined in one preset can be referenced by another.
    return expandStVariables(sections.map((s) => s.text).join('\n\n'));
  }

  /// Estimates the token usage of the next would-be request using the same
  /// variable expansion, prompt-side regex scripts, and history budget trimming
  /// as [_buildRequest].
  Future<TokenUsage> estimateTokenUsage(
    AppDatabase db,
    Session session,
    String userInput,
  ) async {
    final built = await _buildSections(
      db,
      session,
      pendingUserInput: userInput,
    );
    final variables = ScriptVariables(db, session.id);
    final sections = <({String label, int tokens})>[];
    for (final s in built.sections) {
      final expanded = await variables.expandReads(expandStVariables(s.text));
      sections.add((label: s.label, tokens: estimateTokens(expanded)));
    }

    final character = await db.getCharacter(session.characterId);
    final userName = await db.getSetting('user_name') ?? '我';
    final scripts = _parseRegexScripts(character);
    final history = built.history;
    final msgCosts = <int>[];
    for (var i = 0; i < history.length; i++) {
      final m = history[i];
      if (m.type == 'file') continue;
      final depth = history.length - 1 - i;
      if (m.type == 'image') {
        msgCosts.add(estimateTokens('（用户发送了一张图片）') + 4);
        continue;
      }
      final content = (m.role == 'user' || m.role == 'assistant')
          ? applyPromptRegexScripts(
              scripts,
              m.content,
              role: m.role,
              depth: depth,
              charName: character?.name,
              userName: userName,
            )
          : m.content;
      final expanded = await variables.expandReads(content);
      msgCosts.add(estimateTokens(expanded) + 4);
    }
    if (userInput.trim().isNotEmpty) {
      final pending = applyPromptRegexScripts(
        scripts,
        userInput.trim(),
        role: 'user',
        depth: 0,
        charName: character?.name,
        userName: userName,
      );
      msgCosts.add(estimateTokens(await variables.expandReads(pending)) + 4);
    }

    final contextLimit = await _resolveContextLimit(db, session);
    final outputReserve = session.maxTokens ?? 4096;
    final budget = contextLimit - outputReserve;
    final sectionTokens = sections.fold(0, (sum, s) => sum + s.tokens) + 4;
    var historyTokens = msgCosts.fold(0, (sum, c) => sum + c);
    var start = 0;
    while (sectionTokens + historyTokens > budget &&
        msgCosts.length - start > 2) {
      historyTokens -= msgCosts[start];
      start++;
    }

    final worldbookHits = await _diagnoseWorldbookHits(
      db,
      session,
      character,
      built.history,
      depth: built.allMessages.length,
      pendingUserInput: userInput,
    );

    return TokenUsage(
      sections: sections,
      historyTokens: historyTokens,
      contextLimit: contextLimit,
      outputReserve: outputReserve,
      worldbookHits: worldbookHits,
    );
  }

  Future<List<WorldbookHit>> _diagnoseWorldbookHits(
    AppDatabase db,
    Session session,
    Character? character,
    List<Message> history, {
    required int depth,
    String? pendingUserInput,
  }) async {
    final worldbookIds = session.worldbookIdsJson != null
        ? _parseWorldbookIds(session.worldbookIdsJson!)
        : character == null
            ? const <String>{}
            : (await db.getCharacterWorldbookIds(character.id)).toSet();
    final worldCtx = await WorldContextBuilder(db).build(
      worldIds: [session.worldId ?? ''],
      worldbookIds: worldbookIds,
    );
    final textMessages = <String>[
      for (final m in history)
        if (m.type == null || m.type == 'text') m.content,
      if (pendingUserInput != null && pendingUserInput.trim().isNotEmpty)
        pendingUserInput.trim(),
    ];
    final recent = textMessages.length <= MemoryService.worldbookScanMessages
        ? textMessages
        : textMessages.sublist(
            textMessages.length - MemoryService.worldbookScanMessages);
    final recentContext = recent.join('\n');
    final hits = <WorldbookHit>[
      if (character != null)
        ...WorldbookMatcher.diagnose(
          character.worldbookJson,
          recentContext,
          depth: depth,
          recentMessages: textMessages,
          bookName: '内置世界书',
        ).hits,
      ...worldCtx
          .diagnoseEntries(
            recentContext,
            depth: depth,
            recentMessages: textMessages,
          )
          .hits,
    ];
    return hits;
  }

  Future<int> _resolveContextLimit(AppDatabase db, Session session) async {
    ProviderConfig? row;
    if (session.providerId != null && session.providerId!.isNotEmpty) {
      row = await db.getProviderConfig(session.providerId!);
    }
    row ??= await db.getDefaultProviderConfig();
    return row?.contextWindowLimit ?? 32000;
  }

  Set<String> _parseWorldbookIds(String raw) {
    if (raw.isEmpty) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded
            .map((e) => e.toString())
            .where((e) => e.isNotEmpty)
            .toSet();
      }
    } catch (_) {}
    return const {};
  }

  /// Parses a character's `core['regex_scripts']` into the script list used by
  /// [applyPromptRegexScripts] (prompt cleanup) / [applyRegexScripts] (display).
  List<Map<String, dynamic>> _parseRegexScripts(Character? c) {
    try {
      final decoded = c == null ? null : jsonDecode(c.corePersonaJson);
      final scripts = decoded is Map ? decoded['regex_scripts'] : null;
      return scripts is List
          ? [
              for (final s in scripts)
                if (s is Map) Map<String, dynamic>.from(s),
            ]
          : const [];
    } catch (_) {
      return const [];
    }
  }

  /// Reads an image file as a base64 data URL for multimodal input; null when
  /// the file can't be read or exceeds 20 MB.
  Future<String?> _imageDataUrl(String path) async {
    try {
      final file = File(path);
      if (await file.length() > 20 * 1024 * 1024) return null;
      final bytes = await file.readAsBytes();
      return 'data:${_mimeOf(path)};base64,${base64Encode(bytes)}';
    } catch (_) {
      return null;
    }
  }

  String _mimeOf(String path) {
    final lower = path.toLowerCase();
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.gif')) return 'image/gif';
    if (lower.endsWith('.webp')) return 'image/webp';
    if (lower.endsWith('.bmp')) return 'image/bmp';
    return 'image/jpeg';
  }

  static const Set<String> _textExtensions = {
    '.txt', '.md', '.markdown', '.json', '.csv', '.log', '.yaml', '.yml',
    '.xml', '.html', '.htm', '.js', '.ts', '.py', '.dart', '.java', '.c',
    '.cpp', '.h', '.sh', '.bat', '.ini', '.cfg', '.conf',
  };

  /// Reads a text file's content for the model (null when it's not a text
  /// file, is binary, or can't be read). Long files are truncated.
  Future<String?> _readTextFile(String path) async {
    final lower = path.toLowerCase();
    final ext =
        lower.contains('.') ? lower.substring(lower.lastIndexOf('.')) : '';
    if (!_textExtensions.contains(ext)) return null;
    try {
      final chunks = await File(path).openRead(0, 65536).toList();
      final bytes = chunks.expand((c) => c).toList(growable: false);
      if (bytes.contains(0)) return null; // binary
      final text = utf8.decode(bytes, allowMalformed: true).trim();
      if (text.isEmpty) return null;
      return text.length > 8000 ? text.substring(0, 8000) : text;
    } catch (_) {
      return null;
    }
  }

  List<PromptSection> _memorySections(
    CharacterMemory? memory,
    CharacterRelation? relation, {
    bool skipRelation = false,
  }) {
    final sections = <PromptSection>[];
    if (memory != null && memory.summaryText.isNotEmpty) {
      sections.add((label: '历史摘要', text: '【历史摘要】\n${memory.summaryText}'));
    }
    if (memory != null && memory.stateJson.isNotEmpty && memory.stateJson != '{}') {
      final formatted = formatStateForPrompt(memory.stateJson);
      if (formatted.isNotEmpty) {
        sections.add((label: '当前状态', text: '【当前状态】\n$formatted'));
      }
    }
    if (!skipRelation &&
        relation != null &&
        relation.relationJson.isNotEmpty &&
        relation.relationJson != '{}') {
      final formatted = formatRelationForPrompt(relation.relationJson);
      if (formatted.isNotEmpty) {
        sections.add(
            (label: '你与用户的关系', text: '【你与用户的关系】\n$formatted'));
      }
    }
    return sections;
  }

  Future<({
    PromptSection? world,
    PromptSection? beforeChar,
    PromptSection? afterChar,
  })> _worldSections(
    AppDatabase db,
    Session session,
    Character? character,
    List<Message> history, {
    required int depth,
    String? pendingUserInput,
  }) async {
    final worldbookIds = session.worldbookIdsJson != null
        ? _parseWorldbookIds(session.worldbookIdsJson!)
        : character == null
            ? const <String>{}
            : (await db.getCharacterWorldbookIds(character.id)).toSet();
    final worldCtx = await WorldContextBuilder(db).build(
      worldIds: [session.worldId ?? ''],
      worldbookIds: worldbookIds,
    );
    // Only scan text messages (never local file paths from image/file rows).
    final textMessages = <String>[
      for (final m in history)
        if (m.type == null || m.type == 'text') m.content,
      if (pendingUserInput != null && pendingUserInput.trim().isNotEmpty)
        pendingUserInput.trim(),
    ];
    final recent = textMessages.length <= MemoryService.worldbookScanMessages
        ? textMessages
        : textMessages.sublist(
            textMessages.length - MemoryService.worldbookScanMessages);
    final recentContext = recent.join('\n');
    final worldSection = worldCtx.buildWorldSection();
    // The character's own built-in worldbook + bound library/world worldbooks,
    // split by `position` (`before_char` vs default `after_char`) and deduped.
    final charPos = character == null
        ? (beforeChar: const <String>[], afterChar: const <String>[])
        : WorldbookMatcher.triggeredPositioned(
            character.worldbookJson,
            recentContext,
            depth: depth,
            recentMessages: textMessages,
          );
    final libPos = worldCtx.matchedPositionedEntries(
      recentContext,
      depth: depth,
      recentMessages: textMessages,
    );
    final beforeEntries = <String>{
      ...charPos.beforeChar,
      ...libPos.beforeChar,
    }.toList();
    final afterEntries = <String>{
      ...charPos.afterChar,
      ...libPos.afterChar,
    }.where((e) => !beforeEntries.contains(e)).toList();

    return (
      world: worldSection.isEmpty
          ? null
          : (label: '世界', text: worldSection),
      beforeChar: beforeEntries.isEmpty
          ? null
          : (label: '世界书（前置）', text: '【世界书】\n${beforeEntries.join('\n\n')}'),
      afterChar: afterEntries.isEmpty
          ? null
          : (label: '世界书', text: '【世界书】\n${afterEntries.join('\n\n')}'),
    );
  }

  /// Semantic recall: injects the top-K most similar past messages (trimmed
  /// from context) as a `【相关记忆】` section. No-op when the feature is
  /// disabled or no embedding provider is configured.
  Future<String?> _vectorRecallSection(
    AppDatabase db,
    Session session,
    LlmProviderConfig config,
    List<Message> allMessages, {
    required Set<String> inContext,
    required int tokenBudget,
    List<Map<String, dynamic>> regexScripts = const [],
    String? charName,
    String? userName,
  }) async {
    if (await db.getSetting('vector_recall_enabled') != 'true') return null;
    final topK =
        int.tryParse(await db.getSetting('vector_recall_top_k') ?? '') ?? 3;
    final visible = allMessages.where(_canEmbed).toList();
    if (visible.isEmpty) return null;

    // Query with the most recent few messages, and exclude anything still in
    // context (already sent) so recall only brings back trimmed-away content.
    final query = visible
        .skip(visible.length <= MemoryService.worldbookScanMessages
            ? 0
            : visible.length - MemoryService.worldbookScanMessages)
        .map((m) => m.content)
        .join('\n');
    if (query.trim().isEmpty) return null;
    final roleById = {for (final m in visible) m.id: m.role};
    try {
      final hits = await VectorStore(db, config).search(
        query,
        session: session,
        candidates: {
          for (final m in visible)
            if (!inContext.contains(m.id)) m.id: m.content,
        },
        topK: topK,
        minScore: 0.35,
      );
      const header = '【相关记忆】';
      final lines = [header];
      var remaining = tokenBudget - estimateTokens('$header\n\n');
      for (final hit in hits) {
        final cleaned = regexScripts.isEmpty
            ? hit.content.trim()
            : applyPromptRegexScripts(
                regexScripts,
                hit.content,
                role: roleById[hit.id] ?? 'assistant',
                depth: 999,
                charName: charName,
                userName: userName,
              ).trim();
        if (cleaned.isEmpty) continue;
        final line = '- $cleaned';
        final cost = estimateTokens('$line\n');
        if (cost > remaining) continue;
        lines.add(line);
        remaining -= cost;
      }
      return lines.length > 1 ? lines.join('\n') : null;
    } catch (_) {
      return null;
    }
  }

  bool _canEmbed(Message message) => message.visibleToAi &&
      (message.role == 'user' || message.role == 'assistant') &&
      (message.type == null || message.type == 'text') &&
      message.content.trim().isNotEmpty;

  /// Embeds each visible message into the vector store after a turn. Incremental
  /// (dedup by message id) and best-effort.
  Future<void> _updateVectors(
    AppDatabase db,
    Session session,
    LlmProviderConfig config,
    int revision,
    bool Function() isLatest,
  ) async {
    try {
      if (!session.memoryEnabled) return;
      if (await db.getSetting('vector_recall_enabled') != 'true') return;
      if (config.embeddingModel?.isNotEmpty != true) return;
      final store = VectorStore(db, config);
      final existingRows = await db.getMemoryVectors(
        session.characterId,
        session.worldId ?? '',
        store.kind,
      );
      final existingContentById = <String, String>{
        for (final row in existingRows) row.id: row.content,
      };
      final messages = await db.getMessages(session.id);
      for (final m in messages.where(_canEmbed)) {
        if (revision != db.dataRevision || !isLatest()) return;
        if (existingContentById[m.id] == m.content) continue;
        await store.upsert(message: m, session: session, revision: revision);
      }
    } catch (_) {
      // Vector recall is best-effort — never surface errors to the user.
    }
  }

  /// Invalidates any in-flight background memory job for [sessionId] so a
  /// manual user edit in MemoryEditorSheet cannot be overwritten by a stale
  /// extraction finishing moments later.
  void invalidateMemoryJob(String sessionId) {
    _memoryJobs.remove(sessionId);
  }

  Future<void> _runMemoryUpdate(AppDatabase db, String sessionId, int revision) async {
    final job = Object();
    _memoryJobs[sessionId] = job;
    bool isLatest() =>
        revision == db.dataRevision && identical(_memoryJobs[sessionId], job);
    try {
      final session = await db.getSession(sessionId);
      if (session == null || !session.memoryEnabled || !isLatest()) return;
      final character = await db.getCharacter(session.characterId);
      if (character == null ||
          character.builtInKey != null ||
          character.sourceType == 'assistant') {
        return;
      }
      final config = await resolveProvider(
        db,
        ref.read(secureKeyStoreProvider),
        providerId: session.providerId,
      );
      if (config == null || !isLatest()) return;
      await MemoryService(db).updateAfterTurn(
        sessionId,
        MemoryService.buildProvider(config),
        isLatest: isLatest,
      );
      if (isLatest()) await _updateVectors(db, session, config, revision, isLatest);
    } catch (_) {
      // Memory update is best-effort — never surface errors to the user.
    } finally {
      if (identical(_memoryJobs[sessionId], job)) _memoryJobs.remove(sessionId);
    }
  }

  List<PromptSection> _systemPromptSections(
    Character character,
    CharacterAdaptation? adaptation,
    Map<String, dynamic>? affinity, {
    bool includeExample = true,
  }) {
    Map<String, dynamic> core;
    try {
      core = jsonDecode(character.corePersonaJson) as Map<String, dynamic>;
    } catch (_) {
      core = const {};
    }

    final sections = <PromptSection>[];
    final description = core['description']?.toString() ?? '';
    final personality = core['personality']?.toString() ?? '';
    final scenario = core['scenario']?.toString() ?? '';
    final systemPrompt = core['system_prompt']?.toString() ?? '';
    final mesExample = core['mes_example']?.toString() ?? '';
    final firstMes = core['first_mes']?.toString() ?? '';

    if (description.isNotEmpty) {
      sections.add((label: '角色设定', text: '【角色设定】\n$description'));
    }
    if (personality.isNotEmpty) {
      sections.add((label: '性格', text: '【性格】\n$personality'));
    }
    if (scenario.isNotEmpty) {
      sections.add((label: '场景', text: '【场景】\n$scenario'));
    }
    final virtualAge = character.virtualAge?.trim() ?? '';
    final realAge = character.realAge?.trim() ?? '';
    if (virtualAge.isNotEmpty || realAge.isNotEmpty) {
      final lines = <String>[
        if (virtualAge.isNotEmpty) '角色对外呈现/自称的年龄：$virtualAge',
        if (realAge.isNotEmpty)
          '设定内实际年龄：$realAge（幕后设定，仅用于判断角色已成年；被问及年龄时不按这个回答）',
      ];
      if (virtualAge.isNotEmpty && realAge.isNotEmpty) {
        lines.add('被问及年龄时，按「角色对外呈现/自称的年龄」回答。');
      }
      sections.add((label: '年龄', text: '【年龄】\n${lines.join('\n')}'));
    }
    // Raw skill/system prompt — added without a 【】 header.
    if (systemPrompt.isNotEmpty) {
      sections.add((label: '系统提示', text: systemPrompt));
    }
    if (mesExample.isNotEmpty) {
      sections.add((label: '对话示例', text: '【对话示例】\n$mesExample'));
    }
    if (affinity != null && affinity.isNotEmpty) {
      sections.add(
          (label: '好感度状态', text: '【好感度状态】\n${jsonEncode(affinity)}'));
    }
    // The opening example is dropped once the user has replied (redundant).
    if (firstMes.isNotEmpty && includeExample) {
      sections.add((label: '开场白示例', text: '【开场白示例】\n$firstMes'));
    }

    // World-bound adaptation persona (world rules/state are injected via
    // [_worldSections] so chat/group/story share one path).
    final persona = _adaptationPersona(adaptation);
    if (persona.isNotEmpty) {
      sections.add((label: '世界适配', text: '【世界适配】\n$persona'));
    }

    return sections;
  }

  /// Highest-priority trailing instructions placed at the end of the system
  /// prompt (after presets, memory, and worldbooks). Regular RP characters keep
  /// the default OOC/message-handling guide even when `post_history_instructions`
  /// is set; built-in assistants only emit their own non-RP instruction.
  List<PromptSection> _trailingInstructionSections(Character character) {
    Map<String, dynamic> core;
    try {
      core = jsonDecode(character.corePersonaJson) as Map<String, dynamic>;
    } catch (_) {
      core = const {};
    }
    final postHistory =
        (core['post_history_instructions'] ?? '').toString().trim();
    final isAssistant =
        character.builtInKey != null || character.sourceType == 'assistant';
    final sections = <PromptSection>[];
    if (!isAssistant) {
      sections.add((label: '用户消息处理', text: _defaultMessageHandling));
    }
    if (postHistory.isNotEmpty) {
      sections.add((label: '后置指令', text: '【后置指令】\n$postHistory'));
    }
    return sections;
  }

  /// The character's bound system-prompt presets, injected as raw sections
  /// (no 【】 header, matching the raw system_prompt section).
  Future<List<PromptSection>> _systemPromptPresetSections(
    AppDatabase db,
    Character character,
  ) async {
    final presets = await db.getSystemPromptPresetsForCharacter(character.id);
    return [
      for (final p in presets)
        if (p.content.trim().isNotEmpty)
          (label: '系统提示词预设', text: p.content.trim()),
    ];
  }

  /// Resolves the skill growth state for a character in a world: the per-world
  /// stored state if present, otherwise the seed from `core['affinity']`.
  Future<Map<String, dynamic>?> _loadAffinity(
    AppDatabase db,
    Character character,
    String worldId,
  ) async {
    Map<String, dynamic> core;
    try {
      core = jsonDecode(character.corePersonaJson) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
    final seedRaw = core['affinity'];
    if (seedRaw is! Map || seedRaw.isEmpty) return null;
    final seed = Map<String, dynamic>.from(seedRaw);

    final row = await db.getCharacterAffinity(character.id, worldId);
    if (row != null) {
      try {
        final a = jsonDecode(row.affinityJson) as Map<String, dynamic>;
        if (a.isNotEmpty) return a;
      } catch (_) {}
    }
    return seed;
  }

  String _adaptationPersona(CharacterAdaptation? adaptation) {
    if (adaptation == null) return '';
    try {
      final map = jsonDecode(adaptation.adaptationJson) as Map<String, dynamic>;
      return (map['persona'] ?? '').toString().trim();
    } catch (_) {
      return '';
    }
  }
}

/// Mutable per-session streaming state held by [ChatController]. Kept out of
/// [ChatUiState] (which is immutable) so the map is cheap to copy per delta.
class _SessionStream {
  _SessionStream(this.revision);

  final int revision;
  LlmProvider? provider;
  final StringBuffer buffer = StringBuffer();
  bool cancelling = false;
}
