import 'dart:async';

import 'package:paracosm/core/backup/backup_service.dart';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paracosm/core/db/database.dart';
import 'package:paracosm/core/network/llm/llm_provider.dart';
import 'package:paracosm/features/chat/data/memory_service.dart';

/// A deterministic fake LLM that returns valid JSON for extraction prompts and
/// a short text for summary prompts, keyed on the prompt content.
class _FakeMemoryProvider implements LlmProvider {
  _FakeMemoryProvider({this.beforeReply});

  final Future<void> Function()? beforeReply;
  @override
  String get id => 'fake-memory';

  @override
  ProviderType get type => ProviderType.openaiCompatible;

  @override
  Stream<ChatChunk> streamChat(ChatRequest request) async* {
    await beforeReply?.call();
    final prompt = request.messages.last.content;
    final String reply;
    if (prompt.contains('状态 JSON')) {
      // Merged extraction prompt: one call returns both state and relation.
      reply = '{"state":{"scene":"图书馆","facts":["已聊多轮"],"items":["书签"]},'
          '"relation":{"affection":50,"trust":40,"intimacy":30,"notes":"关系升温"}}';
    } else {
      reply = '摘要：在图书馆聊天，关系逐渐升温。';
    }
    yield ChatChunk(textDelta: reply);
    yield ChatChunk(finishReason: 'stop');
  }

  @override
  Future<void> cancel() async {}

  @override
  bool get supportsEmbeddings => false;

  @override
  Future<List<double>> embed(String text) async =>
      throw UnsupportedError('no embeddings');
}

void main() {
  test('20+ turns update state, relation, and produce a rolling summary',
      () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());

    await db.insertCharacter(CharactersCompanion.insert(
      id: 'c1',
      name: '宁宁',
      corePersonaJson: '{}',
      sourceType: 'manual',
      createdAt: 1,
      updatedAt: 1,
    ));
    await db.insertSession(SessionsCompanion.insert(
      id: 's1',
      characterId: 'c1',
      createdAt: 1,
      updatedAt: 1,
      lastMessageAt: 1,
    ));

    // Gaps model recalled messages and invisible command messages.
    for (var i = 0; i < 24; i++) {
      await db.insertMessage(MessagesCompanion.insert(
        id: 'm$i',
        sessionId: 's1',
        role: i.isEven ? 'user' : 'assistant',
        content: '消息 $i',
        orderIndex: i * 3,
        timestamp: i,
      ));
    }

    await MemoryService(db).updateAfterTurn('s1', _FakeMemoryProvider());

    // State changed from the default '{}' (now world-scoped memory).
    final memory = await db.getCharacterMemory('c1', '');
    expect(memory, isNotNull);
    expect(memory!.stateJson, contains('图书馆'));

    // Relation changed from the default '{}'.
    final relation = await db.getCharacterRelation('c1', '');
    expect(relation, isNotNull);
    expect(relation!.relationJson, contains('affection'));

    // Rolling summary happened (world-scoped): text non-empty; summaryIndex
    // stays session-scoped and advances past the summarized messages.
    expect(memory.summaryText, isNotEmpty);
    final state = await db.getSessionState('s1');
    expect(state, isNotNull);
    expect(state!.summaryIndex, 60);
    for (var i = 19; i < 24; i++) {
      await db.deleteMessage('m$i');
    }
    expect(await db.nextOrderIndex('s1'), 60);

    await db.close();
  });

  test('restoring the same session rejects pre-restore memory writes', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db.insertCharacter(CharactersCompanion.insert(
      id: 'c1', name: 'Test', corePersonaJson: '{}', sourceType: 'manual',
      createdAt: 1, updatedAt: 1,
    ));
    await db.insertSession(SessionsCompanion.insert(
      id: 's1', characterId: 'c1', createdAt: 1, updatedAt: 1, lastMessageAt: 1,
    ));
    await db.insertMessage(MessagesCompanion.insert(
      id: 'm1', sessionId: 's1', role: 'user', content: 'Test message',
      orderIndex: 0, timestamp: 1,
    ));
    final backup = BackupService(db);
    final snapshot = await backup.exportAll();
    final revision = db.dataRevision;
    final started = Completer<void>();
    final resume = Completer<void>();
    final update = MemoryService(db).updateAfterTurn(
      's1',
      _FakeMemoryProvider(beforeReply: () {
        started.complete();
        return resume.future;
      }),
    );
    await started.future;
    try {
      await backup.importAll(snapshot);
      expect(db.dataRevision, greaterThan(revision));
      expect(await db.getSession('s1'), isNotNull);
    } finally {
      resume.complete();
      await update;
    }
    expect(await db.getCharacterMemory('c1', ''), isNull);
    expect(await db.getCharacterRelation('c1', ''), isNull);
  });

  test('deleting a session while extraction runs cannot recreate its memory',
      () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db.insertCharacter(CharactersCompanion.insert(
      id: 'c1', name: '宁宁', corePersonaJson: '{}', sourceType: 'manual',
      createdAt: 1, updatedAt: 1,
    ));
    await db.insertSession(SessionsCompanion.insert(
      id: 's1', characterId: 'c1', createdAt: 1, updatedAt: 1, lastMessageAt: 1,
    ));
    await db.insertMessage(MessagesCompanion.insert(
      id: 'm1', sessionId: 's1', role: 'user', content: '你好',
      orderIndex: 0, timestamp: 1,
    ));
    final started = Completer<void>();
    final resume = Completer<void>();
    final update = MemoryService(db).updateAfterTurn('s1',
        _FakeMemoryProvider(beforeReply: () {
      started.complete();
      return resume.future;
    }));
    await started.future;
    await db.deleteSession('s1');
    resume.complete();
    await update;

    expect(await db.getCharacterMemory('c1', ''), isNull);
    expect(await db.getCharacterRelation('c1', ''), isNull);
  });

  test('session with memoryEnabled=false skips extraction and preserves live memory on delete',
      () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db.insertCharacter(CharactersCompanion.insert(
      id: 'c1', name: '宁宁', corePersonaJson: '{}', sourceType: 'manual',
      createdAt: 1, updatedAt: 1,
    ));
    await db.upsertCharacterMemory(CharacterMemoriesCompanion.insert(
      characterId: 'c1', worldId: const Value(''), stateJson: const Value('{"place":"书房"}'),
      summaryText: const Value('原有记忆'), updatedAt: 1,
    ));
    await db.insertSession(SessionsCompanion.insert(
      id: 'imported', characterId: 'c1', memoryEnabled: const Value(false),
      createdAt: 1, updatedAt: 1, lastMessageAt: 1,
    ));
    await db.insertMessage(MessagesCompanion.insert(
      id: 'm1', sessionId: 'imported', role: 'user', content: '你好',
      orderIndex: 0, timestamp: 1,
    ));

    await MemoryService(db).updateAfterTurn('imported', _FakeMemoryProvider());
    expect((await db.getCharacterMemory('c1', ''))?.summaryText, '原有记忆');

    await db.deleteSession('imported');
    expect((await db.getCharacterMemory('c1', ''))?.summaryText, '原有记忆');
  });
}
