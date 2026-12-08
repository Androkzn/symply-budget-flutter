// AC-PLAN-01 widget layer: the planning view renders the same totals as the
// dashboard and writes caps, sub-budgets and planned items through the log.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:symply_budget_flutter/budget_ui/budget_home.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/domain/budget_controller.dart';
import 'package:symply_budget_flutter/planning/planning_actions.dart';
import 'package:symply_budget_flutter/planning/planning_page.dart';
import 'package:symply_budget_flutter/ui_kit/format.dart';

String _id(int v) => '00000000-0000-4000-8000-${v.toString().padLeft(12, '0')}';

BudgetController _controller() {
  var n = 10;
  var ms = 0;
  return BudgetController(
    state: BudgetState.fold([]),
    deviceId: _id(1),
    memberId: _id(2),
    persist: (_) async {},
    now: () => DateTime.utc(2026, 7, 3, 0, 0, 0, ms += 10),
    nextId: () => _id(n++),
  );
}

Future<Map<String, String>> _seed(BudgetController c) async {
  await c.addAccount('Main', const Money(100000));
  final group = c.newId();
  await c.edit(
    entity: EntityKind.categoryGroup,
    id: group,
    fields: {'name': 'Everyday', 'order': 0},
  );
  final ids = <String, String>{};
  for (final (i, name) in ['Groceries', 'Utilities'].indexed) {
    final id = c.newId();
    await c.edit(
      entity: EntityKind.category,
      id: id,
      fields: {'groupId': group, 'name': name, 'order': i, 'archived': false},
    );
    ids[name] = id;
  }
  await c.addTransaction(
    kind: 'expense',
    amount: const Money(4500),
    accountId: c.view.accounts.single.id,
    date: '2026-07-02',
    categoryId: ids['Groceries'],
  );
  await c.edit(
    entity: EntityKind.monthBudget,
    id: monthBudgetId(ids['Groceries']!, '2026-07'),
    fields: {'amount': const Money(20000).toJson()},
  );
  return ids;
}

Future<void> _mount(WidgetTester tester, Widget home) async {
  tester.view.physicalSize = const Size(1000, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(MaterialApp(home: home));
  await tester.pumpAndSettle();
}

String? _text(WidgetTester tester, String key) =>
    tester.widget<Text>(find.byKey(ValueKey(key))).data;

Future<void> _tab(WidgetTester tester, String name) async {
  await tester.tap(
    find.descendant(of: find.byType(TabBar), matching: find.text(name)),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('overview equals the dashboard totals for the month', (
    tester,
  ) async {
    final c = _controller();
    addTearDown(c.dispose);
    await _seed(c);
    await c.setMonthCap('2026-07', const Money(50000));
    await _mount(tester, BudgetHome(controller: c, onLock: c.lock));
    final dashboard = {
      for (final k in ['Spent', 'Budgeted', 'Remaining', 'Income'])
        k: _text(tester, 'total-$k'),
    };
    // Home shows RN whole units (U3); the planning page still shows cents
    // until its screen packet. Both render the same month summary.
    final totals = c.summary('2026-07').totals;
    await _mount(tester, PlanningPage(controller: c));
    expect(_text(tester, 'planning-month'), 'July 2026');
    expect(dashboard['Spent'], formatMoney(totals.spent));
    // RN BudgetDashboardView: with a cap set, Home "Budget" is the cap
    // (plannedBudget) and "Remaining" is cap − spent, as on Planning (U4).
    expect(dashboard['Budgeted'], formatMoney(const Money(50000)));
    expect(dashboard['Remaining'], formatMoney(const Money(45500)));
    expect(dashboard['Income'], formatMoney(totals.income));
    expect(_text(tester, 'plan-Spent'), formatMoney(totals.spent));
    expect(_text(tester, 'plan-Budgeted'), formatMoney(totals.budgeted));
    expect(_text(tester, 'plan-Income'), formatMoney(totals.income));
    expect(_text(tester, 'plan-Spent'), formatMoney(const Money(4500)));
    expect(_text(tester, 'plan-Cap'), formatMoney(const Money(50000)));
    expect(_text(tester, 'plan-Remaining'), formatMoney(const Money(45500)));
    await tester.tap(find.byTooltip('Next month'));
    await tester.pumpAndSettle();
    expect(_text(tester, 'plan-Cap'), 'Not set');
    expect(_text(tester, 'plan-Spent'), formatMoney(const Money(0)));
  });

  testWidgets('year caps: save one month, apply to the rest of the year', (
    tester,
  ) async {
    final c = _controller();
    addTearDown(c.dispose);
    await _seed(c);
    await _mount(tester, PlanningPage(controller: c));
    await _tab(tester, 'Year');
    expect(_text(tester, 'year-summary'), '0 of 12 months set');
    await tester.enterText(find.byKey(const ValueKey('field-cap-10')), 'x');
    await tester.pump();
    await tester.tap(find.text('Save 1 month'));
    await tester.pumpAndSettle();
    expect(
      find.text('Please enter a valid monthly budget for October.'),
      findsOneWidget,
    );
    expect(yearPlan(c.view, 2026).setCount, 0);
    await tester.enterText(find.byKey(const ValueKey('field-cap-10')), '1000');
    await tester.pump();
    await tester.tap(find.text('Save 1 month'));
    await tester.pumpAndSettle();
    expect(find.text('Apply this budget?'), findsOneWidget);
    await tester.tap(find.text('Same for rest of year'));
    await tester.pumpAndSettle();
    expect(
      _text(tester, 'year-summary'),
      '3 of 12 months set · ${formatMoney(const Money(300000))} planned for 2026',
    );
    expect(
      _text(tester, 'year-spent'),
      'Spent in 2026: ${formatMoney(const Money(4500))}',
    );
    expect(monthCap(c.view, '2026-12'), const Money(100000));
  });

  testWidgets('year setup page prefills later months and skips blanks', (
    tester,
  ) async {
    final c = _controller();
    addTearDown(c.dispose);
    await _seed(c);
    await _mount(
      tester,
      YearSetupPage(
        controller: c,
        year: 2026,
        fromMonth: 9,
        plannedBudget: const Money(25000),
      ),
    );
    expect(find.byKey(const ValueKey('field-setup-9')), findsNothing);
    await tester.enterText(find.byKey(const ValueKey('field-setup-11')), '');
    await tester.enterText(find.byKey(const ValueKey('field-setup-12')), '300');
    await tester.tap(find.text('Save all'));
    await tester.pumpAndSettle();
    expect(
      [for (final m in yearPlan(c.view, 2026).months.skip(8)) m.cap?.minor],
      [null, 25000, null, 30000],
    );
  });

  testWidgets('sub-budget add, totals and over-allocation', (tester) async {
    final c = _controller();
    addTearDown(c.dispose);
    final ids = await _seed(c);
    await c.setMonthCap('2026-07', const Money(10000));
    await _mount(tester, PlanningPage(controller: c));
    await _tab(tester, 'Sub-budgets');
    await tester.tap(find.text('Add sub-budget'));
    await tester.pumpAndSettle();
    // RN editor sheet: CATEGORY picker → "Select category" modal.
    await tester.tap(
      find.byKey(const ValueKey('budget-sub-budget-category-picker')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Select category'), findsWidgets);
    await tester.tap(find.text('Groceries').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('sub-limit-percent')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('field-sub-value')),
      '150',
    );
    await tester.tap(find.byKey(const ValueKey('budget-sub-budget-save')));
    await tester.pumpAndSettle();
    expect(
      find.text('A percent sub-budget must be between 0 and 100%.'),
      findsOneWidget,
    );
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('field-sub-value')),
      '12.5',
    );
    await tester.tap(find.byKey(const ValueKey('budget-sub-budget-save')));
    await tester.pumpAndSettle();
    final row = subBudgetRows(c.view, 2026).single;
    expect(row.categoryId, ids['Groceries']);
    expect(row.percentBps, 1250);
    expect(row.month, isNull);
    expect(
      _text(tester, 'sub-totals'),
      'Caps ${formatMoney(const Money(1250))} · Monthly cap '
      '${formatMoney(const Money(10000))}',
    );
    expect(
      find.textContaining(
        'Spent ${formatMoney(const Money(4500))} of '
        '${formatMoney(const Money(1250))}',
      ),
      findsOneWidget,
    );
    await c.upsertSubBudget(
      categoryId: ids['Utilities']!,
      year: 2026,
      month: 7,
      limitType: 'amount',
      amount: const Money(9000),
    );
    await tester.pumpAndSettle();
    expect(
      find.text(
        'Sub-budgets exceed the monthly cap by '
        '${formatMoney(const Money(250))}',
      ),
      findsOneWidget,
    );
  });

  testWidgets('planned item form adds to timeline and all-planned explorer', (
    tester,
  ) async {
    final c = _controller();
    addTearDown(c.dispose);
    await _seed(c);
    await _mount(tester, PlanningPage(controller: c));
    await _tab(tester, 'Timeline');
    await tester.tap(find.text('Add planned spending'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Add a name'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('field-title')), 'Desk');
    await tester.enterText(find.byKey(const ValueKey('field-min')), '300');
    await tester.enterText(find.byKey(const ValueKey('field-max')), '450');
    await tester.enterText(
      find.byKey(const ValueKey('field-date')),
      '2026-07-20',
    );
    await tester.tap(find.text('High'));
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    final item = plannedItems(c.view).single;
    expect(item.priority, 'high');
    expect(item.estimatedMax, const Money(45000));
    expect(
      _text(tester, 'timeline-planned'),
      '${formatMoney(const Money(30000))} – ${formatMoney(const Money(45000))}',
    );
    expect(_text(tester, 'timeline-spent'), formatMoney(const Money(4500)));
    await _tab(tester, 'All planned');
    expect(_text(tester, 'all-total'), formatMoney(const Money(37500)));
    expect(_text(tester, 'all-count'), '1');
    await tester.enterText(find.byKey(const ValueKey('field-search')), 'chair');
    await tester.pumpAndSettle();
    expect(_text(tester, 'all-count'), '0');
    await _tab(tester, 'Overview');
    expect(_text(tester, 'plan-Committed'), formatMoney(const Money(45000)));
  });
}
