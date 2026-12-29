import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paracosm/core/db/database.dart';
import 'package:paracosm/core/utils/app_exception.dart';
import 'package:paracosm/core/commands/slash_commands.dart';
import 'package:paracosm/features/chat/data/session_exporter.dart';
import 'package:paracosm/features/chat/data/session_repository.dart';
import 'package:paracosm/features/chat/data/sillytavern_chat_import.dart';

Message message(int index, String role, String text, {String? type}) => Message(
  id: '$index',
  sessionId: 'session',
  role: role,
  content: text,
  orderIndex: index,
  timestamp: index * 1000,
  metadata: '{}',
  type: type,
  visibleToAi: true,
);

void main() {
  test('JSONL round trip creates a separate session and rejects partial input',
      () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db.insertCharacter(CharactersCompanion.insert(
      id: 'c1',
      name: '角色',
      corePersonaJson: '{}',
      sourceType: 'manual',
      createdAt: 1,
      updatedAt: 1,
    ));
    await db.insertSession(SessionsCompanion.insert(
      id: 'existing',
      characterId: 'c1',
      createdAt: 1,
      updatedAt: 1,
      lastMessageAt: 1,
    ));
    final repository = SessionRepository(db);
    final commandSession = (await db.getSession('existing'))!;
    await executeCommand(db, commandSession, '/setvar score 12');
    expect(await executeCommand(db, commandSession, '/getvar score'), '12');
    final jsonl = exportSillyTavernChatJsonl([
      message(2, 'assistant', '回答'),
      message(1, 'user', '第一行\n第二行'),
    ], characterName: '角色');
    await expectLater(
      repository.importSillyTavernChat(
        sourceSessionId: 'existing',
        text: '$jsonl\n{',
      ),
      throwsA(isA<AppException>()),
    );
    expect(await db.select(db.sessions).get(), hasLength(1));

    final id = await repository.importSillyTavernChat(
      sourceSessionId: 'existing',
      text: '\uFEFF$jsonl\r\n',
    );
    expect(id, isNot('existing'));
    expect(await db.getMessages('existing'), isEmpty);
    expect((await db.getSession(id))?.memoryEnabled, isFalse);
    final otherSession = (await db.getSession(id))!;
    expect(await executeCommand(db, otherSession, '/getvar score'), '');
    await executeCommand(db, commandSession, '/setglobalvar shared value');
    expect(await executeCommand(db, otherSession, '/getglobalvar shared'), 'value');
    final imported = await db.getMessages(id);
    expect(imported.map((row) => row.content), ['第一行\n第二行', '回答']);
    expect(imported.map((row) => row.role), ['user', 'assistant']);
    expect(imported.map((row) => row.timestamp), [1000, 2000]);
    expect(exportSillyTavernChatJsonl(imported, characterName: '角色'), jsonl);
  });

  test('candidate replies and extension metadata survive persistence', () async {
    final source = '{"chat_metadata":{}}\n'
        '{"mes":"second","is_user":false,"swipes":["first","second"],'
        '"swipe_id":1,"swipe_info":[{"extra":{"x":1}},{"extra":{"x":2}}],'
        '"extra":{"custom":"value"}}';
    final parsed = parseSillyTavernChat(source).single;
    final output = exportSillyTavernChatJsonl([
      message(1, parsed.role, parsed.content).copyWith(metadata: parsed.metadata),
    ], characterName: '角色');
    final row = jsonDecode(const LineSplitter().convert(output).last);
    expect(row['swipes'], ['first', 'second']);
    expect(row['swipe_id'], 1);
    expect(row['swipe_info'][1]['extra']['x'], 2);
    expect(row['extra']['custom'], 'value');
    expect(
      () => parseSillyTavernChat(
        '{"chat_metadata":{}}\n'
        '{"mes":"bad","is_user":false,"swipes":["one"],"swipe_id":3}',
      ),
      throwsA(isA<AppException>()),
    );
  });

  test('legacy timestamp and hidden message are retained', () {
    final messages = parseSillyTavernChat(
      '{"chat_metadata":{}}\n'
      '{"mes":"note","is_user":false,"is_system":true,'
      '"send_date":"2026-01-02@03h04m05s006ms"}',
    );
    expect(messages.single.visibleToAi, isFalse);
    expect(messages.single.timestamp,
        DateTime(2026, 1, 2, 3, 4, 5, 6).millisecondsSinceEpoch);
    expect(() => parseSillyTavernChat('{"chat_metadata":{}}'),
        throwsA(isA<AppException>()));
  });

  test('SillyTavern text export follows the import header and message order', () {
    final output = exportSillyTavernChatJsonl([
      message(3, 'assistant', '回答'),
      message(2, 'user', '/help', type: 'command'),
      message(1, 'user', '第一行\n第二行'),
      message(4, 'user', '/private/path', type: 'image'),
    ], characterName: '角色');

    final rows = const LineSplitter().convert(output).map(jsonDecode).toList();
    expect(rows.first['chat_metadata'], isEmpty);
    expect(rows.first['character_name'], '角色');
    expect(rows.skip(1).map((row) => row['mes']), ['第一行\n第二行', '回答']);
    expect(rows.skip(1).map((row) => row['is_user']), [true, false]);
    expect(rows.last['send_date'], '1970-01-01T00:00:03.000Z');
  });
}
