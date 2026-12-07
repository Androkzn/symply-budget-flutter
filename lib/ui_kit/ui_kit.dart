// Shared widgets that port the reference RN components (Symply Budget
// e112797). Each widget cites its RN source; values come from tokens.g.dart.
import 'package:material_ui/material_ui.dart';

import '../theme/sb_theme.dart';

export '../theme/sb_theme.dart' show SbAppBackground, SbTheme, sbHairline;
export 'appearance.dart';
export 'auth_wave.dart';
export 'charts.dart';
export 'format.dart';
export 'sheets.dart';
export 'shell.dart';

enum SbCardVariant { elevated, outlined, filled, surface }

/// RN src/components/ui/Card.tsx: backgroundSecondary fill, radius lg,
/// padding base; elevated adds the 0/4/12 card shadow, outlined a 1 px
/// borderColor edge. [SbCardVariant.surface] is the app-wide card look the
/// Material [Card] gets through CardTheme: the elevated shadow plus a
/// hairline borderColor edge, which is how RN's elevated cards read on the
/// user's light reference (white on the mint gradient).
class SbCard extends StatelessWidget {
  const SbCard({
    super.key,
    required this.child,
    this.variant = SbCardVariant.elevated,
    this.padding = const EdgeInsets.all(SbSpace.base),
    this.radius = SbRadius.lg,
    this.onTap,
  });

  final Widget child;
  final SbCardVariant variant;
  final EdgeInsetsGeometry padding;
  final double radius;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = SbTheme.of(context);
    final shape = BorderRadius.circular(radius);
    final body = Padding(padding: padding, child: child);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: c.backgroundSecondary,
        borderRadius: shape,
        border: switch (variant) {
          SbCardVariant.outlined => Border.all(color: c.borderColor),
          SbCardVariant.surface => Border.all(
            color: c.borderColor,
            width: sbHairline,
          ),
          _ => null,
        },
        boxShadow:
            variant == SbCardVariant.elevated ||
                variant == SbCardVariant.surface
            ? c.shadowCard.boxShadows
            : null,
      ),
      child: onTap == null
          ? body
          : Material(
              type: MaterialType.transparency,
              child: InkWell(borderRadius: shape, onTap: onTap, child: body),
            ),
    );
  }
}

/// The RN Typography roles screens reach for by meaning rather than size
/// (src/components/ui/Typography.tsx over designTokens Typography).
abstract final class SbText {
  /// Small grey label: RN SavingsStatCell label (caption1, textSecondary).
  static TextStyle label(BuildContext context) =>
      SbType.caption1.style.copyWith(color: SbTheme.of(context).textSecondary);

  /// Bold mid-size value: RN SavingsStatCell value (title3, bold).
  static TextStyle value(BuildContext context, {Color? color}) =>
      SbType.title3.style.copyWith(
        fontWeight: FontWeight.w700,
        color: color ?? SbTheme.of(context).textPrimary,
      );

  /// Colour for a signed amount. RN SavingsStatCell paints negatives in
  /// chartNegative (#F97316, 2.8:1 on white); AC-UI-01 keeps AA, so negatives
  /// use errorText. [accentPositive] paints positives in the accent text
  /// colour (RN Savings Projection "+$1,472", Home "Saved so far").
  static Color signed(
    BuildContext context,
    int minor, {
    bool accentPositive = false,
  }) {
    final c = SbTheme.of(context);
    if (minor < 0) return c.errorText;
    final accent = accentPositive && minor > 0;
    return accent ? Theme.of(context).colorScheme.primary : c.textPrimary;
  }
}

/// RN BudgetDashboardView.tsx SavingsStatCell: a grey caption label over a
/// bold title3 value; negatives take the signed colour.
class SbStat extends StatelessWidget {
  const SbStat({
    super.key,
    required this.label,
    required this.value,
    this.minor = 0,
    this.accentPositive = false,
    this.valueKey,
  });

  final String label;
  final String value;

  /// The signed amount behind [value], for its colour.
  final int minor;
  final bool accentPositive;
  final Key? valueKey;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(label, style: SbText.label(context)),
      const SizedBox(height: SbSpace.xxs),
      Text(
        value,
        key: valueKey,
        style: SbText.value(
          context,
          color: SbText.signed(context, minor, accentPositive: accentPositive),
        ),
      ),
    ],
  );
}

/// Section title in the RN overline style (designTokens Typography.overline,
/// textSecondary) with an optional trailing link such as "See all"
/// (RN BudgetSpendingsView.tsx section rows).
class SbSectionHeader extends StatelessWidget {
  const SbSectionHeader(this.title, {super.key, this.action, this.onAction});

  final String title;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final c = SbTheme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: SbSpace.sm),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              header: true,
              child: Text(
                SbType.overline.uppercase ? title.toUpperCase() : title,
                style: SbType.overline.style.copyWith(color: c.textSecondary),
              ),
            ),
          ),
          if (action != null)
            TextButton(onPressed: onAction, child: Text(action!)),
        ],
      ),
    );
  }
}

/// RN src/components/ui/FilterTabs.tsx: a secondaryButtonBackground track
/// (radius smd, inset 3) whose active tab is a segmentActiveBackground thumb
/// with a soft shadow; labels textPrimary when active, else textSecondary.
class SbSegmentControl<T> extends StatelessWidget {
  const SbSegmentControl({
    super.key,
    required this.segments,
    required this.selected,
    required this.onChanged,
    this.labelKey,
    this.scaleDown = false,
  });

  final Map<T, String> segments;
  final T selected;
  final ValueChanged<T> onChanged;

  /// Key for a segment's label (test handle), e.g. `savings-tab-<name>`.
  final Key Function(T value)? labelKey;

  /// RN FilterTabs `adjustsFontSizeToFit`: a label that does not fit its
  /// equal-width slot scales down on one line instead of wrapping.
  final bool scaleDown;

  @override
  Widget build(BuildContext context) {
    final c = SbTheme.of(context);
    return Container(
      decoration: BoxDecoration(
        color: c.secondaryButtonBackground,
        borderRadius: BorderRadius.circular(SbSpace.smd),
      ),
      // Ink (focus highlight) paints on this transparent Material, above the
      // track colour.
      child: Material(
        type: MaterialType.transparency,
        child: Row(
          children: [
            for (final entry in segments.entries)
              Expanded(
                child: Semantics(
                  button: true,
                  selected: entry.key == selected,
                  // InkWell, not a bare GestureDetector: a segment takes
                  // keyboard focus and Enter/Space activate it (AC-UI-01).
                  child: InkWell(
                    borderRadius: BorderRadius.circular(SbRadius.sm),
                    splashFactory: NoSplash.splashFactory,
                    onTap: () => onChanged(entry.key),
                    // The track inset sits inside each segment's tap area, so
                    // a segment is a full 48 pt target (AC-UI-01, Android).
                    child: Padding(
                      padding: const EdgeInsets.all(SbSpace.inset3),
                      child: Container(
                        constraints: const BoxConstraints(
                          minHeight: 48 - 2 * SbSpace.inset3,
                        ),
                        alignment: Alignment.center,
                        padding: const EdgeInsets.symmetric(
                          horizontal: SbSpace.smd,
                          vertical: SbSpace.sm,
                        ),
                        decoration: entry.key == selected
                            ? BoxDecoration(
                                color: c.segmentActiveBackground,
                                borderRadius: BorderRadius.circular(
                                  SbRadius.sm,
                                ),
                                boxShadow: [
                                  BoxShadow(
                                    color: c.black.withValues(
                                      alpha: SbMetrics.opacityTabThumb,
                                    ),
                                    offset: const Offset(0, 1),
                                    blurRadius: 4,
                                  ),
                                ],
                              )
                            : null,
                        child: _fit(
                          Text(
                            entry.value,
                            key: labelKey?.call(entry.key),
                            maxLines: scaleDown ? 1 : null,
                            textAlign: TextAlign.center,
                            style: SbType.caption1.style.copyWith(
                              // Dark inactive textSecondary misses 4.5:1 on the
                              // track (AC-UI-01), so dark uses textPrimary.
                              color:
                                  entry.key == selected ||
                                      Theme.of(context).brightness ==
                                          Brightness.dark
                                  ? c.textPrimary
                                  : c.textSecondary,
                              fontWeight: entry.key == selected
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _fit(Widget label) =>
      scaleDown ? FittedBox(fit: BoxFit.scaleDown, child: label) : label;
}

enum SbChipVariant { primary, secondary, success, warning, error }

/// RN src/components/ui/Chip.tsx: variant colour at 0x20 alpha behind its
/// text colour (secondary: groupedListBackground / textSecondary), radius lg,
/// caption label.
class SbChip extends StatelessWidget {
  const SbChip(
    this.label, {
    super.key,
    this.variant = SbChipVariant.secondary,
    this.icon,
    this.onTap,
  });

  final String label;
  final SbChipVariant variant;
  final IconData? icon;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = SbTheme.of(context);
    final fg = switch (variant) {
      SbChipVariant.primary => c.primary,
      SbChipVariant.success => c.success,
      SbChipVariant.warning => c.warning,
      SbChipVariant.error => c.error,
      SbChipVariant.secondary => c.textSecondary,
    };
    final bg = variant == SbChipVariant.secondary
        ? c.groupedListBackground
        : fg.withAlpha(0x20);
    final chip = Container(
      padding: const EdgeInsets.symmetric(
        horizontal: SbSpace.md,
        vertical: SbMetrics.chatCompactGap,
      ),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(SbRadius.lg),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: SbMetrics.iconSm, color: fg),
            const SizedBox(width: SbSpace.xs),
          ],
          Text(label, style: SbType.caption1.style.copyWith(color: fg)),
        ],
      ),
    );
    return onTap == null
        ? chip
        : Semantics(
            button: true,
            child: GestureDetector(onTap: onTap, child: chip),
          );
  }
}

enum SbButtonSize { sm, md, lg }

/// RN src/components/ui/GradientButton.tsx with buttonGradients.ts: the
/// variant gradient left → right, white label (headline / subheadline), the
/// 0/3/6 shadow at Opacity.gradientButton; disabled is the flat
/// actionDisabled fill with a textSecondary label. Full width uses
/// ButtonMetrics.primaryCornerRadius.
class SbGradientButton extends StatelessWidget {
  const SbGradientButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.size = SbButtonSize.md,
    this.fullWidth = false,
    this.gradient,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final SbButtonSize size;
  final bool fullWidth;

  /// Defaults to `gradientPrimary`; pass e.g. `gradientOrange`.
  final LinearGradient? gradient;

  @override
  Widget build(BuildContext context) {
    final c = SbTheme.of(context);
    final enabled = onPressed != null;
    final (padV, padH, radius) = switch (size) {
      SbButtonSize.sm => (
        SbMetrics.gradientButtonSmPaddingV,
        SbMetrics.gradientButtonSmPaddingH,
        SbMetrics.gradientButtonSmRadius,
      ),
      SbButtonSize.md => (
        SbMetrics.gradientButtonMdPaddingV,
        SbMetrics.gradientButtonMdPaddingH,
        SbMetrics.gradientButtonMdRadius,
      ),
      SbButtonSize.lg => (
        SbMetrics.gradientButtonLgPaddingV,
        SbMetrics.gradientButtonLgPaddingH,
        SbMetrics.gradientButtonLgRadius,
      ),
    };
    final r = BorderRadius.circular(
      fullWidth ? SbMetrics.buttonPrimaryRadius : radius,
    );
    final fg = enabled ? c.white : c.textSecondary;
    final token = size == SbButtonSize.sm
        ? SbType.subheadline
        : SbType.headline;
    return Semantics(
      button: true,
      enabled: enabled,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: r,
          color: enabled ? null : c.actionDisabled,
          gradient: enabled ? (gradient ?? c.gradientPrimary) : null,
          boxShadow: enabled
              ? [
                  BoxShadow(
                    color: c.black.withValues(
                      alpha: SbMetrics.opacityGradientButton,
                    ),
                    offset: const Offset(0, 3),
                    blurRadius: 6,
                  ),
                ]
              : null,
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: r,
            onTap: onPressed,
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: padV, horizontal: padH),
              child: Row(
                mainAxisSize: fullWidth ? MainAxisSize.max : MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (icon != null) ...[
                    Icon(icon, color: fg, size: SbMetrics.iconMd),
                    const SizedBox(width: SbSpace.sm),
                  ],
                  Flexible(
                    child: Text(
                      label,
                      textAlign: TextAlign.center,
                      style: token.style.copyWith(color: fg),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

enum SbSocialAuthProvider { apple, google }

/// RN src/components/auth/SocialAuthButton.tsx: shared outline CTA for
/// Apple / Google auth on Login + Register — `card` fill, 1 px
/// `borderColor`, 50 px tall, centred icon + semibold label, 0.6 opacity
/// while disabled/loading, a small spinner replacing the label while
/// loading. The Google mark is [SbGoogleIcon] (RN GoogleIcon.tsx).
class SbSocialAuthButton extends StatelessWidget {
  const SbSocialAuthButton({
    super.key,
    required this.provider,
    required this.label,
    required this.onPressed,
    this.loading = false,
  });

  final SbSocialAuthProvider provider;
  final String label;
  final VoidCallback? onPressed;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final c = SbTheme.of(context);
    final enabled = onPressed != null && !loading;
    return Semantics(
      button: true,
      enabled: enabled,
      child: Opacity(
        opacity: enabled || loading ? 1 : 0.6,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: c.card,
            borderRadius: BorderRadius.circular(SbRadius.lg),
            border: Border.all(color: c.borderColor),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              borderRadius: BorderRadius.circular(SbRadius.lg),
              onTap: loading ? null : onPressed,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 50),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: SbSpace.md,
                    vertical: SbSpace.sm,
                  ),
                  child: Center(
                    child: loading
                        ? SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: c.textSecondary,
                            ),
                          )
                        : Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (provider == SbSocialAuthProvider.apple)
                                Icon(
                                  Icons.apple,
                                  size: 20,
                                  color: c.textPrimary,
                                )
                              else
                                const SbGoogleIcon(),
                              const SizedBox(width: SbSpace.sm),
                              Flexible(
                                child: Text(
                                  label,
                                  textAlign: TextAlign.center,
                                  style: SbType.callout.style.copyWith(
                                    color: c.textPrimary,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// RN src/components/ui/Button.tsx variant=secondary:
/// secondaryButtonBackground, 1 px borderColor, textPrimary label, radius md.
/// RN src/components/ui/GoogleIcon.tsx: the four-colour "G" (viewBox 48,
/// #4285F4 / #34A853 / #FBBC05 / #EA4335), drawn as ring arcs plus the blue
/// crossbar since the app ships no SVG renderer. Brand colours are fixed
/// by Google's mark, outside the theme tokens, as in RN.
class SbGoogleIcon extends StatelessWidget {
  const SbGoogleIcon({super.key, this.size = 20});

  final double size;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: CustomPaint(size: Size.square(size), painter: _GooglePainter()),
  );
}

class _GooglePainter extends CustomPainter {
  static const _blue = Color(0xFF4285F4);
  static const _green = Color(0xFF34A853);
  static const _yellow = Color(0xFFFBBC05);
  static const _red = Color(0xFFEA4335);

  @override
  void paint(Canvas canvas, Size size) {
    final u = size.width / 48;
    final stroke = 8.8 * u;
    final rect = Rect.fromCircle(
      center: Offset(24 * u, 24 * u),
      radius: (22 - 4.4) * u,
    );
    Paint p(Color c) => Paint()
      ..color = c
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke;
    double d(double deg) => deg * 3.141592653589793 / 180;
    // Angles clockwise from 3 o'clock (y grows down).
    canvas
      ..drawArc(rect, d(-140), d(100), false, p(_red))
      ..drawArc(rect, d(145), d(75), false, p(_yellow))
      ..drawArc(rect, d(40), d(105), false, p(_green))
      ..drawArc(rect, d(0), d(42), false, p(_blue))
      ..drawRect(
        Rect.fromLTRB(24 * u, 19.9 * u, 45.6 * u, 28.5 * u),
        Paint()..color = _blue,
      );
  }

  @override
  bool shouldRepaint(_GooglePainter oldDelegate) => false;
}

class SbSecondaryButton extends StatelessWidget {
  const SbSecondaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => icon == null
      ? OutlinedButton(onPressed: onPressed, child: Text(label))
      : OutlinedButton.icon(
          onPressed: onPressed,
          icon: Icon(icon),
          label: Text(label),
        );
}

/// RN src/components/ui/FloatingActionButton.tsx: primary gradient pill
/// (ButtonMetrics.primaryHeight, primaryCornerRadius), white headline label,
/// 0/4/8 shadow.
class SbFab extends StatelessWidget {
  const SbFab({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: SbMetrics.buttonPrimaryHeight,
    child: SbGradientButton(
      label: label,
      icon: icon,
      onPressed: onPressed,
      fullWidth: false,
      size: SbButtonSize.md,
    ),
  );
}

/// RN src/components/common/HeaderActionButton.tsx circle variant: a
/// Header.circleButtonSize disc in pillBackground with a borderColor edge.
class SbCircleIconButton extends StatelessWidget {
  const SbCircleIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final c = SbTheme.of(context);
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: tooltip,
        excludeSemantics: true,
        child: SizedBox.square(
          dimension: SbMetrics.buttonMinTapTarget,
          child: Center(
            child: Material(
              color: c.pillBackground,
              shape: CircleBorder(side: BorderSide(color: c.borderColor)),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: onPressed,
                child: SizedBox.square(
                  dimension: SbMetrics.headerCircleButtonSize,
                  child: Icon(
                    icon,
                    size: SbMetrics.iconMd,
                    color: c.primaryDark,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// RN src/components/common/BrandWordmark.tsx via HeaderLogo.tsx: the first
/// word in textPrimary, the rest in the brand wordmark gradient
/// (getBrandWordmarkGradient). A custom [title] (screen headers such as
/// "Savings") is drawn entirely in the gradient, as RN does.
class SbWordmark extends StatelessWidget {
  const SbWordmark({super.key, this.title, this.fontSize = 32});

  final String? title;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final c = SbTheme.of(context);
    final style = TextStyle(
      fontSize: fontSize,
      fontWeight: FontWeight.w700,
      height: 1.2,
    );
    Widget gradientText(String text) => ShaderMask(
      blendMode: BlendMode.srcIn,
      shaderCallback: (bounds) => c.wordmarkGradient.createShader(bounds),
      child: Text(text, style: style.copyWith(color: c.white)),
    );
    final custom = title;
    final mark = Semantics(
      label: custom ?? 'Symply Budget',
      header: custom != null,
      excludeSemantics: true,
      child: custom != null
          ? gradientText(custom)
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('Symply ', style: style.copyWith(color: c.textPrimary)),
                gradientText('Budget'),
              ],
            ),
    );
    // RN sizes the SVG canvas to the text; scale down rather than overflow.
    return FittedBox(fit: BoxFit.scaleDown, child: mark);
  }
}

/// The RN logo mark (brands/symply-budget logo-splash-teal-coral.png).
class SbLogoMark extends StatelessWidget {
  const SbLogoMark({super.key, this.size = 36});

  final double size;

  @override
  Widget build(BuildContext context) => Image.asset(
    'assets/images/logo-mark.png',
    width: size,
    height: size,
    excludeFromSemantics: true,
  );
}

/// RN src/components/common/HeaderLogo.tsx: logo mark beside (horizontal) or
/// above (vertical) the wordmark; font size 0.44 × height, capped at 32.
class SbHeaderLogo extends StatelessWidget {
  const SbHeaderLogo({
    super.key,
    this.height = 36,
    this.title,
    this.vertical = false,
  });

  final double height;
  final String? title;
  final bool vertical;

  @override
  Widget build(BuildContext context) {
    final fontSize = (height * 0.44).roundToDouble().clamp(0, 32).toDouble();
    final gap = (height * (vertical ? 0.1 : 0.14)).roundToDouble();
    final children = [
      SbLogoMark(size: height),
      SizedBox(width: vertical ? 0 : gap, height: vertical ? gap : 0),
      SbWordmark(title: title, fontSize: fontSize),
    ];
    return vertical
        ? Column(mainAxisSize: MainAxisSize.min, children: children)
        : Row(mainAxisSize: MainAxisSize.min, children: children);
  }
}

/// RN Login tagline (LoginScreen.tsx GradientText with loginTheme
/// sloganGradient): "Plan. Spend. Save." in a brand gradient (see below).
class SbGradientText extends StatelessWidget {
  const SbGradientText(this.text, {super.key, this.fontSize = 18});

  final String text;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final c = SbTheme.of(context);
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: ShaderMask(
        blendMode: BlendMode.srcIn,
        // RN's tealCoral sloganGradient (#14B8A6 → #F97316) is 2.8:1 on
        // the light background, under AC-UI-01's 3:1 for large text, so the
        // tagline uses the brand wordmark gradient, which starts darker.
        shaderCallback: (bounds) => c.wordmarkGradient.createShader(bounds),
        child: Text(
          text,
          style: TextStyle(
            fontSize: fontSize,
            fontWeight: FontWeight.w600,
            color: c.white,
          ),
        ),
      ),
    );
  }
}
