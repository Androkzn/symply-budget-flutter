// RN app shell navigation for the Android journeys (U2): the floating tab
// bar (keys tab-<route>), the More hub, the header gear (Settings) and the
// header avatar (Profile). Keys mirror the RN testIDs. Each journey passes
// its own tap and settle helpers so its tappability checks still apply.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

typedef ShellTap = Future<void> Function(WidgetTester tester, Finder finder);
typedef ShellSettle = Future<void> Function(
  WidgetTester tester,
  Duration duration,
);

const _tabs = {
  'Dashboard': 'index',
  'Home': 'index',
  'Savings': 'savings',
  'Spending': 'spending',
  'Planning': 'planning',
  'More': 'settings',
};
const _moreRows = {
  'Wishes': 'more-tab-wishes',
  'Pension': 'more-tab-pension',
  'Mortgage': 'more-tab-mortgage',
};

class ShellNav {
  const ShellNav(this._tap, this._settle);

  final ShellTap _tap;
  final ShellSettle _settle;

  Future<void> _pause(WidgetTester tester, [int ms = 400]) =>
      _settle(tester, Duration(milliseconds: ms));

  /// Leaves pushed pages (Back) until the tab bar is reachable again.
  Future<void> backToTabs(WidgetTester tester) async {
    final home = find.byKey(const ValueKey('tab-index'));
    for (var i = 0; i < 6 && home.hitTestable().evaluate().isEmpty; i++) {
      final back = find.byTooltip('Back').hitTestable();
      if (back.evaluate().isEmpty) break;
      await tester.tap(back.last);
      await _pause(tester, 700);
    }
  }

  /// A bottom tab, or an overflow tab (Wishes, Pension, Mortgage) via More.
  Future<void> tab(WidgetTester tester, String name) async {
    final row = _moreRows[name];
    if (row != null) return more(tester, row);
    await backToTabs(tester);
    await _tap(tester, find.byKey(ValueKey('tab-${_tabs[name] ?? name}')));
    await _pause(tester);
  }

  /// More tab, then the row with [key].
  Future<void> more(WidgetTester tester, String key) async {
    await tab(tester, 'More');
    await _tap(tester, find.byKey(ValueKey(key)));
    await _pause(tester);
  }

  /// More > Sign out, then "Sign out" on the confirm dialog (RN
  /// SettingsScreen.tsx:192-198 handleSignOut, U8).
  Future<void> signOut(WidgetTester tester) async {
    await more(tester, 'settings-row-sign-out');
    await _tap(tester, find.byKey(const ValueKey('sign-out-confirm-ok')));
    await _pause(tester);
  }

  /// Home header avatar (Profile), then the row with [key].
  Future<void> profile(WidgetTester tester, String key) async {
    await tab(tester, 'Home');
    await _tap(tester, find.byKey(const ValueKey('header-profile-button')));
    await _pause(tester, 700);
    await _tap(tester, find.byKey(ValueKey(key)));
    await _pause(tester);
  }

  /// Home header gear (Settings), then the row with [key].
  Future<void> settings(WidgetTester tester, String key) async {
    await tab(tester, 'Home');
    await _tap(tester, find.byKey(const ValueKey('budget-settings-button')));
    await _pause(tester, 700);
    await _tap(tester, find.byKey(ValueKey(key)));
    await _pause(tester);
  }
}
