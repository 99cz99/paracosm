import 'dart:convert';

/// Parses an imported SillyTavern regex script — a single script object, an
/// array of script objects, or `{regex_scripts: [...]}` — into valid script
/// maps (requiring a non-empty `findRegex` string). Returns empty on invalid
/// or unrelated JSON.
List<Map<String, dynamic>> parseRegexScriptImport(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return const [];
  try {
    final data = jsonDecode(trimmed);
    Iterable<dynamic> raw;
    if (data is List) {
      raw = data;
    } else if (data is Map<String, dynamic>) {
      final nested = data['regex_scripts'];
      raw = nested is List ? nested : [data];
    } else {
      return const [];
    }
    return [
      for (final e in raw)
        if (e is Map &&
            e['findRegex'] is String &&
            (e['findRegex'] as String).trim().isNotEmpty)
          Map<String, dynamic>.from(e),
    ];
  } catch (_) {}
  return const [];
}
