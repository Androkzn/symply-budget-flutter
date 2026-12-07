// Auth-screen atmosphere backdrop, ported from RN e112797
// src/components/common/BrandBackground.tsx (rendered on every auth screen
// as `AuthWave`, per rn-source-map.md). A low-saturation base gradient + two
// faint corner radial glows + a glowing wave ribbon anchored to the bottom
// (bloom + parallel light trails + bright core threads). Non-interactive;
// render as the first child of the auth screen's background Stack so the
// form draws on top.
//
// Bespoke decorative hex, intentionally outside the semantic theme tokens
// (tokens.g.dart), same as the RN source's own `eslint-disable
// no-restricted-syntax` escape hatch.
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

/// RN `gradients.lightBackground` (brand/budget/tokens.generated.ts).
const List<Color> _lightBase = [
  Color(0xFFFFFFFF),
  Color(0xFFEAF8F1),
  Color(0xFFD9F2E6),
];
const List<double> _lightLoc = [0, 0.4, 1];
const List<Color> _darkBase = [
  Color(0xFF020713),
  Color(0xFF071426),
  Color(0xFF091A31),
];
const List<double> _darkLoc = [0, 0.55, 1];

const List<Color> _lightRibbon = [
  Color(0xFFC8EFA2),
  Color(0xFFA2E3AA),
  Color(0xFF7EDCBA),
  Color(0xFF6ED6C8),
  Color(0xFF74CFD4),
  Color(0xFF82C8D8),
];
const List<Color> _lightHighlight = [
  Color(0xFF52D07C),
  Color(0xFF2FC49A),
  Color(0xFF2FB6B2),
];
const List<Color> _darkRibbon = [
  Color(0xFFC6FF7C),
  Color(0xFF86F088),
  Color(0xFF4EE89C),
  Color(0xFF2EDEB2),
  Color(0xFF2CCCC6),
  Color(0xFF34B6D2),
];
const List<Color> _darkHighlight = [
  Color(0xFFDEFFB0),
  Color(0xFF9CFFC2),
  Color(0xFF7CF0E4),
];

// RN `o` opacity tiers: light { bandOpacity: 0.16, lineOpacity: 0.5,
// highlightOpacity: 0.6, fillOpacity: 0.12, mintGlow: 0, violetGlow: 0.05 };
// dark { 0.2, 0.62, 0.95, 0.18, 0.12, 0.1 }.
class _WaveOpacity {
  const _WaveOpacity({
    required this.band,
    required this.line,
    required this.highlight,
    required this.fill,
    required this.glowA,
    required this.glowB,
  });
  final double band;
  final double line;
  final double highlight;
  final double fill;
  final double glowA;
  final double glowB;
}

const _lightOpacity = _WaveOpacity(
  band: 0.16,
  line: 0.5,
  highlight: 0.6,
  fill: 0.12,
  glowA: 0,
  glowB: 0.05,
);
const _darkOpacity = _WaveOpacity(
  band: 0.2,
  line: 0.62,
  highlight: 0.95,
  fill: 0.18,
  glowA: 0.12,
  glowB: 0.1,
);

// RN view box 400x300; the ribbon is a single cubic path (crest left, trough
// right, recovering), redrawn at a handful of vertical offsets for the bloom
// band + parallel trails + bright core threads.
const double _viewW = 400;
const double _viewH = 300;
const List<double> _trailOffsets = [0, 6, 12, 19, 27, 36, 46];

Path _ribbonPath(double o) {
  final path = Path()..moveTo(-20, 170 + o);
  path.cubicTo(75, 120 + o, 145, 130 + o, 218, 172 + o);
  path.cubicTo(292, 214 + o, 352, 246 + o, 420, 222 + o);
  return path;
}

/// Auth-screen backdrop (base gradient + corner glows + wave ribbon). Draws
/// behind [child] when provided.
class AuthWave extends StatelessWidget {
  const AuthWave({super.key, this.child});

  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Stack(
      fit: StackFit.expand,
      children: [
        Positioned.fill(
          child: CustomPaint(painter: _AuthWavePainter(isDark: isDark)),
        ),
        ?child,
      ],
    );
  }
}

class _AuthWavePainter extends CustomPainter {
  _AuthWavePainter({required this.isDark});

  final bool isDark;

  @override
  void paint(Canvas canvas, Size size) {
    final base = isDark ? _darkBase : _lightBase;
    final baseLoc = isDark ? _darkLoc : _lightLoc;
    final ribbon = isDark ? _darkRibbon : _lightRibbon;
    final highlight = isDark ? _darkHighlight : _lightHighlight;
    final o = isDark ? _darkOpacity : _lightOpacity;

    // 1. Base linear background, top to bottom.
    final baseRect = Rect.fromLTWH(0, 0, size.width, size.height);
    canvas.drawRect(
      baseRect,
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(size.width / 2, 0),
          Offset(size.width / 2, size.height),
          base,
          baseLoc,
        ),
    );

    // 2. Faint corner radial glows, reusing the ribbon's own mid + deep hues.
    final glowA = ribbon[1];
    final glowB = ribbon[4];
    if (o.glowA > 0) {
      canvas.drawRect(
        baseRect,
        Paint()
          ..shader = ui.Gradient.radial(
            Offset(0, size.height * 0.18),
            size.longestSide * 0.8,
            [glowA.withValues(alpha: o.glowA), glowA.withValues(alpha: 0)],
          ),
      );
    }
    if (o.glowB > 0) {
      canvas.drawRect(
        baseRect,
        Paint()
          ..shader = ui.Gradient.radial(
            Offset(size.width, size.height * 0.88),
            size.longestSide * 0.9,
            [glowB.withValues(alpha: o.glowB), glowB.withValues(alpha: 0)],
          ),
      );
    }

    // 3. Glowing wave ribbon, anchored to the bottom, kept in the lower third
    // so its crest clears the footer text (RN: min(width*0.64, height*0.4)).
    final waveHeight = math.min(size.width * 0.64, size.height * 0.4);
    canvas.save();
    canvas.translate(0, size.height - waveHeight);
    canvas.scale(size.width / _viewW, waveHeight / _viewH);
    _paintRibbon(canvas, ribbon, highlight, o);
    canvas.restore();
  }

  void _paintRibbon(
    Canvas canvas,
    List<Color> ribbon,
    List<Color> highlight,
    _WaveOpacity o,
  ) {
    Shader ribbonShader() => ui.Gradient.linear(
      const Offset(0, 0),
      const Offset(_viewW, 0),
      _withEdgeFade(ribbon),
      _stopsFor(ribbon.length),
    );
    Shader highlightShader() => ui.Gradient.linear(
      const Offset(0, 0),
      const Offset(_viewW, 0),
      _withEdgeFade(highlight),
      _stopsFor(highlight.length),
    );

    // Soft fill under the ribbon.
    final fillPath = Path.from(_ribbonPath(24))
      ..lineTo(_viewW + 20, _viewH + 20)
      ..lineTo(-20, _viewH + 20)
      ..close();
    canvas.drawPath(
      fillPath,
      Paint()
        ..shader = ui.Gradient.linear(
          const Offset(0, 0),
          const Offset(0, _viewH),
          [
            ribbon[2].withValues(alpha: o.fill),
            ribbon[3].withValues(alpha: o.fill * 0.3),
            ribbon[4].withValues(alpha: 0),
          ],
          const [0, 0.7, 1],
        ),
    );

    // Bloom band: three widths of the same offset stroke.
    for (final (width, opacity) in [
      (62.0, o.band * 0.35),
      (42.0, o.band * 0.7),
      (26.0, o.band),
    ]) {
      canvas.drawPath(
        _ribbonPath(20),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeWidth = width
          ..shader = ribbonShader()
          ..colorFilter = _opacityFilter(opacity),
      );
    }

    // Parallel light trails.
    for (var i = 0; i < _trailOffsets.length; i++) {
      final opacity = (o.line * (1 - i * 0.11)).clamp(0.0, 1.0);
      canvas.drawPath(
        _ribbonPath(_trailOffsets[i]),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeWidth = 1.7
          ..shader = ribbonShader()
          ..colorFilter = _opacityFilter(opacity),
      );
    }

    // Bright core threads.
    canvas.drawPath(
      _ribbonPath(3),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = 2.6
        ..shader = highlightShader()
        ..colorFilter = _opacityFilter(o.highlight * 0.5),
    );
    canvas.drawPath(
      _ribbonPath(2),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = 1.4
        ..shader = highlightShader()
        ..colorFilter = _opacityFilter(o.highlight),
    );
  }

  /// Scales a shader's own alpha without discarding its RGB: `modulate`
  /// multiplies the shader's output by this filter colour channel-by-channel
  /// (including alpha), so a white filter at [opacity] dims the stroke
  /// uniformly while keeping its gradient hue.
  ColorFilter _opacityFilter(double opacity) => ColorFilter.mode(
    Color.fromRGBO(255, 255, 255, opacity.clamp(0, 1)),
    BlendMode.modulate,
  );

  @override
  bool shouldRepaint(covariant _AuthWavePainter oldDelegate) =>
      oldDelegate.isDark != isDark;
}

// Each ribbon/highlight gradient fades out at both ends (edge fade) so a
// stroke drawn along the whole path tapers in and out like the RN SVG
// gradient's own 0%/100% zero-opacity stops.
List<double> _stopsFor(int count) {
  final stops = <double>[0];
  for (var i = 0; i < count; i++) {
    stops.add(0.12 + (0.76 * i) / (count - 1));
  }
  stops.add(1);
  return stops;
}

List<Color> _withEdgeFade(List<Color> colors) => [
  colors.first.withValues(alpha: 0),
  ...colors,
  colors.last.withValues(alpha: 0),
];
