import 'dart:convert';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paracosm/core/db/database.dart';
import 'package:paracosm/features/assistant/data/assistant_tools.dart';

Future<AppDatabase> _setupDb() async {
  final db = AppDatabase.forTesting(NativeDatabase.memory());
  await db.insertCharacter(CharactersCompanion.insert(
    id: 'c1',
    name: '艾琳',
    corePersonaJson: jsonEncode({
      'description': '旧描述',
      'personality': '温柔',
      'first_mes': '你好',
    }),
    sourceType: 'manual',
    createdAt: 1,
    updatedAt: 1,
  ));
  await db.insertCharacter(CharactersCompanion.insert(
    id: 'a1',
    name: '角色制作助手',
    corePersonaJson: '{}',
    sourceType: 'assistant',
    builtInKey: const Value('char-helper'),
    createdAt: 1,
    updatedAt: 1,
  ));
  await db.insertWorld(WorldsCompanion.insert(
    id: 'w1',
    name: '星尘学院',
    description: const Value('魔法学院'),
    rulesJson: Value(jsonEncode({'text': '旧规则'})),
    createdAt: 1,
    updatedAt: 1,
  ));
  await db.insertWorldbook(WorldbooksCompanion.insert(
    id: 'wb1',
    name: '魔法设定',
    bookJson: Value(jsonEncode({
      'entries': [
        {'comment': '火球术', 'keys': ['火球'], 'content': '基础火系法术'},
      ],
    })),
    createdAt: 1,
    updatedAt: 1,
  ));
  await db.insertSession(SessionsCompanion.insert(
    id: 's1',
    characterId: 'c1',
    worldId: const Value(''),
    createdAt: 1,
    updatedAt: 1,
    lastMessageAt: 1,
  ));
  await db.upsertSessionState(SessionStatesCompanion.insert(
    sessionId: 's1',
    summaryIndex: const Value(12),
    updatedAt: 1,
  ));
  await db.upsertCharacterMemory(CharacterMemoriesCompanion.insert(
    characterId: 'c1',
    worldId: const Value(''),
    stateJson: Value(jsonEncode({'place': '图书馆', 'time': '黄昏'})),
    summaryText: const Value('已有摘要'),
    updatedAt: 1,
  ));
  return db;
}

void main() {
  test('parseAssistantActions & stripAssistantActionTags handle closed and streaming tags', () {
    const text = '我帮你查一下：\n'
        '<paracosm_action>{"tool":"list_characters","args":{}}</paracosm_action>\n'
        '并且修改设置：\n'
        '<paracosm_action>{"tool":"update_settings","args":{"user_name":"阿明"},"summary":"改用户名"}</paracosm_action>';
    final actions = parseAssistantActions(text);
    expect(actions, hasLength(2));
    expect(actions[0].tool, 'list_characters');
    expect(actions[0].isRead, isTrue);
    expect(actions[1].tool, 'update_settings');
    expect(actions[1].isRead, isFalse);
    expect(actions[1].displayTitle, '改用户名');
    expect(stripAssistantActionTags(text), '我帮你查一下：\n\n并且修改设置：');

    // Unclosed streaming tag is stripped cleanly.
    expect(
      stripAssistantActionTags('说明文字\n<paracosm_action>{"tool":"update'),
      '说明文字',
    );
  });

  test('read tools return real local data without exposing secrets', () async {
    final db = await _setupDb();
    addTearDown(db.close);

    final chars = jsonDecode(await AssistantTools.executeRead(
      db,
      const AssistantAction(tool: 'list_characters', args: {}),
    )) as Map<String, dynamic>;
    expect(chars['count'], 1);
    expect((chars['characters'] as List).first['name'], '艾琳');

    final detail = jsonDecode(await AssistantTools.executeRead(
      db,
      const AssistantAction(tool: 'get_character', args: {'name': '艾琳'}),
    )) as Map<String, dynamic>;
    expect(detail['description'], '旧描述');

    final mem = jsonDecode(await AssistantTools.executeRead(
      db,
      const AssistantAction(
        tool: 'get_memory',
        args: {'characterName': '艾琳', 'worldId': ''},
      ),
    )) as Map<String, dynamic>;
    expect(mem['summaryText'], '已有摘要');
    expect((mem['state'] as Map)['place'], '图书馆');

    final settings = jsonDecode(await AssistantTools.executeRead(
      db,
      const AssistantAction(tool: 'get_settings', args: {}),
    )) as Map<String, dynamic>;
    expect(settings.containsKey('apiKey'), isFalse);
  });

  test('write tools update character/world/worldbook/preset/memory/settings safely', () async {
    final db = await _setupDb();
    addTearDown(db.close);

    // Built-in assistant cannot be modified or deleted.
    final blocked = await AssistantTools.executeWrite(
      db,
      const AssistantAction(
        tool: 'delete_character',
        args: {'characterId': 'a1'},
      ),
    );
    expect(blocked.ok, isFalse);

    // Partial update preserves untouched character fields.
    final charRes = await AssistantTools.executeWrite(
      db,
      const AssistantAction(
        tool: 'update_character',
        args: {
          'name': '艾琳',
          'fields': {'personality': '外冷内热', 'virtualAge': '18岁'},
        },
      ),
    );
    expect(charRes.ok, isTrue);
    final updatedChar = (await db.getCharacter('c1'))!;
    final core = jsonDecode(updatedChar.corePersonaJson) as Map<String, dynamic>;
    expect(core['description'], '旧描述');
    expect(core['personality'], '外冷内热');
    expect(updatedChar.virtualAge, '18岁');

    // Worldbook entry insert & update by comment.
    final wbAdd = await AssistantTools.executeWrite(
      db,
      const AssistantAction(
        tool: 'upsert_worldbook_entry',
        args: {
          'worldbookName': '魔法设定',
          'entry': {
            'comment': '禁咒',
            'keys': ['禁咒'],
            'content': '高阶禁忌法术',
          },
        },
      ),
    );
    expect(wbAdd.ok, isTrue);
    final wbDel = await AssistantTools.executeWrite(
      db,
      const AssistantAction(
        tool: 'delete_worldbook_entry',
        args: {'worldbookName': '魔法设定', 'comment': '火球术'},
      ),
    );
    expect(wbDel.ok, isTrue);
    final wbJson =
        jsonDecode((await db.getWorldbook('wb1'))!.bookJson) as Map;
    expect((wbJson['entries'] as List).length, 1);
    expect((wbJson['entries'] as List).first['comment'], '禁咒');

    // System prompt preset upsert + bind to character.
    final presetRes = await AssistantTools.executeWrite(
      db,
      const AssistantAction(
        tool: 'upsert_system_prompt_preset',
        args: {'name': '文风增强', 'content': '描写细腻'},
      ),
    );
    expect(presetRes.ok, isTrue);
    final bindRes = await AssistantTools.executeWrite(
      db,
      const AssistantAction(
        tool: 'bind_character_preset',
        args: {'characterName': '艾琳', 'presetName': '文风增强', 'bind': true},
      ),
    );
    expect(bindRes.ok, isTrue);
    expect(await db.getCharacterSystemPromptIds('c1'), hasLength(1));

    // Memory update merges state, clears summary & resets summaryIndex, and
    // invalidates in-flight background memory job.
    String? invalidatedSession;
    final memRes = await AssistantTools.executeWrite(
      db,
      const AssistantAction(
        tool: 'update_memory',
        args: {
          'characterName': '艾琳',
          'worldId': '',
          'state': {'place': '钟楼'},
          'summaryText': '',
          'relation': {'affection': 80},
        },
      ),
      onInvalidateMemoryJob: (sid) => invalidatedSession = sid,
    );
    expect(memRes.ok, isTrue);
    expect(invalidatedSession, 's1');
    final mem = (await db.getCharacterMemory('c1', ''))!;
    final state = jsonDecode(mem.stateJson) as Map<String, dynamic>;
    expect(state['place'], '钟楼');
    expect(state['time'], '黄昏');
    expect(mem.summaryText, isEmpty);
    expect((await db.getSessionState('s1'))!.summaryIndex, 0);

    // Settings + sampling preset.
    final setRes = await AssistantTools.executeWrite(
      db,
      const AssistantAction(
        tool: 'update_settings',
        args: {'user_name': '林默', 'vector_recall_enabled': true},
      ),
    );
    expect(setRes.ok, isTrue);
    expect(await db.getSetting('user_name'), '林默');
    expect(await db.getSetting('vector_recall_enabled'), 'true');

    final sampRes = await AssistantTools.executeWrite(
      db,
      const AssistantAction(
        tool: 'upsert_sampling_preset',
        args: {'name': '剧情稳态', 'temperature': 0.8, 'maxTokens': 8192},
      ),
    );
    expect(sampRes.ok, isTrue);
    final presets = await db.watchPresets().first;
    expect(presets.single.name, '剧情稳态');
    expect(presets.single.maxTokens, 8192);
  });
}
