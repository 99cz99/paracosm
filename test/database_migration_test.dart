import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paracosm/core/config/app_config.dart';
import 'package:paracosm/core/db/database.dart';
import 'package:paracosm/core/utils/app_exception.dart';

void main() {
  test('a newer database is rejected without rewriting its version or data',
      () async {
    final directory = await Directory.systemTemp.createTemp('mj-newer-schema-');
    addTearDown(() => directory.delete(recursive: true));
    final path = File.fromUri(directory.uri.resolve('synthetic.db')).path;
    final newerVersion = AppConfig.schemaVersion + 1;
    final seed = AppDatabase.forTesting(NativeDatabase(File(path)));
    try {
      await seed.customStatement('CREATE TABLE sentinel (id TEXT NOT NULL)');
      await seed.customStatement("INSERT INTO sentinel VALUES ('original')");
      await seed.customStatement('PRAGMA user_version = $newerVersion');
    } finally {
      await seed.close();
    }
    final before = await File(path).readAsBytes();
    final db = AppDatabase.forTesting(NativeDatabase(File(path)));
    try {
      await expectLater(
        db.customSelect('SELECT id FROM sentinel').get(),
        throwsA(isA<AppException>()),
      );
    } finally {
      await db.close();
    }
    final after = await File(path).readAsBytes();
    expect(after, before);
    // SQLite's big-endian user_version is stored at header offset 60.
    expect(ByteData.sublistView(after).getUint32(60), newerVersion);
  });

  for (final (version, partial) in [
    (19, false),
    (19, true),
    (20, false),
    (21, false),
  ]) {
    test(
      'schema v$version (partial: $partial) upgrades and preserves sessions',
      () async {
        final db = AppDatabase.forTesting(
          NativeDatabase.memory(
            setup: (sqlite) {
              sqlite.execute('PRAGMA user_version = $version');
              sqlite.execute('''
          CREATE TABLE sessions (
            id TEXT PRIMARY KEY
            ${version >= 20 || partial ? ', bubble_user_color TEXT, bubble_assistant_color TEXT' : ''}
            ${version >= 21 || partial ? ', user_text_color TEXT, assistant_text_color TEXT' : ''}
          )
        ''');
              sqlite.execute(
                "INSERT INTO sessions (id) VALUES ('prior-session')",
              );
              sqlite.execute('''
                CREATE TABLE provider_configs (
                  id TEXT PRIMARY KEY, name TEXT NOT NULL, type TEXT NOT NULL,
                  base_url TEXT NOT NULL, model TEXT NOT NULL,
                  api_key_ref TEXT NOT NULL DEFAULT '',
                  extra_params_json TEXT NOT NULL DEFAULT '{}',
                  memory_model TEXT, context_window_limit INTEGER,
                  is_default INTEGER NOT NULL DEFAULT 0,
                  created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL
                )
              ''');
            },
          ),
        );
        addTearDown(db.close);

        final columns = await db
            .customSelect('PRAGMA table_info(sessions)')
            .get();
        expect(columns.map((row) => row.read<String>('name')), [
          'id',
          'bubble_user_color',
          'bubble_assistant_color',
          'user_text_color',
          'assistant_text_color',
        ]);
        final row = await db
            .customSelect('SELECT id FROM sessions')
            .getSingle();
        expect(row.read<String>('id'), 'prior-session');
        final schema = await db.customSelect('PRAGMA user_version').getSingle();
        expect(schema.read<int>('user_version'), AppConfig.schemaVersion);
      },
    );
  }
}
