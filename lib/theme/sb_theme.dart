import 'package:material_ui/material_ui.dart';

import 'tokens.g.dart';

export 'tokens.g.dart';

/// The RN design tokens for the active brightness, reachable from any widget
/// as `SbTheme.of(context).colors`. Light is the RN "clean" skin and dark is
/// RN buildDark(), both for the tealCoral accent scheme (tokens.g.dart).
class SbTheme extends ThemeExtension<SbTheme> {
  const SbTheme(this.colors);

  final SbColors colors;

  static SbColors of(BuildContext context) =>
      (Theme.of(context).extension<SbTheme>() ??
              (Theme.of(context).brightness == Brightness.dark
                  ? const SbTheme(SbColors.dark)
                  : const SbTheme(SbColors.light)))
          .colors;

  @override
  SbTheme copyWith({SbColors? colors}) => SbTheme(colors ?? this.colors);

  @override
  SbTheme lerp(covariant SbTheme? other, double t) =>
      other == null || t < 0.5 ? this : other;
}

/// Paints the RN AppBackground (src/components/common/AppBackground.tsx):
/// a solid `backgroundMain` fill under the brand gradient
/// (`gradients.lightBackground` / `darkBackground`).
class SbAppBackground extends StatelessWidget {
  const SbAppBackground({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = SbTheme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(color: c.backgroundMain),
      child: DecoratedBox(
        decoration: BoxDecoration(gradient: c.appBackgroundGradient),
        child: child,
      ),
    );
  }
}

/// Gives every page route the RN AppBackground: the scaffold is transparent
/// and the page sits on the brand gradient, while the platform transition
/// still runs (so a pushed page stays opaque over the one below).
class _SbPageTransitionsBuilder extends PageTransitionsBuilder {
  const _SbPageTransitionsBuilder(this.inner);

  final PageTransitionsBuilder inner;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => inner.buildTransitions(
    route,
    context,
    animation,
    secondaryAnimation,
    SbAppBackground(child: child),
  );
}

/// RN StyleSheet.hairlineWidth at the common 2x-3x densities.
const double sbHairline = 0.5;

TextStyle _t(SbTextToken token, Color color) =>
    token.style.copyWith(color: color);

/// Builds the app theme from the generated RN tokens. Material roles map onto
/// RN AppColors; component themes follow the RN components cited inline.
ThemeData buildSymplyTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final c = dark ? SbColors.dark : SbColors.light;
  // AC-UI-01 keeps WCAG AA text contrast, which RN's palette misses in three
  // places; each substitute is another RN token (or a generated variant):
  // - accent text/links: RN primary #14B8A6 is 2.5:1 on white, so light
  //   uses the tealCoral seed's primaryDarkOnDark (#0A756C, also the wordmark
  //   start) and dark uses primaryLight;
  // - filled buttons: white on primary is 2.5:1, so fills use primaryDark
  //   (the RN gradient's end stop) with a bold label (RN GradientButton's
  //   700 fallback), which is "large text" at 3:1;
  // - error text: tokens.g.dart errorText (RN error mixed to 4.5:1).
  final accentText = dark ? c.primaryLight : c.schemePrimaryDarkOnDark;
  final buttonFill = c.primaryDark;
  final scheme = ColorScheme(
    brightness: brightness,
    primary: accentText,
    onPrimary: dark ? c.black : c.white,
    primaryContainer: c.segmentActiveBackground,
    onPrimaryContainer: c.textPrimary,
    secondary: c.primaryDark,
    onSecondary: c.white,
    secondaryContainer: c.pillBackground,
    onSecondaryContainer: c.textPrimary,
    tertiary: c.schemeSecondaryAccent,
    onTertiary: c.white,
    error: c.errorText,
    onError: dark ? c.black : c.white,
    errorContainer: c.destructiveSubtle,
    onErrorContainer: c.textPrimary,
    surface: c.backgroundMain,
    onSurface: c.textPrimary,
    onSurfaceVariant: c.textSecondary,
    surfaceContainerLowest: c.backgroundMain,
    surfaceContainerLow: c.card,
    surfaceContainer: c.sheetBackground,
    surfaceContainerHigh: c.sheetBackground,
    surfaceContainerHighest: c.pillBackground,
    outline: c.borderColor,
    outlineVariant: c.divider,
    shadow: c.black,
    scrim: c.modalBackdrop,
    inverseSurface: dark ? c.white : c.black,
    onInverseSurface: dark ? c.black : c.white,
    inversePrimary: c.primaryLight,
    surfaceTint: Colors.transparent,
  );
  final primaryText = c.textPrimary;
  final secondaryText = c.textSecondary;
  // Material text roles onto the RN Typography ramp (designTokens Typography).
  final text = TextTheme(
    displayLarge: _t(SbType.display, primaryText),
    displayMedium: _t(SbType.display, primaryText),
    displaySmall: _t(SbType.display, primaryText),
    headlineLarge: _t(SbType.heading, primaryText),
    headlineMedium: _t(SbType.heading, primaryText),
    headlineSmall: _t(SbType.title, primaryText),
    titleLarge: _t(SbType.titleSmall, primaryText),
    titleMedium: _t(SbType.bodyMedium, primaryText),
    titleSmall: _t(SbType.bodySmallMedium, primaryText),
    bodyLarge: _t(SbType.body, primaryText),
    bodyMedium: _t(SbType.bodySmall, primaryText),
    bodySmall: _t(SbType.caption, secondaryText),
    labelLarge: _t(SbType.bodySmallMedium, primaryText),
    labelMedium: _t(SbType.captionSmall, primaryText),
    labelSmall: _t(SbType.micro, primaryText),
  );
  // RN Button.tsx: radius CornerRadius.md, padding md/xl.
  final buttonShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(SbRadius.md),
  );
  const buttonPadding = EdgeInsets.symmetric(
    horizontal: SbSpace.xl,
    vertical: SbSpace.md,
  );
  final buttonText = SbType.buttonLabel.style.copyWith(
    fontWeight: FontWeight.bold,
  );
  final transitions = {
    for (final platform in TargetPlatform.values)
      platform: _SbPageTransitionsBuilder(
        const PageTransitionsTheme().builders[platform] ??
            const ZoomPageTransitionsBuilder(),
      ),
  };
  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    textTheme: text,
    extensions: [SbTheme(c)],
    pageTransitionsTheme: PageTransitionsTheme(builders: transitions),
    // The page route paints AppBackground under a transparent scaffold.
    scaffoldBackgroundColor: Colors.transparent,
    canvasColor: c.backgroundMain,
    dividerColor: c.divider,
    dividerTheme: DividerThemeData(color: c.divider, space: 1, thickness: 1),
    appBarTheme: AppBarTheme(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      foregroundColor: primaryText,
      iconTheme: IconThemeData(color: primaryText),
      titleTextStyle: _t(SbType.titleSmall, primaryText),
    ),
    // RN Card.tsx variant=elevated: backgroundSecondary, radius lg, shadow
    // 0/4/12 at 8 % (30 % dark), plus a hairline borderColor edge
    // (SbCardVariant.surface; see ui_kit SbCard).
    cardTheme: CardThemeData(
      color: c.backgroundSecondary,
      surfaceTintColor: Colors.transparent,
      shadowColor: c.shadowCard.color,
      elevation: 3,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(SbRadius.lg),
        side: BorderSide(color: c.borderColor, width: sbHairline),
      ),
    ),
    // RN FloatingTabBar ((tabs)/_layout.tsx) colours; the shell packet ports
    // its floating layout.
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: c.bottomNavigationBackground,
      surfaceTintColor: Colors.transparent,
      indicatorColor: c.tabBarIndicator,
      iconTheme: WidgetStateProperty.resolveWith(
        (s) => IconThemeData(
          color: s.contains(WidgetState.selected)
              ? c.tabBarActive
              : c.tabBarInactiveIcon,
        ),
      ),
      labelTextStyle: WidgetStatePropertyAll(
        _t(SbType.captionSmall, c.tabBarLabel),
      ),
    ),
    // RN Button.tsx primary: colors.primary fill, white label.
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: buttonFill,
        foregroundColor: c.white,
        disabledBackgroundColor: c.actionDisabled,
        disabledForegroundColor: secondaryText,
        shape: buttonShape,
        padding: buttonPadding,
        textStyle: buttonText,
      ),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: buttonFill,
        foregroundColor: c.white,
        shape: buttonShape,
        padding: buttonPadding,
        textStyle: buttonText,
      ),
    ),
    // RN Button.tsx secondary: secondaryButtonBackground, 1 px borderColor,
    // textPrimary label.
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        backgroundColor: c.secondaryButtonBackground,
        foregroundColor: primaryText,
        side: BorderSide(color: c.borderColor),
        shape: buttonShape,
        padding: buttonPadding,
        textStyle: buttonText,
      ),
    ),
    // RN Button.tsx ghost: transparent, colors.primary label.
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: accentText,
        textStyle: SbType.label.style,
      ),
    ),
    // RN FloatingActionButton.tsx: primary gradient, radius
    // ButtonMetrics.primaryCornerRadius, white label.
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      backgroundColor: buttonFill,
      foregroundColor: c.white,
      elevation: 4,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(SbMetrics.buttonPrimaryRadius),
      ),
      extendedTextStyle: buttonText,
    ),
    // RN FilterTabs.tsx: secondaryButtonBackground track, active thumb
    // segmentActiveBackground, caption labels.
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        backgroundColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected)
              ? c.segmentActiveBackground
              : c.secondaryButtonBackground,
        ),
        foregroundColor: WidgetStateProperty.resolveWith(
          // RN inactive textSecondary is 4.4:1 on the dark track (AC-UI-01).
          (s) => s.contains(WidgetState.selected) || dark
              ? primaryText
              : secondaryText,
        ),
        side: WidgetStatePropertyAll(BorderSide(color: c.borderColor)),
        textStyle: WidgetStatePropertyAll(SbType.bodySmallMedium.style),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(SbSpace.smd),
          ),
        ),
      ),
    ),
    // RN Chip.tsx secondary: groupedListBackground, textSecondary label.
    chipTheme: ChipThemeData(
      backgroundColor: c.groupedListBackground,
      selectedColor: c.segmentActiveBackground,
      side: BorderSide(color: c.borderColor),
      labelStyle: _t(SbType.caption, primaryText),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(SbRadius.lg),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: c.inputFieldBackground,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(SbRadius.md),
        borderSide: BorderSide(color: c.borderColor),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(SbRadius.md),
        borderSide: BorderSide(color: c.borderColor),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(SbRadius.md),
        borderSide: BorderSide(color: accentText, width: 1.5),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: c.sheetBackground,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(SbRadius.xl),
      ),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: c.sheetBackground,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(SbMetrics.sheetTopRadius),
        ),
      ),
    ),
    listTileTheme: ListTileThemeData(
      iconColor: secondaryText,
      textColor: primaryText,
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(color: c.primary),
  );
}
