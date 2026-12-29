import 'dart:convert';

/// What kind of importable payload an assistant reply contains.
enum ImportableKind { character, world, worldbook }

class ImportableResult {
  const ImportableResult(this.kind, this.json);

  final ImportableKind kind;

  /// The raw JSON object string (validated, braces balanced).
  final String json;
}

/// Detects whether an assistant reply contains an importable card / world /
/// worldbook JSON and returns its raw JSON (scanning all ```json fences first,
/// then any balanced top-level JSON objects). Returns null when nothing
/// importable is found.
ImportableResult? detectImportable(String content) {
  // Preferred: scan every ```json (or ```) code fence until one classifies.
  final fenceRe = RegExp(r'```(?:json)?\s*\n?([\s\S]*?)```');
  for (final match in fenceRe.allMatches(content)) {
    final body = match.group(1);
    if (body == null) continue;
    for (final candidate in _allJsonObjects(body)) {
      final kind = _classify(candidate);
      if (kind != null) return ImportableResult(kind, candidate);
    }
  }
  // Fallback: scan balanced JSON objects in the raw text.
  for (final candidate in _allJsonObjects(content)) {
    final kind = _classify(candidate);
    if (kind != null) return ImportableResult(kind, candidate);
  }
  return null;
}

/// Yields all top-level balanced, valid JSON objects in [text] in order.
Iterable<String> _allJsonObjects(String text) sync* {
  var pos = 0;
  while (pos < text.length) {
    final start = text.indexOf('{', pos);
    if (start < 0) return;
    var depth = 0;
    var inString = false;
    var escaped = false;
    var foundEnd = -1;
    for (var i = start; i < text.length; i++) {
      final c = text[i];
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (c == '\\') {
          escaped = true;
        } else if (c == '"') {
          inString = false;
        }
        continue;
      }
      if (c == '"') {
        inString = true;
      } else if (c == '{') {
        depth++;
      } else if (c == '}') {
        depth--;
        if (depth == 0) {
          foundEnd = i;
          break;
        }
      }
    }
    if (foundEnd < 0) return;
    final candidate = text.substring(start, foundEnd + 1);
    try {
      jsonDecode(candidate);
      yield candidate;
      pos = foundEnd + 1;
    } catch (_) {
      pos = start + 1;
    }
  }
}

ImportableKind? _classify(String json) {
  try {
    final map = jsonDecode(json);
    if (map is! Map<String, dynamic>) return null;
    // World export: explicit type or the rules/initialState/npc fields.
    if (map['type'] == 'paracosm_world' ||
        (map.containsKey('rulesJson') && map.containsKey('initialStateJson'))) {
      return ImportableKind.world;
    }
    // Worldbook: an entries array or ST-style keyed entries map.
    final entries = map['entries'];
    if (entries is List || (entries is Map && entries.isNotEmpty)) {
      return ImportableKind.worldbook;
    }
    // Character card: SillyTavern V2/V3 wrap fields under `data`, V1 is flat
    // (mirror StCardParser.parseMap). `name` may sit at the top level beside
    // `data` on non-standard cards — accept both.
    final card = map['data'] is Map<String, dynamic>
        ? map['data'] as Map<String, dynamic>
        : map;
    const cardFields = [
      'description',
      'personality',
      'scenario',
      'first_mes',
      'system_prompt',
      'mes_example',
    ];
    final nameValue = card['name'] ?? map['name'];
    final hasCardField =
        card.keys.any(cardFields.contains) || map.keys.any(cardFields.contains);
    if (nameValue is String &&
        nameValue.trim().isNotEmpty &&
        hasCardField) {
      return ImportableKind.character;
    }
    return null;
  } catch (_) {
    return null;
  }
}

/// Extracts the `<img="名字">` gallery names referenced anywhere in a card's
/// JSON (decoded first, so JSON-escaped quotes are handled), in order of first
/// appearance and de-duplicated. Used to map user-attached images to the names
/// the assistant declared in its card. Does not match `<img src="url">`.
List<String> extractImageNames(String json) {
  final names = <String>[];
  final seen = <String>{};
  final re = RegExp(r'<img="([^"]+)"');
  Object? root;
  try {
    root = jsonDecode(json);
  } catch (_) {
    return names;
  }

  void walk(Object? v) {
    if (v is String) {
      for (final m in re.allMatches(v)) {
        final name = m.group(1)!.trim();
        if (name.isNotEmpty && seen.add(name)) names.add(name);
      }
    } else if (v is List) {
      for (final e in v) {
        walk(e);
      }
    } else if (v is Map) {
      for (final e in v.values) {
        walk(e);
      }
    }
  }

  walk(root);
  return names;
}
