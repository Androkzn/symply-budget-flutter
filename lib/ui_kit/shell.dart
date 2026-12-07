// App shell widgets ported from the reference RN app (Symply Budget e112797):
// the floating tab bar, the screen header and the month band. Each widget
// cites its RN source; values come from tokens.g.dart.
import 'package:material_ui/material_ui.dart';

import '../theme/sb_theme.dart';
import 'ui_kit.dart' show SbHeaderLogo, SbWordmark;

/// RN `Layout.bottomTabBarClearance` (designTokens.ts, 116): bottom scroll
/// padding that keeps the last row clear of the floating tab bar.
const double sbTabBarClearance = 116;

/// Bottom padding for a tab body: the floating bar's full height (10 + 68 +
/// 6 above the safe area) plus the safe area plus a 16 pt gap, never less
/// than RN's [sbTabBarClearance].
double sbTabBarInset(BuildContext context) {
  final inset = 10 + 68 + 6 + MediaQuery.viewPaddingOf(context).bottom + 16;
  return inset < sbTabBarClearance ? sbTabBarClearance : inset;
}

const double _tapSlot = 48;

/// A brand icon from brands/symply-budget/src/assets/icons/png (RN
/// src/brand/icons.generated.ts): `selected` when active, otherwise the
/// light or dark unselected set.
class SbBrandIcon extends StatelessWidget {
  const SbBrandIcon(this.name, {super.key, this.size = 24, this.active = true});

  final String name;
  final double size;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final set = active
        ? 'selected'
        : dark
        ? 'unselected-dark'
        : 'unselected-light';
    return Image.asset(
      'assets/icons/$set/$name.png',
      width: size,
      height: size,
      excludeFromSemantics: true,
    );
  }
}

/// One destination of [SbTabBar]: RN brand.cjs `tabs` entry.
class SbTabItem {
  const SbTabItem({
    required this.route,
    required this.label,
    required this.icon,
  });

  /// RN route name; the item key is `tab-<route>` (RN testID).
  final String route;
  final String label;

  /// Brand icon name (`brandIcon` in brand.cjs).
  final String icon;
}

/// RN app/(tabs)/_layout.tsx FloatingTabBar: a 68 pt capsule in `surface`
/// with a faint brand border and a 0/4/12 shadow, floating above the safe
/// area; a 60 pt pill (primary at 20 %) slides under the active tab. Every tab
/// shows its brand icon (24 pt) over an 11 pt semibold label.
class SbTabBar extends StatelessWidget {
  const SbTabBar({
    super.key,
    required this.items,
    required this.currentIndex,
    required this.onSelected,
  });

  final List<SbTabItem> items;
  final int currentIndex;
  final ValueChanged<int> onSelected;

  static const double _height = 68;
  static const double _inset = 3; // TAB_BAR_H_PADDING

  @override
  Widget build(BuildContext context) {
    final c = SbTheme.of(context);
    final bottom = MediaQuery.viewPaddingOf(context).bottom;
    // RN NATIVE_BACKDROP_TINT_STOPS: a surface-tinted scrim under the
    // capsule so content scrolling past it fades out instead of colliding.
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: const [0, 0.3, 0.55, 0.8, 1],
          colors: [
            for (final a in const [0.0, 0.03, 0.12, 0.35, 0.6])
              c.surface.withValues(alpha: a),
          ],
        ),
      ),
      child: Padding(
        // container: paddingTop 10, paddingBottom insets.bottom + 6,
        // paddingHorizontal content padding (16) + 4.
        padding: EdgeInsets.fromLTRB(20, 10, 20, bottom + 6),
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 600),
            child: Container(
              height: _height,
              decoration: BoxDecoration(
                color: c.surface,
                borderRadius: BorderRadius.circular(_height / 2),
                border: Border.all(color: c.tabBarBorder),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x1A000000),
                    offset: Offset(0, 4),
                    blurRadius: 12,
                  ),
                ],
              ),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final cell =
                      (constraints.maxWidth - _inset * 2) / items.length;
                  return Stack(
                    children: [
                      AnimatedPositioned(
                        duration: const Duration(milliseconds: 260),
                        curve: Curves.easeOutBack,
                        left: _inset + currentIndex * cell,
                        top: _inset - 1,
                        width: cell,
                        height: 60,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: c.tabBarIndicator,
                            borderRadius: BorderRadius.circular(30),
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: _inset),
                        child: Row(
                          children: [
                            for (var i = 0; i < items.length; i++)
                              Expanded(
                                child: _TabButton(
                                  item: items[i],
                                  focused: i == currentIndex,
                                  onTap: () => onSelected(i),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TabButton extends StatelessWidget {
  const _TabButton({
    required this.item,
    required this.focused,
    required this.onTap,
  });

  final SbTabItem item;
  final bool focused;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = SbTheme.of(context);
    // The capsule has a fixed height (RN numberOfLines={1} in a 68 pt bar),
    // so large font sizes are capped here as platform tab bars do; the full
    // label stays available to screen readers.
    final scaler = MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.3);
    return Semantics(
      key: ValueKey('tab-${item.route}'),
      button: true,
      selected: focused,
      label: item.label,
      onTap: onTap,
      excludeSemantics: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(30),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              SizedBox(
                height: 32,
                child: Center(child: SbBrandIcon(item.icon, active: focused)),
              ),
              const SizedBox(height: SbMetrics.tabBarLabelMarginTop),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  item.label,
                  maxLines: 1,
                  textScaler: scaler,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.2,
                    height: 1.2,
                    // RN tabBarActive (#0D9488) is 3.0:1 on the active pill,
                    // under AC-UI-01's 4.5:1, so the label uses the theme's
                    // accessible accent text colour (as U1 did for links).
                    color: focused
                        ? Theme.of(context).colorScheme.primary
                        : c.tabBarLabel.withValues(alpha: 0.88),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// RN src/components/common/ScreenHeader.tsx.
///
/// Tab roots (`headerContext="tab"`): HeaderLogo with the tab title as its
/// gradient wordmark on the left, the right actions (settings gear,
/// notifications bell, profile avatar) as 40 pt circles. Drill-ins
/// (`showBackButton`): a back circle and the centred gradient title.
class SbScreenHeader extends StatelessWidget {
  const SbScreenHeader({
    super.key,
    required this.title,
    this.onBack,
    this.onSettings,
    this.settingsLabel = 'Budget settings',
    this.onNotifications,
    this.onProfile,
    this.trailing,
    this.titleWidget,
  });

  final String title;

  /// RN ScreenHeader `titleElement` (BudgetScreen.tsx:345-355, e.g. the
  /// PensionMemberSwitcher): replaces the centred drill-in title.
  final Widget? titleWidget;

  /// RN ScreenHeader `rightElement` (e.g. WishDetailScreen.tsx:378-382, the
  /// ellipsis menu): shown after the circle actions.
  final Widget? trailing;

  /// Set for drill-in screens: shows the back button and a centred title.
  final VoidCallback? onBack;
  final VoidCallback? onSettings;
  final String settingsLabel;
  final VoidCallback? onNotifications;
  final VoidCallback? onProfile;

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top;
    final actions = <Widget>[
      if (onSettings case final open?)
        _HeaderCircle(
          key: const ValueKey('budget-settings-button'),
          label: settingsLabel,
          onTap: open,
          child: const SbBrandIcon('settings'),
        ),
      if (onNotifications case final open?)
        _HeaderCircle(
          key: const ValueKey('header-notifications-button'),
          label: 'Notifications',
          onTap: open,
          child: const SbBrandIcon('notifications'),
        ),
      if (onProfile case final open?)
        _HeaderCircle(
          key: const ValueKey('header-profile-button'),
          label: 'Profile',
          onTap: open,
          child: const SbBrandIcon('profile', size: 26),
        ),
      ?trailing,
    ];
    final back = onBack;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        SbMetrics.headerPaddingHorizontal,
        top + SbMetrics.headerSafeAreaTopExtra,
        SbMetrics.headerPaddingHorizontal,
        SbMetrics.headerPaddingBottom,
      ),
      child: SizedBox(
        height: _tapSlot,
        child: back == null
            ? Row(
                children: [
                  Expanded(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: AlignmentDirectional.centerStart,
                      child: SbHeaderLogo(height: 36, title: title),
                    ),
                  ),
                  ...actions,
                ],
              )
            : Stack(
                children: [
                  Center(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: SbMetrics.headerSideColumnWidth,
                      ),
                      // RN ScreenHeader centres a gradient drill-in title,
                      // but the light gradient (teal → coral on white) is
                      // 2.7:1, under AC-UI-01's 3:1 for large text; light
                      // uses the gradient's teal (primaryDark) solid. Dark
                      // keeps the gradient, which passes.
                      child:
                          titleWidget ??
                          (Theme.of(context).brightness == Brightness.dark
                              ? SbWordmark(title: title, fontSize: 20)
                              : _SolidTitle(title)),
                    ),
                  ),
                  Row(
                    children: [
                      _HeaderCircle(
                        label: 'Back',
                        onTap: back,
                        child: Icon(
                          Icons.chevron_left,
                          size: SbMetrics.iconLg,
                          color: SbTheme.of(context).primaryDark,
                        ),
                      ),
                      const Spacer(),
                      ...actions,
                    ],
                  ),
                ],
              ),
      ),
    );
  }
}

/// The light drill-in title: [SbWordmark]'s type and header semantics in
/// solid primaryDark (see [SbScreenHeader]).
class _SolidTitle extends StatelessWidget {
  const _SolidTitle(this.title);
  final String title;

  @override
  Widget build(BuildContext context) => FittedBox(
    fit: BoxFit.scaleDown,
    child: Semantics(
      label: title,
      header: true,
      excludeSemantics: true,
      child: Text(
        title,
        style: TextStyle(
          fontSize: 20,
          fontWeight: FontWeight.w700,
          height: 1.2,
          color: SbTheme.of(context).primaryDark,
        ),
      ),
    ),
  );
}

/// RN HeaderActionButton circle / the ScreenHeader bell: a 40 pt disc in
/// primary at 20 % with a hairline light edge, inside a 48 dp tap target.
class _HeaderCircle extends StatelessWidget {
  const _HeaderCircle({
    super.key,
    required this.label,
    required this.onTap,
    required this.child,
  });

  final String label;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = SbTheme.of(context);
    return Tooltip(
      message: label,
      child: Semantics(
        button: true,
        label: label,
        onTap: onTap,
        excludeSemantics: true,
        // 48 dp slot: the Android tap-target minimum (AC-UI-01); the visible
        // disc keeps RN's 40 pt.
        child: SizedBox.square(
          dimension: _tapSlot,
          child: Center(
            child: Container(
              width: SbMetrics.headerCircleButtonSize,
              height: SbMetrics.headerCircleButtonSize,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: c.primary.withValues(alpha: 0.2),
                border: Border.all(color: c.headerNotificationBorder),
                boxShadow: [
                  BoxShadow(
                    color: c.primary.withValues(alpha: 0.15),
                    offset: const Offset(0, 2),
                    blurRadius: 6,
                  ),
                ],
              ),
              child: Material(
                type: MaterialType.transparency,
                shape: const CircleBorder(),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: onTap,
                  child: Center(child: child),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// RN src/screens/budget/BudgetMonthHeader.tsx: the one period stepper
/// ("November 2026" for months, "2026" for years, as on RN Savings
/// Projection): a card-surface strip with chevrons either side of a 17 pt
/// semibold label. [pinned] false is RN's `pinned={false}` bare row
/// (Pension), which keeps the host's background and only restates the gap
/// below. Use [SbMonthHeader.year] for the year variant.
class SbMonthHeader extends StatelessWidget {
  const SbMonthHeader({
    super.key,
    required this.label,
    required this.onPrev,
    required this.onNext,
    this.prevTooltip = 'Previous month',
    this.nextTooltip = 'Next month',
    this.prevKey,
    this.nextKey,
    this.labelKey,
    this.announce = false,
    this.pinned = true,
  });

  /// RN BudgetMonthHeader with `unit="year"`: arrows read "Previous year" /
  /// "Next year".
  const SbMonthHeader.year({
    super.key,
    required this.label,
    required this.onPrev,
    required this.onNext,
    this.prevKey,
    this.nextKey,
    this.labelKey,
    this.pinned = true,
  }) : prevTooltip = 'Previous year',
       nextTooltip = 'Next year',
       announce = false;

  final String label;
  final VoidCallback? onPrev;
  final VoidCallback? onNext;
  final String prevTooltip;
  final String nextTooltip;
  final Key? prevKey;
  final Key? nextKey;
  final Key? labelKey;

  /// Announce the label as a live header (the budget month).
  final bool announce;

  /// RN `pinned`: the opaque band (true) or the bare row (false).
  final bool pinned;

  @override
  Widget build(BuildContext context) {
    final c = SbTheme.of(context);
    Widget arrow(Key? key, String tip, IconData icon, VoidCallback? onTap) =>
        IconButton(
          key: key,
          tooltip: tip,
          onPressed: onTap,
          icon: Icon(icon, size: SbMetrics.iconMd),
          color: c.textPrimary,
          disabledColor: c.textTertiary,
        );
    Widget text = Text(
      label,
      key: labelKey,
      textAlign: TextAlign.center,
      style: TextStyle(
        fontSize: 17,
        fontWeight: FontWeight.w600,
        color: c.textPrimary,
      ),
    );
    if (announce) {
      text = Semantics(liveRegion: true, header: true, child: text);
    }
    // RN pins the band in backgroundMain; dark backgroundMain is pure black,
    // which reads as a hole in the navy gradient on the user's phone, so the
    // band uses the card surface (white in light, as in the reference).
    return Container(
      color: pinned ? c.backgroundSecondary : null,
      margin: const EdgeInsets.only(bottom: SbSpace.base),
      padding: pinned
          ? const EdgeInsets.symmetric(vertical: SbSpace.xs)
          : const EdgeInsets.only(bottom: SbSpace.sm),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          arrow(prevKey, prevTooltip, Icons.chevron_left, onPrev),
          const SizedBox(width: SbSpace.md),
          Flexible(child: text),
          const SizedBox(width: SbSpace.md),
          arrow(nextKey, nextTooltip, Icons.chevron_right, onNext),
        ],
      ),
    );
  }
}

/// RN SettingsScreen.tsx group label (footnote, textSecondary, upper case).
class SbGroupLabel extends StatelessWidget {
  const SbGroupLabel(this.text, {super.key, this.color});

  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(left: 4, bottom: SbSpace.md),
    child: Semantics(
      header: true,
      child: Text(
        text.toUpperCase(),
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.5,
          color: color ?? SbTheme.of(context).textSecondary,
        ),
      ),
    ),
  );
}

/// RN SettingsScreen.tsx SettingItem / TabOverflowSection row: a filled card
/// with a 40 pt icon tile (28 pt brand icon), title, optional subtitle and a
/// chevron.
class SbSettingRow extends StatelessWidget {
  const SbSettingRow({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.onTap,
    this.chevron = true,
    this.titleColor,
    this.trailing,
  });

  final String icon;
  final String title;
  final String? subtitle;
  final VoidCallback? onTap;
  final bool chevron;
  final Color? titleColor;

  /// Overrides the chevron with an inline control (e.g. a toggle), for a row
  /// that acts in place rather than navigating. RN keeps a handful of More /
  /// Profile rows as switches inside the row (Face ID) rather than a drill-in.
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final c = SbTheme.of(context);
    final shape = BorderRadius.circular(SbRadius.lg);
    return Padding(
      padding: const EdgeInsets.only(bottom: SbSpace.md),
      child: Material(
        color: c.backgroundSecondary,
        borderRadius: shape,
        child: InkWell(
          borderRadius: shape,
          onTap: onTap,
          child: Semantics(
            button: true,
            enabled: onTap != null,
            child: Padding(
              padding: const EdgeInsets.all(SbSpace.base),
              child: Row(
                children: [
                  SizedBox.square(
                    dimension: 40,
                    child: Center(child: SbBrandIcon(icon, size: 28)),
                  ),
                  const SizedBox(width: SbSpace.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w500,
                            color: onTap == null
                                ? c.textTertiary
                                : titleColor ?? c.textPrimary,
                          ),
                        ),
                        if (subtitle case final s?)
                          Text(
                            s,
                            style: TextStyle(
                              fontSize: 13,
                              color: c.textSecondary,
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (trailing case final t?)
                    t
                  else if (chevron)
                    Icon(
                      Icons.chevron_right,
                      size: SbMetrics.iconMd,
                      color: c.textSecondary,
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
