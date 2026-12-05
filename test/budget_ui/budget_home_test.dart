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
        onLock: h.controller.lock,
        onBackup: onBackup,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> tapText(WidgetTester tester, String text) async {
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
      await tapText(tester, 'Add transaction');
      await enter(tester, 'amount', '12.34');
      await enter(tester, 'payee', 'Market');
      await tapText(tester, 'Save');
      expect(
        h.restored.view.transactions.single.amount,
        Money.parse('12.34', 'CAD'),
      );
      await tapText(tester, 'Dashboard');
      expect(find.byKey(const ValueKey('total-Spent')), findsOneWidget);
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('total-Spent'))).data,
        'CAD 12.34',
      );
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('total-Remaining'))).data,
        'CAD 237.91',
      );
      expect(
        tester
            .widget<Text>(
              find.byKey(
                ValueKey('balance-${h.controller.view.accounts.single.id}'),
              ),
            )
            .data,
        'CAD 987.76',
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
      await tapText(tester, 'Add transaction');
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
      expect(find.text('Saving…'), findsOneWidget);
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
      await tapText(tester, 'Add transaction');
      await select(tester, 'Transaction type', 'Income');
      await enter(tester, 'amount', '20.01');
      await tapText(tester, 'Save');
      await tapText(tester, 'Dashboard');
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('total-Income'))).data,
        'CAD 20.01',
      );
      await tester.tap(find.byTooltip('Next month'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('total-Income'))).data,
        'CAD 0.00',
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
    await tapText(tester, 'Add transaction');
    expect(
      tester
          .widget<TextFormField>(find.byKey(const ValueKey('field-date')))
          .controller!
          .text,
      '2026-12-01',
    );
    await tester.tap(find.byTooltip('Sign out').last);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('field-date')), findsNothing);
    expect(find.text('Budget locked'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Wishes tab opens the wish board and returns to dashboard', (
    tester,
  ) async {
    final h = Harness();
    await mount(tester, h);
    await tester.tap(find.text('Wishes'));
    await tester.pumpAndSettle();
    expect(find.text('Dream a little'), findsOneWidget);
    expect(find.byType(NavigationBar), findsOneWidget);
    await tester.tap(find.text('Dashboard'));
    await tester.pumpAndSettle();
    expect(find.text('Dream a little'), findsNothing);
    expect(find.text('Accounts'), findsWidgets);
  });

  testWidgets('Backup & restore entry appears only when wired and opens it', (
    tester,
  ) async {
    final plain = Harness();
    await mount(tester, plain);
    expect(find.byTooltip('Backup & restore'), findsNothing);

    final h = Harness();
    var opened = 0;
    await mount(
      tester,
      h,
      onBackup: (context) async {
        opened++;
      },
    );
    await tester.tap(find.byTooltip('Backup & restore'));
    await tester.pumpAndSettle();
    expect(opened, 1);
  });

  testWidgets('Planning tools opens the planning page', (tester) async {
    final h = Harness();
    await mount(tester, h);
    await tester.tap(find.byTooltip('Planning tools'));
    await tester.pumpAndSettle();
    expect(find.byType(PlanningPage), findsOneWidget);
  });

  testWidgets('Savings tab opens the savings page and returns', (tester) async {
    final h = Harness();
    await mount(tester, h);
    await tester.tap(find.text('Savings').last);
    await tester.pumpAndSettle();
    expect(find.byType(SavingsPage), findsOneWidget);
    expect(find.byType(NavigationBar), findsOneWidget);
    await tester.tap(find.text('Dashboard').last);
    await tester.pumpAndSettle();
    expect(find.byType(SavingsPage), findsNothing);
  });

  testWidgets('Filter & select opens the spending list', (tester) async {
    final h = Harness();
    await mount(tester, h);
    await tester.tap(find.text('Spending').last);
    await tester.pumpAndSettle();
    await tapText(tester, 'Filter & select');
    expect(find.byType(SpendingListPage), findsOneWidget);
  });

  testWidgets('Pension tab opens the pension page', (tester) async {
    final h = Harness();
    await mount(tester, h);
    await tester.tap(find.text('Pension').last);
    await tester.pumpAndSettle();
    expect(find.byType(PensionPage), findsOneWidget);
    expect(find.byType(NavigationBar), findsOneWidget);
  });
}
