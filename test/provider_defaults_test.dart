import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paracosm/core/db/database.dart';

ProviderConfigsCompanion _provider(String id, {bool isDefault = false}) =>
    ProviderConfigsCompanion.insert(
      id: id,
      name: id,
      type: 'openaiCompatible',
      baseUrl: 'https://provider.example',
      model: 'model',
      isDefault: Value(isDefault),
      createdAt: 1,
      updatedAt: 1,
    );

void main() {
  test(
    'rapid selections keep one default and honor the last selection',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      await db.insertProviderConfig(_provider('a'));
      await db.insertProviderConfig(_provider('b'));
      await db.insertProviderConfig(_provider('c'));
      expect((await db.getDefaultProviderConfig())!.id, 'a');

      final observed = <List<String>>[];
      final subscription = db.watchProviderConfigs().listen((rows) {
        observed.add(
          rows.where((row) => row.isDefault).map((row) => row.id).toList(),
        );
      });
      addTearDown(subscription.cancel);
      await Future.wait([
        db.setDefaultProvider('b'),
        db.setDefaultProvider('c'),
        db.setDefaultProvider('a'),
        db.setDefaultProvider('missing'),
      ]);
      expect((await db.getDefaultProviderConfig())!.id, 'a');
      expect(observed, isNotEmpty);
      expect(observed.every((defaults) => defaults.length == 1), isTrue);
      final rows = await db.select(db.providerConfigs).get();
      expect(rows.where((row) => row.isDefault).map((row) => row.id), ['a']);
    },
  );

  test(
    'saving and deleting providers preserve a default while rows remain',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      await db.insertProviderConfig(_provider('a'));
      await db.insertProviderConfig(_provider('b', isDefault: true));
      expect((await db.getDefaultProviderConfig())!.id, 'b');
      await db.updateProviderConfig(
        'b',
        const ProviderConfigsCompanion(isDefault: Value(false)),
      );
      expect((await db.getDefaultProviderConfig())!.id, 'a');
      await db.deleteProviderConfig('a');
      await db.updateProviderConfig(
        'b',
        const ProviderConfigsCompanion(isDefault: Value(false)),
      );
      expect((await db.getDefaultProviderConfig())!.isDefault, isTrue);
      await db.deleteProviderConfig('b');
      expect(await db.getDefaultProviderConfig(), isNull);
    },
  );

  test(
    'schema v23 repairs multiple defaults before creating the index',
    () async {
      final db = AppDatabase.forTesting(
        NativeDatabase.memory(
          setup: (sqlite) {
            sqlite.execute('PRAGMA user_version = 23');
            sqlite.execute('''
        CREATE TABLE provider_configs (
          id TEXT PRIMARY KEY, name TEXT NOT NULL, type TEXT NOT NULL,
          base_url TEXT NOT NULL, model TEXT NOT NULL,
          api_key_ref TEXT NOT NULL DEFAULT '',
          extra_params_json TEXT NOT NULL DEFAULT '{}',
          memory_model TEXT, embedding_model TEXT, context_window_limit INTEGER,
          is_default INTEGER NOT NULL DEFAULT 0,
          created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL
        )
      ''');
            sqlite.execute('''
        INSERT INTO provider_configs
          (id, name, type, base_url, model, is_default, created_at, updated_at)
        VALUES
          ('a', 'a', 'openaiCompatible', 'local', 'model', 1, 1, 1),
          ('b', 'b', 'openaiCompatible', 'local', 'model', 1, 1, 2),
          ('c', 'c', 'openaiCompatible', 'local', 'model', 0, 1, 3)
      ''');
          },
        ),
      );
      addTearDown(db.close);
      final rows = await db.select(db.providerConfigs).get();
      expect(rows.where((row) => row.isDefault).map((row) => row.id), ['b']);
      await expectLater(
        db.into(db.providerConfigs).insert(_provider('d', isDefault: true)),
        throwsA(isA<Exception>()),
      );
    },
  );
}
