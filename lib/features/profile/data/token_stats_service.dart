import 'dart:convert';

import 'package:drift/drift.dart';

import '../../../core/db/database.dart';

enum TokenStatsRange { today, week, month, all }

class TurnTokenPoint {
  const TurnTokenPoint({
    required this.turn,
    required this.promptTokens,
    required this.completionTokens,
    required this.timestamp,
    this.model,
    this.compressed = false,
  });

  final int turn;
  final int promptTokens;
  final int completionTokens;
  final int timestamp;
  final String? model;
  final bool compressed;

  int get totalTokens => promptTokens + completionTokens;
}

class TrendBucket {
  const TrendBucket({
    required this.label,
    required this.promptTokens,
    required this.completionTokens,
  });

  final String label;
  final int promptTokens;
  final int completionTokens;

  int get totalTokens => promptTokens + completionTokens;
}

class RankEntry {
  const RankEntry({
    required this.id,
    required this.name,
    required this.turns,
    required this.promptTokens,
    required this.completionTokens,
    this.avatarPath,
  });

  final String id;
  final String name;
  final String? avatarPath;
  final int turns;
  final int promptTokens;
  final int completionTokens;

  int get totalTokens => promptTokens + completionTokens;
}

class GlobalTokenStats {
  const GlobalTokenStats({
    required this.totalPrompt,
    required this.totalCompletion,
    required this.totalTurns,
    required this.trend,
    required this.byCharacter,
    required this.byModel,
  });

  final int totalPrompt;
  final int totalCompletion;
  final int totalTurns;
  final List<TrendBucket> trend;
  final List<RankEntry> byCharacter;
  final List<RankEntry> byModel;

  int get totalTokens => totalPrompt + totalCompletion;
}

/// Aggregates real token usage stored in `Messages.metadata` (promptTokens,
/// completionTokens, model) without requiring any additional DB tables.
class TokenStatsService {
  TokenStatsService(this._db);

  final AppDatabase _db;

  /// Loads up to [limit] recent assistant turns with recorded token usage for
  /// a single session. Marks [TurnTokenPoint.compressed] when prompt tokens
  /// drop by at least 30% vs. the previous turn (typically after rolling summary).
  Future<List<TurnTokenPoint>> loadRecentTurns(
    String sessionId, {
    int limit = 16,
  }) async {
    final messages = await _db.getMessages(sessionId);
    final raw = <({
      int prompt,
      int completion,
      int timestamp,
      String? model,
    })>[];
    for (final m in messages) {
      if (m.role != 'assistant' || m.type != null) continue;
      final parsed = _parseUsage(m.metadata);
      if (parsed == null) continue;
      raw.add((
        prompt: parsed.prompt,
        completion: parsed.completion,
        timestamp: m.timestamp,
        model: parsed.model,
      ));
    }
    if (raw.isEmpty) return const [];

    final startIdx = raw.length > limit ? raw.length - limit : 0;
    final points = <TurnTokenPoint>[];
    int? prevPrompt;
    for (var i = startIdx; i < raw.length; i++) {
      final item = raw[i];
      final compressed = prevPrompt != null &&
          prevPrompt > 0 &&
          item.prompt <= (prevPrompt * 0.7).round();
      points.add(TurnTokenPoint(
        turn: i + 1,
        promptTokens: item.prompt,
        completionTokens: item.completion,
        timestamp: item.timestamp,
        model: item.model,
        compressed: compressed,
      ));
      prevPrompt = item.prompt;
    }
    return points;
  }

  /// Aggregates global single-chat token usage for [range].
  Future<GlobalTokenStats> loadGlobalStats(
    TokenStatsRange range, {
    DateTime? now,
  }) async {
    final anchor = now ?? DateTime.now();
    final todayStart = DateTime(anchor.year, anchor.month, anchor.day);
    final int? minTs = switch (range) {
      TokenStatsRange.today => todayStart.millisecondsSinceEpoch,
      TokenStatsRange.week =>
        todayStart.subtract(const Duration(days: 6)).millisecondsSinceEpoch,
      TokenStatsRange.month =>
        todayStart.subtract(const Duration(days: 29)).millisecondsSinceEpoch,
      TokenStatsRange.all => null,
    };

    final query = _db.select(_db.messages)
      ..where((m) {
        Expression<bool> cond = m.role.equals('assistant') & m.type.isNull();
        if (minTs != null) {
          cond = cond & m.timestamp.isBiggerOrEqualValue(minTs);
        }
        return cond;
      })
      ..orderBy([(m) => OrderingTerm.asc(m.timestamp)]);

    final rows = await query.get();
    final sessions = await _db.select(_db.sessions).get();
    final characters = await _db.select(_db.characters).get();
    final sessionToChar = {for (final s in sessions) s.id: s.characterId};
    final charMap = {for (final c in characters) c.id: c};

    var totalPrompt = 0;
    var totalCompletion = 0;
    var totalTurns = 0;

    final charAcc = <String, _Acc>{};
    final modelAcc = <String, _Acc>{};
    final events = <({int ts, int prompt, int completion})>[];

    for (final m in rows) {
      final parsed = _parseUsage(m.metadata, useSpent: true);
      if (parsed == null) continue;
      totalPrompt += parsed.prompt;
      totalCompletion += parsed.completion;
      totalTurns++;
      events.add((
        ts: m.timestamp,
        prompt: parsed.prompt,
        completion: parsed.completion,
      ));

      final charId = sessionToChar[m.sessionId] ?? '_unknown';
      final char = charMap[charId];
      charAcc
          .putIfAbsent(
            charId,
            () => _Acc(
              id: charId,
              name: char?.name ?? '已删除角色',
              avatarPath: char?.avatarPath,
            ),
          )
          .add(parsed.prompt, parsed.completion);

      final modelName =
          (parsed.model == null || parsed.model!.isEmpty) ? '未知模型' : parsed.model!;
      modelAcc
          .putIfAbsent(modelName, () => _Acc(id: modelName, name: modelName))
          .add(parsed.prompt, parsed.completion);
    }

    final byCharacter = charAcc.values.map((a) => a.toEntry()).toList()
      ..sort((a, b) => b.totalTokens.compareTo(a.totalTokens));
    final byModel = modelAcc.values.map((a) => a.toEntry()).toList()
      ..sort((a, b) => b.totalTokens.compareTo(a.totalTokens));

    final trend = _buildTrend(range, events, anchor);
    return GlobalTokenStats(
      totalPrompt: totalPrompt,
      totalCompletion: totalCompletion,
      totalTurns: totalTurns,
      trend: trend,
      byCharacter: byCharacter,
      byModel: byModel,
    );
  }

  List<TrendBucket> _buildTrend(
    TokenStatsRange range,
    List<({int ts, int prompt, int completion})> events,
    DateTime anchor,
  ) {
    final todayStart = DateTime(anchor.year, anchor.month, anchor.day);
    switch (range) {
      case TokenStatsRange.today:
        // Six 4-hour blocks across today.
        final prompts = List<int>.filled(6, 0);
        final comps = List<int>.filled(6, 0);
        for (final e in events) {
          final dt = DateTime.fromMillisecondsSinceEpoch(e.ts);
          final slot = (dt.hour ~/ 4).clamp(0, 5);
          prompts[slot] += e.prompt;
          comps[slot] += e.completion;
        }
        const labels = ['00时', '04时', '08时', '12时', '16时', '20时'];
        return [
          for (var i = 0; i < 6; i++)
            TrendBucket(
              label: labels[i],
              promptTokens: prompts[i],
              completionTokens: comps[i],
            ),
        ];

      case TokenStatsRange.week:
        final start = todayStart.subtract(const Duration(days: 6));
        final prompts = List<int>.filled(7, 0);
        final comps = List<int>.filled(7, 0);
        for (final e in events) {
          final dt = DateTime.fromMillisecondsSinceEpoch(e.ts);
          final day = DateTime(dt.year, dt.month, dt.day);
          final idx = day.difference(start).inDays;
          if (idx >= 0 && idx < 7) {
            prompts[idx] += e.prompt;
            comps[idx] += e.completion;
          }
        }
        return [
          for (var i = 0; i < 7; i++)
            TrendBucket(
              label: i == 6
                  ? '今天'
                  : _weekdayLabel(start.add(Duration(days: i)).weekday),
              promptTokens: prompts[i],
              completionTokens: comps[i],
            ),
        ];

      case TokenStatsRange.month:
        // 6 five-day buckets across the last 30 days.
        final start = todayStart.subtract(const Duration(days: 29));
        final prompts = List<int>.filled(6, 0);
        final comps = List<int>.filled(6, 0);
        for (final e in events) {
          final dt = DateTime.fromMillisecondsSinceEpoch(e.ts);
          final day = DateTime(dt.year, dt.month, dt.day);
          final diff = day.difference(start).inDays;
          if (diff >= 0 && diff < 30) {
            final idx = (diff ~/ 5).clamp(0, 5);
            prompts[idx] += e.prompt;
            comps[idx] += e.completion;
          }
        }
        return [
          for (var i = 0; i < 6; i++)
            TrendBucket(
              label: i == 5
                  ? '近5天'
                  : '${start.add(Duration(days: i * 5)).month}/${start.add(Duration(days: i * 5)).day}',
              promptTokens: prompts[i],
              completionTokens: comps[i],
            ),
        ];

      case TokenStatsRange.all:
        if (events.isEmpty) return const [];
        final map = <String, ({int prompt, int comp})>{};
        for (final e in events) {
          final dt = DateTime.fromMillisecondsSinceEpoch(e.ts);
          final key =
              '${dt.year}-${dt.month.toString().padLeft(2, '0')}';
          final prev = map[key];
          map[key] = (
            prompt: (prev?.prompt ?? 0) + e.prompt,
            comp: (prev?.comp ?? 0) + e.completion,
          );
        }
        final keys = map.keys.toList()..sort();
        // Keep at most the most recent 12 months for readable chart density.
        final visible =
            keys.length > 12 ? keys.sublist(keys.length - 12) : keys;
        final singleYear = visible.every((k) => k.startsWith('${anchor.year}-'));
        return [
          for (final k in visible)
            TrendBucket(
              label: singleYear ? '${int.parse(k.substring(5))}月' : k.substring(2),
              promptTokens: map[k]!.prompt,
              completionTokens: map[k]!.comp,
            ),
        ];
    }
  }

  static String _weekdayLabel(int weekday) => switch (weekday) {
        DateTime.monday => '周一',
        DateTime.tuesday => '周二',
        DateTime.wednesday => '周三',
        DateTime.thursday => '周四',
        DateTime.friday => '周五',
        DateTime.saturday => '周六',
        _ => '周日',
      };

  static ({int prompt, int completion, String? model})? _parseUsage(
    String rawMetadata, {
    bool useSpent = false,
  }) {
    if (rawMetadata.isEmpty || rawMetadata == '{}') return null;
    try {
      final decoded = jsonDecode(rawMetadata);
      if (decoded is! Map) return null;
      final p = useSpent
          ? (decoded['spentPromptTokens'] ?? decoded['promptTokens'])
          : decoded['promptTokens'];
      final c = useSpent
          ? (decoded['spentCompletionTokens'] ?? decoded['completionTokens'])
          : decoded['completionTokens'];
      final prompt = p is num ? p.toInt() : 0;
      final completion = c is num ? c.toInt() : 0;
      if (prompt <= 0 && completion <= 0) return null;
      final model = decoded['model']?.toString();
      return (prompt: prompt, completion: completion, model: model);
    } catch (_) {
      return null;
    }
  }
}

class _Acc {
  _Acc({required this.id, required this.name, this.avatarPath});

  final String id;
  final String name;
  final String? avatarPath;
  int turns = 0;
  int prompt = 0;
  int completion = 0;

  void add(int p, int c) {
    turns++;
    prompt += p;
    completion += c;
  }

  RankEntry toEntry() => RankEntry(
        id: id,
        name: name,
        avatarPath: avatarPath,
        turns: turns,
        promptTokens: prompt,
        completionTokens: completion,
      );
}
