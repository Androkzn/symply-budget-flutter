// App shell widgets ported from the reference RN app (Symply Budget e112797):
// the floating tab bar, the screen header and the month band. Each widget
// cites its RN source; values come from tokens.g.dart.
import 'package:material_ui/material_ui.dart';

import '../theme/sb_theme.dart';
import 'ui_kit.dart' show SbHeaderLogo, SbWordmark;

/// RN `Layout.bottomTabBarClearance` (designTokens.ts): bottom scroll padding
/// that keeps the last row clear of the floating tab bar.
const double sbTabBarClearance = 116;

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
    return Padding(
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
                final cell = (constraints.maxWidth - _inset * 2) / items.length;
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
                    color: focused
                        ? c.tabBarActive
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
  });

  final String title;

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
        height: SbMetrics.buttonMinTapTarget,
        child: back == null
            ? Row(
                children: [
                  Expanded(
                    child: Align(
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
                      child: SbWordmark(title: title, fontSize: 20),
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

/// RN HeaderActionButton circle / the ScreenHeader bell: a 40 pt disc in
/// primary at 20 % with a hairline light edge, inside a 44 pt tap target.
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
        excludeSemantics: true,
        child: SizedBox.square(
          dimension: SbMetrics.buttonMinTapTarget,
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

/// RN src/screens/budget/BudgetMonthHeader.tsx: the pinned month band, a
/// `backgroundMain` strip with chevrons either side of a 17 pt semibold
/// label, 24 pt apart.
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
  });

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
    return Container(
      color: c.backgroundMain,
      margin: const EdgeInsets.only(bottom: SbSpace.base),
      padding: const EdgeInsets.symmetric(vertical: SbSpace.xs),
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
  });

  final String icon;
  final String title;
  final String? subtitle;
  final VoidCallback? onTap;
  final bool chevron;
  final Color? titleColor;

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
                  if (chevron)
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
