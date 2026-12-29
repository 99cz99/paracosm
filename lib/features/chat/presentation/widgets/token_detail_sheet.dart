import 'package:flutter/material.dart';

import '../../../../core/db/database.dart';
import '../../../../core/widgets/token_charts.dart';
import '../../../profile/data/token_stats_service.dart';
import '../chat_controller.dart';

/// Opens the v4 Token Detail bottom sheet (~70% max height, scrollable) with
/// the semi-circle radial gauge, gapped segmented bar + compact inline legend,
/// and recent-turns smooth dual-curve area line chart.
Future<void> showTokenDetailSheet(
  BuildContext context, {
  required AppDatabase db,
  required String sessionId,
  required String characterName,
  required TokenUsage usage,
  required int userInputTokens,
  ({int promptTokens, int completionTokens})? sessionTokens,
}) =>
    showModalBottomSheet<void>(
      context: context,
      useRootNavigator: false,
      isScrollControlled: true,
      enableDrag: false,
      backgroundColor: Colors.transparent,
      builder: (_) => _TokenDetailSheetBody(
        db: db,
        sessionId: sessionId,
        characterName: characterName,
        usage: usage,
        userInputTokens: userInputTokens,
        sessionTokens: sessionTokens,
      ),
    );

class _TokenDetailSheetBody extends StatefulWidget {
  const _TokenDetailSheetBody({
    required this.db,
    required this.sessionId,
    required this.characterName,
    required this.usage,
    required this.userInputTokens,
    this.sessionTokens,
  });

  final AppDatabase db;
  final String sessionId;
  final String characterName;
  final TokenUsage usage;
  final int userInputTokens;
  final ({int promptTokens, int completionTokens})? sessionTokens;

  @override
  State<_TokenDetailSheetBody> createState() => _TokenDetailSheetBodyState();
}

class _TokenDetailSheetBodyState extends State<_TokenDetailSheetBody> {
  List<TurnTokenPoint>? _turns;
  int _selectedTurn = 0;
  double _dragOffset = 0;
  String? _selectedSegment;

  @override
  void initState() {
    super.initState();
    _loadTurns();
  }

  Future<void> _loadTurns() async {
    final turns = await TokenStatsService(widget.db)
        .loadRecentTurns(widget.sessionId, limit: 16);
    if (!mounted) return;
    setState(() {
      _turns = turns;
      _selectedTurn = turns.isEmpty ? 0 : turns.length - 1;
    });
  }

  List<ContextSegment> _buildSegments(ColorScheme scheme) {
    var persona = 0;
    var worldbook = 0;
    var memory = 0;
    for (final s in widget.usage.sections) {
      if (s.label.contains('世界') || s.label.contains('设定')) {
        worldbook += s.tokens;
      } else if (s.label.contains('摘要') ||
          s.label.contains('状态') ||
          s.label.contains('关系') ||
          s.label.contains('记忆') ||
          s.label.contains('召回')) {
        memory += s.tokens;
      } else {
        persona += s.tokens;
      }
    }
    return [
      if (persona > 0)
        ContextSegment(
          key: 'persona',
          label: '人设',
          tokens: persona,
          color: scheme.primary,
        ),
      if (worldbook > 0)
        ContextSegment(
          key: 'worldbook',
          label: '世界书',
          tokens: worldbook,
          color: Colors.amber.shade700,
        ),
      if (memory > 0)
        ContextSegment(
          key: 'memory',
          label: '记忆',
          tokens: memory,
          color: Colors.purple.shade400,
        ),
      ContextSegment(
        key: 'history',
        label: '对话',
        tokens: widget.usage.historyTokens,
        color: Colors.teal.shade400,
      ),
      if (widget.userInputTokens > 0)
        ContextSegment(
          key: 'input',
          label: '输入',
          tokens: widget.userInputTokens,
          color: Colors.pink.shade400,
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final total = widget.usage.totalWith(widget.userInputTokens);
    final available = widget.usage.available;
    final remaining = (available - total).clamp(0, 1 << 30);
    final ratio = available <= 0 ? 1.5 : total / available;
    final health = contextHealthStyle(ratio, scheme);
    final segments = _buildSegments(scheme);
    final maxHeight = MediaQuery.of(context).size.height * 0.78;

    return AnimatedContainer(
      duration: _dragOffset == 0
          ? const Duration(milliseconds: 180)
          : Duration.zero,
      curve: Curves.easeOut,
      transform: Matrix4.translationValues(0, _dragOffset, 0),
      child: Material(
        color: scheme.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        clipBehavior: Clip.antiAlias,
        child: SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxHeight),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Only dragging the top handle bar pulls/closes the sheet.
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onVerticalDragUpdate: (details) {
                    setState(() {
                      _dragOffset = (_dragOffset + details.delta.dy)
                          .clamp(0.0, maxHeight);
                    });
                  },
                  onVerticalDragEnd: (details) {
                    final velocity = details.primaryVelocity ?? 0;
                    if (_dragOffset > 72 || velocity > 450) {
                      Navigator.of(context).pop();
                    } else {
                      setState(() => _dragOffset = 0);
                    }
                  },
                  onVerticalDragCancel: () => setState(() => _dragOffset = 0),
                  child: Padding(
                    padding: const EdgeInsets.only(top: 12, bottom: 10),
                    child: Center(
                      child: Container(
                        width: 40,
                        height: 4.5,
                        decoration: BoxDecoration(
                          color: scheme.outlineVariant,
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                    ),
                  ),
                ),
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(20, 4, 20, 28),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '上下文占用',
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleMedium
                                        ?.copyWith(fontWeight: FontWeight.w600),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '${widget.characterName} · 上限 ${formatTokenK(widget.usage.contextLimit)}',
                                    style: Theme.of(context)
                                        .textTheme
                                        .bodySmall
                                        ?.copyWith(color: scheme.onSurfaceVariant),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ],
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 4),
                              decoration: BoxDecoration(
                                color: health.color.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(
                                  color: health.color.withValues(alpha: 0.5),
                                ),
                              ),
                              child: Text(
                                health.label,
                                style: Theme.of(context)
                                    .textTheme
                                    .labelSmall
                                    ?.copyWith(
                                      color: health.color,
                                      fontWeight: FontWeight.w600,
                                    ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Center(
                          child: ContextArcGauge(
                            ratio: ratio,
                            color: health.color,
                            subtitle:
                                '${formatTokenK(total)} / ${formatTokenK(available)} 可用 · 预留 ${formatTokenK(widget.usage.outputReserve)}',
                          ),
                        ),
                        const SizedBox(height: 16),
                        SegmentedContextBar(
                          segments: segments,
                          remainingTokens: remaining,
                          outputReserve: widget.usage.outputReserve,
                          contextLimit: widget.usage.contextLimit,
                          onSelectSegment: (key) =>
                              setState(() => _selectedSegment = key),
                        ),
                        if (_selectedSegment == 'worldbook' &&
                            widget.usage.worldbookHits.isNotEmpty) ...[
                          const SizedBox(height: 10),
                          Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: scheme.surfaceContainerLowest,
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '本轮命中世界书（${widget.usage.worldbookHits.length} 条）',
                                  style: Theme.of(context)
                                      .textTheme
                                      .labelSmall
                                      ?.copyWith(color: scheme.onSurfaceVariant),
                                ),
                                const SizedBox(height: 6),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  children: [
                                    for (final h in widget.usage.worldbookHits)
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 4,
                                        ),
                                        decoration: BoxDecoration(
                                          color: scheme.surface,
                                          borderRadius:
                                              BorderRadius.circular(999),
                                          border: Border.all(
                                            color: scheme.outlineVariant
                                                .withValues(alpha: 0.6),
                                          ),
                                        ),
                                        child: Text(
                                          '${h.name} · ${h.reasonLabel} · ${h.tokens}t',
                                          style: Theme.of(context)
                                              .textTheme
                                              .labelSmall,
                                        ),
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ],
                        const SizedBox(height: 18),
                        Divider(
                            height: 1,
                            color: scheme.outlineVariant.withValues(alpha: 0.5)),
                        const SizedBox(height: 16),
                        _buildTurnsSection(context, scheme),
                        if (widget.sessionTokens != null) ...[
                          const SizedBox(height: 12),
                          _buildSessionFooter(
                              context, scheme, widget.sessionTokens!),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTurnsSection(BuildContext context, ColorScheme scheme) {
    final turns = _turns;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '近 16 轮真实消耗',
                  style: Theme.of(context)
                      .textTheme
                      .titleSmall
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
                Text(
                  '点按或滑动曲线查看单轮明细',
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _lineLegend(context, scheme.primary, '输入'),
                const SizedBox(width: 10),
                _lineLegend(context, Colors.teal.shade400, '输出'),
              ],
            ),
          ],
        ),
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.fromLTRB(10, 10, 10, 10),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLowest,
            borderRadius: BorderRadius.circular(18),
          ),
          child: turns == null
              ? const SizedBox(
                  height: 120,
                  child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
                )
              : turns.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.symmetric(vertical: 24),
                      child: Center(
                        child: Text(
                          '暂无实测数据（需 API 服务商回传 usage）',
                          style: Theme.of(context)
                              .textTheme
                              .bodySmall
                              ?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ),
                    )
                  : Column(
                      children: [
                        SmoothTokenLineChart(
                          height: 136,
                          points: [
                            for (final t in turns)
                              LineChartPoint(
                                xLabel: '${t.turn}',
                                promptTokens: t.promptTokens,
                                completionTokens: t.completionTokens,
                                highlighted: t.compressed,
                              ),
                          ],
                          selectedIndex: _selectedTurn,
                          onSelect: (i) => setState(() => _selectedTurn = i),
                        ),
                        const SizedBox(height: 8),
                        Divider(
                          height: 1,
                          color: scheme.outlineVariant.withValues(alpha: 0.4),
                        ),
                        const SizedBox(height: 8),
                        _turnDetailRow(
                          context,
                          scheme,
                          turns[_selectedTurn.clamp(0, turns.length - 1)],
                        ),
                      ],
                    ),
        ),
      ],
    );
  }

  Widget _turnDetailRow(
    BuildContext context,
    ColorScheme scheme,
    TurnTokenPoint cur,
  ) =>
      Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '第 ${cur.turn} 轮',
                style: Theme.of(context)
                    .textTheme
                    .labelMedium
                    ?.copyWith(fontWeight: FontWeight.w600),
              ),
              if (cur.compressed) ...[
                const SizedBox(width: 6),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: Colors.purple.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '摘要瘦身',
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: Colors.purple.shade400,
                          fontSize: 10,
                        ),
                  ),
                ),
              ],
            ],
          ),
          Flexible(
            child: Text(
              '输入 ${formatTokenK(cur.promptTokens)} · 输出 ${formatTokenK(cur.completionTokens)}'
              '${cur.model != null && cur.model!.isNotEmpty ? ' · ${cur.model}' : ''}',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      );

  Widget _buildSessionFooter(
    BuildContext context,
    ColorScheme scheme,
    ({int promptTokens, int completionTokens}) tokens,
  ) {
    final total = tokens.promptTokens + tokens.completionTokens;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            '本会话累计',
            style: Theme.of(context)
                .textTheme
                .bodySmall
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
          Text(
            total == 0
                ? '暂无'
                : '输入 ${formatTokenK(tokens.promptTokens)} · 输出 ${formatTokenK(tokens.completionTokens)} · 合计 ${formatTokenK(total)}',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  fontWeight: FontWeight.w600,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
          ),
        ],
      ),
    );
  }

  Widget _lineLegend(BuildContext context, Color color, String label) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 10,
            height: 2.5,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(999),
            ),
          ),
          const SizedBox(width: 4),
          Text(
            label,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
          ),
        ],
      );
}
