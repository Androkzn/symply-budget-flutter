// Chart primitives for the RN dashboard charts, drawn with CustomPainter so
// no chart package is needed. RN e112797 draws them with react-native-gifted-
// charts (PieChart, and AppBarChart over BarChart); only the shapes the Home
// screen shows are ported.
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../theme/sb_theme.dart';

/// One donut slice: a non-negative weight and its colour.
typedef SbSlice = ({int value, Color color});

/// RN gifted-charts `PieChart donut`: slices clockwise from 12 o'clock on a
/// ring of [radius] with an [innerRadius] hole, with [center] in the hole.
/// Zero and negative slices are skipped (RN filters them before drawing).
class SbDonut extends StatelessWidget {
  const SbDonut({
    super.key,
    required this.slices,
    required this.radius,
    required this.innerRadius,
    this.center,
    this.semanticsLabel,
  });

  final List<SbSlice> slices;
  final double radius, innerRadius;
  final Widget? center;
  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) {
    final ring = CustomPaint(
      size: Size.square(radius * 2),
      painter: _DonutPainter(
        [
          for (final s in slices)
            if (s.value > 0) s,
        ],
        innerRadius / radius,
        SbTheme.of(context).borderColor,
      ),
      child: SizedBox.square(
        dimension: radius * 2,
        child: center == null
            ? null
            : Center(
                child: Padding(
                  padding: EdgeInsets.all(radius - innerRadius + 4),
                  child: FittedBox(fit: BoxFit.scaleDown, child: center),
                ),
              ),
      ),
    );
    if (semanticsLabel == null) return ring;
    return Semantics(label: semanticsLabel, child: ring);
  }
}

class _DonutPainter extends CustomPainter {
  _DonutPainter(this.slices, this.hole, this.empty);
  final List<SbSlice> slices;
  final double hole;
  final Color empty;

  @override
  void paint(Canvas canvas, Size size) {
    final r = size.shortestSide / 2;
    final stroke = r * (1 - hole);
    final rect = Rect.fromCircle(
      center: size.center(Offset.zero),
      radius: r - stroke / 2,
    );
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke;
    final total = slices.fold<int>(0, (s, e) => s + e.value);
    if (total <= 0) {
      canvas.drawArc(rect, 0, 2 * math.pi, false, paint..color = empty);
      return;
    }
    var start = -math.pi / 2;
    for (final s in slices) {
      final sweep = 2 * math.pi * s.value / total;
      canvas.drawArc(rect, start, sweep, false, paint..color = s.color);
      start += sweep;
    }
  }

  @override
  bool shouldRepaint(_DonutPainter old) =>
      old.hole != hole ||
      old.empty != empty ||
      old.slices.length != slices.length ||
      [for (var i = 0; i < slices.length; i++) slices[i] != old.slices[i]]
          .any((changed) => changed);
}

/// One bar: a signed value (minor units), its fill, and its x-axis label.
/// [outline] draws a dotted edge in that colour (RN upcoming months).
typedef SbBar = ({int value, Color color, String label, Color? outline});

/// RN `AppBarChart` (src/components/ui/AppBarChart.tsx over gifted-charts
/// BarChart) as the Home cashflow card uses it: dashed horizontal rules with
/// y labels on the left, rounded bars from a zero line, month labels below.
/// Negative values hang below zero when [allowNegative]; otherwise they clamp.
class SbBarChart extends StatelessWidget {
  const SbBarChart({
    super.key,
    required this.bars,
    required this.axisLabel,
    this.allowNegative = false,
    this.height = 240,
    this.onBarTap,
    this.semanticsLabel,
  });

  final List<SbBar> bars;

  /// Formats a y-axis tick (minor units), e.g. "$8.0k".
  final String Function(int minor) axisLabel;
  final bool allowNegative;
  final double height;
  final ValueChanged<int>? onBarTap;
  final String? semanticsLabel;

  /// "Nice" tick step (1, 2, 2.5, 4 or 5 × 10^n) so about four steps cover
  /// [span]. RN gifted-charts picks its own sections; this keeps the look.
  static int niceStep(int span) {
    if (span <= 0) return 1;
    final raw = span / 4;
    final magnitude = math.pow(10, (math.log(raw) / math.ln10).floor());
    for (final m in const [1, 2, 2.5, 4, 5, 10]) {
      if (m * magnitude >= raw) return (m * magnitude).ceil();
    }
    return (10 * magnitude).ceil();
  }

  @override
  Widget build(BuildContext context) {
    final c = SbTheme.of(context);
    final scale = MediaQuery.textScalerOf(context);
    // TextPainter does not inherit; merge the ambient style for the font.
    final labelStyle = DefaultTextStyle.of(context).style
        .merge(SbType.caption2.style.copyWith(color: c.textSecondary));
    final values = [
      for (final b in bars) allowNegative ? b.value : math.max(0, b.value),
    ];
    final maxV = values.fold<int>(0, math.max);
    final minV = values.fold<int>(0, math.min);
    final step = niceStep(math.max(maxV, -minV));
    final top = maxV <= 0 ? 0 : (maxV / step).ceil() * step;
    final bottom = minV >= 0 ? 0 : (minV / step).floor() * step;
    final ticks = [for (var v = top; v >= bottom; v -= step) v];
    if (ticks.length < 2) ticks.add(ticks.first == 0 ? step : 0);
    final chart = LayoutBuilder(
      builder: (context, constraints) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: onBarTap == null
            ? null
            : (details) {
                final i = _ChartPainter.barAt(
                  details.localPosition.dx,
                  constraints.maxWidth,
                  _ChartPainter.axisWidth(ticks, axisLabel, labelStyle, scale),
                  bars.length,
                );
                if (i != null) onBarTap!(i);
              },
        child: CustomPaint(
          size: Size(constraints.maxWidth, height),
          painter: _ChartPainter(
            bars: bars,
            values: values,
            ticks: ticks,
            axisLabel: axisLabel,
            labelStyle: labelStyle,
            grid: c.borderColor,
            scale: scale,
          ),
        ),
      ),
    );
    return Semantics(
      label: semanticsLabel,
      container: true,
      child: ExcludeSemantics(child: chart),
    );
  }
}

class _ChartPainter extends CustomPainter {
  _ChartPainter({
    required this.bars,
    required this.values,
    required this.ticks,
    required this.axisLabel,
    required this.labelStyle,
    required this.grid,
    required this.scale,
  });
  final List<SbBar> bars;
  final List<int> values, ticks;
  final String Function(int) axisLabel;
  final TextStyle labelStyle;
  final Color grid;
  final TextScaler scale;

  static TextPainter _text(String s, TextStyle style, TextScaler scale) =>
      TextPainter(
        text: TextSpan(text: s, style: style),
        textDirection: TextDirection.ltr,
        textScaler: scale,
      )..layout();

  static double axisWidth(
    List<int> ticks,
    String Function(int) label,
    TextStyle style,
    TextScaler scale,
  ) =>
      ticks
          .map((t) => _text(label(t), style, scale).width)
          .fold<double>(0, math.max) +
      8;

  /// Index of the bar slot under [dx], or null outside the plot.
  static int? barAt(double dx, double width, double axis, int count) {
    if (count == 0 || dx < axis) return null;
    final slot = (width - axis) / count;
    final i = ((dx - axis) / slot).floor();
    return i >= 0 && i < count ? i : null;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final axis = axisWidth(ticks, axisLabel, labelStyle, scale);
    final monthH = _text('M', labelStyle, scale).height + 6;
    final plotTop = _text('0', labelStyle, scale).height / 2;
    final plotH = size.height - monthH - plotTop;
    final top = ticks.first, bottom = ticks.last;
    final span = (top - bottom) == 0 ? 1 : top - bottom;
    double y(int v) => plotTop + plotH * (top - v) / span;

    final dash = Paint()
      ..color = grid
      ..strokeWidth = 1;
    for (final t in ticks) {
      final ty = y(t);
      final label = _text(axisLabel(t), labelStyle, scale);
      label.paint(
        canvas,
        Offset(axis - 8 - label.width, ty - label.height / 2),
      );
      if (t == 0) {
        canvas.drawLine(Offset(axis, ty), Offset(size.width, ty), dash);
      } else {
        for (var x = axis; x < size.width; x += 8) {
          canvas.drawLine(
            Offset(x, ty),
            Offset(math.min(x + 4, size.width), ty),
            dash,
          );
        }
      }
    }

    if (bars.isEmpty) return;
    final slot = (size.width - axis) / bars.length;
    final barW = math.min(28.0, slot * 0.6);
    for (var i = 0; i < bars.length; i++) {
      final cx = axis + slot * i + slot / 2;
      final v = values[i];
      if (v != 0) {
        final rect = Rect.fromLTRB(
          cx - barW / 2,
          math.min(y(v), y(0)),
          cx + barW / 2,
          math.max(y(v), y(0)),
        );
        final radius = Radius.circular(math.min(4, barW / 2));
        final rrect = v > 0
            ? RRect.fromRectAndCorners(rect, topLeft: radius, topRight: radius)
            : RRect.fromRectAndCorners(
                rect,
                bottomLeft: radius,
                bottomRight: radius,
              );
        canvas.drawRRect(rrect, Paint()..color = bars[i].color);
        final outline = bars[i].outline;
        if (outline != null) {
          canvas.drawRRect(
            rrect,
            Paint()
              ..color = outline
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1,
          );
        }
      }
      final label = _text(bars[i].label, labelStyle, scale);
      if (label.width <= slot + 4 || i.isEven) {
        label.paint(
          canvas,
          Offset(cx - label.width / 2, size.height - monthH + 6),
        );
      }
    }
  }

  @override
  bool shouldRepaint(_ChartPainter old) => true;
}
