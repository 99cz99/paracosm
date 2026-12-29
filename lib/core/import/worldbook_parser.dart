/// Normalizes a SillyTavern `character_book` / lorebook into the canonical
/// shape stored in `Characters.worldbookJson`.
///
/// Handles both the embedded form (V2/V3, `entries` as a list) and the
/// standalone lorebook form (`entries` as an object keyed by id). Keyword
/// triggering itself lands in P2 — here we only preserve a stable structure.
class WorldbookParser {
  Map<String, dynamic> normalize(Map<String, dynamic> book) {
    final entries = <Map<String, dynamic>>[];

    final rawEntries = book['entries'];
    if (rawEntries is List) {
      for (final e in rawEntries) {
        if (e is Map) entries.add(_entry(Map<String, dynamic>.from(e)));
      }
    } else if (rawEntries is Map) {
      // Standalone lorebook: entries keyed by id.
      for (final e in rawEntries.values) {
        if (e is Map) entries.add(_entry(Map<String, dynamic>.from(e)));
      }
    }

    return <String, dynamic>{
      ...book,
      'name': book['name']?.toString() ?? '',
      'description': book['description']?.toString() ?? '',
      'scan_depth': book['scan_depth'] ?? book['scanDepth'],
      'token_budget': book['token_budget'] ?? book['tokenBudget'],
      'recursive_scanning':
          book['recursive_scanning'] ?? book['recursiveScanning'] ?? false,
      'max_recursion_steps':
          book['max_recursion_steps'] ?? book['maxRecursionSteps'],
      'entries': entries,
    };
  }

  Map<String, dynamic> _entry(Map<String, dynamic> e) {
    // Newer SillyTavern cards nest several trigger fields under `extensions`
    // (case_sensitive / match_whole_words / exclude_recursion / probability /
    // group / depth …); older cards keep them at the top level. Read both,
    // preferring the top level, so depth-layered / rich cards don't lose them.
    final ext = e['extensions'] is Map
        ? Map<String, dynamic>.from(e['extensions'] as Map)
        : const <String, dynamic>{};
    return <String, dynamic>{
      ...e,
      'keys': (e['keys'] ?? e['key']) is List
          ? List<dynamic>.from((e['keys'] ?? e['key']) as List)
          : <dynamic>[],
      'secondary_keys': (e['secondary_keys'] ?? e['keysecondary']) is List
          ? List<dynamic>.from((e['secondary_keys'] ?? e['keysecondary']) as List)
          : <dynamic>[],
      'content': e['content']?.toString() ?? '',
      'enabled': e['enabled'] ?? (e['disable'] != true),
      'constant': e['constant'] ?? false,
      'insertion_order': e['insertion_order'] ?? e['order'],
      'position': e['position']?.toString(),
      'use_regex': e['use_regex'] ?? e['useRegex'] ?? ext['use_regex'] ?? ext['useRegex'] ?? false,
      'case_sensitive': e['case_sensitive'] ?? e['caseSensitive'] ?? ext['case_sensitive'] ?? ext['caseSensitive'] ?? false,
      'selective': e['selective'] ?? false,
      'selective_logic': e['selective_logic'] ??
          e['selectiveLogic'] ??
          ext['selective_logic'] ??
          ext['selectiveLogic'] ??
          0,
      'priority': e['priority'] ?? ext['priority'],
      'comment': e['comment']?.toString() ?? '',
      // Preserved metadata so non-standard / complex cards don't lose detail.
      'group': (e['group'] ?? ext['group'])?.toString(),
      'probability': e['probability'] ?? ext['probability'],
      'useProbability': e['useProbability'] ??
          e['use_probability'] ??
          ext['useProbability'] ??
          ext['use_probability'],
      'exclude_recursion':
          e['exclude_recursion'] ?? e['excludeRecursion'] ?? ext['exclude_recursion'] ?? ext['excludeRecursion'] ?? false,
      'prevent_recursion':
          e['prevent_recursion'] ?? e['preventRecursion'] ?? ext['prevent_recursion'] ?? ext['preventRecursion'] ?? false,
      'match_whole_words':
          e['match_whole_words'] ?? e['matchWholeWords'] ?? ext['match_whole_words'] ?? ext['matchWholeWords'] ?? false,
      'delay': e['delay'] ?? ext['delay'],
      'depth': e['depth'] ?? ext['depth'],
    };
  }
}
