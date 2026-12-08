import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/budget_ui/budget_home.dart';
import 'package:symply_budget_flutter/pension/pension_page.dart';
import 'package:symply_budget_flutter/planning/planning_page.dart';
import 'package:symply_budget_flutter/savings/savings_page.dart';
import 'package:symply_budget_flutter/budget_ui/spending_list_page.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/domain/budget_controller.dart';
import 'package:symply_budget_flutter/lock/biometric_lock.dart';
import 'package:symply_budget_flutter/ui_kit/ui_kit.dart';

import '../support/shell_nav.dart';
import '../lock/biometric_lock_test.dart' show ScriptedAuthenticator;

String uuid(int value) =>
    '00000000-0000-4000-8000-${value.toString().padLeft(12, '0')}';

class Harness {
  final writes = <Map<String, Object?>>[];
  int next = 10;
  bool fail = false;
  Completer<void>? pending;
  late final controller = BudgetController(
    state: BudgetState.fold([]),
    deviceId: uuid(1),
    memberId: uuid(2),
    now: () => DateTime(2026, 11, 12),
    nextId: () => uuid(next++),
    persist: (snapshot) async {
      if (pending != null) await pending!.future;
      if (fail) throw StateError('disk unavailable');
      writes.add(snapshot);
    },
  );
  BudgetState get restored => BudgetState.fromJson(
    Map<String, Object?>.from(writes.last['ledger'] as Map),
  );
}

Future<void> mount(
  WidgetTester tester,
  Harness h, {
  Size size = const Size(1000, 1400),
  Future<void> Function(BuildContext context)? onBackup,
  VoidCallback? onLock,
  AppearanceController? appearance,
  BiometricLockController? biometricLock,
  String biometricScope = 'scope',
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(h.controller.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: BudgetHome(
        controller: h.controller,
        onLock: onLock ?? h.controller.lock,
        onBackup: onBackup,
        appearance: appearance,
        biometricLock: biometricLock,
        biometricScope: biometricLock == null ? null : biometricScope,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// Spending tab (U5): the add flows sit behind the RN "+ Add" corner FAB
/// (key budget-add-menu), so an add label not on screen opens that sheet.
Future<void> tapText(WidgetTester tester, String text) async {
  final fab = find.byKey(const ValueKey('budget-add-menu'));
  if (find.text(text).evaluate().isEmpty && fab.evaluate().isNotEmpty) {
    await tester.tap(fab);
    await tester.pumpAndSettle();
  }
  final finder = find.text(text).last;
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> enter(WidgetTester tester, String name, String value) async {
  final field = find.byKey(ValueKey('field-$name'));
  await tester.ensureVisible(field);
  await tester.enterText(field, value);
  await tester.pump();
}

Future<void> account(WidgetTester tester, String name, String balance) async {
  await tapText(tester, 'Add account');
  await enter(tester, 'name', name);
  await enter(tester, 'amount', balance);
  await tapText(tester, 'Save');
}

Future<void> category(WidgetTester tester) async {
  await tapText(tester, 'Add category');
  await enter(tester, 'name', 'Groceries');
  await tapText(tester, 'Save');
}

Future<void> select(WidgetTester tester, String label, String text) async {
  if (label == 'Transaction type') {
    // RN Type pills (BudgetItemFormScreen.tsx:1459-1514), not a dropdown.
    final pill = find.byKey(ValueKey('kind-${text.toLowerCase()}'));
    await tester.ensureVisible(pill);
    await tester.tap(pill);
    await tester.pumpAndSettle();
    return;
  }
  if (label == 'Category') {
    // RN picker row + "Select category" modal (BudgetItemFormScreen.tsx
    // :1845-1880, :2041-2190), not a dropdown.
    final row = find.byKey(const ValueKey('budget-item-category-picker'));
    await tester.ensureVisible(row);
    await tester.tap(row);
    await tester.pumpAndSettle();
    await tester.tap(
      find
          .descendant(
            of: find.byKey(const ValueKey('budget-item-category-sheet')),
            matching: find.text(text),
          )
          .last,
    );
    await tester.pumpAndSettle();
    return;
  }
  final dropdown = find.byWidgetPredicate(
    (widget) =>
        widget is DropdownButtonFormField<String> &&
        widget.decoration.labelText == label,
  );
  await tester.ensureVisible(dropdown);
  await tester.tap(dropdown);
  await tester.pumpAndSettle();
  await tester.tap(find.text(text).last);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'empty vault account/category/expense journey persists and updates dashboard',
    (tester) async {
      final h = Harness();
      await mount(tester, h);
      await account(tester, 'Everyday account', '1000.10');
      await category(tester);
      expect(h.restored.view.categoryGroups.single.name, 'Everyday');
      await tapText(tester, 'Planning');
      await tapText(tester, 'Allocate to Groceries');
      await enter(tester, 'amount', '250.25');
      await tapText(tester, 'Save');
      await tapText(tester, 'Spending');
      await tapText(tester, 'Add Manually');
      await enter(tester, 'amount', '12.34');
      await enter(tester, 'payee', 'Market');
      await tapText(tester, 'Save');
      expect(
        h.restored.view.transactions.single.amount,
        Money.parse('12.34', 'CAD'),
      );
      await goTo(tester, 'Home');
      expect(find.byKey(const ValueKey('total-Spent')), findsOneWidget);
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('total-Spent'))).data,
        r'$12',
      );
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('total-Remaining'))).data,
        r'$238',
      );
      // The RN summaries drop cents (budgetFormat.ts); the exact amounts are
      // the controller's.
      final totals = h.controller.summary('2026-11').totals;
      expect(totals.spent, Money.parse('12.34', 'CAD'));
      expect(totals.remaining, Money.parse('237.91', 'CAD'));
      expect(
        accountBalance(h.controller.view, h.controller.view.accounts.single.id),
        Money.parse('987.76', 'CAD'),
      );
      expect(
        tester
            .widget<Text>(
              find.byKey(
                ValueKey('balance-${h.controller.view.accounts.single.id}'),
              ),
            )
            .data,
        r'$988',
      );
      final persisted = monthSummary(h.restored.view, '2026-11');
      expect(
        persisted.totals.spent,
        h.controller.summary('2026-11').totals.spent,
      );
      expect(h.writes.length, 5);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'transfer moves balances, excludes totals; edit and confirmed delete persist',
    (tester) async {
      final h = Harness();
      await mount(tester, h);
      await account(tester, 'Chequing', '100.00');
      await account(tester, 'Savings', '20.00');
      await tapText(tester, 'Spending');
      await tapText(tester, 'Add Manually');
      await select(tester, 'Transaction type', 'Transfer');
      await enter(tester, 'amount', '10.05');
      await select(tester, 'Destination account', 'Savings');
      await tapText(tester, 'Save');
      final view = h.controller.view;
      expect(h.controller.summary('2026-11').totals.spent.minor, 0);
      expect(h.controller.summary('2026-11').totals.income.minor, 0);
      expect(
        accountBalance(
          view,
          view.accounts.firstWhere((a) => a.name == 'Chequing').id,
        ).minor,
        8995,
      );
      expect(
        accountBalance(
          view,
          view.accounts.firstWhere((a) => a.name == 'Savings').id,
        ).minor,
        3005,
      );
      await tester.tap(find.byTooltip('Edit transfer on 2026-11-01'));
      await tester.pumpAndSettle();
      await enter(tester, 'amount', '15.25');
      await tapText(tester, 'Save');
      expect(h.restored.view.transactions.single.amount.minor, 1525);
      await tester.tap(find.byTooltip('Edit transfer on 2026-11-01'));
      await tester.pumpAndSettle();
      await tapText(tester, 'Delete transaction');
      await tapText(tester, 'Cancel');
      expect(h.controller.view.transactions, hasLength(1));
      await tapText(tester, 'Delete transaction');
      await tapText(tester, 'Delete');
      expect(h.restored.view.transactions, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'pending and failed persistence never publishes; retry works on narrow screen',
    (tester) async {
      final h = Harness();
      await mount(tester, h, size: const Size(390, 844));
      await tapText(tester, 'Add account');
      await enter(tester, 'name', 'Cash');
      await enter(tester, 'amount', '1.001');
      await tapText(tester, 'Save');
      expect(find.textContaining('Enter an exact amount'), findsOneWidget);
      expect(h.writes, isEmpty);
      await enter(tester, 'amount', '10.01');
      h.pending = Completer<void>();
      h.fail = true;
      await tester.ensureVisible(find.text('Save'));
      await tester.tap(find.text('Save'));
      await tester.pump();
      expect(h.controller.saving, isTrue);
      expect(h.controller.view.accounts, isEmpty);
      // RN SheetHeader rightLoading (:145-146): the Save label is a spinner.
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('budget-editor-save')),
          matching: find.byType(CircularProgressIndicator),
        ),
        findsOneWidget,
      );
      h.pending!.complete();
      await tester.pumpAndSettle();
      expect(h.controller.view.accounts, isEmpty);
      expect(find.textContaining('Could not save'), findsOneWidget);
      h.fail = false;
      h.pending = null;
      await tapText(tester, 'Save');
      expect(h.restored.view.accounts.single.openingMinor, 1001);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'income can become transfer with cleared category and month-local totals',
    (tester) async {
      final h = Harness();
      await mount(tester, h);
      await account(tester, 'Chequing', '100');
      await account(tester, 'Savings', '0');
      await category(tester);
      await tapText(tester, 'Spending');
      await tapText(tester, 'Add Manually');
      await select(tester, 'Transaction type', 'Income');
      await enter(tester, 'amount', '20.01');
      await tapText(tester, 'Save');
      await goTo(tester, 'Home');
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('total-Income'))).data,
        r'$20',
      );
      expect(
        h.controller.summary('2026-11').totals.income,
        Money.parse('20.01', 'CAD'),
      );
      await tester.tap(find.byTooltip('Next month'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('total-Income'))).data,
        r'$0',
      );
      await tester.tap(find.byTooltip('Previous month'));
      await tester.pumpAndSettle();
      await tapText(tester, 'Spending');
      await tester.tap(find.byTooltip('Edit income on 2026-11-01'));
      await tester.pumpAndSettle();
      await select(tester, 'Transaction type', 'Transfer');
      await select(tester, 'Destination account', 'Savings');
      await tapText(tester, 'Save');
      final transaction = h.restored.view.transactions.single;
      expect(transaction.kind, 'transfer');
      expect(transaction.categoryId, isNull);
      expect(transaction.toAccountId, isNotNull);
      expect(h.controller.summary('2026-11').totals.income.minor, 0);
      expect(h.controller.summary('2026-11').totals.spent.minor, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'zero-decimal currency account defaults and amounts remain exact',
    (tester) async {
      final h = Harness();
      await h.controller.edit(
        entity: EntityKind.settings,
        id: 'settings',
        fields: {'name': 'Home', 'currency': 'JPY', 'monthStartDay': 1},
      );
      await mount(tester, h);
      await tapText(tester, 'Add account');
      expect(
        tester
            .widget<TextFormField>(find.byKey(const ValueKey('field-amount')))
            .controller!
            .text,
        '0',
      );
      await enter(tester, 'name', 'Cash');
      await tapText(tester, 'Save');
      expect(
        h.restored.view.accounts.single.openingBalance,
        const Money(0, currency: 'JPY'),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('month is shared across tabs and lock redacts open editor', (
    tester,
  ) async {
    final h = Harness();
    await mount(tester, h);
    await tester.tap(find.byTooltip('Next month'));
    await tester.pumpAndSettle();
    await tapText(tester, 'Spending');
    expect(find.text('December 2026'), findsOneWidget);
    await tapText(tester, 'Add Manually');
    // RN date picker row (BudgetItemFormScreen.tsx:1807-1825).
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('field-date')),
        matching: find.text('Tue, Dec 1, 2026'),
      ),
      findsOneWidget,
    );
    // The editor sheet covers the shell, so the lock arrives from outside
    // (the owner's onLock, as More → Sign out calls it).
    h.controller.lock();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('field-date')), findsNothing);
    expect(find.text('Budget locked'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('More → Wishes opens the wish board and Back returns to More', (
    tester,
  ) async {
    final h = Harness();
    await mount(tester, h);
    await goTo(tester, 'Wishes');
    expect(find.text('Dream a little'), findsOneWidget);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Dream a little'), findsNothing);
    expect(find.byKey(const ValueKey('more-tab-wishes')), findsOneWidget);
    await goTo(tester, 'Home');
    expect(find.text('Accounts'), findsWidgets);
  });

  testWidgets('Backup & restore entry appears only when wired and opens it', (
    tester,
  ) async {
    final plain = Harness();
    await mount(tester, plain);
    await tester.tap(find.byKey(const ValueKey('header-profile-button')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('budget-settings-backup-link')),
      findsNothing,
    );
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();

    final h = Harness();
    var opened = 0;
    await mount(
      tester,
      h,
      onBackup: (context) async {
        opened++;
      },
    );
    await openProfileRow(tester, 'budget-settings-backup-link');
    expect(opened, 1);
  });

  testWidgets('the gear opens Settings, whose rows open the planning page', (
    tester,
  ) async {
    final h = Harness();
    await mount(tester, h);
    await openSettingsRow(tester, 'budget-settings-sub-budgets-link');
    expect(find.byType(PlanningPage), findsOneWidget);
  });

  testWidgets(
    'Planning tab gear opens the same Settings screen, in RN row order',
    (tester) async {
      final h = Harness();
      await mount(tester, h);
      await tester.tap(tabFinder('Planning'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('budget-settings-button')));
      await tester.pumpAndSettle();

      final monthly = tester.getCenter(
        find.byKey(const ValueKey('budget-settings-monthly-caps-link')),
      );
      final transfer = tester.getCenter(
        find.byKey(const ValueKey('budget-settings-transfer-link')),
      );
      final subBudgets = tester.getCenter(
        find.byKey(const ValueKey('budget-settings-sub-budgets-link')),
      );
      expect(monthly.dy, lessThan(transfer.dy));
      expect(transfer.dy, lessThan(subBudgets.dy));
    },
  );

  testWidgets(
    'Budget Transfer has no screen yet: the row opens the not-ported page',
    (tester) async {
      final h = Harness();
      await mount(tester, h);
      await openSettingsRow(tester, 'budget-settings-transfer-link');
      expect(
        find.byKey(const ValueKey('not-ported-budget transfer')),
        findsOneWidget,
      );
    },
  );

  testWidgets('More → Long-term plan opens the planning page', (tester) async {
    final h = Harness();
    await mount(tester, h);
    await openMoreRow(tester, 'settings-row-budget-timeline');
    expect(find.byType(PlanningPage), findsOneWidget);
  });

  testWidgets('More → Appearance opens the RN theme toggles', (tester) async {
    final h = Harness();
    final appearance = AppearanceController(storage: MemoryAppearanceStorage());
    await mount(tester, h, appearance: appearance);
    await openMoreRow(tester, 'settings-row-appearance');
    expect(find.byKey(const ValueKey('appearance-screen')), findsOneWidget);
    expect(find.byKey(const ValueKey('not-ported-appearance')), findsNothing);
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('appearance-dark-mode')),
        matching: find.byType(Switch),
      ),
    );
    await tester.pumpAndSettle();
    expect(appearance.mode, SbThemeMode.dark);
  });

  testWidgets('More → Sign out calls onLock', (tester) async {
    final h = Harness();
    var locks = 0;
    await mount(
      tester,
      h,
      onLock: () {
        locks++;
        h.controller.lock();
      },
    );
    await signOutViaMore(tester);
    expect(locks, 1);
    expect(find.text('Budget locked'), findsOneWidget);
  });

  testWidgets('the floating tab bar names the five RN tabs and marks the '
      'current one', (tester) async {
    final h = Harness();
    await mount(tester, h);
    final handle = tester.ensureSemantics();
    for (final name in ['Home', 'Savings', 'Spending', 'Planning', 'More']) {
      expect(find.text(name), findsWidgets);
    }
    expect(
      tester.getSemantics(tabFinder('Home')),
      isSemantics(
        label: 'Home',
        isButton: true,
        isSelected: true,
        hasTapAction: true,
      ),
    );
    handle.dispose();
  });

  testWidgets('Savings tab opens the savings page and returns', (tester) async {
    final h = Harness();
    await mount(tester, h);
    await goTo(tester, 'Savings');
    expect(find.byType(SavingsPage), findsOneWidget);
    expect(find.byType(SbTabBar), findsOneWidget);
    await goTo(tester, 'Home');
    expect(find.byType(SavingsPage), findsNothing);
  });

  testWidgets('Spending FAB opens the add sheet with every add flow (U5)', (
    tester,
  ) async {
    final h = Harness();
    await mount(tester, h);
    await tester.tap(find.text('Spending').last);
    await tester.pumpAndSettle();
    expect(
      find.widgetWithText(OutlinedButton, 'Add transaction'),
      findsNothing,
    );
    await tester.tap(find.byKey(const ValueKey('budget-add-menu')));
    await tester.pumpAndSettle();
    for (final kind in ['transaction', 'account', 'category']) {
      expect(find.byKey(ValueKey('add-sheet-$kind')), findsOneWidget);
    }
    await tester.tap(find.byKey(const ValueKey('add-sheet-account')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('field-name')), findsOneWidget);
  });

  testWidgets('More → Pension opens the pension page', (tester) async {
    final h = Harness();
    await mount(tester, h);
    await goTo(tester, 'Pension');
    expect(find.byType(PensionPage), findsOneWidget);
  });

  testWidgets('Home follows RN: Left card, savings, trend, categories '
      '(AC-UI-PARITY-HOME)', (tester) async {
    final h = Harness();
    await mount(tester, h);
    await account(tester, 'Everyday account', '1000');
    await category(tester);
    await tapText(tester, 'Spending');
    await tapText(tester, 'Add Manually');
    await enter(tester, 'amount', '12.34');
    await enter(tester, 'payee', 'Market');
    await tapText(tester, 'Save');
    await goTo(tester, 'Home');
    double top(String text) => tester.getTopLeft(find.text(text).first).dy;
    expect(top('Committed'), lessThan(top('Savings summary')));
    expect(top('Savings summary'), lessThan(top('Cashflow trend')));
    expect(top('Cashflow trend'), lessThan(top('Spending by category')));
    expect(top('Spending by category'), lessThan(top('Accounts')));
    // No allocations or cap yet: the RN no-budget message, keys still there.
    expect(find.byKey(const ValueKey('home-no-budget')), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('total-Spent'))).data,
      r'$12',
    );
    expect(find.text('100% of spending'), findsOneWidget);
    // RN onCategoryPress: the row drills into that category's spending.
    await tapText(tester, 'Groceries');
    expect(find.byType(SpendingListPage), findsOneWidget);
    expect(find.textContaining('Market'), findsWidgets);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    // No savings income: the RN prompt; Add income opens the Savings tab.
    expect(
      find.text(
        'Add your income for November to see your savings for this month.',
      ),
      findsOneWidget,
    );
    await tapText(tester, 'Add income');
    expect(find.byType(SavingsPage), findsOneWidget);
  });

  // AC-UI-PARITY-MORE (U8): Face ID inline toggle, sign-out confirm dialog,
  // Profile section order.

  testWidgets(
    'More → Face ID row is an inline toggle, hidden until available',
    (tester) async {
      final auth = ScriptedAuthenticator()..available = false;
      final lock = BiometricLockController(
        authenticator: auth,
        store: BiometricLockStore(MemoryBiometricLockStorage()),
      );
      final h = Harness();
      await mount(tester, h, biometricLock: lock);
      await tester.tap(tabFinder('More'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('settings-row-biometric')),
        findsNothing,
      );

      auth.available = true;
      await lock.probe();
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('settings-row-biometric')),
        findsOneWidget,
      );
      expect(find.text('Enable for faster login'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('settings-toggle-biometric')));
      await tester.pumpAndSettle();
      expect(find.text('Enabled for quick sign in'), findsOneWidget);
      // Still on the More tab: the toggle acts in place, never navigates.
      expect(find.byKey(const ValueKey('settings-screen')), findsOneWidget);
    },
  );

  testWidgets(
    'More → Sign out asks "Are you sure?"; Cancel keeps the session',
    (tester) async {
      final h = Harness();
      var locks = 0;
      await mount(tester, h, onLock: () => locks++);
      await openMoreRow(tester, 'settings-row-sign-out');
      expect(find.text('Sign out'), findsWidgets);
      expect(find.text('Are you sure you want to sign out?'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('sign-out-confirm-cancel')));
      await tester.pumpAndSettle();
      expect(locks, 0);
      expect(find.byKey(const ValueKey('settings-screen')), findsOneWidget);

      await signOutViaMore(tester);
      expect(locks, 1);
    },
  );

  testWidgets('Profile also confirms sign out before calling onLock', (
    tester,
  ) async {
    final h = Harness();
    var locks = 0;
    await mount(tester, h, onLock: () => locks++);
    await openProfileRow(tester, 'profile-sign-out');
    expect(find.text('Are you sure you want to sign out?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('sign-out-confirm-ok')));
    await tester.pumpAndSettle();
    expect(locks, 1);
  });

  testWidgets(
    'Profile follows RN section order: sync & sharing, sign out, danger zone',
    (tester) async {
      final h = Harness();
      await mount(tester, h, onBackup: (context) async {});
      await tester.tap(find.byKey(const ValueKey('header-profile-button')));
      await tester.pumpAndSettle();
      double top(Key key) => tester.getTopLeft(find.byKey(key)).dy;
      final sync = top(const ValueKey('budget-settings-backup-link'));
      final export = top(const ValueKey('budget-settings-export-link'));
      final signOut = top(const ValueKey('profile-sign-out'));
      expect(sync, lessThan(export));
      expect(export, lessThan(signOut));
    },
  );
}
