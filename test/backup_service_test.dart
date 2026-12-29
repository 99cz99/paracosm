import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paracosm/core/backup/backup_service.dart';
import 'package:paracosm/core/db/database.dart';
import 'package:paracosm/core/providers/llm_providers.dart';
import 'package:paracosm/core/storage/secure_storage.dart';
import 'package:paracosm/core/utils/app_exception.dart';
import 'package:path/path.dart' as p;

class _KeyStore extends SecureKeyStore {
  final reads = <String>[];

  @override
  Future<String?> read(String key) async {
    reads.add(key);
    return 'local-credential';
  }
}

Future<void> _insertCharacter(AppDatabase db, {String? path}) =>
    db.insertCharacter(
      CharactersCompanion.insert(
        id: 'c1',
        name: '角色',
        corePersonaJson: '{}',
        sourceType: 'assistant',
        builtInKey: const Value('character'),
        realAge: const Value('25'),
        avatarPath: Value(path),
        imageGalleryJson: Value(
          path == null
              ? null
              : jsonEncode([
                  {'name': '头像', 'path': path},
                ]),
        ),
        createdAt: 1,
        updatedAt: 1,
      ),
    );

void main() {
  late AppDatabase db;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
  });

  test(
    'restore normalizes a legacy backup with multiple default providers',
    () async {
      for (final (id, updatedAt) in [('a', 3), ('b', 2), ('c', 9)]) {
        await db.insertProviderConfig(
          ProviderConfigsCompanion.insert(
            id: id,
            name: id,
            type: 'openaiCompatible',
            baseUrl: 'https://provider.example',
            model: 'model',
            createdAt: 1,
            updatedAt: updatedAt,
          ),
        );
      }
      final service = BackupService(db);
      final data =
          jsonDecode(await service.exportAll()) as Map<String, dynamic>;
      data
        ..remove('format')
        ..remove('media')
        ..['version'] = 1;
      for (final row
          in (data['providerConfigs'] as List).cast<Map<String, dynamic>>()) {
        row['isDefault'] = row['id'] != 'c';
      }
      await service.importAll(jsonEncode(data));
      final rows = await db.select(db.providerConfigs).get();
      expect(rows.where((row) => row.isDefault).map((row) => row.id), ['a']);
    },
  );

  test('unrelated or incomplete JSON cannot overwrite the database', () async {
    await _insertCharacter(db);
    final backup = BackupService(db);
    for (final input in [
      '{}',
      '{"version":1}',
      '{"format":"paracosm-backup","version":2}',
    ]) {
      await expectLater(backup.importAll(input), throwsA(isA<AppException>()));
      expect(await db.getCharacter('c1'), isNotNull);
    }

    final invalid =
        jsonDecode(await backup.exportAll()) as Map<String, dynamic>;
    invalid['sessions'] = [false];
    await expectLater(
      backup.importAll(jsonEncode(invalid)),
      throwsA(isA<AppException>()),
    );
    expect(await db.getCharacter('c1'), isNotNull);
  });

  test('failed database restore preserves existing data and removes staged media',
      () async {
    final root = await Directory.systemTemp.createTemp(
      'paracosm-restore-failure',
    );
    addTearDown(() => root.delete(recursive: true));
    final avatar = await File(p.join(root.path, 'avatar.png')).writeAsBytes(
      [1, 2, 3],
    );
    await _insertCharacter(db, path: avatar.path);
    final backup = BackupService(db, mediaRoot: root);
    final snapshot = await backup.exportAll();
    final revision = db.dataRevision;

    await db.customStatement('''
      CREATE TRIGGER reject_test_restore BEFORE INSERT ON characters
      BEGIN
        SELECT RAISE(ABORT, 'forced restore failure');
      END
    ''');

    await expectLater(
      backup.importAll(snapshot),
      throwsA(predicate((Object error) =>
          error.toString().contains('forced restore failure'))),
    );

    expect((await db.getCharacter('c1'))?.avatarPath, avatar.path);
    expect(await avatar.readAsBytes(), [1, 2, 3]);
    expect(await root.list().map((entry) => entry.path).toList(), [avatar.path]);
    expect(db.dataRevision, revision);
  });

  test('startup removes only unreferenced restore staging directories',
      () async {
    final root = await Directory.systemTemp.createTemp('paracosm-restore-cleanup');
    addTearDown(() => root.delete(recursive: true));
    final live = await root.createTemp('restored_media_');
    final orphan = await root.createTemp('restored_media_');
    final unrelated = await root.createTemp('other_media_');
    final unfamiliar = await root.createTemp('restored_media_');
    final avatar = await File(p.join(live.path, '0.png')).writeAsBytes([1, 2]);
    await File(p.join(orphan.path, '0.png')).writeAsBytes([3]);
    await File(p.join(unrelated.path, '0.png')).writeAsBytes([4]);
    await File(p.join(unfamiliar.path, 'notes.txt')).writeAsString('keep');
    await _insertCharacter(db, path: avatar.path);

    final backup = BackupService(db, mediaRoot: root);
    await backup.cleanupInterruptedRestoreMedia();
    await backup.cleanupInterruptedRestoreMedia();

    expect(await orphan.exists(), isFalse);
    expect(await avatar.readAsBytes(), [1, 2]);
    expect(await unrelated.exists(), isTrue);
    expect(await unfamiliar.exists(), isTrue);
    expect((await db.getCharacter('c1'))?.avatarPath, avatar.path);
  });

  test(
    'full backup restores media, message flags and newer settings',
    () async {
      final from = await Directory.systemTemp.createTemp(
        'paracosm-backup-from',
      );
      final to = await Directory.systemTemp.createTemp('paracosm-backup-to');
      addTearDown(() => from.delete(recursive: true));
      addTearDown(() => to.delete(recursive: true));
      final image = await File(p.join(from.path, 'avatar.png'))
          .writeAsBytes([1, 2, 3]);
      await _insertCharacter(db, path: image.path);
      await db.insertSession(
        SessionsCompanion.insert(
          id: 's1',
          characterId: 'c1',
          createdAt: 1,
          updatedAt: 1,
          lastMessageAt: 1,
          worldbookIdsJson: const Value('[]'),
          totalPromptTokens: const Value(42),
          userTextColor: const Value('#112233'),
        ),
      );
      await db.insertMessage(
        MessagesCompanion.insert(
          id: 'image',
          sessionId: 's1',
          role: 'user',
          content: image.path,
          orderIndex: 0,
          timestamp: 1,
          type: const Value('image'),
        ),
      );
      await db.insertMessage(
        MessagesCompanion.insert(
          id: 'command',
          sessionId: 's1',
          role: 'system',
          content: '本地输出',
          orderIndex: 1,
          timestamp: 1,
          type: const Value('command_reply'),
          visibleToAi: const Value(false),
        ),
      );
      await db.insertGroup(
        GroupsCompanion.insert(
          id: 'g1',
          name: '群聊',
          autoSpeakJson: const Value('[]'),
          createdAt: 1,
          updatedAt: 1,
          lastMessageAt: 1,
        ),
      );
      await db.insertGroupMessage(
        GroupMessagesCompanion.insert(
          id: 'gm1',
          groupId: 'g1',
          role: 'system',
          content: '本地输出',
          orderIndex: 0,
          timestamp: 1,
          type: const Value('command_reply'),
          visibleToAi: const Value(false),
        ),
      );
      final json = await BackupService(db, mediaRoot: from).exportAll();
      await BackupService(db, mediaRoot: to).importAll(json);

      final character = (await db.getCharacter('c1'))!;
      expect(character.builtInKey, 'character');
      expect(character.realAge, '25');
      expect(p.isWithin(to.path, character.avatarPath!), isTrue);
      expect(await File(character.avatarPath!).readAsBytes(), [1, 2, 3]);
      expect(
        jsonDecode(character.imageGalleryJson!).single['path'],
        character.avatarPath,
      );
      expect((await db.getMessage('image'))!.content, character.avatarPath);
      final command = (await db.getMessage('command'))!;
      expect(command.type, 'command_reply');
      expect(command.visibleToAi, isFalse);
      final session = (await db.getSession('s1'))!;
      expect(session.worldbookIdsJson, '[]');
      expect(session.totalPromptTokens, 42);
      expect(session.userTextColor, '#112233');
      expect((await db.getGroup('g1'))!.autoSpeakJson, '[]');
      final groupMessage = (await db.getGroupMessages('g1')).single;
      expect(groupMessage.type, 'command_reply');
      expect(groupMessage.visibleToAi, isFalse);
    },
  );

  test(
    'v1 backups restore and provider credentials follow the local binding',
    () async {
      await db.insertProviderConfig(
        ProviderConfigsCompanion.insert(
          id: 'p1',
          name: '服务',
          type: 'openaiCompatible',
          baseUrl: 'https://original.example/v1',
          model: 'model',
          apiKeyRef: const Value('llm_api_key_p1:current'),
          contextWindowLimit: const Value(8192),
          isDefault: const Value(true),
          createdAt: 1,
          updatedAt: 1,
        ),
      );
      final service = BackupService(db);
      final data =
          jsonDecode(await service.exportAll()) as Map<String, dynamic>;
      data
        ..remove('format')
        ..remove('media')
        ..remove('systemPromptPresets')
        ..remove('characterSystemPrompts')
        ..['version'] = 1;
      final provider = (data['providerConfigs'] as List).single as Map;
      expect(provider.containsKey('apiKeyRef'), isFalse);

      await service.importAll(jsonEncode(data));
      final keyStore = _KeyStore();
      expect(
        (await resolveActiveProvider(db, keyStore))!.apiKey,
        'local-credential',
      );
      expect(keyStore.reads, ['llm_api_key_p1:current']);
      expect((await db.getProviderConfig('p1'))!.contextWindowLimit, 8192);

      provider['baseUrl'] = 'https://other.example/v1';
      provider['apiKeyRef'] = 'llm_api_key_p1:current';
      await service.importAll(jsonEncode(data));
      expect((await resolveActiveProvider(db, keyStore))!.apiKey, isEmpty);
      expect(keyStore.reads, hasLength(1));
    },
  );
}
