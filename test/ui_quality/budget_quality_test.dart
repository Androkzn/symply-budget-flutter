// AC-UI-01 critical flow: budget home (dashboard), add/edit transaction, and
// the spending list with its filters.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:symply_budget_flutter/budget_ui/budget_home.dart';
import 'package:symply_budget_flutter/budget_ui/spending_list_page.dart';

import '../budget_ui/spending_list_page_test.dart' show Harness;
import 'quality_harness.dart';

Future<Harness> _home(WidgetTester tester, {bool seed = true}) async {
  final h = Harness();
  if (seed) await h.seed();
  addTearDown(h.controller.dispose);
  await tester.pumpWidget(
    qualityApp(BudgetHome(controller: h.controller, onLock: () {})),
  );
  await tester.pumpAndSettle();
  return h;
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _spendingTab(WidgetTester tester) =>
    _tap(tester, destination('Spending'));

Future<void> _addTransaction(WidgetTester tester) async {
  await _home(tester);
  await _spendingTab(tester);
  await _openAddTransaction(tester);
}

/// U5: the add flows sit behind the RN "+ Add" corner FAB and its sheet.
Future<void> _openAddTransaction(WidgetTester tester) async {
  await _tap(tester, find.byKey(const ValueKey('budget-add-menu')));
  await _tap(tester, find.byKey(const ValueKey('add-sheet-transaction')));
}

Future<void> _editTransaction(WidgetTester tester) async {
  await _home(tester);
  await _spendingTab(tester);
  await _tap(
    tester,
    find.byWidgetPredicate(
      (w) => w is Tooltip && (w.message ?? '').startsWith('Edit Costco on '),
    ),
  );
}

Future<void> _spendingList(WidgetTester tester) async {
  final h = Harness();
  await h.seed();
  addTearDown(h.controller.dispose);
  await tester.pumpWidget(
    qualityApp(
      SpendingListPage(
        controller: h.controller,
        month: '2026-12',
        onOpen: (_) {},
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('dashboard: phone/tablet, light/dark', (tester) async {
    await auditScreen(tester, 'dashboard', (t) => _home(t));
  });

  testWidgets('empty dashboard explains what to do next', (tester) async {
    await auditScreen(tester, 'dashboard-empty', (t) async {
      await _home(t, seed: false);
      await expectMessage(t, 'Start with an account');
    });
  });

  testWidgets('spending tab: phone/tablet, light/dark', (tester) async {
    await auditScreen(tester, 'spending-tab', (t) async {
      await _home(t);
      await _spendingTab(t);
    });
  });

  testWidgets('add transaction: phone/tablet, light/dark', (tester) async {
    await auditScreen(tester, 'add-transaction', _addTransaction);
  });

  testWidgets('add transaction: a rejected save shows why', (tester) async {
    await auditScreen(tester, 'add-transaction-error', (t) async {
      await _addTransaction(t);
      await _tap(t, find.byKey(const ValueKey('budget-editor-save')));
      await expectMessage(t, 'Enter an exact amount');
    });
  });

  testWidgets('edit transaction: phone/tablet, light/dark', (tester) async {
    await auditScreen(tester, 'edit-transaction', _editTransaction);
  });

  testWidgets('spending list and filters: phone/tablet, light/dark', (
    tester,
  ) async {
    await auditScreen(tester, 'spending-list', _spendingList);
  });

  testWidgets('keyboard: Tab reaches Add account and Enter opens the editor', (
    tester,
  ) async {
    applySurface(tester, phoneLight);
    await _home(tester);
    await expectKeyboardActivation(
      tester,
      find.widgetWithText(OutlinedButton, 'Add account'),
      key: LogicalKeyboardKey.enter,
      activated: () => find
          .byKey(const ValueKey('budget-editor-save'))
          .evaluate()
          .isNotEmpty,
    );
  });

  testWidgets('keyboard: Tab reaches the Spending tab and Space opens it', (
    tester,
  ) async {
    applySurface(tester, tabletDark);
    await _home(tester);
    await expectKeyboardActivation(
      tester,
      destination('Spending'),
      key: LogicalKeyboardKey.space,
      activated: () =>
          find.byKey(const ValueKey('budget-add-menu')).evaluate().isNotEmpty,
    );
  });

  testWidgets('keyboard: the editor Save is reachable and Enter saves', (
    tester,
  ) async {
    applySurface(tester, phoneDark);
    final h = await _home(tester);
    await _spendingTab(tester);
    await _openAddTransaction(tester);
    await tester.enterText(find.byKey(const ValueKey('field-amount')), '12.50');
    final before = h.writes.length;
    await expectKeyboardActivation(
      tester,
      find.byKey(const ValueKey('budget-editor-save')),
      key: LogicalKeyboardKey.enter,
      activated: () => h.writes.length > before,
    );
  });

  testWidgets('navigation at font scale 2.0 on a phone: the floating tab '
      'bar keeps every destination named', (tester) async {
    applySurface(tester, phoneLargeText);
    await _home(tester);
    final handle = tester.ensureSemantics();
    await tester.pump();
    for (final name in ['Home', 'Savings', 'Spending', 'Planning', 'More']) {
      expect(find.bySemanticsLabel(name), findsWidgets);
      expect(tester.getSize(tabFinder(name)).height, greaterThanOrEqualTo(48));
    }
    handle.dispose();
  });
}
