import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paracosm/core/commands/script_variables.dart';
import 'package:paracosm/core/db/database.dart';
import 'package:paracosm/core/import/worldbook_exporter.dart';
import 'package:paracosm/core/import/worldbook_parser.dart';
import 'package:paracosm/features/group_chat/data/group_repository.dart';
import 'package:paracosm/features/group_chat/data/group_service.dart';
import 'package:paracosm/features/worlds/data/world_exporter.dart';

void main() {
  test('deleteWorld cleans vectors/variables and reassigns Group & Story worldId',
      () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    await db.insertCharacter(CharactersCompanion.insert(
      id: 'c1', name: '宁宁', corePersonaJson: '{}', sourceType: 'manual',
      createdAt: 1, updatedAt: 1,
    ));
    await db.insertWorld(WorldsCompanion.insert(
      id: 'w1', name: '世界1', createdAt: 1, updatedAt: 1,
    ));
    await db.insertWorld(WorldsCompanion.insert(
      id: 'w2', name: '世界2', createdAt: 2, updatedAt: 2,
    ));
    await db.insertSession(SessionsCompanion.insert(
      id: 's1', characterId: 'c1', worldId: const Value('w1'),
      createdAt: 1, updatedAt: 1, lastMessageAt: 1,
    ));
    await ScriptVariables(db, 's1').set('flag', 'on');
    await db.upsertMemoryVector(MemoryVectorsCompanion.insert(
      id: 'v1', characterId: const Value('c1'), worldId: const Value('w1'),
      kind: 'message', content: 'hi', embeddingJson: '[1,0]',
      createdAt: 1,
    ));

    final groupId = await GroupRepository(db).createGroup(
      name: '群1', characterIds: ['c1'], worldIds: ['w1', 'w2'],
    );

    await db.insertStory(StoriesCompanion.insert(
      id: 'st1', name: '剧本1', worldId: const Value('w1'),
      createdAt: 1, updatedAt: 1,
    ));

    await db.deleteWorld('w1');

    expect(await ScriptVariables(db, 's1').get('flag'), isNull);
    expect(await db.getMemoryVectors('c1', 'w1', 'message'), isEmpty);
    expect((await db.getGroup(groupId))?.worldId, 'w2');
    expect((await db.getStory('st1'))?.worldId, isNull);
  });

  test('deleteWorldbook prunes session worldbookIdsJson and upsert/deleteAdaptation stay consistent',
      () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    await db.insertCharacter(CharactersCompanion.insert(
      id: 'c1', name: '宁宁', corePersonaJson: '{}', sourceType: 'manual',
      createdAt: 1, updatedAt: 1,
    ));
    await db.insertWorldbook(WorldbooksCompanion.insert(
      id: 'wb1', name: '书1', createdAt: 1, updatedAt: 1,
    ));
    await db.insertWorldbook(WorldbooksCompanion.insert(
      id: 'wb2', name: '书2', createdAt: 1, updatedAt: 1,
    ));
    await db.upsertAdaptation(CharacterAdaptationsCompanion.insert(
      id: 'a1', characterId: 'c1', worldId: const Value('w1'),
      adaptationJson: '{"persona":"旧"}', createdAt: 1, updatedAt: 1,
    ));
    // Different id, same (characterId, worldId) should update instead of throwing UNIQUE.
    await db.upsertAdaptation(CharacterAdaptationsCompanion.insert(
      id: 'a2', characterId: 'c1', worldId: const Value('w1'),
      adaptationJson: '{"persona":"新"}', createdAt: 2, updatedAt: 2,
    ));
    final ad = (await db.getAdaptation('c1', 'w1'))!;
    expect(ad.adaptationJson, '{"persona":"新"}');

    await db.insertSession(SessionsCompanion.insert(
      id: 's1', characterId: 'c1', worldId: const Value('w1'),
      adaptationId: Value(ad.id),
      worldbookIdsJson: const Value('["wb1","wb2"]'),
      createdAt: 1, updatedAt: 1, lastMessageAt: 1,
    ));

    await db.deleteWorldbook('wb1');
    expect((await db.getSession('s1'))?.worldbookIdsJson, '["wb2"]');

    await db.deleteAdaptation(ad.id);
    expect((await db.getSession('s1'))?.adaptationId, isNull);
  });

  test('WorldbookParser/Exporter preserve top-level camelCase settings and useProbability',
      () {
    final normalized = WorldbookParser().normalize({
      'name': '独立书',
      'recursiveScanning': true,
      'scanDepth': 4,
      'tokenBudget': 1024,
      'entries': [
        {
          'key': ['龙'],
          'content': '巨龙设定',
          'extensions': {'probability': 50, 'useProbability': false},
        },
      ],
    });
    expect(normalized['recursive_scanning'], isTrue);
    expect(normalized['scan_depth'], 4);
    expect(normalized['token_budget'], 1024);
    final entry = (normalized['entries'] as List).first as Map;
    expect(entry['useProbability'], isFalse);

    final exported = jsonDecode(exportWorldbookJson(
      name: '独立书',
      description: 'desc',
      bookJson: jsonEncode(normalized),
    )) as Map<String, dynamic>;
    expect(exported['recursive_scanning'], isTrue);
    expect(exported['scan_depth'], 4);
  });

  test('parseWorldJson rejects non-world JSON like a character card', () {
    expect(parseWorldJson('{"name":"只是角色","description":"desc"}'), isNull);
    expect(
      parseWorldJson('{"type":"paracosm_world","name":"魔法大陆"}'),
      isNotNull,
    );
  });

  test('GroupService.buildRequest injects character world adaptation', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    await db.insertCharacter(CharactersCompanion.insert(
      id: 'c1', name: '宁宁', corePersonaJson: '{"description":"温柔"}',
      sourceType: 'manual', createdAt: 1, updatedAt: 1,
    ));
    await db.insertWorld(WorldsCompanion.insert(
      id: 'w1', name: '赛博城', createdAt: 1, updatedAt: 1,
    ));
    await db.upsertAdaptation(CharacterAdaptationsCompanion.insert(
      id: 'a1', characterId: 'c1', worldId: const Value('w1'),
      adaptationJson: '{"persona":"在赛博城里是黑客"}', createdAt: 1, updatedAt: 1,
    ));
    final gid = await GroupRepository(db).createGroup(
      name: '赛博小队', characterIds: ['c1'], worldIds: ['w1'],
    );

    final req = await GroupService(db).buildRequest(gid);
    expect(req.systemPrompt, contains('世界适配：在赛博城里是黑客'));
  });
}
