// Navigation through the RN app shell (U2): the floating tab bar, the More
// hub, the header gear (Settings) and the header avatar (Profile). Keys are
// the RN testIDs the shell mirrors.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _tabRoutes = {
  'Home': 'index',
  'Dashboard': 'index',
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

/// A bottom tab by its label ('Dashboard' is the old name of Home).
Finder tabFinder(String label) =>
    find.byKey(ValueKey('tab-${_tabRoutes[label] ?? label}'));

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

/// Opens a destination: a bottom tab, or an overflow tab (Wishes, Pension,
/// Mortgage) through the More hub.
Future<void> goTo(WidgetTester tester, String label) async {
  final row = _moreRows[label];
  if (row == null) {
    await _tapVisible(tester, tabFinder(label));
    return;
  }
  await openMoreRow(tester, row);
}

/// Opens the More tab and scrolls its lazily built list to the row with
/// [key]; returns the row finder.
Future<Finder> showMoreRow(WidgetTester tester, String key) async {
  await _tapVisible(tester, tabFinder('More'));
  final row = find.byKey(ValueKey(key));
  if (row.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      row,
      120,
      scrollable: find.descendant(
        of: find.byKey(const ValueKey('settings-screen')),
        matching: find.byType(Scrollable),
      ),
    );
  }
  await tester.ensureVisible(row);
  await tester.pumpAndSettle();
  return row;
}

/// Taps the More tab, then the More row with [key].
Future<void> openMoreRow(WidgetTester tester, String key) async {
  final row = await showMoreRow(tester, key);
  await tester.tap(row);
  await tester.pumpAndSettle();
}

/// Opens Profile from the Home header avatar, then the row with [key].
Future<void> openProfileRow(WidgetTester tester, String key) async {
  await _tapVisible(tester, tabFinder('Home'));
  await _tapVisible(
    tester,
    find.byKey(const ValueKey('header-profile-button')),
  );
  await _tapVisible(tester, find.byKey(ValueKey(key)));
}

/// Opens the header gear's Settings, then the row with [key].
Future<void> openSettingsRow(WidgetTester tester, String key) async {
  await _tapVisible(
    tester,
    find.byKey(const ValueKey('budget-settings-button')).first,
  );
  await _tapVisible(tester, find.byKey(ValueKey(key)));
}

/// Signs out through More → Sign out → the RN confirm dialog ("Are you sure
/// you want to sign out?", SettingsScreen.tsx:193-198).
Future<void> signOutViaMore(WidgetTester tester) async {
  await openMoreRow(tester, 'settings-row-sign-out');
  await confirmSignOut(tester);
}

/// Taps "Sign out" on the confirm dialog raised by the More row or the
/// Profile button.
Future<void> confirmSignOut(WidgetTester tester) async {
  await _tapVisible(
    tester,
    find.byKey(const ValueKey('sign-out-confirm-ok')),
  );
}
