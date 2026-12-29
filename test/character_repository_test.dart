import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paracosm/core/db/database.dart';
import 'package:paracosm/core/import/imported_character.dart';
import 'package:paracosm/features/contacts/data/character_repository.dart';

void main() {
  test('import protects assistants and preserves ambiguous user characters', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = CharacterRepository(db);
    await db.insertCharacter(CharactersCompanion.insert(
      id: 'assistant', name: '同名', sourceType: 'assistant',
      builtInKey: const Value('writer'), corePersonaJson: '{"description":"内置"}',
      createdAt: 1, updatedAt: 1,
    ));
    final first = await repo.importCharacter(ImportedCharacter(
      name: '同名', core: {'description': '第一次导入'}, adaptation: {},
    ));
    expect(first, isNot('assistant'));
    expect((await db.getCharacter('assistant'))!.corePersonaJson, contains('内置'));

    final manual = await repo.createCharacter(name: '同名', core: {});
    final next = await repo.importCharacter(ImportedCharacter(
      name: '同名', core: {'description': '新卡'}, adaptation: {},
    ));
    expect(next, isNot(anyOf(first, manual, 'assistant')));
    expect((await db.getCharacter(first))!.corePersonaJson, contains('第一次导入'));
    expect((await db.getCharacter(manual))!.corePersonaJson, '{}');
  });

  test('concurrent imports of one unambiguous name reuse the same row', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = CharacterRepository(db);
    final first = repo.importCharacter(ImportedCharacter(
      name: '新角色', core: {'description': '第一次'}, adaptation: {},
    ));
    final second = repo.importCharacter(ImportedCharacter(
      name: '新角色', core: {'description': '第二次'}, adaptation: {},
    ));
    final ids = await Future.wait([first, second]);
    expect(ids.toSet(), hasLength(1));
    expect((await db.getCharacter(ids.first))!.corePersonaJson,
        contains('第二次'));
  });

  test('createCharacter inserts a manual character + default adaptation',
      () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    final id = await CharacterRepository(db).createCharacter(
      name: '自定义角色',
      core: {
        'description': '测试',
        'personality': '温柔',
        'system_prompt': '规则',
      },
      tags: ['自定义'],
    );

    final c = await db.getCharacter(id);
    expect(c!.sourceType, 'manual');
    expect(c.name, '自定义角色');

    final adaptation = await db.getAdaptation(id, '');
    expect(adaptation, isNotNull);
    expect(adaptation!.adaptationJson, '{}');
    await db.close();
  });

  test('importCharacter overwrites a same-named character in place', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    final repo = CharacterRepository(db);

    final id1 = await repo.importCharacter(ImportedCharacter(
      name: '宁宁',
      core: {'description': 'v1'},
      adaptation: {'persona': 'a1'},
      stateSchema: {'scene': '场景'},
    ));
    await db.updateCharacter(
      id1,
      CharactersCompanion(
        avatarPath: Value('/avatar.png'),
        pinnedAt: Value(12345),
      ),
    );

    final id2 = await repo.importCharacter(ImportedCharacter(
      name: '宁宁',
      core: {'description': 'v2'},
      adaptation: {'persona': 'a2'},
      stateSchema: {'scene': '位置', 'mood': '心情'},
    ));

    expect(id2, id1); // same id → no duplicate

    final c = await db.getCharacter(id1);
    expect(c!.corePersonaJson, contains('v2'));
    expect(c.corePersonaJson, contains('位置'));
    expect(c.avatarPath, '/avatar.png'); // preserved
    expect(c.pinnedAt, 12345); // preserved

    final adaptation = await db.getAdaptation(id1, '');
    expect(adaptation!.adaptationJson, '{"persona":"a2"}'); // updated

    final byName = await db.getCharacterByName('宁宁');
    expect(byName!.id, id1); // still a single row by name

    await db.close();
  });
}
