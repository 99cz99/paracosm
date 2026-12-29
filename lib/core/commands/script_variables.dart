import 'dart:convert';
import 'package:drift/drift.dart';

import '../db/database.dart';

/// Script values are separate from native character memory and growth.
class ScriptVariables {
  ScriptVariables(this.db, this.scope);
  final AppDatabase db;
  final String scope;

  String _key(String name, bool global) => global
      ? 'script_variables:${jsonEncode(['global', name])}'
      : 'script_variables:${jsonEncode(['local', scope, name])}';

  String? _legacyLocalKey(String name) => scope == 'global'
      ? null
      : 'script_variables:${jsonEncode([scope, name])}';

  Future<String?> get(String name, {bool global = false}) async {
    final current = await db.getSetting(_key(name, global));
    if (current != null || global) return current;
    final legacy = _legacyLocalKey(name);
    return legacy == null ? null : db.getSetting(legacy);
  }

  Future<void> set(String name, String value, {bool global = false}) =>
      db.setSetting(_key(name, global), value);

  /// Deletes all local script variables belonging to [scope].
  static Future<void> deleteScope(AppDatabase db, String scope) async {
    final prefixes = <String>[
      _prefix(['local', scope]),
      if (scope != 'global') _prefix([scope]),
    ];
    for (final prefix in prefixes) {
      await (db.delete(db.settings)
            ..where((row) => row.key.substr(1, prefix.runes.length).equals(prefix)))
          .go();
    }
  }

  static String _prefix(List<String> parts) {
    final encoded = jsonEncode(parts);
    return 'script_variables:${encoded.substring(0, encoded.length - 1)},';
  }

  /// Only this chat's local values; never global values, memory or API keys.
  Future<Map<String, String>> snapshot() async {
    final result = <String, String>{};
    if (scope != 'global') {
      final legacyPrefix = _prefix([scope]);
      final legacyRows = await (db.select(db.settings)
            ..where((row) =>
                row.key.substr(1, legacyPrefix.runes.length).equals(legacyPrefix)))
          .get();
      for (final row in legacyRows) {
        try {
          final key = jsonDecode(row.key.substring('script_variables:'.length));
          if (key is List && key.length == 2 && key[0] == scope && key[1] is String) {
            result[key[1] as String] = row.value;
          }
        } on FormatException { /* skip invalid legacy rows */ }
      }
    }
    final prefix = _prefix(['local', scope]);
    final rows = await (db.select(db.settings)
          ..where((row) => row.key.substr(1, prefix.runes.length).equals(prefix)))
        .get();
    for (final row in rows) {
      try {
        final key = jsonDecode(row.key.substring('script_variables:'.length));
        if (key is List &&
            key.length == 3 &&
            key[0] == 'local' &&
            key[1] == scope &&
            key[2] is String) {
          result[key[2] as String] = row.value;
        }
      } on FormatException { /* skip invalid legacy rows */ }
    }
    return result;
  }

  /// Read-only expansion: imported prompts and previews cannot persist writes.
  /// Resolve each value once so values containing macros are never executed.
  Future<String> expandReads(String text) async {
    final pattern = RegExp(r'\{\{(getvar|getglobalvar)::([^:}]+)\}\}', caseSensitive: false);
    final values = <String, String>{};
    for (final match in pattern.allMatches(text)) {
      final token = match.group(0)!;
      if (values.containsKey(token)) continue;
      values[token] = await get(match.group(2)!.trim(),
          global: match.group(1)!.toLowerCase() == 'getglobalvar') ?? token;
    }
    return text.replaceAllMapped(pattern, (match) => values[match.group(0)]!);
  }
}
