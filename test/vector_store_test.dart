import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paracosm/core/db/database.dart';
import 'package:paracosm/core/memory/vector_store.dart';
import 'package:paracosm/core/network/llm/llm_provider.dart';
import 'package:paracosm/core/network/llm/mock_stream_provider.dart';
import 'package:paracosm/core/network/llm/provider_config.dart';

class _EmbeddingProvider extends MockStreamProvider {
  Future<void> Function()? beforeEmbed;

  @override
  Future<List<double>> embed(String text) async {
    await beforeEmbed?.call();
    return text == '相关' ? [1, 0] : [0, 1];
  }
}

void main() {
  test(
    'recall ranks eligible live messages and cannot recreate a recalled vector',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      await db.insertCharacter(
        CharactersCompanion.insert(
          id: 'c1',
          name: '角色',
          corePersonaJson: '{}',
          sourceType: 'manual',
          createdAt: 1,
          updatedAt: 1,
        ),
      );
      await db.insertSession(
        SessionsCompanion.insert(
          id: 's1',
          characterId: 'c1',
          createdAt: 1,
          updatedAt: 1,
          lastMessageAt: 1,
        ),
      );
      final session = (await db.getSession('s1'))!;
      final provider = _EmbeddingProvider();
      final store = VectorStore(
        db,
        LlmProviderConfig(
          id: 'p1',
          name: '服务',
          type: ProviderType.openaiCompatible,
          baseUrl: 'https://provider.example/v1',
          model: 'chat',
          embeddingModel: 'embed',
        ),
        provider: provider,
      );

      Future<Message> add(String id, String content, int index) async {
        await db.insertMessage(
          MessagesCompanion.insert(
            id: id,
            sessionId: session.id,
            role: 'user',
            content: content,
            orderIndex: index,
            timestamp: 1,
          ),
        );
        return (await db.getMessage(id))!;
      }

      final eligible = await add('eligible', '另一条', 0);
      final inContext = await add('in-context', '相关', 1);
      for (final message in [eligible, inContext]) {
        await store.upsert(
          message: message,
          session: session,
          revision: db.dataRevision,
        );
      }
      final hits = await store.search(
        '相关',
        session: session,
        candidates: {eligible.id: eligible.content},
        topK: 1,
      );
      expect(hits.single.id, eligible.id);

      // With a positive minScore, orthogonal candidate (score 0.0) is filtered out.
      final filtered = await store.search(
        '相关',
        session: session,
        candidates: {eligible.id: eligible.content},
        topK: 1,
        minScore: 0.35,
      );
      expect(filtered, isEmpty);

      final recalled = await add('recalled', '相关', 2);
      final started = Completer<void>();
      final resume = Completer<void>();
      provider.beforeEmbed = () {
        started.complete();
        return resume.future;
      };
      final indexing = store.upsert(
        message: recalled,
        session: session,
        revision: db.dataRevision,
      );
      await started.future;
      await db.deleteMessage(recalled.id);
      resume.complete();
      await indexing;
      expect(await db.getMemoryVector(recalled.id), isNull);
      await db.deleteMessage(eligible.id);
      expect(await db.getMemoryVector(eligible.id), isNull);
    },
  );
  test('cosineSimilarity returns 1 for identical vectors', () {
    expect(VectorStore.cosineSimilarity([1, 0], [1, 0]), closeTo(1.0, 1e-9));
    expect(VectorStore.cosineSimilarity([1, 1], [1, 1]), closeTo(1.0, 1e-9));
  });

  test('cosineSimilarity returns 0 for orthogonal vectors', () {
    expect(VectorStore.cosineSimilarity([1, 0], [0, 1]), closeTo(0.0, 1e-9));
  });

  test('cosineSimilarity handles zero vectors and mismatched lengths', () {
    expect(VectorStore.cosineSimilarity([0, 0], [1, 0]), 0.0);
    expect(VectorStore.cosineSimilarity([1, 0], [1, 0, 0]), 0.0);
  });
}
