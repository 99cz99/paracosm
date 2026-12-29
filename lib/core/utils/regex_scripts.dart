// SillyTavern-style "regex scripts": JS-regex find/replace rules.
//
// [findRegex] is either `/pattern/flags` or a bare literal; [replaceString]
// uses `$1`..`$n` back-references. Invalid regexes are skipped silently.
//
// SillyTavern semantics mirrored here:
// - `placement` selects which message source a script applies to:
//   1 = user input, 2 = AI output.
// - `markdownOnly` scripts run at display time; `promptOnly` scripts run at
//   prompt-build time. A script that is neither would apply + persist at save
//   time, but Paracosm stores raw text, so only the first two are used.
// - `minDepth`/`maxDepth` gate by message depth (0 = the most recent message).

/// SillyTavern `regex_placement` values (see SillyTavern engine.js).
const int _placementUser = 1;
const int _placementAi = 2;

/// Applies display-side (`promptOnly == false`) scripts to a rendered message.
/// [role] is 'user' or 'assistant'; scripts targeting the other side are
/// skipped. Prompt-only deletions (e.g. `<TTL>…</TTL>`) never run here — doing
/// so would erase the panels they wrap (status bar / WeChat / forum).
/// [depth] (0 = the newest message) gates scripts with `minDepth`/`maxDepth`,
/// so a deletion like "微信删除" only clears old messages, not the recent ones.
String applyRegexScripts(
  List<Map<String, dynamic>> scripts,
  String text, {
  String role = 'assistant',
  int? depth,
  String? charName,
  String? userName,
}) {
  return _apply(
    scripts,
    text,
    promptMode: false,
    role: role,
    depth: depth,
    charName: charName,
    userName: userName,
  );
}

/// Applies prompt-side scripts to a message's content before it is sent to the
/// model. Scripts with `promptOnly == true`, or dual-mode scripts where both
/// `markdownOnly` and `promptOnly` are false, apply here.
String applyPromptRegexScripts(
  List<Map<String, dynamic>> scripts,
  String text, {
  String role = 'assistant',
  int? depth,
  String? charName,
  String? userName,
}) {
  return _apply(
    scripts,
    text,
    promptMode: true,
    role: role,
    depth: depth,
    charName: charName,
    userName: userName,
  );
}

String _apply(
  List<Map<String, dynamic>> scripts,
  String text, {
  required bool promptMode,
  required String role,
  required int? depth,
  String? charName,
  String? userName,
}) {
  final placement = role == 'user' ? _placementUser : _placementAi;
  var result = text;
  for (final s in scripts) {
    if (s['disabled'] == true) continue;
    final promptOnly = s['promptOnly'] == true;
    final markdownOnly = s['markdownOnly'] == true;
    // Dual-mode (both false, or both true) runs in both stages; otherwise
    // markdownOnly runs only at display time and promptOnly only at prompt time.
    if (promptMode ? (markdownOnly && !promptOnly) : (promptOnly && !markdownOnly)) {
      continue;
    }
    if (!_placementHas(s, placement)) continue;
    // minDepth/maxDepth gate by distance from the latest message (0 = last).
    if (depth != null) {
      final minD = _toIntOrNull(s['minDepth']);
      final maxD = _toIntOrNull(s['maxDepth']);
      if (minD != null && minD >= -1 && depth < minD) continue;
      if (maxD != null && maxD >= 0 && depth > maxD) continue;
    }
    result = _applyOne(s, result, charName: charName, userName: userName);
  }
  return result;
}

String _applyOne(
  Map<String, dynamic> s,
  String text, {
  String? charName,
  String? userName,
}) {
  var find = s['findRegex']?.toString() ?? '';
  var replace = s['replaceString']?.toString() ?? '';
  final subMode = _toIntOrNull(s['substituteRegex']) ?? 0;
  if (subMode == 1 || subMode == 2) {
    final escape = subMode == 2;
    String sub(String input, {required bool forRegex}) {
      var out = input;
      if (charName != null) {
        final v = (forRegex && escape) ? RegExp.escape(charName) : charName;
        out = out.replaceAll(RegExp(r'\{\{char\}\}', caseSensitive: false), v);
      }
      if (userName != null) {
        final v = (forRegex && escape) ? RegExp.escape(userName) : userName;
        out = out.replaceAll(RegExp(r'\{\{user\}\}', caseSensitive: false), v);
      }
      return out;
    }
    find = sub(find, forRegex: true);
    replace = sub(replace, forRegex: false);
  }
  final parsed = _parseFind(find);
  if (parsed == null) return text;
  final (pattern, flags) = parsed;
  try {
    final regex = RegExp(
      pattern,
      multiLine: flags.contains('m'),
      caseSensitive: !flags.contains('i'),
      dotAll: flags.contains('s'),
      unicode: flags.contains('u'),
    );
    String replacement(Match m) {
      // ST uses a replacement callback: native JS $&, $$ and prefix/suffix
      // tokens remain literal. Expand captures once, never inside captures.
      return replace.replaceAllMapped(
          RegExp(r'\{\{match\}\}|\$(\d+)|\$<([^>]+)>', caseSensitive: false),
          (token) {
        String value = '';
        final raw = token.group(0)!;
        if (raw.startsWith('{')) {
          value = m.group(0) ?? '';
        } else {
          final index = int.tryParse(token.group(1) ?? '');
          if (index != null && index <= m.groupCount) {
            value = m.group(index) ?? '';
          } else if (index == null && m is RegExpMatch) {
            try { value = m.namedGroup(token.group(2)!) ?? ''; } catch (_) { /* absent group */ }
          }
        }
        final trims = s['trimStrings'];
        if (trims is List) {
          for (final trim in trims.whereType<String>()) {
            if (trim.isNotEmpty) value = value.replaceAll(trim, '');
          }
        }
        return value;
      });
    }
    return flags.contains('g') || !find.trim().startsWith('/')
        ? text.replaceAllMapped(regex, replacement)
        : text.replaceFirstMapped(regex, replacement);
  } catch (_) {
    // Skip this script on a bad regex.
    return text;
  }
}

/// Whether [s] targets the given placement. Missing/empty `placement` means
/// "no constraint" (older cards predate the field), so it applies everywhere.
bool _placementHas(Map<String, dynamic> s, int value) {
  final p = s['placement'];
  if (p is! List || p.isEmpty) return true;
  return p.any((v) => v == value);
}

int? _toIntOrNull(dynamic v) {
  if (v is num) return v.toInt();
  if (v == null) return null;
  return int.tryParse(v.toString());
}

(String, String)? _parseFind(String raw) {
  if (raw.isEmpty) return null;
  final trimmed = raw.trim();
  if (trimmed.startsWith('/')) {
    final lastSlash = trimmed.lastIndexOf('/');
    if (lastSlash <= 0) return null;
    return (trimmed.substring(1, lastSlash), trimmed.substring(lastSlash + 1));
  }
  // Bare (non-`/`) value — treat as a regex pattern; cards may omit the
  // surrounding slashes (e.g. `\[QQ\]` means "match the literal `[QQ]`").
  return (raw, '');
}
