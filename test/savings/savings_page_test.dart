import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/domain/budget_controller.dart';
import 'package:symply_budget_flutter/savings/savings_actions.dart';
import 'package:symply_budget_flutter/savings/savings_page.dart';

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

String _cad(int minor) => Money(minor).toString();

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

void main() {
  testWidgets('income, monthly payments and overview agree with the ledger', (
    tester,
  ) async {
    final c = _controller();
    await _expense(c, 12345);
    await _mount(tester, c);
    expect(_text(tester, 'savings-period-label'), 'June 2026');
    expect(_text(tester, 'savings-overview-spendings'), _cad(12345));
    expect(
      _text(tester, 'savings-overview-spendings'),
      c.summary('2026-06').totals.spent.toString(),
    );

    await tester.tap(find.byKey(const ValueKey('savings-tab-income')));
    await tester.pumpAndSettle();
    await _tapKey(tester, 'savings-add-income');
    await _enter(tester, 'amount', '0');
    await _tapKey(tester, 'savings-save');
    expect(find.textContaining('not_positive'), findsOneWidget);
    await _enter(tester, 'amount', '3,000.50');
    await _enter(tester, 'date', '2026-06-01');
    await _tapKey(tester, 'savings-save');
    expect(find.text('Payroll'), findsWidgets);
    expect(c.savings.income.single.amount, 300050);

    await tester.tap(find.byKey(const ValueKey('savings-tab-overview')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Monthly payments'));
    await tester.pumpAndSettle();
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
    expect(_text(tester, 'savings-overview-net'), _cad(o.netSavings));
    expect(_text(tester, 'savings-overview-monthly-payments'), _cad(150000));
    expect(_text(tester, 'savings-overview-ytd'), _cad(o.ytdNet));

    await tester.tap(find.byKey(const ValueKey('savings-tab-projection')));
    await tester.pumpAndSettle();
    expect(_text(tester, 'savings-period-label'), '2026');
    final p = c.savingsProjectionFor(2026);
    expect(
      _text(tester, 'savings-projection-year-end'),
      _cad(p.projectedYearEnd),
    );
    await tester.tap(
      find.byKey(const ValueKey('savings-scenario-select-pessimistic')),
    );
    await tester.pumpAndSettle();
    expect(
      _text(tester, 'savings-projection-year-end'),
      _cad(
        c
            .savingsProjectionFor(2026, scenario: Scenario.pessimistic)
            .projectedYearEnd,
      ),
    );
    await _tapKey(tester, 'savings-projection-month-8');
    await _enter(tester, 'target', '250');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(c.savings.targets, {'2026-08': 25000});
  });

  testWidgets('goal lifecycle', (tester) async {
    final c = _controller();
    await _mount(tester, c);
    await tester.tap(find.byKey(const ValueKey('savings-tab-goals')));
    await tester.pumpAndSettle();
    expect(find.text('No savings goals yet.'), findsOneWidget);
    await _tapKey(tester, 'savings-add-goal');
    await _enter(tester, 'name', 'Trip');
    await _enter(tester, 'target', '1200');
    await _enter(tester, 'current', '200');
    await _enter(tester, 'target-date', '2026-11-30');
    await _tapKey(tester, 'savings-save');
    final goal = c.savings.goals.single;
    expect(goal.paceCents, 20000);
    expect(find.textContaining('to stay on pace'), findsOneWidget);
    await tester.tap(find.byTooltip('Goal actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Mark achieved'));
    await tester.pumpAndSettle();
    expect(c.savings.goals.single.status, SavingsGoalStatus.achieved);
    await tester.tap(find.byKey(const ValueKey('savings-tab-overview')));
    await tester.pumpAndSettle();
    expect(find.text('Goals'), findsOneWidget); // the tab label only
  });

  testWidgets('import is a draft until confirmed', (tester) async {
    final c = _controller();
    await _mount(tester, c);
    await tester.tap(find.byTooltip('Import'));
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

    await tester.tap(find.byTooltip('Import'));
    await tester.pumpAndSettle();
    await _enter(tester, 'import-text', 'Coffee 4.50');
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
    await _mount(tester, c);
    await tester.tap(find.byTooltip('History'));
    await tester.pumpAndSettle();
    final h = yearHistory(c.savings, 2026);
    expect(_text(tester, 'savings-history-total-net'), _cad(h.totals.net));
    expect(h.totals.net, 95000);
    expect(_text(tester, 'savings-history-delta'), _cad(95000));
  });
}
