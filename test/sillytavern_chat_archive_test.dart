import 'dart:convert';
import 'dart:io';
import 'package:archive/archive.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paracosm/core/db/database.dart';
import 'package:paracosm/features/chat/data/sillytavern_chat_archive.dart';

List<int> pack(Map<String, List<int>> files) {
  final archive = Archive();
  for (final e in files.entries) { archive.addFile(ArchiveFile(e.key, e.value.length, e.value)); }
  return ZipEncoder().encode(archive);
}

void main() {
  late AppDatabase db;
  late Directory root;
  late SillyTavernChatArchive service;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('mj-st-archive-');
    db = AppDatabase.forTesting(NativeDatabase.memory());
    await db.insertCharacter(CharactersCompanion.insert(id: 'c', name: 'Synthetic', corePersonaJson: '{}', sourceType: 'manual', createdAt: 1, updatedAt: 1));
    await db.insertSession(SessionsCompanion.insert(id: 's', characterId: 'c', createdAt: 1, updatedAt: 1, lastMessageAt: 1));
    service = SillyTavernChatArchive(db, root);
  });
  tearDown(() async { await db.close(); await root.delete(recursive: true); });

  test('ST media and files keep parent, order, metadata and bytes across MJ export', () async {
    final text = [
      jsonEncode({'character_name': 'Synthetic', 'chat_metadata': {}}),
      jsonEncode({'name': 'User', 'is_user': true, 'mes': '正文', 'extra': {
        'vendor': {'preserve': true},
        'media': [{'url': 'user/images/a.png', 'type': 'image', 'title': '原图.png', 'source': 'upload'}],
        'files': [{'url': '/user/files/a.txt', 'name': '原名.txt', 'size': 3, 'created': 7}],
      }}),
      jsonEncode({'name': 'Synthetic', 'is_user': false, 'mes': '回复', 'swipes': ['回复', '候选二'], 'swipe_id': 0}),
    ].join('\n');
    final input = pack({'chat.jsonl': utf8.encode(text), 'user/images/a.png': [1, 2], 'user/files/a.txt': utf8.encode('abc')});
    final id = await service.import('s', input);
    final rows = await db.getMessages(id);
    expect(rows.map((m) => m.type), [null, 'image', 'file', null]);
    expect(rows.where((m) => m.type != null).every((m) => !m.visibleToAi), isTrue);
    expect(await File(rows[2].content).readAsString(), 'abc');
    final exported = await service.export(id, characterName: 'Synthetic');
    // Source resources can disappear; the exported archive contains the bytes.
    for (final row in rows.where((m) => m.type != null)) { await File(row.content).delete(); }
    final again = await service.import('s', exported);
    final restored = await db.getMessages(again);
    expect(await File(restored[1].content).readAsBytes(), [1, 2]);
    expect(await File(restored[2].content).readAsString(), 'abc');
    final zip = ZipDecoder().decodeBytes(exported);
    final lines = const LineSplitter().convert(utf8.decode(zip.findFile('chat.jsonl')!.content)).map(jsonDecode).toList();
    expect(lines, hasLength(3));
    expect(lines[1]['extra']['vendor'], {'preserve': true});
    expect(lines[1]['extra']['files'][0]['name'], '原名.txt');
    expect(lines[1]['extra']['files'][0]['created'], 7);
    expect(lines[2]['swipes'], ['回复', '候选二']);
  });

  test('missing, remote, duplicate and traversal resources fail without partial import', () async {
    String chat(String url) => '${jsonEncode({'character_name': 'Synthetic'})}\n${jsonEncode({'is_user': true, 'mes': 'x', 'extra': {'media': [{'url': url, 'type': 'image'}]}})}';
    for (final url in ['user/images/missing.png', '../escape.png', 'https://example.invalid/a.png', 'user/%2e%2e/escape.png']) {
      await expectLater(service.import('s', pack({'chat.jsonl': utf8.encode(chat(url))})), throwsException);
    }
    await expectLater(service.import('s', pack({'../escape': [1], 'chat.jsonl': utf8.encode(chat('missing'))})), throwsException);
    final duplicate = Archive()..addFile(ArchiveFile('chat.jsonl', 1, [1]))..addFile(ArchiveFile('chat.jsonl', 1, [2]));
    await expectLater(service.import('s', ZipEncoder().encode(duplicate)), throwsException);
    expect(await db.select(db.sessions).get(), hasLength(1));
    expect(await root.list().toList(), isEmpty);
  });

  test('native standalone attachments retain order and original names', () async {
    for (final (index, type) in ['file', 'image'].indexed) {
      final file = await File('${root.path}/$type.bin').writeAsBytes([index]);
      await db.insertMessage(MessagesCompanion.insert(id: type, sessionId: 's', role: 'user', content: file.path,
        type: Value(type), metadata: Value(jsonEncode({'filename': '$type.bin'})), orderIndex: index, timestamp: 1));
    }
    await db.insertMessage(MessagesCompanion.insert(id: 'text', sessionId: 's', role: 'user', content: 'after', orderIndex: 2, timestamp: 1));
    final bytes = await service.export('s', characterName: 'Synthetic');
    final zip = ZipDecoder().decodeBytes(bytes);
    final lines = const LineSplitter().convert(utf8.decode(zip.findFile('chat.jsonl')!.content)).map(jsonDecode).toList();
    expect(lines[1]['extra']['files'][0]['name'], 'file.bin');
    expect(lines[2]['extra']['media'][0]['title'], 'image.bin');
    expect(lines[3]['mes'], 'after');
  });

  test('export succeeds after recalling an imported attachment', () async {
    final text = [
      jsonEncode({'character_name': 'Synthetic', 'chat_metadata': {}}),
      jsonEncode({'name': 'User', 'is_user': true, 'mes': '正文', 'extra': {
        'media': [{'url': 'user/images/a.png', 'type': 'image', 'title': '原图.png'}],
        'files': [{'url': 'user/files/a.txt', 'name': '原名.txt', 'size': 3}],
      }}),
    ].join('\n');
    final input = pack({'chat.jsonl': utf8.encode(text), 'user/images/a.png': [1, 2], 'user/files/a.txt': utf8.encode('abc')});
    final id = await service.import('s', input);
    final rows = await db.getMessages(id);
    // Recall the image attachment, keep the file attachment.
    await db.deleteMessage(rows[1].id);
    final exported = await service.export(id, characterName: 'Synthetic');
    final zip = ZipDecoder().decodeBytes(exported);
    final lines = const LineSplitter().convert(utf8.decode(zip.findFile('chat.jsonl')!.content)).map(jsonDecode).toList();
    expect(lines[1]['extra']['media'], isNull);
    expect(lines[1]['extra']['files'], hasLength(1));
    expect(lines[1]['extra']['files'][0]['name'], '原名.txt');
  });
}
