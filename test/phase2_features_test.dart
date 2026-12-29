import 'dart:convert';
import 'dart:math';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paracosm/core/commands/script_variables.dart';
import 'package:paracosm/core/db/database.dart';
import 'package:paracosm/core/providers/db_providers.dart';
import 'package:paracosm/core/world/world_context.dart';
import 'package:paracosm/features/chat/data/session_repository.dart';
import 'package:paracosm/features/chat/presentation/chat_controller.dart';
import 'package:paracosm/features/chat/presentation/widgets/message_bubble.dart';

void main() {
  test('selectSwipe switches native candidates even with memoryEnabled=true',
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
      id: 'm1',
      sessionId: 's1',
      role: 'assistant',
      content: '候选二',
      orderIndex: 1,
      timestamp: 1,
      metadata: Value(jsonEncode({
        'swipes': ['候选一', '候选二', '候选三'],
        'swipe_id': 1,
      })),
    ));

    await SessionRepository(db).selectSwipe('m1', 2);
    final updated = (await db.getMessage('m1'))!;
    expect(updated.content, '候选三');
    final meta = jsonDecode(updated.metadata) as Map<String, dynamic>;
    expect(meta['swipe_id'], 2);
  });

  test('splitThinkBlocks extracts closed and streaming think blocks', () {
    final closed = splitThinkBlocks('<think>先想一下</think>\n正式回复');
    expect(closed.thinking, '先想一下');
    expect(closed.answer, '正式回复');
    expect(closed.isThinkingOpen, isFalse);

    final streaming = splitThinkBlocks('<think>正在推理...');
    expect(streaming.thinking, '正在推理...');
    expect(streaming.answer, '');
    expect(streaming.isThinkingOpen, isTrue);

    final multi = splitThinkBlocks(
      '<thought>第一段</thought>正文前半<reasoning>第二段</reasoning>后半',
    );
    expect(multi.thinking, '第一段\n\n第二段');
    expect(multi.answer, '正文前半后半');
    expect(multi.isThinkingOpen, isFalse);

    final plain = splitThinkBlocks('普通回复');
    expect(plain.thinking, isNull);
    expect(plain.answer, '普通回复');
    expect(plain.isThinkingOpen, isFalse);
  });

  test('WorldbookMatcher honors probability and group exclusion', () {
    final book = jsonEncode({
      'entries': [
        {
          'keys': ['雨'],
          'content': '高优先级天气',
          'group': 'weather',
          'priority': 20,
        },
        {
          'keys': ['雨'],
          'content': '低优先级天气',
          'group': 'weather',
          'priority': 10,
        },
        {
          'keys': ['雨'],
          'content': '绝不触发',
          'probability': 0,
        },
        {
          'keys': ['雨'],
          'content': '必定触发',
          'probability': 100,
        },
      ],
    });

    final hits = WorldbookMatcher.triggered(book, '外面下雨了', random: Random(1));
    expect(hits, contains('高优先级天气'));
    expect(hits, isNot(contains('低优先级天气')));
    expect(hits, isNot(contains('绝不触发')));
    expect(hits, contains('必定触发'));
  });

  test('estimateTokenUsage applies prompt regex, variables, and skips file rows',
      () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db.insertCharacter(CharactersCompanion.insert(
      id: 'c1',
      name: '宁宁',
      corePersonaJson: jsonEncode({
        'description': '地点：{{getvar::loc}}',
        'regex_scripts': [
          {
            'findRegex': r'/<TTL>[\s\S]*?<\/TTL>/g',
            'replaceString': '',
            'promptOnly': true,
            'placement': [2],
          },
        ],
      }),
      sourceType: 'manual',
      createdAt: 1,
      updatedAt: 1,
    ));
    await db.insertSession(SessionsCompanion.insert(
      id: 's1', characterId: 'c1', createdAt: 1, updatedAt: 1, lastMessageAt: 1,
    ));
    await ScriptVariables(db, 's1').set('loc', '旧图书馆二楼阅览室');
    await db.insertMessage(MessagesCompanion.insert(
      id: 'm1',
      sessionId: 's1',
      role: 'assistant',
      content: '你好<TTL>${'面板噪音' * 200}</TTL>',
      orderIndex: 0,
      timestamp: 1,
    ));
    await db.insertMessage(MessagesCompanion.insert(
      id: 'm2',
      sessionId: 's1',
      role: 'user',
      type: const Value('file'),
      content: '/very/long/local/path/${'x' * 500}.txt',
      orderIndex: 1,
      timestamp: 2,
    ));

    final container = ProviderContainer(
      overrides: [dbProvider.overrideWithValue(db)],
    );
    addTearDown(container.dispose);
    final session = (await db.getSession('s1'))!;
    final usage = await container
        .read(chatControllerProvider.notifier)
        .estimateTokenUsage(db, session, '');

    // Prompt regex stripped the 800-char <TTL> block and skipped the file row.
    expect(usage.historyTokens, lessThan(20));
  });
}
