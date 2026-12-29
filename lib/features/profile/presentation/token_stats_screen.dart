import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/providers/db_providers.dart';
import '../../../core/widgets/token_charts.dart';
import '../../contacts/presentation/widgets/character_avatar.dart';
import '../data/token_stats_service.dart';

class TokenStatsScreen extends ConsumerStatefulWidget {
  const TokenStatsScreen({super.key});

  @override
  ConsumerState<TokenStatsScreen> createState() => _TokenStatsScreenState();
}

class _TokenStatsScreenState extends ConsumerState<TokenStatsScreen> {
  TokenStatsRange _range = TokenStatsRange.week;
  bool _rankByCharacter = true;
  GlobalTokenStats? _stats;
  bool _loading = true;
  int _selectedTrendIndex = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final stats =
        await TokenStatsService(ref.read(dbProvider)).loadGlobalStats(_range);
    if (!mounted) return;
    setState(() {
      _stats = stats;
      _loading = false;
      _selectedTrendIndex =
          stats.trend.isEmpty ? 0 : stats.trend.length - 1;
    });
  }

  void _setRange(TokenStatsRange next) {
    if (_range == next) return;
    _range = next;
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final stats = _stats;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Token 用量统计'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: '刷新',
            onPressed: _load,
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          _buildRangeTabs(scheme),
          const SizedBox(height: 16),
          if (_loading && stats == null)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 80),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (stats == null || stats.totalTurns == 0)
            _buildEmptyState(context, scheme)
          else ...[
            _buildHeroCard(context, scheme, stats),
            const SizedBox(height: 20),
            _buildTrendCard(context, scheme, stats),
            const SizedBox(height: 20),
            _buildRankingSection(context, scheme, stats),
          ],
        ],
      ),
    );
  }

  Widget _buildRangeTabs(ColorScheme scheme) {
    const items = [
      (TokenStatsRange.today, '今日'),
      (TokenStatsRange.week, '近 7 天'),
      (TokenStatsRange.month, '近 30 天'),
      (TokenStatsRange.all, '全部'),
    ];
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        children: [
          for (final (range, label) in items)
            Expanded(
              child: GestureDetector(
                onTap: () => _setRange(range),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  decoration: BoxDecoration(
                    color: _range == range ? scheme.surface : Colors.transparent,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    label,
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                          color: _range == range
                              ? scheme.onSurface
                              : scheme.onSurfaceVariant,
                          fontWeight: _range == range
                              ? FontWeight.w600
                              : FontWeight.normal,
                        ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildHeroCard(
    BuildContext context,
    ColorScheme scheme,
    GlobalTokenStats stats,
  ) {
    final total = stats.totalTokens;
    final promptFrac = total > 0 ? stats.totalPrompt / total : 0.0;
    final compFrac = 1.0 - promptFrac;
    final promptColor = scheme.primary;
    final compColor = Colors.teal.shade400;

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(24),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '总消耗 Token',
                    style: Theme.of(context)
                        .textTheme
                        .bodySmall
                        ?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    formatTokenK(total),
                    style: Theme.of(context).textTheme.headlineLarge?.copyWith(
                          fontWeight: FontWeight.w700,
                          fontFeatures: const [FontFeature.tabularFigures()],
                          height: 1.0,
                        ),
                  ),
                ],
              ),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: scheme.surface,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '${stats.totalTurns} 轮回复',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          SizedBox(
            height: 8,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: Row(
                children: [
                  if (stats.totalPrompt > 0)
                    Expanded(
                      flex: (promptFrac * 1000).round().clamp(1, 1000),
                      child: Container(color: promptColor),
                    ),
                  if (stats.totalPrompt > 0 && stats.totalCompletion > 0)
                    const SizedBox(width: 2),
                  if (stats.totalCompletion > 0)
                    Expanded(
                      flex: (compFrac * 1000).round().clamp(1, 1000),
                      child: Container(color: compColor),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              _kpiDot(
                context,
                promptColor,
                '输入',
                formatTokenK(stats.totalPrompt),
                '${(promptFrac * 100).round()}%',
              ),
              _kpiDot(
                context,
                compColor,
                '输出',
                formatTokenK(stats.totalCompletion),
                '${(compFrac * 100).round()}%',
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _kpiDot(
    BuildContext context,
    Color color,
    String label,
    String value,
    String pct,
  ) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Text(
          '$label ',
          style: Theme.of(context)
              .textTheme
              .bodySmall
              ?.copyWith(color: scheme.onSurfaceVariant),
        ),
        Text(
          value,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                fontWeight: FontWeight.w600,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
        ),
        Text(
          ' $pct',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
        ),
      ],
    );
  }

  Widget _buildTrendCard(
    BuildContext context,
    ColorScheme scheme,
    GlobalTokenStats stats,
  ) {
    final trend = stats.trend;
    final idx = trend.isEmpty
        ? 0
        : _selectedTrendIndex.clamp(0, trend.length - 1);
    final cur = trend.isEmpty ? null : trend[idx];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              '消耗趋势',
              style: Theme.of(context)
                  .textTheme
                  .titleSmall
                  ?.copyWith(fontWeight: FontWeight.w600),
            ),
            if (cur != null)
              Text(
                '${cur.label} · 输入 ${formatTokenK(cur.promptTokens)} / 输出 ${formatTokenK(cur.completionTokens)}',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
              ),
          ],
        ),
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.fromLTRB(10, 12, 10, 10),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLow,
            borderRadius: BorderRadius.circular(22),
          ),
          child: trend.isEmpty
              ? const SizedBox(height: 120)
              : SmoothTokenLineChart(
                  height: 150,
                  points: [
                    for (final b in trend)
                      LineChartPoint(
                        xLabel: b.label,
                        promptTokens: b.promptTokens,
                        completionTokens: b.completionTokens,
                      ),
                  ],
                  selectedIndex: idx,
                  onSelect: (i) => setState(() => _selectedTrendIndex = i),
                ),
        ),
      ],
    );
  }

  Widget _buildRankingSection(
    BuildContext context,
    ColorScheme scheme,
    GlobalTokenStats stats,
  ) {
    final items = _rankByCharacter ? stats.byCharacter : stats.byModel;
    final maxTotal = items.isEmpty ? 1 : items.first.totalTokens.clamp(1, 1 << 30);
    final promptColor = scheme.primary;
    final compColor = Colors.teal.shade400;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              '消耗排行',
              style: Theme.of(context)
                  .textTheme
                  .titleSmall
                  ?.copyWith(fontWeight: FontWeight.w600),
            ),
            Container(
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest.withValues(alpha: 0.65),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _rankPill(scheme, '按角色', _rankByCharacter,
                      () => setState(() => _rankByCharacter = true)),
                  _rankPill(scheme, '按模型', !_rankByCharacter,
                      () => setState(() => _rankByCharacter = false)),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLow,
            borderRadius: BorderRadius.circular(22),
          ),
          child: Column(
            children: [
              for (var i = 0; i < items.length; i++) ...[
                if (i > 0) const SizedBox(height: 14),
                _rankRow(
                  context,
                  scheme,
                  items[i],
                  maxTotal: maxTotal,
                  promptColor: promptColor,
                  compColor: compColor,
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _rankPill(
    ColorScheme scheme,
    String label,
    bool active,
    VoidCallback onTap,
  ) =>
      GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          decoration: BoxDecoration(
            color: active ? scheme.surface : Colors.transparent,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: active ? scheme.onSurface : scheme.onSurfaceVariant,
                  fontWeight: active ? FontWeight.w600 : FontWeight.normal,
                ),
          ),
        ),
      );

  Widget _rankRow(
    BuildContext context,
    ColorScheme scheme,
    RankEntry entry, {
    required int maxTotal,
    required Color promptColor,
    required Color compColor,
  }) {
    final widthFactor = (entry.totalTokens / maxTotal).clamp(0.04, 1.0);
    final pShare =
        entry.totalTokens > 0 ? entry.promptTokens / entry.totalTokens : 1.0;

    return Row(
      children: [
        if (_rankByCharacter)
          CharacterAvatar(
            name: entry.name,
            avatarPath: entry.avatarPath,
            radius: 18,
          )
        else
          CircleAvatar(
            radius: 18,
            backgroundColor: promptColor.withValues(alpha: 0.14),
            child: Text(
              entry.name.isEmpty ? '?' : entry.name[0].toUpperCase(),
              style: TextStyle(
                color: promptColor,
                fontWeight: FontWeight.w600,
                fontSize: 14,
              ),
            ),
          ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: entry.name,
                            style: Theme.of(context)
                                .textTheme
                                .bodyMedium
                                ?.copyWith(fontWeight: FontWeight.w500),
                          ),
                          TextSpan(
                            text: '  ${entry.turns}轮',
                            style: Theme.of(context)
                                .textTheme
                                .bodySmall
                                ?.copyWith(color: scheme.onSurfaceVariant),
                          ),
                        ],
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    formatTokenK(entry.totalTokens),
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Container(
                height: 6,
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(999),
                ),
                alignment: Alignment.centerLeft,
                child: FractionallySizedBox(
                  widthFactor: widthFactor,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(999),
                    child: Row(
                      children: [
                        if (entry.promptTokens > 0)
                          Expanded(
                            flex: (pShare * 1000).round().clamp(1, 1000),
                            child: Container(color: promptColor),
                          ),
                        if (entry.completionTokens > 0)
                          Expanded(
                            flex: ((1 - pShare) * 1000).round().clamp(1, 1000),
                            child: Container(color: compColor),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildEmptyState(BuildContext context, ColorScheme scheme) => Container(
        padding: const EdgeInsets.symmetric(vertical: 64, horizontal: 24),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(24),
        ),
        child: Column(
          children: [
            Icon(
              Icons.show_chart_rounded,
              size: 44,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
            ),
            const SizedBox(height: 12),
            Text(
              '该时间段暂无 Token 用量记录',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const SizedBox(height: 6),
            Text(
              '开始单聊对话且服务商回传 usage 后，这里会自动汇总统计。',
              textAlign: TextAlign.center,
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      );
}
