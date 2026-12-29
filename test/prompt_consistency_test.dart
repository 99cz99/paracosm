import 'dart:convert';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paracosm/core/db/database.dart';
import 'package:paracosm/core/providers/db_providers.dart';
import 'package:paracosm/core/world/world_context.dart';
import 'package:paracosm/features/chat/presentation/chat_controller.dart';
import 'package:paracosm/features/group_chat/data/group_service.dart';

void main() {
  test('WorldbookMatcher.triggeredPositioned separates before_char and after_char', () {
    final bookJson = jsonEncode({
      'entries': [
        {
          'comment': '前置',
          'keys': ['魔法'],
          'content': '前置世界观',
          'position': 'before_char',
          'enabled': true,
        },
        {
          'comment': '后置',
          'keys': ['魔法'],
          'content': '后置设定',
          'position': 'after_char',
          'enabled': true,
        },
      ],
    });
    final res = WorldbookMatcher.triggeredPositioned(bookJson, '聊聊魔法吧');
    expect(res.beforeChar, ['前置世界观']);
    expect(res.afterChar, ['后置设定']);
  });

  test('Single chat prompt puts before_char first, includes mes_example, puts post_history last, and counts pendingUserInput', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [dbProvider.overrideWithValue(db)],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });

    await db.insertCharacter(CharactersCompanion.insert(
      id: 'c1',
      name: '艾琳',
      corePersonaJson: jsonEncode({
        'description': '图书管理员',
        'mes_example': '<START>\n艾琳：请保持安静。',
        'post_history_instructions': '始终用简短句回复',
      }),
      worldbookJson: Value(jsonEncode({
        'entries': [
          {
            'comment': '前置规则',
            'keys': ['禁书'],
            'content': '禁书区规则',
            'position': 'before_char',
            'enabled': true,
          },
          {
            'comment': '后置规则',
            'keys': ['禁书'],
            'content': '禁书目录',
            'position': 'after_char',
            'enabled': true,
          },
        ],
      })),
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
    final session = (await db.getSession('s1'))!;
    final controller = container.read(chatControllerProvider.notifier);

    final emptyUsage = await controller.estimateTokenUsage(db, session, '');
    final pendingUsage =
        await controller.estimateTokenUsage(db, session, '我想看看禁书区的藏书');

    // Pending user input increases historyTokens.
    expect(pendingUsage.historyTokens, greaterThan(emptyUsage.historyTokens));

    final labels = pendingUsage.sections.map((s) => s.label).toList();
    expect(labels, contains('对话示例'));
    expect(labels, contains('用户消息处理'));
    expect(labels, contains('后置指令'));
    expect(labels.first, '世界书（前置）');
    expect(labels.last, '后置指令');
    expect(labels.indexOf('世界书'), lessThan(labels.indexOf('后置指令')));
  });

  test('GroupService.buildRequest injects member built-in worldbook and age context', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    await db.insertCharacter(CharactersCompanion.insert(
      id: 'c1',
      name: '艾琳',
      corePersonaJson: jsonEncode({'description': '精灵法师'}),
      worldbookJson: Value(jsonEncode({
        'entries': [
          {
            'comment': '秘银',
            'keys': ['秘银'],
            'content': '秘银能增幅法术',
            'enabled': true,
          },
        ],
      })),
      virtualAge: const Value('外表18岁'),
      realAge: const Value('实际300岁'),
      sourceType: 'manual',
      createdAt: 1,
      updatedAt: 1,
    ));
    await db.insertGroup(GroupsCompanion.insert(
      id: 'g1',
      name: '冒险小队',
      createdAt: 1,
      updatedAt: 1,
      lastMessageAt: 1,
    ));
    await db.insertMember(GroupMembersCompanion.insert(
      id: 'm1',
      groupId: 'g1',
      characterId: 'c1',
      joinOrder: 0,
    ));
    await db.insertGroupMessage(GroupMessagesCompanion.insert(
      id: 'gm1',
      groupId: 'g1',
      role: 'user',
      content: '这把秘银法杖怎么样？',
      orderIndex: 0,
      timestamp: 1,
    ));

    final req = await GroupService(db).buildRequest('g1');
    expect(req.systemPrompt, contains('秘银能增幅法术'));
    expect(req.systemPrompt, contains('外表18岁'));
    expect(req.systemPrompt, contains('实际300岁'));
  });
}
