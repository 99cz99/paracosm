import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Compact human-readable token formatter (`1.37M`, `18.4K`, `320`).
String formatTokenK(int tokens) {
  if (tokens >= 1000000) return '${(tokens / 1000000).toStringAsFixed(2)}M';
  if (tokens >= 1000) return '${(tokens / 1000).toStringAsFixed(1)}K';
  return '$tokens';
}

/// Returns a consistent status color & label for context utilization ratio.
({Color color, String label}) contextHealthStyle(
  double ratio,
  ColorScheme scheme,
) {
  if (ratio >= 1.0) return (color: scheme.error, label: '触发自动裁剪');
  if (ratio >= 0.85) return (color: Colors.deepOrange.shade600, label: '接近上限');
  if (ratio >= 0.6) return (color: Colors.amber.shade700, label: '占用适中');
  return (color: Colors.teal.shade600, label: '空间充裕');
}

/// Semi-circle radial arc gauge for context window utilization.
class ContextArcGauge extends StatelessWidget {
  const ContextArcGauge({
    super.key,
    required this.ratio,
    required this.color,
    required this.subtitle,
  });

  final double ratio;
  final Color color;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final clamped = ratio.clamp(0.0, 1.0);
    final pct = (ratio * 100).round();
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      width: 240,
      height: 132,
      child: Stack(
        alignment: Alignment.bottomCenter,
        children: [
          TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: clamped),
            duration: const Duration(milliseconds: 380),
            curve: Curves.easeOutCubic,
            builder: (context, value, _) => CustomPaint(
              size: const Size(240, 132),
              painter: _ArcGaugePainter(
                progress: value,
                activeColor: color,
                trackColor: scheme.surfaceContainerHighest,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '$pct%',
                  style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        fontFeatures: const [FontFeature.tabularFigures()],
                        height: 1.0,
                      ),
                ),
                const SizedBox(height: 6),
                Text(
                  subtitle,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ArcGaugePainter extends CustomPainter {
  _ArcGaugePainter({
    required this.progress,
    required this.activeColor,
    required this.trackColor,
  });

  final double progress;
  final Color activeColor;
  final Color trackColor;

  @override
  void paint(Canvas canvas, Size size) {
    const stroke = 15.0;
    final radius = (size.width - stroke * 2) / 2;
    final center = Offset(size.width / 2, size.height - stroke);
    final rect = Rect.fromCircle(center: center, radius: radius);

    final trackPaint = Paint()
      ..color = trackColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(rect, math.pi, math.pi, false, trackPaint);

    if (progress > 0) {
      final activePaint = Paint()
        ..color = activeColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..strokeCap = StrokeCap.round;
      canvas.drawArc(rect, math.pi, math.pi * progress, false, activePaint);
    }
  }

  @override
  bool shouldRepaint(_ArcGaugePainter old) =>
      old.progress != progress ||
      old.activeColor != activeColor ||
      old.trackColor != trackColor;
}

class ContextSegment {
  const ContextSegment({
    required this.key,
    required this.label,
    required this.tokens,
    required this.color,
  });

  final String key;
  final String label;
  final int tokens;
  final Color color;
}

/// iOS Storage-style gapped rounded segmented bar with a compact inline legend.
class SegmentedContextBar extends StatefulWidget {
  const SegmentedContextBar({
    super.key,
    required this.segments,
    required this.remainingTokens,
    required this.outputReserve,
    required this.contextLimit,
    this.onSelectSegment,
  });

  final List<ContextSegment> segments;
  final int remainingTokens;
  final int outputReserve;
  final int contextLimit;
  final ValueChanged<String?>? onSelectSegment;

  @override
  State<SegmentedContextBar> createState() => _SegmentedContextBarState();
}

class _SegmentedContextBarState extends State<SegmentedContextBar> {
  String? _selectedKey;

  void _toggle(String key) {
    final next = _selectedKey == key ? null : key;
    setState(() => _selectedKey = next);
    widget.onSelectSegment?.call(next);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final inputTotal = widget.segments.fold(0, (s, e) => s + e.tokens);
    final barTotal =
        math.max(widget.contextLimit, inputTotal + widget.outputReserve);

    final barParts = <({String key, int tokens, Color color, double opacity})>[
      for (final seg in widget.segments)
        if (seg.tokens > 0)
          (
            key: seg.key,
            tokens: seg.tokens,
            color: seg.color,
            opacity: _selectedKey == null || _selectedKey == seg.key ? 1.0 : 0.28,
          ),
      if (widget.remainingTokens > 0)
        (
          key: '_remaining',
          tokens: widget.remainingTokens,
          color: scheme.surfaceContainerHighest,
          opacity: 0.7,
        ),
      if (widget.outputReserve > 0)
        (
          key: '_reserve',
          tokens: widget.outputReserve,
          color: scheme.outlineVariant,
          opacity: 0.55,
        ),
    ];

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 12,
          child: Row(
            children: [
              for (var i = 0; i < barParts.length; i++) ...[
                if (i > 0) const SizedBox(width: 3),
                Expanded(
                  flex: math.max(1, ((barParts[i].tokens / barTotal) * 1000).round()),
                  child: GestureDetector(
                    onTap: barParts[i].key.startsWith('_')
                        ? null
                        : () => _toggle(barParts[i].key),
                    child: AnimatedOpacity(
                      duration: const Duration(milliseconds: 160),
                      opacity: barParts[i].opacity,
                      child: Container(
                        decoration: BoxDecoration(
                          color: barParts[i].color,
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 12,
          runSpacing: 6,
          children: [
            for (final seg in widget.segments)
              GestureDetector(
                onTap: () => _toggle(seg.key),
                child: AnimatedOpacity(
                  duration: const Duration(milliseconds: 160),
                  opacity:
                      _selectedKey == null || _selectedKey == seg.key ? 1.0 : 0.4,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: seg.color,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '${seg.label} ${formatTokenK(seg.tokens)}',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: _selectedKey == seg.key
                                  ? scheme.onSurface
                                  : scheme.onSurfaceVariant,
                              fontWeight: _selectedKey == seg.key
                                  ? FontWeight.w600
                                  : FontWeight.normal,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

class LineChartPoint {
  const LineChartPoint({
    required this.xLabel,
    required this.promptTokens,
    required this.completionTokens,
    this.highlighted = false,
  });

  final String xLabel;
  final int promptTokens;
  final int completionTokens;

  /// Draws an accent halo (e.g., when rolling summary compressed the context).
  final bool highlighted;
}

/// Pure Flutter smooth dual-curve area line chart (Prompt + Completion) with
/// tap/drag selection, dashed gridlines, and optional highlight rings.
class SmoothTokenLineChart extends StatelessWidget {
  const SmoothTokenLineChart({
    super.key,
    required this.points,
    required this.selectedIndex,
    required this.onSelect,
    this.height = 148,
    this.promptColor,
    this.completionColor,
    this.highlightColor,
  });

  final List<LineChartPoint> points;
  final int selectedIndex;
  final ValueChanged<int> onSelect;
  final double height;
  final Color? promptColor;
  final Color? completionColor;
  final Color? highlightColor;

  static const double _padL = 40;
  static const double _padR = 14;
  static const double _padT = 14;
  static const double _padB = 22;

  void _handlePointer(Offset localPos, double width) {
    if (points.isEmpty) return;
    if (points.length == 1) {
      onSelect(0);
      return;
    }
    final plotW = (width - _padL - _padR).clamp(1.0, double.infinity);
    final t = ((localPos.dx - _padL) / plotW).clamp(0.0, 1.0);
    final idx = (t * (points.length - 1)).round().clamp(0, points.length - 1);
    if (idx != selectedIndex) onSelect(idx);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final pColor = promptColor ?? scheme.primary;
    final cColor = completionColor ?? Colors.teal.shade400;
    final hColor = highlightColor ?? Colors.purple.shade400;

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth.isFinite ? constraints.maxWidth : 320.0;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (d) => _handlePointer(d.localPosition, width),
          onHorizontalDragUpdate: (d) => _handlePointer(d.localPosition, width),
          child: SizedBox(
            width: width,
            height: height,
            child: CustomPaint(
              painter: _SmoothLineChartPainter(
                points: points,
                selectedIndex:
                    points.isEmpty ? -1 : selectedIndex.clamp(0, points.length - 1),
                promptColor: pColor,
                completionColor: cColor,
                highlightColor: hColor,
                surfaceColor: scheme.surface,
                gridColor: scheme.outlineVariant.withValues(alpha: 0.45),
                labelColor: scheme.onSurfaceVariant,
                activeLabelColor: scheme.onSurface,
              ),
            ),
          ),
        );
      },
    );
  }
}

class _SmoothLineChartPainter extends CustomPainter {
  _SmoothLineChartPainter({
    required this.points,
    required this.selectedIndex,
    required this.promptColor,
    required this.completionColor,
    required this.highlightColor,
    required this.surfaceColor,
    required this.gridColor,
    required this.labelColor,
    required this.activeLabelColor,
  });

  final List<LineChartPoint> points;
  final int selectedIndex;
  final Color promptColor;
  final Color completionColor;
  final Color highlightColor;
  final Color surfaceColor;
  final Color gridColor;
  final Color labelColor;
  final Color activeLabelColor;

  static const double _padL = SmoothTokenLineChart._padL;
  static const double _padR = SmoothTokenLineChart._padR;
  static const double _padT = SmoothTokenLineChart._padT;
  static const double _padB = SmoothTokenLineChart._padB;

  @override
  void paint(Canvas canvas, Size size) {
    if (points.isEmpty) return;
    final plotW = (size.width - _padL - _padR).clamp(1.0, double.infinity);
    final plotH = (size.height - _padT - _padB).clamp(1.0, double.infinity);
    final baseY = _padT + plotH;

    var maxVal = 100.0;
    for (final p in points) {
      if (p.promptTokens > maxVal) maxVal = p.promptTokens.toDouble();
      if (p.completionTokens > maxVal) maxVal = p.completionTokens.toDouble();
    }
    maxVal *= 1.15;

    double xOf(int i) => points.length == 1
        ? _padL + plotW / 2
        : _padL + (i / (points.length - 1)) * plotW;
    double yOf(int v) => _padT + plotH - (v / maxVal) * plotH;

    // 1. Horizontal dashed gridlines & Y-axis labels.
    final gridPaint = Paint()
      ..color = gridColor
      ..strokeWidth = 1;
    for (final frac in const [0.0, 0.5, 1.0]) {
      final v = (maxVal * frac).round();
      final y = yOf(v);
      _drawDashedLine(canvas, Offset(_padL, y), Offset(size.width - _padR, y), gridPaint);
      _drawText(
        canvas,
        formatTokenK(v),
        Offset(_padL - 6, y),
        alignRight: true,
        color: labelColor,
        fontSize: 10,
      );
    }

    final promptOffsets = [
      for (var i = 0; i < points.length; i++) Offset(xOf(i), yOf(points[i].promptTokens)),
    ];
    final compOffsets = [
      for (var i = 0; i < points.length; i++) Offset(xOf(i), yOf(points[i].completionTokens)),
    ];

    // 2. Vertical selection guide line.
    if (selectedIndex >= 0 && selectedIndex < promptOffsets.length) {
      final sx = promptOffsets[selectedIndex].dx;
      _drawDashedLine(
        canvas,
        Offset(sx, _padT),
        Offset(sx, baseY),
        Paint()
          ..color = activeLabelColor.withValues(alpha: 0.22)
          ..strokeWidth = 1,
      );
    }

    // 3. Smooth prompt area fill + curves.
    if (points.length >= 2) {
      final pPath = _smoothPath(promptOffsets);
      final areaPath = Path.from(pPath)
        ..lineTo(promptOffsets.last.dx, baseY)
        ..lineTo(promptOffsets.first.dx, baseY)
        ..close();
      final areaPaint = Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            promptColor.withValues(alpha: 0.26),
            promptColor.withValues(alpha: 0.02),
          ],
        ).createShader(Rect.fromLTWH(_padL, _padT, plotW, plotH));
      canvas.drawPath(areaPath, areaPaint);

      canvas.drawPath(
        pPath,
        Paint()
          ..color = promptColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.2
          ..strokeCap = StrokeCap.round,
      );

      final cPath = _smoothPath(compOffsets);
      canvas.drawPath(
        cPath,
        Paint()
          ..color = completionColor.withValues(alpha: 0.9)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.8
          ..strokeCap = StrokeCap.round,
      );
    }

    // 4. Data points & highlight halos.
    for (var i = 0; i < points.length; i++) {
      final pt = promptOffsets[i];
      final cPt = compOffsets[i];
      final isSel = i == selectedIndex;
      if (points[i].highlighted) {
        canvas.drawCircle(
          pt,
          6.5,
          Paint()
            ..color = highlightColor
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2,
        );
      }
      if (isSel) {
        canvas.drawCircle(pt, 4.5, Paint()..color = surfaceColor);
        canvas.drawCircle(
          pt,
          4.5,
          Paint()
            ..color = promptColor
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.4,
        );
        canvas.drawCircle(cPt, 3.5, Paint()..color = surfaceColor);
        canvas.drawCircle(
          cPt,
          3.5,
          Paint()
            ..color = completionColor
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.0,
        );
      } else {
        canvas.drawCircle(
          pt,
          2.2,
          Paint()..color = promptColor.withValues(alpha: 0.65),
        );
      }
    }

    // 5. X-axis labels (thin out automatically when > 8 points).
    final step = points.length <= 7 ? 1 : (points.length / 4).ceil();
    for (var i = 0; i < points.length; i++) {
      final isSel = i == selectedIndex;
      final show = isSel || i == 0 || i == points.length - 1 || i % step == 0;
      if (!show) continue;
      _drawText(
        canvas,
        points[i].xLabel,
        Offset(xOf(i), size.height - 6),
        alignRight: false,
        centerX: true,
        color: isSel ? activeLabelColor : labelColor,
        fontSize: 10,
        bold: isSel,
      );
    }
  }

  Path _smoothPath(List<Offset> pts) {
    final path = Path()..moveTo(pts.first.dx, pts.first.dy);
    for (var i = 0; i < pts.length - 1; i++) {
      final p0 = pts[math.max(0, i - 1)];
      final p1 = pts[i];
      final p2 = pts[i + 1];
      final p3 = pts[math.min(pts.length - 1, i + 2)];
      final cp1 = Offset(
        p1.dx + (p2.dx - p0.dx) / 6,
        p1.dy + (p2.dy - p0.dy) / 6,
      );
      final cp2 = Offset(
        p2.dx - (p3.dx - p1.dx) / 6,
        p2.dy - (p3.dy - p1.dy) / 6,
      );
      path.cubicTo(cp1.dx, cp1.dy, cp2.dx, cp2.dy, p2.dx, p2.dy);
    }
    return path;
  }

  void _drawDashedLine(Canvas canvas, Offset a, Offset b, Paint paint) {
    final total = (b - a).distance;
    if (total <= 0) return;
    final dir = (b - a) / total;
    const dash = 3.5;
    const gap = 3.5;
    var dist = 0.0;
    while (dist < total) {
      final end = math.min(dist + dash, total);
      canvas.drawLine(a + dir * dist, a + dir * end, paint);
      dist += dash + gap;
    }
  }

  void _drawText(
    Canvas canvas,
    String text,
    Offset anchor, {
    required Color color,
    required double fontSize,
    bool alignRight = false,
    bool centerX = false,
    bool bold = false,
  }) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: color,
          fontSize: fontSize,
          fontWeight: bold ? FontWeight.w600 : FontWeight.normal,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final dx = alignRight
        ? anchor.dx - tp.width
        : centerX
            ? anchor.dx - tp.width / 2
            : anchor.dx;
    final dy = anchor.dy - tp.height / 2;
    tp.paint(canvas, Offset(dx, dy));
  }

  @override
  bool shouldRepaint(_SmoothLineChartPainter old) =>
      old.points != points ||
      old.selectedIndex != selectedIndex ||
      old.promptColor != promptColor ||
      old.completionColor != completionColor;
}
