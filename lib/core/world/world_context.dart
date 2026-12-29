import 'dart:convert';
import 'dart:math';

import '../db/database.dart';
import '../network/llm/token_estimator.dart';

enum WorldbookHitReason { constant, keyword, recursive }

/// Diagnostic record for a single triggered worldbook entry.
class WorldbookHit {
  const WorldbookHit({
    required this.entry,
    required this.name,
    required this.reason,
    required this.tokens,
    this.matchedKey,
    this.bookName,
  });

  final Map<String, dynamic> entry;
  final String name;
  final WorldbookHitReason reason;
  final String? matchedKey;
  final int tokens;
  final String? bookName;

  String get reasonLabel => switch (reason) {
        WorldbookHitReason.constant => '常驻',
        WorldbookHitReason.keyword =>
          matchedKey != null && matchedKey!.isNotEmpty
              ? '关键词: $matchedKey'
              : '关键词',
        WorldbookHitReason.recursive =>
          matchedKey != null && matchedKey!.isNotEmpty
              ? '递归: $matchedKey'
              : '递归',
      };
}

/// Pure keyword-matching over a single worldbook JSON, extracted from
/// `MemoryService.triggeredWorldbook` so single chat, group chat and story all
/// share the one matching logic.
///
/// Honors the rich SillyTavern entry fields (regex / case-sensitivity /
/// secondary keys / selective AND / whole-word / recursion / priority) that
/// [WorldbookParser] already preserves, so imported books trigger correctly.
class WorldbookMatcher {
  /// Returns the `content` of every matching entry, with `{{random:a|b}}`
  /// expanded, honoring `probability`, `group` exclusion, and `token_budget`.
  static List<String> triggered(
    String? bookJson,
    String context, {
    int? depth,
    List<String>? recentMessages,
    Random? random,
  }) {
    final rng = random ?? Random();
    return [
      for (final e in matchedEntries(
        bookJson,
        context,
        depth: depth,
        recentMessages: recentMessages,
        random: rng,
        applyProbability: true,
        applyBudget: true,
      ))
        _expandRandom(e['content']?.toString() ?? '', rng),
    ];
  }

  /// Same as [triggered], but splits matched entries by SillyTavern `position`
  /// into `beforeChar` (`position == 'before_char'` or `0`) and `afterChar`.
  static ({List<String> beforeChar, List<String> afterChar})
      triggeredPositioned(
    String? bookJson,
    String context, {
    int? depth,
    List<String>? recentMessages,
    Random? random,
  }) {
    final rng = random ?? Random();
    final before = <String>[];
    final after = <String>[];
    for (final e in matchedEntries(
      bookJson,
      context,
      depth: depth,
      recentMessages: recentMessages,
      random: rng,
      applyProbability: true,
      applyBudget: true,
    )) {
      final text = _expandRandom(e['content']?.toString() ?? '', rng);
      if (text.isEmpty) continue;
      final pos = e['position'];
      if (pos == 'before_char' || pos == 0 || pos == '0') {
        before.add(text);
      } else {
        after.add(text);
      }
    }
    return (beforeChar: before, afterChar: after);
  }

  /// Returns the matching entry maps (`comment`/`keys`/`content`/…), honoring
  /// `enabled`/`constant` and SillyTavern fields.
  static List<Map<String, dynamic>> matchedEntries(
    String? bookJson,
    String context, {
    int? depth,
    List<String>? recentMessages,
    Random? random,
    bool applyProbability = false,
    bool applyBudget = false,
  }) =>
      [
        for (final h in diagnose(
          bookJson,
          context,
          depth: depth,
          recentMessages: recentMessages,
          random: random,
          applyProbability: applyProbability,
          applyBudget: applyBudget,
        ).hits)
          h.entry,
      ];

  /// Detailed trigger diagnosis returning each hit's reason (constant / matched
  /// keyword / recursive), estimated token cost, and count of entries skipped
  /// by `token_budget`.
  static ({List<WorldbookHit> hits, int truncatedCount}) diagnose(
    String? bookJson,
    String context, {
    int? depth,
    List<String>? recentMessages,
    Random? random,
    bool applyProbability = false,
    bool applyBudget = true,
    String? bookName,
  }) {
    if (bookJson == null || bookJson.isEmpty) {
      return (hits: const [], truncatedCount: 0);
    }
    final Map<String, dynamic> book;
    try {
      book = jsonDecode(bookJson) as Map<String, dynamic>;
    } catch (_) {
      return (hits: const [], truncatedCount: 0);
    }
    final rawEntries = book['entries'];
    if (rawEntries is! List) return (hits: const [], truncatedCount: 0);
    final entries = <Map<String, dynamic>>[
      for (final e in rawEntries)
        if (e is Map) Map<String, dynamic>.from(e),
    ];

    // Honor per-book `scan_depth` (> 0) when the caller supplies the full
    // recent message list; otherwise use `context` as-is.
    var scanText = context;
    if (recentMessages != null && recentMessages.isNotEmpty) {
      final bookScanDepth = _toInt(book['scan_depth'] ?? book['scanDepth'], 0);
      if (bookScanDepth > 0 && recentMessages.length > bookScanDepth) {
        scanText = recentMessages
            .sublist(recentMessages.length - bookScanDepth)
            .join('\n');
      } else if (bookScanDepth > 0) {
        scanText = recentMessages.join('\n');
      }
    }

    final rng = random ?? Random();
    final matched = <WorldbookHit>[];
    final seen = <String>{};
    final usedGroups = <String>{};

    bool acceptBatch(
      List<({Map<String, dynamic> entry, WorldbookHitReason reason, String? key})>
          candidates,
      List<Map<String, dynamic>> nextFrontier,
    ) {
      candidates.sort((a, b) => _compareEntries(a.entry, b.entry));
      var added = false;
      for (final item in candidates) {
        final e = item.entry;
        final dedupKey = '${e['comment'] ?? ''}\u0000${e['content'] ?? ''}';
        if (seen.contains(dedupKey)) continue;
        if (applyProbability &&
            e['useProbability'] != false &&
            e['probability'] != null) {
          final prob = _toInt(e['probability'], 100).clamp(0, 100);
          if (prob <= 0) continue;
          if (prob < 100 && rng.nextInt(100) >= prob) continue;
        }
        final group = (e['group']?.toString() ?? '').trim();
        if (group.isNotEmpty && !usedGroups.add(group)) continue;
        seen.add(dedupKey);
        final content = e['content']?.toString() ?? '';
        matched.add(WorldbookHit(
          entry: e,
          name: _entryLabel(e),
          reason: item.reason,
          matchedKey: item.key,
          tokens: estimateTokens(content),
          bookName: bookName,
        ));
        nextFrontier.add(e);
        added = true;
      }
      return added;
    }

    // 1. Direct matches against the recent context (filtered by probability &
    //    group BEFORE recursion, so rejected entries cannot pull in children).
    final directCandidates =
        <({Map<String, dynamic> entry, WorldbookHitReason reason, String? key})>[];
    for (final e in entries) {
      final res = _matchEntryDetail(e, scanText, depth: depth, recursive: false);
      if (res != null) {
        directCandidates.add((entry: e, reason: res.reason, key: res.key));
      }
    }
    final frontier = <Map<String, dynamic>>[];
    acceptBatch(directCandidates, frontier);

    // 2. Recursive scanning: a matched entry's content re-triggers other
    //    entries, bounded by `max_recursion_steps` (default cap 4 when 0/unset).
    if (book['recursive_scanning'] == true ||
        book['recursiveScanning'] == true) {
      final rawSteps =
          _toInt(book['max_recursion_steps'] ?? book['maxRecursionSteps'], 0);
      final maxSteps = rawSteps > 0 ? rawSteps : 4;
      var step = 0;
      var current = frontier;
      while (current.isNotEmpty && step < maxSteps) {
        final candidates =
            <({Map<String, dynamic> entry, WorldbookHitReason reason, String? key})>[];
        for (final e in current) {
          if (e['prevent_recursion'] == true || e['preventRecursion'] == true) {
            continue;
          }
          final content = e['content']?.toString() ?? '';
          if (content.isEmpty) continue;
          for (final other in entries) {
            if (other['exclude_recursion'] == true ||
                other['excludeRecursion'] == true) {
              continue;
            }
            final res =
                _matchEntryDetail(other, content, depth: depth, recursive: true);
            if (res != null) {
              candidates.add((entry: other, reason: res.reason, key: res.key));
            }
          }
        }
        final next = <Map<String, dynamic>>[];
        if (!acceptBatch(candidates, next)) break;
        current = next;
        step++;
      }
    }

    // 3. Final stable ordering by priority (desc) then insertion_order (asc).
    matched.sort((a, b) => _compareEntries(a.entry, b.entry));

    // 4. Optional `token_budget` enforcement.
    if (applyBudget) {
      final budget = _toInt(book['token_budget'] ?? book['tokenBudget'], 0);
      if (budget > 0) {
        final withinBudget = <WorldbookHit>[];
        var used = 0;
        var truncated = 0;
        for (final h in matched) {
          if (used + h.tokens > budget) {
            truncated++;
            continue;
          }
          used += h.tokens;
          withinBudget.add(h);
        }
        return (hits: withinBudget, truncatedCount: truncated);
      }
    }
    return (hits: matched, truncatedCount: 0);
  }

  static String _entryLabel(Map<String, dynamic> e) {
    final comment = (e['comment']?.toString() ?? '').trim();
    if (comment.isNotEmpty) return comment;
    final keys = _strList(e['keys']).where((k) => k.isNotEmpty).take(2).join(' / ');
    return keys.isNotEmpty ? keys : '（无名称条目）';
  }

  static ({WorldbookHitReason reason, String? key})? _matchEntryDetail(
    Map<String, dynamic> e,
    String context, {
    int? depth,
    required bool recursive,
  }) {
    final enabled = e['enabled'] != false;
    final content = e['content']?.toString() ?? '';
    if (!enabled || content.isEmpty) return null;
    // SillyTavern `delay` gates an entry to only activate once the chat has
    // reached at least N messages. (`depth` is ST's injection depth, not an
    // activation gate.)
    final entryDelay = _toInt(e['delay'], 0);
    if (depth != null && entryDelay > 0 && depth < entryDelay) return null;
    if (e['constant'] == true) {
      return (reason: WorldbookHitReason.constant, key: null);
    }

    final useRegex = e['use_regex'] == true;
    final caseSensitive = e['case_sensitive'] == true;
    final wholeWords = e['match_whole_words'] == true;
    final selective = e['selective'] == true;
    final keys = _strList(e['keys']);
    final secondary = _strList(e['secondary_keys']);
    if (keys.isEmpty && secondary.isEmpty) return null;

    bool hit(String k) =>
        _keyMatches(k, context, useRegex, caseSensitive, wholeWords);
    String? firstHit(List<String> list) {
      for (final k in list) {
        if (hit(k)) return k;
      }
      return null;
    }

    final reason =
        recursive ? WorldbookHitReason.recursive : WorldbookHitReason.keyword;

    // Normalized ST imports declare their secondary-key logic explicitly.
    // Older native books keep their original all-key matching behavior.
    if (e.containsKey('selective_logic')) {
      final primaryHit = firstHit(keys);
      if (primaryHit == null) return null;
      if (!selective || secondary.isEmpty) {
        return (reason: reason, key: primaryHit);
      }
      final ok = switch (_toInt(e['selective_logic'], 0)) {
        0 => secondary.any(hit),
        1 => !secondary.every(hit),
        2 => !secondary.any(hit),
        3 => secondary.every(hit),
        _ => false,
      };
      return ok ? (reason: reason, key: primaryHit) : null;
    }
    if (selective) {
      return keys.every(hit) && secondary.every(hit)
          ? (reason: reason, key: keys.isNotEmpty ? keys.first : secondary.first)
          : null;
    }
    final matched = firstHit(keys) ?? firstHit(secondary);
    return matched == null ? null : (reason: reason, key: matched);
  }

  static final RegExp _jsRegexLiteral = RegExp(r'^/(.+)/([gimsuy]*)$', dotAll: true);

  static bool _keyMatches(String key, String text, bool useRegex,
      bool caseSensitive, bool wholeWords) {
    if (key.isEmpty) return false;
    final jsMatch = _jsRegexLiteral.firstMatch(key.trim());
    if (jsMatch != null) {
      final pattern = jsMatch.group(1)!;
      final flags = jsMatch.group(2)!;
      try {
        return RegExp(
          pattern,
          caseSensitive: !flags.contains('i'),
          multiLine: flags.contains('m'),
          dotAll: flags.contains('s'),
          unicode: flags.contains('u'),
        ).hasMatch(text);
      } catch (_) {
        return false;
      }
    }
    if (useRegex) {
      try {
        return RegExp(key, caseSensitive: caseSensitive).hasMatch(text);
      } catch (_) {
        return false;
      }
    }
    final hay = caseSensitive ? text : text.toLowerCase();
    final needle = caseSensitive ? key : key.toLowerCase();
    if (wholeWords) {
      return RegExp(r'(?<![A-Za-z0-9_])' + RegExp.escape(needle) +
              r'(?![A-Za-z0-9_])')
          .hasMatch(hay);
    }
    return hay.contains(needle);
  }

  static List<String> _strList(dynamic v) =>
      v is List ? [for (final k in v) k.toString()] : <String>[];

  static int _toInt(dynamic v, int fallback) {
    if (v is num) return v.toInt();
    return int.tryParse(v?.toString() ?? '') ?? fallback;
  }

  static int _compareEntries(
      Map<String, dynamic> a, Map<String, dynamic> b) {
    final pa = _toInt(a['priority'], 0);
    final pb = _toInt(b['priority'], 0);
    if (pa != pb) return pb.compareTo(pa); // higher priority first
    return _toInt(a['insertion_order'], 0)
        .compareTo(_toInt(b['insertion_order'], 0));
  }

  static String _expandRandom(String content, Random random) {
    return content.replaceAllMapped(
      RegExp(r'\{\{random:([^}]*)\}\}'),
      (m) {
        final options =
            m.group(1)!.split('|').where((s) => s.isNotEmpty).toList();
        if (options.isEmpty) return '';
        return options[random.nextInt(options.length)];
      },
    );
  }
}

/// Resolved world + worldbook context for a single turn.
class WorldContext {
  WorldContext({required this.worlds, required this.worldbooks});

  final List<World> worlds;
  final List<Worldbook> worldbooks;

  /// One【世界】/【世界规则】/【初始状态】block per world, matching the
  /// single-chat prompt's existing wording.
  String buildWorldSection() {
    final parts = <String>[];
    for (final world in worlds) {
      final desc = (world.description ?? '').trim();
      if (desc.isNotEmpty) parts.add('【世界】${world.name}\n$desc');
      final rules = _jsonText(world.rulesJson);
      if (rules.isNotEmpty) parts.add('【世界规则】\n$rules');
      final initialState = _jsonText(world.initialStateJson);
      if (initialState.isNotEmpty) parts.add('【初始状态】\n$initialState');
    }
    return parts.join('\n\n');
  }

  /// Detailed hit diagnostics across all bound worldbooks.
  ({List<WorldbookHit> hits, int truncatedCount}) diagnoseEntries(
    String recentContext, {
    int? depth,
    List<String>? recentMessages,
    Random? random,
    bool applyProbability = false,
  }) {
    final hits = <WorldbookHit>[];
    var truncated = 0;
    for (final book in worldbooks) {
      final res = WorldbookMatcher.diagnose(
        book.bookJson,
        recentContext,
        depth: depth,
        recentMessages: recentMessages,
        random: random,
        applyProbability: applyProbability,
        applyBudget: true,
        bookName: book.name,
      );
      hits.addAll(res.hits);
      truncated += res.truncatedCount;
    }
    return (hits: hits, truncatedCount: truncated);
  }

  /// Raw union of keyword hits across all bound worldbooks (no section header).
  List<String> matchedEntries(
    String recentContext, {
    int? depth,
    List<String>? recentMessages,
    Random? random,
  }) {
    final out = <String>[];
    for (final book in worldbooks) {
      out.addAll(WorldbookMatcher.triggered(
        book.bookJson,
        recentContext,
        depth: depth,
        recentMessages: recentMessages,
        random: random,
      ));
    }
    return out;
  }

  /// Union of keyword hits across all bound worldbooks, split by `position`
  /// (`before_char` vs default `after_char`).
  ({List<String> beforeChar, List<String> afterChar}) matchedPositionedEntries(
    String recentContext, {
    int? depth,
    List<String>? recentMessages,
    Random? random,
  }) {
    final before = <String>[];
    final after = <String>[];
    for (final book in worldbooks) {
      final res = WorldbookMatcher.triggeredPositioned(
        book.bookJson,
        recentContext,
        depth: depth,
        recentMessages: recentMessages,
        random: random,
      );
      before.addAll(res.beforeChar);
      after.addAll(res.afterChar);
    }
    return (beforeChar: before, afterChar: after);
  }

  /// Union of keyword hits across all bound worldbooks, as one【世界书】block.
  String buildWorldbookSection(
    String recentContext, {
    int? depth,
    List<String>? recentMessages,
    Random? random,
  }) {
    final out = matchedEntries(
      recentContext,
      depth: depth,
      recentMessages: recentMessages,
      random: random,
    );
    if (out.isEmpty) return '';
    return '【世界书】\n${out.join('\n\n')}';
  }

  static String _jsonText(String json) {
    try {
      final map = jsonDecode(json) as Map<String, dynamic>;
      return (map['text'] ?? '').toString().trim();
    } catch (_) {
      return '';
    }
  }
}

/// Assembles the world + worldbook context for one request. Worldbooks bound
/// directly to the entity are merged with those bound to each of its worlds
/// (so a world's lorebook auto-applies on entering it).
class WorldContextBuilder {
  WorldContextBuilder(this._db);

  final AppDatabase _db;

  Future<WorldContext> build({
    required List<String> worldIds,
    required Set<String> worldbookIds,
  }) async {
    final wids = worldIds.where((id) => id.isNotEmpty).toSet();
    final allBooks = <String>{...worldbookIds};
    for (final wid in wids) {
      allBooks.addAll(await _db.getWorldWorldbookIds(wid));
    }
    return WorldContext(
      worlds: await _db.getWorldsByIds(wids),
      worldbooks: await _db.getWorldbooksByIds(allBooks),
    );
  }
}
