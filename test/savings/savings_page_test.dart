import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/domain/budget_controller.dart';
import 'package:symply_budget_flutter/savings/savings_actions.dart';
import 'package:symply_budget_flutter/savings/savings_page.dart';
import 'package:symply_budget_flutter/ui_kit/ui_kit.dart';

String _id(int v) => '00000000-0000-4000-8000-${v.toString().padLeft(12, '0')}';

BudgetController _controller() {
  var n = 10;
  var ms = 0;
  return BudgetController(
    state: BudgetState.fold([]),
    deviceId: _id(1),
    memberId: _id(2),
    persist: (_) async {},
    now: () => DateTime.utc(2026, 6, 15, 0, 0, 0, ms += 10),
    nextId: () => _id(n++),
  );
}

Future<void> _mount(WidgetTester tester, BudgetController c) async {
  tester.view.physicalSize = const Size(900, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(c.dispose);
  await tester.pumpWidget(MaterialApp(home: SavingsPage(controller: c)));
  await tester.pumpAndSettle();
}

Future<void> _enter(WidgetTester tester, String field, String value) async {
  await tester.enterText(find.byKey(ValueKey('field-$field')), value);
  await tester.pump();
}

Future<void> _tapKey(WidgetTester tester, String key) async {
  await tester.ensureVisible(find.byKey(ValueKey(key)));
  await tester.tap(find.byKey(ValueKey(key)));
  await tester.pumpAndSettle();
}

String _text(WidgetTester tester, String key) =>
    tester.widget<Text>(find.byKey(ValueKey(key))).data!;

String _cad(int minor) => formatMinor(minor, 'CAD');

/// RN budgetFormat.ts: whole units, sign before the symbol.
String _rn(int minor) => formatMinor(minor, 'CAD', displayCurrency: 'CAD');

Future<void> _expense(BudgetController c, int minor) async {
  await c.addAccount('Chequing', const Money(0));
  final group = c.newId();
  await c.edit(
    entity: EntityKind.categoryGroup,
    id: group,
    fields: {'name': 'Living', 'order': 0},
  );
  final cat = c.newId();
  await c.edit(
    entity: EntityKind.category,
    id: cat,
    fields: {'groupId': group, 'name': 'Food', 'order': 0, 'archived': false},
  );
  await c.addTransaction(
    kind: 'expense',
    amount: Money(minor),
    accountId: c.view.accounts.single.id,
    date: '2026-06-03',
    categoryId: cat,
  );
}

Finder _key(String k) => find.byKey(ValueKey(k));

Future<void> _tab(WidgetTester tester, String tab) async {
  await tester.tap(_key('savings-tab-$tab'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('income, monthly payments and overview agree with the ledger', (
    tester,
  ) async {
    final c = _controller();
    await _expense(c, 12345);
    await _mount(tester, c);
    expect(_text(tester, 'savings-period-label'), 'June 2026');
    // RN money: whole units; the exact amount is the ledger's.
    expect(_text(tester, 'savings-overview-spendings'), r'$123');
    expect(c.summary('2026-06').totals.spent.minor, 12345);

    await _tab(tester, 'income');
    await _tapKey(tester, 'savings-add-income');
    await _enter(tester, 'amount', '0');
    await _tapKey(tester, 'savings-save');
    expect(find.textContaining('not_positive'), findsOneWidget);
    await _enter(tester, 'amount', '3,000.50');
    await _enter(tester, 'date', '2026-06-01');
    await _tapKey(tester, 'savings-save');
    expect(c.savings.income.single.amount, 300050);
    expect(_text(tester, 'savings-income-total'), r'$3,001');

    // RN: Monthly payments open from the Overview Spending card row.
    await _tab(tester, 'overview');
    await _tapKey(tester, 'savings-overview-monthly-payments-open');
    await _tapKey(tester, 'savings-add-recurring');
    await _enter(tester, 'label', 'Rent');
    await _enter(tester, 'amount', '1500');
    await _enter(tester, 'day', '31');
    await _tapKey(tester, 'savings-save');
    expect(_text(tester, 'savings-recurring-total'), _cad(150000));
    expect(find.text('Housing'), findsWidgets);
    await _tapKey(tester, 'savings-apply-recurring');
    expect(find.text('Applied 1, already there 0'), findsOneWidget);
    expect(c.savings.spending.single.date, '2026-06-30');
    await tester.pageBack();
    await tester.pumpAndSettle();

    final o = c.savingsOverviewFor(2026, 6);
    expect(o.netSavings, 300050 - 150000 - 12345);
    expect(_text(tester, 'savings-overview-net'), _rn(o.netSavings));
    expect(_text(tester, 'savings-overview-monthly-payments'), r'$1,500');
    expect(_text(tester, 'savings-overview-ytd'), _rn(o.ytdNet));

    await _tab(tester, 'projection');
    expect(_text(tester, 'savings-period-label'), '2026');
    final p = c.savingsProjectionFor(2026);
    expect(
      _text(tester, 'savings-projection-year-end'),
      _rn(p.projectedYearEnd),
    );
    await _tapKey(tester, 'savings-scenario-select-pessimistic');
    await tester.drag(_key('savings-list'), const Offset(0, 3000));
    await tester.pumpAndSettle();
    expect(
      _text(tester, 'savings-projection-year-end'),
      _rn(
        c
            .savingsProjectionFor(2026, scenario: Scenario.pessimistic)
            .projectedYearEnd,
      ),
    );
    await _tapKey(tester, 'savings-projection-month-8');
    await _enter(tester, 'target', '250');
    expect(find.text('August 2026'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('projection-target-save')));
    await tester.pumpAndSettle();
    expect(c.savings.targets, {'2026-08': 25000});
  });

  testWidgets('RN FilterTabs pill, no action row under the tabs', (
    tester,
  ) async {
    final c = _controller();
    await _mount(tester, c);
    expect(find.byType(SegmentedButton<Object>), findsNothing);
    expect(_key('savings-tabs'), findsOneWidget);
    for (final t in ['overview', 'income', 'projection', 'goals']) {
      expect(_key('savings-tab-$t'), findsOneWidget);
    }
    for (final tip in ['Monthly payments', 'History', 'Import']) {
      expect(find.byTooltip(tip), findsNothing);
    }
  });

  testWidgets('overview: RN cards with data, and the empty income line', (
    tester,
  ) async {
    final c = _controller();
    await _mount(tester, c);
    expect(find.text('No income recorded this month.'), findsOneWidget);
    expect(_text(tester, 'savings-overview-net'), r'$0');
    expect(find.text('Total savings trend'), findsOneWidget);
    expect(_key('savings-overview-goals'), findsNothing);

    await c.addSavingsIncome(
      sourceType: 'payroll',
      label: 'Pay',
      amount: const Money(982249),
      date: '2026-06-01',
    );
    await c.addSavingsIncome(
      sourceType: 'rrsp_matching',
      label: 'Match',
      amount: const Money(77700),
      date: '2026-06-01',
    );
    await tester.pumpAndSettle();
    expect(_text(tester, 'savings-overview-income-total'), r'$10,599');
    expect(find.text('Payroll'), findsOneWidget);
    expect(find.text(r'$9,822'), findsNWidgets(3)); // source, cash flows
    expect(find.text('Excluded from cash flow'), findsOneWidget);
    expect(_text(tester, 'savings-overview-cash-flow'), r'$9,822');
    expect(find.text('in Spending'), findsOneWidget);
    expect(
      tester.getTopLeft(_key('savings-overview-hero')).dy,
      lessThan(tester.getTopLeft(_key('savings-overview-income')).dy),
    );
    expect(
      tester.getTopLeft(_key('savings-overview-spending')).dy,
      lessThan(tester.getTopLeft(_key('savings-overview-trend')).dy),
    );
  });

  testWidgets('income: RN CTA row, total row, rows; empty month', (
    tester,
  ) async {
    final c = _controller();
    await _mount(tester, c);
    await _tab(tester, 'income');
    expect(_key('savings-income-empty'), findsOneWidget);
    expect(_key('savings-income-total'), findsNothing);
    for (final k in [
      'savings-add-income',
      'savings-apply-templates',
      'savings-income-ai-import',
    ]) {
      expect(_key(k), findsOneWidget);
    }
    await c.addSavingsIncome(
      sourceType: 'rental',
      label: 'Rent income',
      amount: const Money(275000),
      date: '2026-06-01',
    );
    await tester.pumpAndSettle();
    final e = c.savings.income.single;
    expect(_text(tester, 'savings-income-total'), r'$2,750');
    expect(_text(tester, 'savings-income-amount-${e.id}'), r'$2,750');
    expect(find.text('Rental · Jun 1'), findsOneWidget);
    expect(_key('savings-income-empty'), findsNothing);

    // Import (AI) opens the import in the income scope (RN scope: income).
    await _tapKey(tester, 'savings-income-ai-import');
    expect(find.text('Import savings'), findsOneWidget);
    expect(
      tester
          .widget<DropdownButton<SavingsImportScope>>(
            find.byType(DropdownButton<SavingsImportScope>),
          )
          .value,
      SavingsImportScope.income,
    );
  });

  testWidgets('projection: hero bridge, scenarios, range, chart, month rows', (
    tester,
  ) async {
    final c = _controller();
    await c.addSavingsIncome(
      sourceType: 'payroll',
      label: 'Pay',
      amount: const Money(700000),
      date: '2026-03-01',
    );
    await c.setSavingsTargets(2026, [3], const Money(500000));
    await _mount(tester, c);
    await _tab(tester, 'projection');
    final p = c.savingsProjectionFor(2026);
    expect(_text(tester, 'savings-projection-to-date'), _rn(p.actualToDate));
    expect(p.actualToDate, 700000);
    expect(find.textContaining('Estimated total at end of 2026'), findsOne);
    expect(find.text('Savings forecast · scenarios'), findsOneWidget);
    for (final s in Scenario.values) {
      expect(_key('savings-scenario-select-${s.name}'), findsOneWidget);
    }
    expect(find.text('Forecast range'), findsOneWidget);
    expect(_key('savings-projection-chart'), findsOneWidget);
    expect(find.text('2026 month by month'), findsOneWidget);
    await tester.ensureVisible(_key('savings-projection-month-3'));
    expect(
      _text(tester, 'savings-projection-month-caption-3'),
      r'Saved · 140% of $5,000 goal',
    );
    expect(_text(tester, 'savings-projection-amount-3'), r'$7,000');
    expect(find.textContaining('You hit your goal in 1 of 1 month'), findsOne);
  });

  testWidgets('goal lifecycle', (tester) async {
    final c = _controller();
    await _mount(tester, c);
    await _tab(tester, 'goals');
    expect(find.text('Savings goals'), findsOneWidget);
    expect(find.text('No savings goals yet'), findsOneWidget);
    await _tapKey(tester, 'savings-add-goal');
    await _enter(tester, 'name', 'Trip');
    await _enter(tester, 'target', '1200');
    await _enter(tester, 'current', '200');
    await _enter(tester, 'target-date', '2026-11-30');
    await _tapKey(tester, 'savings-save');
    final goal = c.savings.goals.single;
    expect(goal.paceCents, 20000);
    expect(find.text(r'Set aside $200/mo to stay on track'), findsOneWidget);
    final amount = tester.widget<RichText>(
      find.descendant(
        of: _key('savings-goal-amount-${goal.id}'),
        matching: find.byType(RichText),
      ),
    );
    expect(amount.text.toPlainText(), r'$200 of $1,200');
    expect(find.text('Custom goal'), findsOneWidget);
    await tester.tap(find.byTooltip('Goal actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Mark achieved'));
    await tester.pumpAndSettle();
    expect(c.savings.goals.single.status, SavingsGoalStatus.achieved);
    expect(find.text('Fully funded'), findsOneWidget);
    await _tab(tester, 'overview');
    expect(find.text('Goals'), findsOneWidget); // the tab label only
  });

  testWidgets('import is a draft until confirmed', (tester) async {
    final c = _controller();
    await _mount(tester, c);
    await _tab(tester, 'income');
    await _tapKey(tester, 'savings-income-ai-import');
    await tester.tap(find.byType(DropdownButton<SavingsImportScope>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Everything').last);
    await tester.pumpAndSettle();
    await _enter(
      tester,
      'import-text',
      'Payroll deposit 2500.00\nRent 1800\nCoffee 4.50',
    );
    await _tapKey(tester, 'savings-import-analyze');
    expect(find.text('Coffee'), findsOneWidget);
    expect(c.operations, isEmpty);
    await _tapKey(tester, 'savings-import-row-s0');
    await _tapKey(tester, 'savings-import-confirm');
    expect(c.savings.income.single.amount, 250000);
    expect(c.savings.recurring.single.label, 'Rent');
    expect(c.savings.spending, isEmpty);
    expect(find.byType(SavingsPage), findsOneWidget);

    await _tapKey(tester, 'savings-income-ai-import');
    await _enter(tester, 'import-text', 'Payroll deposit 100.00');
    await _tapKey(tester, 'savings-import-analyze');
    final before = c.operations.length;
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(c.operations.length, before);
  });

  testWidgets('history shows the year grid', (tester) async {
    final c = _controller();
    await _expense(c, 5000);
    await c.addSavingsIncome(
      sourceType: 'payroll',
      label: 'Pay',
      amount: const Money(100000),
      date: '2026-06-01',
    );
    addTearDown(c.dispose);
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    // RN: Previous years opens from More → Insights, not from Savings.
    await tester.pumpWidget(
      MaterialApp(home: SavingsHistoryPage(controller: c, year: 2026)),
    );
    await tester.pumpAndSettle();
    final h = yearHistory(c.savings, 2026);
    expect(_text(tester, 'savings-history-total-net'), _cad(h.totals.net));
    expect(h.totals.net, 95000);
    expect(_text(tester, 'savings-history-delta'), _cad(95000));
  });

  testWidgets('Spending → Monthly: RN monthly payments section', (
    tester,
  ) async {
    final c = _controller();
    addTearDown(c.dispose);
    Future<void> pump() async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MonthlyPaymentsSection(controller: c, year: 2026, month: 6),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await pump();
    expect(find.text('Monthly payments · June 2026'), findsOneWidget);
    expect(_text(tester, 'savings-monthly-total'), r'$0');
    expect(find.text('No monthly payments in June 2026.'), findsOneWidget);
    await c.addRecurringPayment(
      label: 'Rent',
      amount: const Money(180050),
      dayOfMonth: 1,
    );
    await pump();
    expect(_text(tester, 'savings-monthly-total'), r'$1,801');
    expect(recurringPayments(c.savings, year: 2026, month: 6).total, 180050);
    expect(find.text('Rent'), findsOneWidget);
    expect(_key('monthly-payments-empty'), findsNothing);
    await _tapKey(tester, 'monthly-payments-manage');
    expect(_key('savings-recurring-total'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await _tapKey(tester, 'monthly-payments-import');
    expect(
      tester
          .widget<DropdownButton<SavingsImportScope>>(
            find.byType(DropdownButton<SavingsImportScope>),
          )
          .value,
      SavingsImportScope.recurring,
    );
  });
}
