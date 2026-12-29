import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:paracosm/core/world/world_context.dart';
import 'package:paracosm/core/import/worldbook_parser.dart';

String _book(
  List<Map<String, dynamic>> entries, {
  bool recursive = false,
  int? scanDepth,
  int? maxRecursionSteps,
  int? tokenBudget,
}) {
  return jsonEncode({
    'entries': entries,
    'recursive_scanning': recursive,
    'scan_depth': ?scanDepth,
    'max_recursion_steps': ?maxRecursionSteps,
    'token_budget': ?tokenBudget,
  });
}

List<String> _contents(List<Map<String, dynamic>> matched) =>
    [for (final e in matched) e['content']?.toString() ?? ''];

void main() {
  test('standalone ST aliases preserve metadata and secondary-key semantics', () {
    for (var logic = 0; logic < 4; logic++) {
      final book = WorldbookParser().normalize({
        'vendor': {'revision': 1},
        'entries': {'7': {
          'key': ['school', 'library'], 'keysecondary': ['day', 'night'],
          'selective': true, 'selectiveLogic': logic,
          'content': 'hit', 'vendor': {'value': 3},
        }},
      });
      expect(book['vendor'], {'revision': 1});
      expect((book['entries'] as List).single['vendor'], {'value': 3});
      final source = jsonEncode(book);
      expect(WorldbookMatcher.matchedEntries(source, 'school day').isNotEmpty,
          [true, true, false, false][logic]);
      expect(WorldbookMatcher.matchedEntries(source, 'day night'), isEmpty);
      expect(WorldbookMatcher.matchedEntries(source, 'school day night').isNotEmpty,
          [true, false, false, true][logic]);
    }
  });
  test('regex keys trigger', () {
    final matched = WorldbookMatcher.matchedEntries(
        _book([
          {'keys': ['^学校'], 'use_regex': true, 'content': 'A'},
        ]),
        '学校门口');
    expect(_contents(matched), contains('A'));
  });

  test('case-insensitive by default', () {
    final matched = WorldbookMatcher.matchedEntries(
        _book([
          {'keys': ['Apple'], 'content': 'A'},
        ]),
        'I like apple');
    expect(_contents(matched), contains('A'));
  });

  test('case_sensitive respects case', () {
    final matched = WorldbookMatcher.matchedEntries(
        _book([
          {'keys': ['Apple'], 'case_sensitive': true, 'content': 'A'},
        ]),
        'apple');
    expect(matched, isEmpty);
  });

  test('selective requires all keys and secondary keys', () {
    final book = _book([
      {
        'keys': ['a', 'b'],
        'secondary_keys': ['c'],
        'selective': true,
        'content': 'A',
      },
    ]);
    expect(WorldbookMatcher.matchedEntries(book, 'a b c'), hasLength(1));
    expect(WorldbookMatcher.matchedEntries(book, 'a c'), isEmpty);
    expect(WorldbookMatcher.matchedEntries(book, 'a b'), isEmpty);
  });

  test('secondary_keys OR by default', () {
    final matched = WorldbookMatcher.matchedEntries(
        _book([
          {'keys': ['x'], 'secondary_keys': ['y'], 'content': 'A'},
        ]),
        'y');
    expect(_contents(matched), contains('A'));
  });

  test('match_whole_words avoids partial hits', () {
    final book = _book([
      {'keys': ['cat'], 'match_whole_words': true, 'content': 'A'},
    ]);
    expect(WorldbookMatcher.matchedEntries(book, 'a cat sat'), hasLength(1));
    expect(WorldbookMatcher.matchedEntries(book, 'catalog'), isEmpty);
  });

  test('recursive_scanning pulls in entries triggered by content', () {
    final book = _book([
      {'keys': ['学校'], 'content': '学校里有图书馆'},
      {'keys': ['图书馆'], 'content': 'B'},
    ], recursive: true);
    final matched = WorldbookMatcher.matchedEntries(book, '我去了学校');
    expect(_contents(matched), containsAll(['学校里有图书馆', 'B']));
  });

  test('recursive matches honor delay and max_recursion_steps', () {
    final book = _book([
      {'keys': ['学校'], 'content': '图书馆'},
      {'keys': ['图书馆'], 'content': '书架', 'delay': 5},
      {'keys': ['书架'], 'content': '地图'},
    ], recursive: true, maxRecursionSteps: 1);

    expect(_contents(WorldbookMatcher.matchedEntries(book, '学校', depth: 4)),
        ['图书馆']);
    expect(_contents(WorldbookMatcher.matchedEntries(book, '学校', depth: 5)),
        ['图书馆', '书架']);
  });

  test('exclude_recursion blocks target and prevent_recursion blocks source', () {
    final excludeBook = _book([
      {'keys': ['学校'], 'content': '学校里有图书馆'},
      {'keys': ['图书馆'], 'content': 'B', 'exclude_recursion': true},
    ], recursive: true);
    expect(
      _contents(WorldbookMatcher.matchedEntries(excludeBook, '我去了学校')),
      ['学校里有图书馆'],
    );
    // Direct hit still triggers an exclude_recursion entry.
    expect(
      _contents(WorldbookMatcher.matchedEntries(excludeBook, '我去了图书馆')),
      ['B'],
    );

    final preventBook = _book([
      {'keys': ['学校'], 'content': '学校里有图书馆', 'prevent_recursion': true},
      {'keys': ['图书馆'], 'content': 'B'},
    ], recursive: true);
    expect(
      _contents(WorldbookMatcher.matchedEntries(preventBook, '我去了学校')),
      ['学校里有图书馆'],
    );
  });

  test('entries are ordered by priority desc', () {
    final book = _book([
      {'keys': ['x'], 'content': 'low', 'priority': 1},
      {'keys': ['x'], 'content': 'high', 'priority': 10},
    ]);
    final matched = WorldbookMatcher.matchedEntries(book, 'x');
    expect(_contents(matched), ['high', 'low']);
  });

  test('{{random}} expands to one of the options', () {
    final book = _book([
      {'keys': ['x'], 'content': '{{random:甲|乙}}'},
    ]);
    final out = WorldbookMatcher.triggered(book, 'x', random: Random(42));
    expect(out.single, anyOf('甲', '乙'));
  });

  test('ST default depth:4 triggers on turn 1 while delay:4 waits until 4 messages', () {
    final stDepthBook = _book([
      {'constant': true, 'keys': [], 'depth': 4, 'content': '常驻设定'},
    ]);
    expect(
      _contents(WorldbookMatcher.matchedEntries(stDepthBook, 'hi', depth: 1)),
      ['常驻设定'],
    );

    final delayBook = _book([
      {'constant': true, 'keys': [], 'delay': 4, 'content': '延迟玩法'},
    ]);
    expect(WorldbookMatcher.matchedEntries(delayBook, 'hi', depth: 3), isEmpty);
    expect(
      _contents(WorldbookMatcher.matchedEntries(delayBook, 'hi', depth: 4)),
      ['延迟玩法'],
    );
  });

  test('JS /pattern/flags regex keys work with or without use_regex', () {
    final book = _book([
      {'keys': ['/学院|校园/i'], 'use_regex': false, 'content': 'A'},
      {'keys': ['/\\bdragon\\b/i'], 'use_regex': true, 'content': 'B'},
    ]);
    expect(
      _contents(WorldbookMatcher.matchedEntries(book, '今天在校园遇见了 Dragon')),
      containsAll(['A', 'B']),
    );
    expect(WorldbookMatcher.matchedEntries(book, 'dragonfly'), isEmpty);
  });

  test('scan_depth: 0 does not disable recursion and per-book scan_depth limits window', () {
    final book = _book([
      {'keys': ['学校'], 'content': '图书馆'},
      {'keys': ['图书馆'], 'content': '书架'},
    ], recursive: true, scanDepth: 0);
    expect(
      _contents(WorldbookMatcher.matchedEntries(book, '学校')),
      containsAll(['图书馆', '书架']),
    );

    final narrow = _book([
      {'keys': ['旧词'], 'content': '旧设定'},
      {'keys': ['新词'], 'content': '新设定'},
    ], scanDepth: 1);
    final hits = WorldbookMatcher.triggered(
      narrow,
      '旧词\n新词',
      recentMessages: const ['旧词', '新词'],
    );
    expect(hits, ['新设定']);
  });

  test('token_budget caps injected entries by priority and failed probability skips recursion', () {
    final budgeted = _book([
      {'keys': ['x'], 'content': '高优' * 5, 'priority': 10},
      {'keys': ['x'], 'content': '低优' * 20, 'priority': 1},
    ], tokenBudget: 15);
    expect(WorldbookMatcher.triggered(budgeted, 'x'), ['高优' * 5]);

    final probRecursive = _book([
      {'keys': ['x'], 'content': '触发子条', 'probability': 0},
      {'keys': ['触发子条'], 'content': '不应被拉入'},
    ], recursive: true);
    expect(WorldbookMatcher.triggered(probRecursive, 'x'), isEmpty);
  });

  test('diagnose reports hit reasons, matched keywords, tokens, and budget truncation', () {
    final book = _book([
      {'comment': '常驻规则', 'constant': true, 'keys': [], 'content': '基础世界观', 'priority': 30},
      {'comment': '学院', 'keys': ['学校', '学院'], 'content': '学院里有图书馆', 'priority': 20},
      {'comment': '图书馆', 'keys': ['图书馆'], 'content': '藏书十万卷', 'priority': 10},
      {'comment': '超大设定', 'keys': ['学院'], 'content': '很长的设定' * 40, 'priority': 1},
    ], recursive: true, tokenBudget: 40);

    final diag = WorldbookMatcher.diagnose(book, '我去了学院', applyBudget: true);
    expect(diag.hits.map((h) => h.name), ['常驻规则', '学院', '图书馆']);
    expect(diag.hits[0].reason, WorldbookHitReason.constant);
    expect(diag.hits[1].reason, WorldbookHitReason.keyword);
    expect(diag.hits[1].matchedKey, '学院');
    expect(diag.hits[2].reason, WorldbookHitReason.recursive);
    expect(diag.hits[2].matchedKey, '图书馆');
    expect(diag.hits.every((h) => h.tokens > 0), isTrue);
    expect(diag.truncatedCount, 1);
  });
}
