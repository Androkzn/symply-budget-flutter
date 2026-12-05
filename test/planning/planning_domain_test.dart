// AC-PLAN-01 domain gate: year setup, caps, sub-budgets and timeline live in
// the operation log and agree with the dashboard's monthSummary totals.
import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/domain/budget_controller.dart';
import 'package:symply_budget_flutter/planning/planning_actions.dart';

String _id(int v) =>
    '00000000-0000-4000-8000-${v.toRadixString(16).padLeft(12, '0')}';

BudgetController _controller(
  int device, {
  BudgetState? state,
  int idBase = 1000,
  Future<void> Function(Map<String, Object?>)? persist,
}) {
  var ms = 0;
  return BudgetController(
    state: state ?? BudgetState.fold([]),
    deviceId: _id(device),
    memberId: _id(device + 50),
    persist: persist ?? (_) async {},
    now: () => DateTime.utc(2026, 7, 1, 0, 0, 0, ms += 5),
    nextId: (() {
      var n = idBase + device * 100000;
      return () => _id(n++);
    })(),
  );
}

Money cad(int minor) => Money(minor);

const _account = 'a';

/// Settings, one account, a group and named categories; returns ids by name.
Future<Map<String, String>> _seed(
  BudgetController c, [
  List<String> categories = const ['Groceries', 'Utilities'],
]) async {
  final ids = <String, String>{};
  await c.edit(
    entity: EntityKind.settings,
    id: 'settings',
    fields: {'name': 'Home', 'currency': 'CAD', 'monthStartDay': 1},
  );
  await c.addAccount('Main', cad(0));
  ids[_account] = c.view.accounts.single.id;
  final group = c.newId();
  await c.edit(
    entity: EntityKind.categoryGroup,
    id: group,
    fields: {'name': 'Everyday', 'order': 0},
  );
  for (final (i, name) in categories.indexed) {
    final id = c.newId();
    await c.edit(
      entity: EntityKind.category,
      id: id,
      fields: {'groupId': group, 'name': name, 'order': i, 'archived': false},
    );
    ids[name] = id;
  }
  return ids;
}

Future<String> _spend(
  BudgetController c,
  Map<String, String> ids,
  String category,
  int minor,
  String date, {
  String kind = 'expense',
}) async {
  final id = c.newId();
  await c.edit(
    entity: EntityKind.transaction,
    id: id,
    fields: {
      'kind': kind,
      'amount': cad(minor).toJson(),
      'date': date,
      'accountId': ids[_account],
      'categoryId': ids[category],
    },
  );
  return id;
}

List<String> _codes(EntityKind kind, Map<String, Object?> f) =>
    validateEntityData(
      kind,
      f,
      currency: 'CAD',
    ).map((e) => '${e.field}:${e.code}').toList();

/// Every cross-view identity AC-PLAN-01 asks for, on one view and month.
void _expectConsistent(BudgetView view, String month) {
  final dash = monthSummary(view, month);
  final plan = planningMonth(view, month);
  expect(plan.dashboard.totals.spent, dash.totals.spent);
  expect(plan.dashboard.totals.budgeted, dash.totals.budgeted);
  expect(plan.dashboard.totals.income, dash.totals.income);
  expect(plan.spent, dash.totals.spent);
  expect(plan.budgeted, dash.totals.budgeted);
  expect(plan.remaining, plan.plannedBudget - dash.totals.spent);
  expect(plan.cap, monthCap(view, month));
  // Sub-budget spend is the dashboard's per-category spend.
  final lines = {for (final l in dash.categories) l.categoryId: l.spent};
  var capSum = Money(0, currency: view.currency);
  for (final e in plan.subBudgets.entries) {
    expect(e.spent, lines[e.categoryId] ?? Money(0, currency: view.currency));
    expect(e.remaining, e.cap - e.spent);
    expect(e.over, e.spent.minor > e.cap.minor);
    capSum += e.cap;
  }
  expect(plan.subBudgets.totalCap, capSum);
  expect(plan.subBudgets.plannedBudget, plan.plannedBudget);
  expect(
    plan.subBudgets.overAllocatedBy.minor,
    max(0, capSum.minor - plan.plannedBudget.minor),
  );
  // Year grid row == dashboard for that month.
  final year = yearPlan(view, int.parse(month.substring(0, 4)));
  final row = year.months[int.parse(month.substring(5)) - 1];
  expect(row.spent, dash.totals.spent);
  expect(row.budgeted, dash.totals.budgeted);
  expect(row.cap, plan.cap);
}

void _expectYearAndTimeline(BudgetView view, int year) {
  final plan = yearPlan(view, year);
  var spent = Money(0, currency: view.currency);
  var capped = Money(0, currency: view.currency);
  var setCount = 0;
  for (var m = 1; m <= 12; m++) {
    final key = monthKey(year, m);
    spent += monthSummary(view, key).totals.spent;
    final cap = monthCap(view, key);
    if (cap != null) {
      capped += cap;
      setCount++;
    }
  }
  expect(plan.annualSpent, spent);
  expect(plan.annualCap, capped);
  expect(plan.setCount, setCount);
  final timeline = planningTimeline(view);
  final months = {
    for (final t in view.transactions)
      if (!t.deleted) t.date.substring(0, 7),
  };
  expect(
    timeline.totalSpent,
    months.fold(
      Money(0, currency: view.currency),
      (s, m) => s + monthSummary(view, m).totals.spent,
    ),
  );
  expect(
    timeline.categories.fold(
      Money(0, currency: view.currency),
      (s, c) => s + c.totalSpent,
    ),
    timeline.totalSpent,
  );
  final items = plannedItems(view);
  expect(timeline.itemCount, items.length);
  expect(
    timeline.totalMin,
    items.fold(
      Money(0, currency: view.currency),
      (s, i) => s + (i.estimatedMin ?? Money(0, currency: view.currency)),
    ),
  );
  expect(
    timeline.totalMax,
    items.fold(
      Money(0, currency: view.currency),
      (s, i) => s + i.committed(view.currency),
    ),
  );
}

void main() {
  group('validation and ids (SB-PLAN-1, SB-BUD-1)', () {
    test('month goal: integer non-negative money in household currency', () {
      expect(
        _codes(EntityKind.monthGoal, {'plannedBudget': cad(0).toJson()}),
        isEmpty,
      );
      expect(
        _codes(EntityKind.monthGoal, {'plannedBudget': cad(-1).toJson()}),
        ['plannedBudget:validation.negative'],
      );
      expect(
        _codes(EntityKind.monthGoal, {
          'plannedBudget': const Money(1, currency: 'USD').toJson(),
        }),
        ['plannedBudget:validation.currency_mismatch'],
      );
      expect(
        _codes(EntityKind.monthGoal, {
          'plannedBudget': {'minor': 1.5, 'currency': 'CAD'},
        }),
        ['plannedBudget:validation.invalid_money'],
      );
      // A cleared cap is the row with plannedBudget nulled (RN keeps the goal
      // row, localBudgetApi.ts:1565-1589); tombstones are absorbing.
      expect(_codes(EntityKind.monthGoal, {}), isEmpty);
      expect(isEntityId(EntityKind.monthGoal, '2026-07'), isTrue);
      expect(isEntityId(EntityKind.monthGoal, '2026-13'), isFalse);
      expect(isEntityId(EntityKind.monthGoal, _id(1)), isFalse);
    });

    test('sub-budget: exactly one limit matching limitType, bps 0..10000', () {
      expect(
        _codes(EntityKind.subBudget, {
          'limitType': 'amount',
          'amount': cad(5000).toJson(),
        }),
        isEmpty,
      );
      expect(
        _codes(EntityKind.subBudget, {
          'limitType': 'percent',
          'percentBps': 10000,
        }),
        isEmpty,
      );
      expect(
        _codes(EntityKind.subBudget, {
          'limitType': 'percent',
          'percentBps': 10001,
        }),
        ['percentBps:validation.invalid_value'],
      );
      expect(
        _codes(EntityKind.subBudget, {
          'limitType': 'percent',
          'percentBps': -1,
        }),
        ['percentBps:validation.invalid_value'],
      );
      expect(
        _codes(EntityKind.subBudget, {
          'limitType': 'percent',
          'percentBps': 1.5,
        }),
        ['percentBps:validation.invalid_value'],
      );
      expect(_codes(EntityKind.subBudget, {'limitType': 'amount'}), [
        'amount:validation.required',
      ]);
      expect(
        _codes(EntityKind.subBudget, {
          'limitType': 'percent',
          'percentBps': 100,
          'amount': cad(1).toJson(),
        }),
        ['amount:validation.not_allowed'],
      );
      expect(_codes(EntityKind.subBudget, {'limitType': 'cap'}), [
        'limitType:validation.invalid_value',
      ]);
      final cat = _id(7);
      expect(subBudgetId(cat, 2026), '$cat:2026');
      expect(subBudgetId(cat, 2026, month: 3), '$cat:2026-03');
      expect(() => subBudgetId(cat, 2026, month: 13), throwsArgumentError);
      expect(() => subBudgetId('x', 2026), throwsArgumentError);
      expect(isEntityId(EntityKind.subBudget, '$cat:2026'), isTrue);
      expect(isEntityId(EntityKind.subBudget, '$cat:2026-03'), isTrue);
      expect(isEntityId(EntityKind.subBudget, '$cat:0000'), isFalse);
      expect(isEntityId(EntityKind.subBudget, '$cat:26'), isFalse);
      expect(isEntityId(EntityKind.subBudget, cat), isFalse);
    });

    test('planned item: required fields, enums, lengths, optional clears', () {
      final ok = {
        'title': 'Roof',
        'timeframe': '1_year',
        'priority': 'high',
        'status': 'planned',
      };
      expect(_codes(EntityKind.plannedItem, ok), isEmpty);
      expect(
        _codes(EntityKind.plannedItem, {
          ...ok,
          'title': 'x' * 200,
          'description': 'd' * 1000,
          'estimatedMin': cad(0).toJson(),
          'estimatedMax': cad(10).toJson(),
          'actualCost': cad(9).toJson(),
          'targetDate': '2027-02-28',
          'categoryId': _id(3),
        }),
        isEmpty,
      );
      expect(_codes(EntityKind.plannedItem, {...ok, 'title': 'x' * 201}), [
        'title:validation.invalid_value',
      ]);
      expect(_codes(EntityKind.plannedItem, {...ok, 'title': ' '}), [
        'title:validation.invalid_value',
      ]);
      expect(_codes(EntityKind.plannedItem, {...ok, 'priority': 'urgent'}), [
        'priority:validation.invalid_value',
      ]);
      expect(_codes(EntityKind.plannedItem, {...ok, 'status': 'done'}), [
        'status:validation.invalid_value',
      ]);
      expect(_codes(EntityKind.plannedItem, {...ok, 'timeframe': 'month'}), [
        'timeframe:validation.invalid_value',
      ]);
      expect(
        _codes(EntityKind.plannedItem, {...ok, 'targetDate': '2027-02-30'}),
        ['targetDate:validation.invalid_value'],
      );
      expect(
        _codes(EntityKind.plannedItem, {
          ...ok,
          'estimatedMin': cad(-1).toJson(),
        }),
        ['estimatedMin:validation.negative'],
      );
      expect(_codes(EntityKind.plannedItem, {...ok, 'extra': 1}), [
        'extra:validation.unknown_field',
      ]);
    });

    test('existing kinds keep their persisted names; new kinds appended', () {
      expect(EntityKind.values.map((k) => k.name).take(8), [
        'account',
        'categoryGroup',
        'category',
        'monthBudget',
        'transaction',
        'settings',
        'wish',
        'wishEntry',
      ]);
      for (final k in ['monthGoal', 'subBudget', 'plannedItem']) {
        expect(EntityKind.values.byName(k).name, k);
      }
    });
  });

  group('action layer rejects invalid input without writing', () {
    test('caps, sub-budgets and items', () async {
      final c = _controller(1);
      final ids = await _seed(c);
      final before = c.operations.length;
      await expectLater(
        c.setMonthCap('2026-07', cad(-1)),
        throwsA(isA<DomainException>()),
      );
      await expectLater(
        c.setMonthCap('2026-07', const Money(1, currency: 'USD')),
        throwsA(isA<DomainException>()),
      );
      await expectLater(
        c.setMonthCap('2026-7', cad(1)),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        c.setYearCaps(2026, {13: cad(1)}),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        c.upsertSubBudget(
          categoryId: _id(999),
          year: 2026,
          limitType: 'amount',
          amount: cad(1),
        ),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        c.upsertSubBudget(
          categoryId: ids['Groceries']!,
          year: 2026,
          limitType: 'percent',
          percentBps: 10001,
        ),
        throwsA(isA<DomainException>()),
      );
      await expectLater(
        c.upsertSubBudget(
          categoryId: ids['Groceries']!,
          year: 2026,
          limitType: 'percent',
        ),
        throwsA(isA<DomainException>()),
      );
      await expectLater(
        c.upsertSubBudget(
          categoryId: ids['Groceries']!,
          year: 2026,
          limitType: 'other',
          amount: cad(1),
        ),
        throwsA(isA<DomainException>()),
      );
      await expectLater(
        c.deleteSubBudget(categoryId: ids['Groceries']!, year: 2026),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        c.addPlannedItem(title: '  '),
        throwsA(isA<DomainException>()),
      );
      await expectLater(
        c.addPlannedItem(title: 'x', priority: 'urgent'),
        throwsA(isA<DomainException>()),
      );
      await expectLater(
        c.addPlannedItem(title: 'x', categoryId: _id(998)),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        c.addPlannedItem(title: 'x', targetDate: '2026-02-31'),
        throwsA(isA<DomainException>()),
      );
      await expectLater(
        c.setPlannedItemStatus(_id(997), 'completed'),
        throwsA(isA<ArgumentError>()),
      );
      expect(c.operations.length, before);
    });

    test(
      'editMany is atomic: an invalid record or failed write applies nothing',
      () async {
        var fail = false;
        final c = _controller(
          1,
          persist: (_) async {
            if (fail) throw StateError('disk full');
          },
        );
        await _seed(c);
        final before = c.view.entities.length;
        await expectLater(
          c.editMany([
            (
              entity: EntityKind.monthGoal,
              id: '2026-01',
              fields: {'plannedBudget': cad(1).toJson()},
              delete: false,
            ),
            (
              entity: EntityKind.subBudget,
              id: subBudgetId(_id(5), 2026),
              fields: {'limitType': 'amount'},
              delete: false,
            ),
          ]),
          throwsA(isA<DomainException>()),
        );
        expect(c.view.entities.length, before);
        fail = true;
        await expectLater(
          c.applyCapToYear(2026, 1, cad(100)),
          throwsA(isA<StateError>()),
        );
        expect(yearPlan(c.view, 2026).setCount, 0);
        fail = false;
        expect(await c.applyCapToYear(2026, 1, cad(100)), [
          for (var m = 1; m <= 12; m++) m,
        ]);
        expect(yearPlan(c.view, 2026).setCount, 12);
      },
    );
  });

  group('year setup and monthly caps', () {
    test(
      'grid summary, single edits, clear, apply-to-year skip rule',
      () async {
        final c = _controller(1);
        await _seed(c);
        expect(isFirstCapForYear(c.view, 2026), isTrue);
        await c.setMonthCap('2026-03', cad(150000));
        expect(isFirstCapForYear(c.view, 2026), isFalse);
        await c.setMonthCap('2026-06', cad(90000));
        expect(applyToYearMonths(c.view, 2026, 3), [
          3,
          4,
          5,
          7,
          8,
          9,
          10,
          11,
          12,
        ]);
        // [month] itself is always rewritten even when set.
        expect(await c.applyCapToYear(2026, 3, cad(120000)), [
          3, 4, 5, 7, 8, 9, 10, 11, 12, //
        ]);
        final plan = yearPlan(c.view, 2026);
        expect(plan.setCount, 10);
        expect(plan.months[2].cap, cad(120000));
        expect(plan.months[5].cap, cad(90000)); // kept
        expect(plan.months[0].cap, isNull);
        expect(plan.annualCap, cad(120000 * 9 + 90000));
        await c.setMonthCap('2026-06', null);
        expect(yearPlan(c.view, 2026).setCount, 9);
        expect(monthCap(c.view, '2026-06'), isNull);
        // Clearing an unset month writes nothing.
        final n = c.operations.length;
        await c.setMonthCap('2026-06', null);
        expect(c.operations.length, n);
        // Re-setting after a clear revives the record with the new value.
        await c.setMonthCap('2026-06', cad(1));
        expect(monthCap(c.view, '2026-06'), cad(1));
      },
    );

    test(
      'year setup: months after fromMonth, prefilled, blanks unset',
      () async {
        final c = _controller(1);
        await _seed(c);
        final written = await c.saveYearSetup(
          2026,
          9,
          cad(200000),
          amounts: {11: null, 12: cad(250000)},
        );
        expect(written, [10, 12]);
        final plan = yearPlan(c.view, 2026);
        expect(
          [for (final m in plan.months) m.cap?.minor],
          [
            null, null, null, null, null, null, null, null, null, //
            200000, null, 250000,
          ],
        );
        expect(await c.saveYearSetup(2026, 12, cad(1)), isEmpty);
        await expectLater(
          c.saveYearSetup(2026, 0, cad(1)),
          throwsA(isA<ArgumentError>()),
        );
      },
    );

    test('batch of caps is one durable write with one op per month', () async {
      var writes = 0;
      final c = _controller(1, persist: (_) async => writes++);
      await _seed(c);
      final w = writes, ops = c.operations.length;
      await c.setYearCaps(2026, {1: cad(10), 2: cad(20), 3: cad(30)});
      expect(writes, w + 1);
      expect(c.operations.length, ops + 3);
    });
  });

  group('sub-budgets', () {
    test(
      'month override beats default; percent resolves live; RN rounding',
      () async {
        final c = _controller(1);
        final ids = await _seed(c, ['Groceries', 'Utilities', 'Fun']);
        final g = ids['Groceries']!, u = ids['Utilities']!, f = ids['Fun']!;
        await c.setMonthCap('2026-07', cad(100001));
        await c.upsertSubBudget(
          categoryId: g,
          year: 2026,
          limitType: 'amount',
          amount: cad(50000),
        );
        await c.upsertSubBudget(
          categoryId: g,
          year: 2026,
          month: 7,
          limitType: 'amount',
          amount: cad(60000),
        );
        await c.upsertSubBudget(
          categoryId: u,
          year: 2026,
          limitType: 'percent',
          percentBps: 3333,
        );
        await c.upsertSubBudget(
          categoryId: f,
          year: 2026,
          month: 8,
          limitType: 'amount',
          amount: cad(1),
        );
        var p = planningMonth(c.view, '2026-07');
        final byCat = {for (final e in p.subBudgets.entries) e.categoryId: e};
        expect(byCat.keys.toSet(), {g, u}); // August-only override not in July
        expect(byCat[g]!.cap, cad(60000));
        expect(byCat[g]!.scope, 'month');
        // round(100001 * 3333 / 10000) = round(33330.3333) = 33330
        expect(byCat[u]!.cap, cad(33330));
        expect(byCat[u]!.scope, 'default');
        expect(
          percentCap(cad(1), 5000),
          cad(1),
        ); // 0.5 rounds up like Math.round
        expect(percentCap(cad(3), 5000), cad(2));
        expect(percentCap(cad(0), 10000), cad(0));
        // June has only the defaults.
        expect(
          planningMonth(
            c.view,
            '2026-06',
          ).subBudgets.entries.firstWhere((e) => e.categoryId == g).cap,
          cad(50000),
        );
        // Percent follows the month cap.
        await c.setMonthCap('2026-07', cad(200000));
        p = planningMonth(c.view, '2026-07');
        expect(
          p.subBudgets.entries.firstWhere((e) => e.categoryId == u).cap,
          cad(66660),
        );
        // Without a cap the percent resolves to 0 (plannedBudget 0).
        await c.setMonthCap('2026-07', null);
        expect(
          planningMonth(
            c.view,
            '2026-07',
          ).subBudgets.entries.firstWhere((e) => e.categoryId == u).cap,
          cad(0),
        );
        // Delete the override: the default shows through again.
        await c.deleteSubBudget(categoryId: g, year: 2026, month: 7);
        expect(
          planningMonth(
            c.view,
            '2026-07',
          ).subBudgets.entries.firstWhere((e) => e.categoryId == g).cap,
          cad(50000),
        );
        // Other years are unaffected.
        expect(planningMonth(c.view, '2027-07').subBudgets.entries, isEmpty);
      },
    );

    test(
      'RN consistency fixture: spend, totals, over-allocation, order',
      () async {
        // budget-subbudgets-consistency.test.ts: Groceries 45000 (cap 50000),
        // Utilities 8000 (cap 5000, over), cap total 55000 > planned 40000.
        final c = _controller(1);
        final ids = await _seed(c, ['Groceries', 'Utilities', 'Other']);
        await c.setMonthCap('2026-07', cad(40000));
        await _spend(c, ids, 'Groceries', 30000, '2026-07-04');
        await _spend(c, ids, 'Groceries', 15000, '2026-07-18');
        await _spend(c, ids, 'Utilities', 8000, '2026-07-09');
        await _spend(c, ids, 'Other', 2000, '2026-07-20');
        await _spend(c, ids, 'Groceries', 99999, '2026-08-01'); // other month
        await _spend(c, ids, 'Groceries', 500, '2026-07-02', kind: 'income');
        await c.upsertSubBudget(
          categoryId: ids['Groceries']!,
          year: 2026,
          limitType: 'amount',
          amount: cad(50000),
        );
        await c.upsertSubBudget(
          categoryId: ids['Utilities']!,
          year: 2026,
          limitType: 'amount',
          amount: cad(5000),
        );
        final p = planningMonth(c.view, '2026-07');
        final s = p.subBudgets;
        expect([for (final e in s.entries) e.name], ['Utilities', 'Groceries']);
        expect(s.entries[0].spent, cad(8000));
        expect(s.entries[0].over, isTrue);
        expect(s.entries[0].remaining, cad(-3000));
        expect(s.entries[1].spent, cad(45000));
        expect(s.entries[1].remaining, cad(5000));
        expect(s.totalCap, cad(55000));
        expect(s.overAllocatedBy, cad(15000));
        expect(p.spent, cad(55000));
        expect(p.remaining, cad(-15000));
        expect(p.income, cad(500));
        expect(monthSummary(c.view, '2026-07').totals.spent, cad(55000));
        _expectConsistent(c.view, '2026-07');
      },
    );

    test(
      'switching limit type clears the other field; deleted category dropped',
      () async {
        final c = _controller(1);
        final ids = await _seed(c);
        final g = ids['Groceries']!;
        await c.upsertSubBudget(
          categoryId: g,
          year: 2026,
          limitType: 'amount',
          amount: cad(10),
        );
        await c.upsertSubBudget(
          categoryId: g,
          year: 2026,
          limitType: 'percent',
          percentBps: 2500,
        );
        final row = subBudgetRows(c.view, 2026).single;
        expect(row.limitType, 'percent');
        expect(row.amount, isNull);
        expect(row.percentBps, 2500);
        await c.edit(entity: EntityKind.category, id: g, delete: true);
        expect(planningMonth(c.view, '2026-07').subBudgets.entries, isEmpty);
        expect(c.view.invalid, isEmpty);
      },
    );
  });

  group('absorbing tombstones (delete-vs-concurrent-edit-divergence)', () {
    test(
      'cap and sub-budget clear then set again: the value returns',
      () async {
        final c = _controller(1);
        final ids = await _seed(c);
        final g = ids['Groceries']!;
        await c.setMonthCap('2026-07', cad(5000));
        await c.setMonthCap('2026-07', null);
        expect(monthCap(c.view, '2026-07'), isNull);
        await c.setMonthCap('2026-07', cad(7000));
        expect(monthCap(c.view, '2026-07'), cad(7000));
        await c.upsertSubBudget(
          categoryId: g,
          year: 2026,
          limitType: 'amount',
          amount: cad(10),
        );
        await c.deleteSubBudget(categoryId: g, year: 2026);
        expect(subBudgetRows(c.view, 2026), isEmpty);
        await expectLater(
          c.deleteSubBudget(categoryId: g, year: 2026),
          throwsA(isA<ArgumentError>()),
        );
        await c.upsertSubBudget(
          categoryId: g,
          year: 2026,
          limitType: 'percent',
          percentBps: 1000,
        );
        expect(subBudgetRows(c.view, 2026).single.percentBps, 1000);
        expect(c.view.invalid, isEmpty);
        expect(c.view.isTombstoned(EntityKind.monthGoal, '2026-07'), isFalse);
      },
    );
  });

  group('planned items and timeline', () {
    test('horizon buckets from target date (budget-service.ts:72-85)', () {
      const today = '2026-07-01';
      String at(int days) => DateTime.utc(
        2026,
        7,
        1,
      ).add(Duration(days: days)).toIso8601String().substring(0, 10);
      expect(timeframeForDate(null, today), 'immediate');
      expect(timeframeForDate('nope', today), 'immediate');
      expect(timeframeForDate(at(-10), today), 'immediate');
      expect(timeframeForDate(at(30), today), 'immediate');
      expect(timeframeForDate(at(31), today), '1_month');
      expect(timeframeForDate(at(45), today), '1_month');
      expect(timeframeForDate(at(46), today), '3_months');
      expect(timeframeForDate(at(135), today), '3_months');
      expect(timeframeForDate(at(270), today), '6_months');
      expect(timeframeForDate(at(545), today), '1_year');
      expect(timeframeForDate(at(1095), today), '2_years');
      expect(timeframeForDate(at(2555), today), '5_years');
      expect(timeframeForDate(at(2556), today), '10_years');
    });

    test(
      'timeline sections, totals, committed this month, status changes',
      () async {
        final c = _controller(1);
        final ids = await _seed(c);
        const today = '2026-07-01';
        final roof = await c.addPlannedItem(
          title: 'Roof',
          priority: 'high',
          estimatedMin: cad(500000),
          estimatedMax: cad(800000),
          targetDate: '2027-06-01',
          categoryId: ids['Utilities'],
          today: today,
        );
        final filter = await c.addPlannedItem(
          title: 'Water filter',
          estimatedMin: cad(25000),
          targetDate: '2026-07-15',
          categoryId: ids['Groceries'],
          today: today,
        );
        final anytime = await c.addPlannedItem(
          title: 'Paint',
          description: 'Living room',
          estimatedMax: cad(9000),
          today: today,
        );
        final items = {for (final i in plannedItems(c.view)) i.id: i};
        expect(items[roof]!.timeframe, '1_year');
        expect(items[filter]!.timeframe, 'immediate');
        expect(
          items[filter]!.estimatedMax,
          cad(25000),
        ); // exact cost = range of one
        expect(items[anytime]!.estimatedMin, isNull);
        expect(items[anytime]!.status, 'planned');
        final t = planningTimeline(c.view);
        expect([for (final s in t.sections) s.timeframe], plannedTimeframes);
        expect(t.sections.first.label, 'Immediate (0-30 days)');
        expect(t.sections.first.itemCount, 2);
        expect(t.sections.first.totalMin, cad(25000));
        expect(t.sections.first.totalMax, cad(34000));
        expect(t.totalMin, cad(525000));
        expect(t.totalMax, cad(834000));
        var p = planningMonth(c.view, '2026-07');
        expect([for (final i in p.openItems) i.id], [filter]);
        expect(p.committed, cad(25000));
        await c.setPlannedItemStatus(filter, 'completed');
        p = planningMonth(c.view, '2026-07');
        expect(p.openItems, isEmpty);
        expect(p.committed, cad(0));
        // Completed items stay on the timeline totals (localBudgetApi.ts:1510-1555).
        expect(planningTimeline(c.view).totalMax, cad(834000));
        await c.updatePlannedItem(
          roof,
          title: 'Roof',
          priority: 'critical',
          estimatedMin: cad(1),
          targetDate: null,
          today: today,
        );
        final r = plannedItems(c.view).firstWhere((i) => i.id == roof);
        expect(r.targetDate, isNull);
        expect(r.timeframe, 'immediate');
        expect(r.categoryId, isNull);
        expect(r.estimatedMax, cad(1));
        await c.deletePlannedItem(anytime);
        expect(plannedItems(c.view).map((i) => i.id), isNot(contains(anytime)));
        _expectYearAndTimeline(c.view, 2026);
      },
    );
  });

  group('persistence and determinism', () {
    Future<BudgetController> fixture() async {
      final c = _controller(1);
      final ids = await _seed(c);
      await c.setYearCaps(2026, {6: cad(100000), 7: cad(120000)});
      await c.upsertSubBudget(
        categoryId: ids['Groceries']!,
        year: 2026,
        limitType: 'percent',
        percentBps: 4000,
      );
      await c.upsertSubBudget(
        categoryId: ids['Utilities']!,
        year: 2026,
        month: 7,
        limitType: 'amount',
        amount: cad(9000),
      );
      await _spend(c, ids, 'Groceries', 4321, '2026-07-03');
      await _spend(c, ids, 'Utilities', 1234, '2026-06-30');
      await c.addPlannedItem(
        title: 'Desk',
        estimatedMin: cad(30000),
        estimatedMax: cad(45000),
        targetDate: '2026-07-20',
        today: '2026-07-01',
      );
      return c;
    }

    String projection(BudgetView v) => canonicalJson({
      'jul': _planJson(planningMonth(v, '2026-07')),
      'jun': _planJson(planningMonth(v, '2026-06')),
      'year': [for (final m in yearPlan(v, 2026).months) m.cap?.minor],
      'timeline': [
        for (final s in planningTimeline(v).sections)
          [s.timeframe, s.totalMin.minor, s.totalMax.minor, s.itemCount],
      ],
    });

    test(
      'vault JSON round trip preserves log, fingerprint and every total',
      () async {
        final c = await fixture();
        final state = BudgetState.fold(c.operations);
        final restored = BudgetState.fromJson(
          Map<String, Object?>.from(
            jsonDecode(jsonEncode(state.toJson())) as Map,
          ),
        );
        expect(restored.fingerprint, state.fingerprint);
        expect(projection(restored.view), projection(state.view));
        expect(restored.view.invalid, isEmpty);
        // A restored controller keeps editing the same records.
        final again = _controller(1, state: restored, idBase: 9000);
        await again.setMonthCap('2026-07', cad(1));
        expect(monthCap(again.view, '2026-07'), cad(1));
      },
    );

    test('fold is order-independent and idempotent', () async {
      final c = await fixture();
      final ops = c.operations;
      final reference = BudgetState.fold(ops);
      final rng = Random(42);
      for (var i = 0; i < 25; i++) {
        final shuffled = [...ops, ...ops.take(rng.nextInt(ops.length))]
          ..shuffle(rng);
        final folded = BudgetState.fold(shuffled);
        expect(folded.fingerprint, reference.fingerprint);
        expect(projection(folded.view), projection(reference.view));
      }
    });

    test(
      'two devices editing one sub-budget and cap converge, record valid',
      () async {
        final a = _controller(1);
        final ids = await _seed(a);
        final g = ids['Groceries']!;
        final b = _controller(2, state: BudgetState.fold(a.operations));
        await a.upsertSubBudget(
          categoryId: g,
          year: 2026,
          limitType: 'amount',
          amount: cad(700),
        );
        await b.upsertSubBudget(
          categoryId: g,
          year: 2026,
          limitType: 'percent',
          percentBps: 1500,
        );
        await a.setMonthCap('2026-07', cad(1000));
        await b.setMonthCap('2026-07', cad(2000));
        final aOps = a.operations, bOps = b.operations;
        await a.mergeRemote(bOps);
        await b.mergeRemote(aOps);
        expect(a.view.invalid, isEmpty);
        expect(
          BudgetState.fold(a.operations).fingerprint,
          BudgetState.fold(b.operations).fingerprint,
        );
        expect(projection(a.view), projection(b.view));
        final row = subBudgetRows(a.view, 2026).single;
        // The later full write wins as a whole: never both limits at once.
        expect((row.amount == null) != (row.percentBps == null), isTrue);
        _expectConsistent(a.view, '2026-07');
      },
    );
  });

  group('property-style: dashboard and planning agree on random ledgers', () {
    test('200 seeded ledgers', () async {
      for (var seed = 0; seed < 200; seed++) {
        final rng = Random(seed);
        final c = _controller(1 + seed % 3, idBase: seed * 1000);
        final names = [for (var i = 0; i < 1 + rng.nextInt(4); i++) 'C$i'];
        final ids = await _seed(c, names);
        final months = [for (var m = 1; m <= 12; m++) monthKey(2026, m)];
        for (var i = 0; i < rng.nextInt(25); i++) {
          final month = months[rng.nextInt(12)];
          final kind = ['expense', 'expense', 'income'][rng.nextInt(3)];
          final id = await _spend(
            c,
            ids,
            names[rng.nextInt(names.length)],
            1 + rng.nextInt(500000),
            '$month-${(1 + rng.nextInt(28)).toString().padLeft(2, '0')}',
            kind: kind,
          );
          if (rng.nextInt(6) == 0) {
            await c.edit(entity: EntityKind.transaction, id: id, delete: true);
          }
        }
        // Transfers never count as spend.
        if (rng.nextBool()) {
          await c.addAccount('Second', cad(0));
          final second = c.view.accounts
              .firstWhere((a) => a.name == 'Second')
              .id;
          await c.edit(
            entity: EntityKind.transaction,
            id: c.newId(),
            fields: {
              'kind': 'transfer',
              'amount': cad(777).toJson(),
              'date': '2026-07-07',
              'accountId': ids[_account],
              'toAccountId': second,
            },
          );
        }
        for (var i = 0; i < rng.nextInt(6); i++) {
          final month = months[rng.nextInt(12)];
          await c.edit(
            entity: EntityKind.monthBudget,
            id: monthBudgetId(ids[names[rng.nextInt(names.length)]]!, month),
            fields: {'amount': cad(rng.nextInt(200000)).toJson()},
          );
        }
        final caps = <int, Money?>{
          for (var i = 0; i < rng.nextInt(8); i++)
            1 + rng.nextInt(12): rng.nextInt(5) == 0
                ? null
                : cad(rng.nextInt(1000000)),
        };
        await c.setYearCaps(2026, caps);
        if (rng.nextBool()) {
          await c.applyCapToYear(
            2026,
            1 + rng.nextInt(12),
            cad(rng.nextInt(300000)),
          );
        }
        for (var i = 0; i < rng.nextInt(5); i++) {
          final percent = rng.nextBool();
          await c.upsertSubBudget(
            categoryId: ids[names[rng.nextInt(names.length)]]!,
            year: 2026,
            month: rng.nextBool() ? null : 1 + rng.nextInt(12),
            limitType: percent ? 'percent' : 'amount',
            amount: percent ? null : cad(rng.nextInt(400000)),
            percentBps: percent ? rng.nextInt(10001) : null,
          );
        }
        for (var i = 0; i < rng.nextInt(5); i++) {
          final id = await c.addPlannedItem(
            title: 'Item $i',
            priority: plannedPriorities[rng.nextInt(4)],
            estimatedMin: rng.nextBool() ? cad(rng.nextInt(100000)) : null,
            estimatedMax: rng.nextBool() ? cad(rng.nextInt(100000)) : null,
            targetDate: rng.nextBool()
                ? '${months[rng.nextInt(12)]}-${(1 + rng.nextInt(28)).toString().padLeft(2, '0')}'
                : null,
            categoryId: rng.nextBool()
                ? ids[names[rng.nextInt(names.length)]]
                : null,
            today: '2026-01-01',
          );
          if (rng.nextInt(3) == 0) {
            await c.setPlannedItemStatus(id, plannedStatuses[rng.nextInt(5)]);
          }
        }
        if (names.length > 1 && rng.nextInt(4) == 0) {
          await c.edit(
            entity: EntityKind.category,
            id: ids[names.last]!,
            delete: true,
          );
        }
        final view = BudgetState.fold(c.operations.reversed).view;
        expect(view.invalid, isEmpty, reason: 'seed $seed');
        for (final m in months) {
          _expectConsistent(view, m);
        }
        _expectYearAndTimeline(view, 2026);
        // Explorer totals equal the entries they summarize.
        final entries = toPlannedEntries(view);
        for (final range in PlanningRange.values) {
          final ranged = filterPlannedByRange(entries, 2026, 7, range);
          final stats = summarizePlanned(ranged, view.currency);
          expect(stats.total, ranged.fold(cad(0), (s, e) => s + e.amount));
          if (range != PlanningRange.all) {
            expect(
              buildPlanBuckets(
                ranged,
                range,
                2026,
                7,
                view.currency,
              ).fold(cad(0), (s, b) => s + b.value),
              stats.total,
              reason: 'seed $seed $range',
            );
          }
        }
      }
    });
  });
}

Map<String, Object?> _planJson(PlanningMonth p) => {
  'cap': p.cap?.minor,
  'spent': p.spent.minor,
  'remaining': p.remaining.minor,
  'budgeted': p.budgeted.minor,
  'committed': p.committed.minor,
  'subs': [
    for (final e in p.subBudgets.entries)
      [e.categoryId, e.scope, e.cap.minor, e.spent.minor],
  ],
  'over': p.subBudgets.overAllocatedBy.minor,
};
