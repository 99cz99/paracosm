import 'package:drift/native.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:paracosm/core/commands/script_variables.dart';
import 'package:paracosm/core/commands/slash_commands.dart';
import 'package:paracosm/core/db/database.dart';
import 'package:paracosm/features/group_chat/data/group_repository.dart';
import 'package:paracosm/features/group_chat/data/group_service.dart';

void main() {
  test('group final request resolves persisted variables before budgeting', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db.insertCharacter(CharactersCompanion.insert(
      id: 'c', name: 'Character',
      corePersonaJson: '{"description":"Place: {{getvar::place}}; Weather: {{getglobalvar::weather}}"}',
      sourceType: 'manual', createdAt: 1, updatedAt: 1,
    ));
    final id = await GroupRepository(db).createGroup(name: 'Group', characterIds: ['c']);
    await ScriptVariables(db, 'group:$id').set('place', 'library');
    await ScriptVariables(db, id).set('place', 'wrong scope');
    await ScriptVariables(db, id).set('weather', 'rain', global: true);
    final request = await GroupService(db).buildRequest(id);
    expect(request.systemPrompt, contains('Place: library; Weather: rain'));
    expect(request.systemPrompt, isNot(contains('wrong scope')));
    expect(request.systemPrompt, isNot(contains('{{get')));
  });
  test('group prompt regex belongs to the message speaker and keeps stored text raw', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    for (final id in ['a', 'b']) {
      await db.insertCharacter(CharactersCompanion.insert(
        id: id, name: id, corePersonaJson: id == 'a'
          ? '{"regex_scripts":[{"findRegex":"/secret/g","replaceString":"public","promptOnly":true,"placement":[2]}]}' : '{}',
        sourceType: 'manual', createdAt: 1, updatedAt: 1,
      ));
    }
    final group = await GroupRepository(db).createGroup(name: 'Group', characterIds: ['a', 'b']);
    for (final (index, id) in ['a', 'b'].indexed) {
      await db.insertGroupMessage(GroupMessagesCompanion.insert(
        id: id, groupId: group, role: 'assistant', speakerCharacterId: Value(id),
        content: 'secret', orderIndex: index, timestamp: 1,
      ));
    }
    final request = await GroupService(db).buildRequest(group);
    expect(request.messages.map((m) => m.content), ['a：public', 'b：secret']);
    expect((await db.getGroupMessages(group)).map((m) => m.content), ['secret', 'secret']);
  });
  test('local and global variables persist without crossing chat scopes', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final first = ScriptVariables(db, 'chat-a');
    final second = ScriptVariables(db, 'chat-b');
    final group = ScriptVariables(db, 'group:chat-a');
    await first.set('location', 'library');
    await first.set('shared', 'world', global: true);
    expect(await second.get('location'), isNull);
    expect(await group.get('location'), isNull);
    expect(await first.snapshot(), {'location': 'library'});
    expect(await second.snapshot(), isEmpty);
    final special = ScriptVariables(db, 'Scope_%"😀');
    await special.set('value', 'only here');
    await ScriptVariables(db, 'scope_%"😀').set('value', 'different case');
    expect(await special.snapshot(), {'value': 'only here'});
    expect(await second.get('shared', global: true), 'world');
    expect(await ScriptVariables(db, 'chat-a').expandReads(
      '{{getvar::location}} {{getglobalvar::shared}} {{getvar::absent}}'),
      'library world {{getvar::absent}}');
    await first.set('literal', '{{setvar::location::changed}}{{getvar::location}}');
    expect(await first.expandReads('{{getvar::literal}}'),
      '{{setvar::location::changed}}{{getvar::location}}');
    expect(await first.get('location'), 'library');
  });

  test('group slash variables use a separate local scope', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db.insertGroup(GroupsCompanion.insert(
      id: 'g', name: 'Group', createdAt: 1, updatedAt: 1, lastMessageAt: 1,
    ));
    final group = (await db.getGroup('g'))!;
    expect(await executeGroupCommand(db, group, '/setvar place library'), '变量已保存');
    expect(await executeGroupCommand(db, group, '/getvar place'), 'library');
    expect(await ScriptVariables(db, 'g').get('place'), isNull);
    expect(await executeGroupCommand(db, group, '/setglobalvar weather rain'), '变量已保存');
    expect(await ScriptVariables(db, 'session').get('weather', global: true), 'rain');
  });

  test('slash /setvar preserves multiline/spaces and scope global does not collide', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db.insertGroup(GroupsCompanion.insert(
      id: 'g2', name: 'Group', createdAt: 1, updatedAt: 1, lastMessageAt: 1,
    ));
    final group = (await db.getGroup('g2'))!;
    expect(await executeGroupCommand(db, group, '/setvar note line1\nline2   end'), '变量已保存');
    expect(await executeGroupCommand(db, group, '/getvar note'), 'line1\nline2   end');

    final localGlobalScope = ScriptVariables(db, 'global');
    await localGlobalScope.set('k', 'local-val');
    await localGlobalScope.set('k', 'global-val', global: true);
    expect(await localGlobalScope.get('k'), 'local-val');
    expect(await localGlobalScope.get('k', global: true), 'global-val');
    expect(await localGlobalScope.snapshot(), {'k': 'local-val'});
  });
}
