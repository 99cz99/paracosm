import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paracosm/core/db/database.dart';
import 'package:paracosm/core/widgets/token_charts.dart';
import 'package:paracosm/features/profile/data/token_stats_service.dart';

void main() {
  test('formatTokenK formats plain, K, and M ranges cleanly', () {
    expect(formatTokenK(320), '320');
    expect(formatTokenK(18400), '18.4K');
    expect(formatTokenK(1370000), '1.37M');
  });

  test('loadRecentTurns extracts usage and flags summary compression drops',
      () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db.insertCharacter(CharactersCompanion.insert(
      id: 'c1', name: '林晚晴', corePersonaJson: '{}', sourceType: 'manual',
      createdAt: 1, updatedAt: 1,
    ));
    await db.insertSession(SessionsCompanion.insert(
      id: 's1', characterId: 'c1', createdAt: 1, updatedAt: 1, lastMessageAt: 1,
    ));

    // User message + invalid metadata assistant + 3 valid assistant turns (turn 3 drops >30%)
    await db.insertMessage(MessagesCompanion.insert(
      id: 'u1', sessionId: 's1', role: 'user', content: 'hi',
      orderIndex: 0, timestamp: 1000,
    ));
    await db.insertMessage(MessagesCompanion.insert(
      id: 'a0', sessionId: 's1', role: 'assistant', content: 'bad',
      orderIndex: 1, timestamp: 1001, metadata: const Value('not-json'),
    ));
    await db.insertMessage(MessagesCompanion.insert(
      id: 'a1', sessionId: 's1', role: 'assistant', content: 'r1',
      orderIndex: 2, timestamp: 2000,
      metadata: Value(jsonEncode({
        'promptTokens': 10000, 'completionTokens': 1200, 'model': 'deepseek-chat',
      })),
    ));
    await db.insertMessage(MessagesCompanion.insert(
      id: 'a2', sessionId: 's1', role: 'assistant', content: 'r2',
      orderIndex: 3, timestamp: 3000,
      metadata: Value(jsonEncode({
        'promptTokens': 20000, 'completionTokens': 1800, 'model': 'deepseek-chat',
      })),
    ));
    await db.insertMessage(MessagesCompanion.insert(
      id: 'a3', sessionId: 's1', role: 'assistant', content: 'r3',
      orderIndex: 4, timestamp: 4000,
      metadata: Value(jsonEncode({
        'promptTokens': 9500, 'completionTokens': 1500, 'model': 'claude-3-7',
      })),
    ));

    final turns = await TokenStatsService(db).loadRecentTurns('s1');
    expect(turns, hasLength(3));
    expect(turns[0].compressed, isFalse);
    expect(turns[1].compressed, isFalse);
    expect(turns[2].compressed, isTrue);
    expect(turns[2].model, 'claude-3-7');
  });

  test('loadGlobalStats aggregates ranges, trend buckets, character and model rankings',
      () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final now = DateTime(2026, 12, 26, 15, 0);

    await db.insertCharacter(CharactersCompanion.insert(
      id: 'c1', name: '林晚晴', corePersonaJson: '{}', sourceType: 'manual',
      createdAt: 1, updatedAt: 1,
    ));
    await db.insertCharacter(CharactersCompanion.insert(
      id: 'c2', name: '白鸦', corePersonaJson: '{}', sourceType: 'manual',
      createdAt: 1, updatedAt: 1,
    ));
    await db.insertSession(SessionsCompanion.insert(
      id: 's1', characterId: 'c1', createdAt: 1, updatedAt: 1, lastMessageAt: 1,
    ));
    await db.insertSession(SessionsCompanion.insert(
      id: 's2', characterId: 'c2', createdAt: 1, updatedAt: 1, lastMessageAt: 1,
    ));

    // Today (12:30)
    await db.insertMessage(MessagesCompanion.insert(
      id: 'm1', sessionId: 's1', role: 'assistant', content: 'a',
      orderIndex: 0,
      timestamp: DateTime(2026, 12, 26, 12, 30).millisecondsSinceEpoch,
      metadata: Value(jsonEncode({
        'promptTokens': 8000, 'completionTokens': 2000, 'model': 'deepseek-chat',
      })),
    ));
    // 3 days ago
    await db.insertMessage(MessagesCompanion.insert(
      id: 'm2', sessionId: 's2', role: 'assistant', content: 'b',
      orderIndex: 0,
      timestamp: DateTime(2026, 12, 23, 20, 0).millisecondsSinceEpoch,
      metadata: Value(jsonEncode({
        'promptTokens': 15000, 'completionTokens': 3000, 'model': 'claude-3-7',
      })),
    ));
    // 45 days ago (only in `all`)
    await db.insertMessage(MessagesCompanion.insert(
      id: 'm3', sessionId: 's1', role: 'assistant', content: 'c',
      orderIndex: 1,
      timestamp: DateTime(2026, 11, 10, 10, 0).millisecondsSinceEpoch,
      metadata: Value(jsonEncode({
        'promptTokens': 5000, 'completionTokens': 1000, 'model': 'deepseek-chat',
      })),
    ));

    final service = TokenStatsService(db);

    final today = await service.loadGlobalStats(TokenStatsRange.today, now: now);
    expect(today.totalTurns, 1);
    expect(today.totalTokens, 10000);
    expect(today.trend, hasLength(6));

    final week = await service.loadGlobalStats(TokenStatsRange.week, now: now);
    expect(week.totalTurns, 2);
    expect(week.totalTokens, 28000);
    expect(week.trend, hasLength(7));
    expect(week.byCharacter.first.name, '白鸦');
    expect(week.byModel.first.name, 'claude-3-7');

    final all = await service.loadGlobalStats(TokenStatsRange.all, now: now);
    expect(all.totalTurns, 3);
    expect(all.totalTokens, 34000);
    expect(all.trend.map((b) => b.label), ['11月', '12月']);
    expect(all.byCharacter.map((e) => e.name), ['白鸦', '林晚晴']);
  });

  test('regenerated message uses active usage for turn chart and spent usage for global stats',
      () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final now = DateTime(2026, 12, 26, 15, 0);

    await db.insertCharacter(CharactersCompanion.insert(
      id: 'c1', name: '林晚晴', corePersonaJson: '{}', sourceType: 'manual',
      createdAt: 1, updatedAt: 1,
    ));
    await db.insertSession(SessionsCompanion.insert(
      id: 's1', characterId: 'c1', createdAt: 1, updatedAt: 1, lastMessageAt: 1,
    ));
    await db.insertMessage(MessagesCompanion.insert(
      id: 'm1',
      sessionId: 's1',
      role: 'assistant',
      content: '重生成后的回复',
      orderIndex: 0,
      timestamp: now.millisecondsSinceEpoch,
      metadata: Value(jsonEncode({
        'promptTokens': 10000,
        'completionTokens': 1500,
        'spentPromptTokens': 20000,
        'spentCompletionTokens': 3200,
        'model': 'deepseek-chat',
      })),
    ));

    final service = TokenStatsService(db);
    final turns = await service.loadRecentTurns('s1');
    expect(turns.single.promptTokens, 10000);
    expect(turns.single.completionTokens, 1500);

    final global = await service.loadGlobalStats(TokenStatsRange.today, now: now);
    expect(global.totalPrompt, 20000);
    expect(global.totalCompletion, 3200);
  });
}
