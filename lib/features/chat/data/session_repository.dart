import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../../core/db/database.dart';
import '../../../core/utils/app_exception.dart';
import '../../../core/utils/prompt_template.dart';
import 'sillytavern_chat_import.dart';

class SessionRepository {
  SessionRepository(this._db);

  final AppDatabase _db;
  static final _uuid = const Uuid();

  /// Switches the active candidate reply (`swipes[index]`) on a native message
  /// (stored at top-level `metadata['swipes']`) or an imported ST message
  /// (stored under `metadata['sillytavern']['swipes']`).
  Future<void> selectSwipe(String messageId, int index) =>
      _db.transaction(() async {
        final message = await _db.getMessage(messageId);
        if (message == null) throw AppException('消息已不存在');
        final metadata = _decodeMetadata(message.metadata);
        final nativeSwipes = metadata['swipes'];
        if (nativeSwipes is List) {
          if (index < 0 ||
              index >= nativeSwipes.length ||
              nativeSwipes[index] is! String) {
            throw AppException('候选回复无效');
          }
          metadata['swipe_id'] = index;
          await (_db.update(_db.messages)
                ..where((row) => row.id.equals(messageId)))
              .write(MessagesCompanion(
            content: Value(nativeSwipes[index] as String),
            metadata: Value(jsonEncode(metadata)),
          ));
          await _db.deleteMemoryVectorsByIds([messageId]);
          return;
        }
        await _selectImportedSwipeInTx(message, metadata, index);
      });

  Future<void> selectImportedSwipe(String messageId, int index) =>
      _db.transaction(() async {
        final message = await _db.getMessage(messageId);
        if (message == null) throw AppException('消息已不存在');
        final metadata = _decodeMetadata(message.metadata);
        await _selectImportedSwipeInTx(message, metadata, index);
      });

  Future<void> _selectImportedSwipeInTx(
    Message message,
    Map<String, dynamic> metadata,
    int index,
  ) async {
    final fields = metadata['sillytavern'] as Map<String, dynamic>?;
    final candidates = fields?['swipes'];
    if (candidates is! List ||
        index < 0 ||
        index >= candidates.length ||
        candidates[index] is! String) {
      throw AppException('候选回复无效');
    }
    final session = await _db.getSession(message.sessionId);
    if (session == null || session.memoryEnabled) {
      throw AppException('请先关闭会话记忆，再切换导入的候选回复');
    }
    fields!['swipe_id'] = index;
    await (_db.update(_db.messages)
          ..where((row) => row.id.equals(message.id)))
        .write(MessagesCompanion(
      content: Value(candidates[index] as String),
      metadata: Value(jsonEncode(metadata)),
    ));
    await _db.deleteMemoryVectorsByIds([message.id]);
  }

  Map<String, dynamic> _decodeMetadata(String raw) {
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map<String, dynamic>
          ? Map<String, dynamic>.from(decoded)
          : <String, dynamic>{};
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  Future<String> importSillyTavernChat({
    required String sourceSessionId,
    required String text,
  }) async {
    final messages = parseSillyTavernChat(text);
    return _db.transaction(() async {
      final source = await _db.getSession(sourceSessionId);
      if (source == null) throw AppException('原会话已不存在');
      final now = DateTime.now().millisecondsSinceEpoch;
      final id = _uuid.v4();
      await _db.insertSession(SessionsCompanion.insert(
        id: id,
        characterId: source.characterId,
        worldId: Value(source.worldId),
        adaptationId: Value(source.adaptationId),
        title: const Value('导入的酒馆聊天'),
        memoryEnabled: const Value(false),
        createdAt: now,
        updatedAt: now,
        lastMessageAt: now,
      ));
      for (final (index, message) in messages.indexed) {
        await _db.insertMessage(MessagesCompanion.insert(
          id: _uuid.v4(),
          sessionId: id,
          role: message.role,
          content: message.content,
          orderIndex: index,
          timestamp: message.timestamp ?? now,
          visibleToAi: Value(message.visibleToAi),
          metadata: Value(message.metadata),
        ));
      }
      return id;
    });
  }

  /// Creates a session bound to a character's adaptation for [worldId]
  /// (default adaptation when null/empty). [openingMessage] overrides the
  /// character's `first_mes` as the first assistant message.
  Future<String> createSession(
    String characterId, {
    String? worldId,
    String? openingMessage,
    List<String>? worldbookIds,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    // Normalize the default world to '' (not NULL), matching relations /
    // affinities / memories, so the "default" spelling is uniform.
    final normalizedWorldId = (worldId == null || worldId.isEmpty) ? '' : worldId;
    final adaptation = await _db.getAdaptation(characterId, normalizedWorldId);
    final id = _uuid.v4();

    await _db.insertSession(SessionsCompanion.insert(
      id: id,
      characterId: characterId,
      worldId: Value(normalizedWorldId),
      adaptationId: Value(adaptation?.id),
      worldbookIdsJson:
          Value(worldbookIds == null ? null : jsonEncode(worldbookIds)),
      createdAt: now,
      updatedAt: now,
      lastMessageAt: now,
    ));

    // Empty session state so the memory system can update in place.
    await _db.upsertSessionState(SessionStatesCompanion.insert(
      sessionId: id,
      updatedAt: now,
    ));

    final opening = (openingMessage?.trim() ?? '').isNotEmpty
        ? openingMessage!.trim()
        : await _firstMessage(characterId);
    if (opening.isNotEmpty) {
      await _db.insertMessage(MessagesCompanion.insert(
        id: _uuid.v4(),
        sessionId: id,
        role: 'assistant',
        content: opening,
        orderIndex: 0,
        timestamp: now,
      ));
    }

    return id;
  }

  /// Opening greetings for the character: `first_mes` first, then unique
  /// `alternate_greetings`. Empty when the character has none.
  Future<List<String>> getGreetings(String characterId) async {
    final character = await _db.getCharacter(characterId);
    if (character == null) return const [];
    final userName = await _db.getSetting('user_name') ?? '我';
    try {
      final core = jsonDecode(character.corePersonaJson) as Map<String, dynamic>;
      final List<String> greetings;
      // Prefer the cached Chinese translations when they exist.
      final zh = core['greetings_zh'];
      if (zh is List && zh.isNotEmpty) {
        greetings = List<String>.from(zh.map((e) => e.toString().trim()))
            .where((s) => s.isNotEmpty)
            .toList();
      } else {
        greetings = [];
        final first = (core['first_mes'] ?? '').toString().trim();
        if (first.isNotEmpty) greetings.add(first);
        final alts = core['alternate_greetings'];
        if (alts is List) {
          for (final a in alts) {
            final s = a.toString().trim();
            if (s.isNotEmpty && !greetings.contains(s)) greetings.add(s);
          }
        }
      }
      return [
        for (final g in greetings)
          applyPlaceholders(g, character.name, userName),
      ];
    } catch (_) {
      return const [];
    }
  }

  /// Returns the existing session for [characterId]/[worldId], or creates one.
  Future<String> getOrCreateSession(
    String characterId, {
    String? worldId,
    String? openingMessage,
    List<String>? worldbookIds,
  }) async {
    final existing = await _db.getSessionForCharacter(characterId, worldId);
    if (existing != null) {
      if (worldbookIds != null) {
        await _db.updateSession(existing.id, SessionsCompanion(
          worldbookIdsJson: Value(jsonEncode(worldbookIds)),
        ));
      }
      return existing.id;
    }
    return createSession(
      characterId,
      worldId: worldId,
      openingMessage: openingMessage,
      worldbookIds: worldbookIds,
    );
  }

  Future<void> deleteSession(String id) => _db.deleteSession(id);

  Future<String> _firstMessage(String characterId) async {
    final character = await _db.getCharacter(characterId);
    if (character == null) return '';
    final userName = await _db.getSetting('user_name') ?? '我';
    try {
      final core = jsonDecode(character.corePersonaJson) as Map<String, dynamic>;
      final zh = core['greetings_zh'];
      final text = (zh is List && zh.isNotEmpty)
          ? zh.first.toString().trim()
          : (core['first_mes'] ?? '').toString().trim();
      return applyPlaceholders(text, character.name, userName);
    } catch (_) {
      return '';
    }
  }
}
