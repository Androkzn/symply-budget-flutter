import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/domain/budget_controller.dart';
import 'package:symply_budget_flutter/planning/planning_actions.dart'
    show PlanningActions;
import 'package:symply_budget_flutter/savings/savings_actions.dart';

String _id(int v) =>
    '00000000-0000-4000-8000-${v.toRadixString(16).padLeft(12, '0')}';

BudgetController _controller(
  int device, {
  BudgetState? state,
  int idBase = 1000,
  DateTime? now,
}) {
  var ms = 0;
  var n = idBase;
  return BudgetController(
    state: state ?? BudgetState.fold([]),
    deviceId: _id(device),
    memberId: _id(device + 50),
    persist: (_) async {},
    now: () =>
        (now ?? DateTime.utc(2026, 6, 15)).add(Duration(milliseconds: ms++)),
    nextId: () => _id(n++),
  );
}

Money _m(int minor) => Money(minor);

class _Budget {
  _Budget(this.c);
  final BudgetController c;
  late String account, groceries, rent, fun;

  Future<void> setup() async {
    await c.addAccount('Chequing', _m(0));
    account = c.view.accounts.single.id;
    final group = c.newId();
    await c.edit(
      entity: EntityKind.categoryGroup,
      id: group,
      fields: {'name': 'Living', 'order': 0},
    );
    Future<String> category(String name, int order) async {
      final id = c.newId();
      await c.edit(
        entity: EntityKind.category,
        id: id,
        fields: {
          'groupId': group,
          'name': name,
          'order': order,
          'archived': false,
        },
      );
      return id;
    }

    groceries = await category('Groceries', 0);
    rent = await category('Rent', 1);
    fun = await category('Fun', 2);
  }

  Future<void> expense(String category, int minor, String date) =>
      c.addTransaction(
        kind: 'expense',
        amount: _m(minor),
        accountId: account,
        date: date,
        categoryId: category,
      );
}

List<String> _codes(EntityKind kind, Map<String, Object?> f) =>
    validateEntityData(
      kind,
      f,
      currency: 'CAD',
    ).map((e) => '${e.field}:${e.code}').toList();

Map<String, Object?> _projectionDigest(SavingsProjection p) => {
  'scenario': p.scenario.name,
  'toDate': p.actualToDate,
  'cash': p.actualCashFlowToDate,
  'warnings': p.warnings,
  'pace': p.paceMonthly,
  'scenarios': [
    for (final s in p.scenarios)
      [
        s.projectedYearEnd,
        s.projectedCashFlowYearEnd,
        for (final m in s.months) [m.status.name, m.projectedNet, m.actualNet],
      ],
  ],
};

void main() {
  group('integer rounding (SB-BUD-1)', () {
    test('roundDiv is Math.round: nearest, ties toward +infinity', () {
      expect(roundDiv(5, 2), 3);
      expect(roundDiv(-5, 2), -2);
      expect(roundDiv(7, 3), 2);
      expect(roundDiv(-7, 3), -2);
      expect(roundDiv(8, 3), 3);
      expect(roundDiv(-8, 3), -3);
      expect(roundDiv(1, -2), 0); // -0.5 → -0
      expect(ceilDiv(7, 3), 3);
      expect(ceilDiv(-7, 3), -2);
      expect(() => roundDiv(1, 0), throwsArgumentError);
    });
    test('quantile interpolates exactly in quarters', () {
      expect(quantile([], 2), 0);
      expect(quantile([10], 1), 10);
      // [100, 200, 400, 1000]: index 0.75 → 175; 1.5 → 300; 2.25 → 550.
      expect(quantile([400, 100, 1000, 200], 1), 175);
      expect(quantile([400, 100, 1000, 200], 2), 300);
      expect(quantile([400, 100, 1000, 200], 3), 550);
      // [1, 2]: 0.25 → 1.25 → 1; 0.75 → 1.75 → 2.
      expect(quantile([1, 2], 1), 1);
      expect(quantile([1, 2], 3), 2);
    });
    test('seeded ids are stable UUIDs', () {
      final a = seededUuid('savings-target|2026-05');
      expect(isUuid(a), isTrue);
      expect(seededUuid('savings-target|2026-05'), a);
      expect(seededUuid('savings-target|2026-06'), isNot(a));
    });
  });

  group('validation (invalid inputs rejected)', () {
    Map<String, Object?> income([Map<String, Object?>? o]) => {
      'sourceType': 'payroll',
      'label': 'Pay',
      'amount': _m(1).toJson(),
      'date': '2026-02-28',
      ...?o,
    };
    test('income', () {
      expect(_codes(EntityKind.savingsIncome, income()), isEmpty);
      expect(
        _codes(EntityKind.savingsIncome, income({'sourceType': 'custom:Kid'})),
        isEmpty,
      );
      expect(
        _codes(EntityKind.savingsIncome, income({'amount': _m(0).toJson()})),
        ['amount:validation.not_positive'],
      );
      expect(
        _codes(EntityKind.savingsIncome, income({'sourceType': 'lottery'})),
        ['sourceType:validation.invalid_value'],
      );
      expect(
        _codes(
          EntityKind.savingsIncome,
          income({'sourceType': 'custom:${'x' * 41}'}),
        ),
        ['sourceType:validation.invalid_value'],
      );
      expect(
        _codes(EntityKind.savingsIncome, income({'sourceType': 'custom:'})),
        ['sourceType:validation.invalid_value'],
      );
      expect(_codes(EntityKind.savingsIncome, income({'date': '2026-02-30'})), [
        'date:validation.invalid_value',
      ]);
      expect(
        _codes(
          EntityKind.savingsIncome,
          income({'amount': const Money(1, currency: 'USD').toJson()}),
        ),
        ['amount:validation.currency_mismatch'],
      );
      expect(_codes(EntityKind.savingsIncome, income({'extra': 1})), [
        'extra:validation.unknown_field',
      ]);
    });
    test('spending: applied rows carry both recurringId and period', () {
      final base = {
        'label': 'Rent',
        'amount': _m(5).toJson(),
        'date': '2026-01-01',
      };
      expect(_codes(EntityKind.savingsSpending, base), isEmpty);
      expect(
        _codes(EntityKind.savingsSpending, {...base, 'recurringId': _id(1)}),
        ['period:validation.required'],
      );
      expect(
        _codes(EntityKind.savingsSpending, {...base, 'period': '2026-01'}),
        ['recurringId:validation.required'],
      );
      expect(
        _codes(EntityKind.savingsSpending, {
          ...base,
          'recurringId': _id(1),
          'period': '2026-13',
        }),
        ['period:validation.invalid_value'],
      );
    });
    test('recurring scope and autopay rules', () {
      final base = {
        'label': 'Rent',
        'amount': _m(5).toJson(),
        'isEssential': true,
        'active': true,
        'isAutomated': false,
        'scopeType': 'all_year',
        'source': 'manual',
      };
      expect(_codes(EntityKind.savingsRecurring, base), isEmpty);
      expect(
        _codes(EntityKind.savingsRecurring, {
          ...base,
          'isAutomated': true,
          'dayOfMonth': 3,
        }),
        ['dayOfMonth:validation.not_allowed'],
      );
      expect(
        _codes(EntityKind.savingsRecurring, {...base, 'scopeYear': 2026}),
        ['scopeYear:validation.not_allowed'],
      );
      expect(
        _codes(EntityKind.savingsRecurring, {
          ...base,
          'scopeType': 'custom_months',
          'scopeYear': 2026,
          'activeMonths': [3, 3],
        }),
        ['activeMonths:validation.invalid_value'],
      );
      expect(
        _codes(EntityKind.savingsRecurring, {
          ...base,
          'scopeType': 'custom_months',
          'activeMonths': [0],
        }),
        ['activeMonths:validation.invalid_value'],
      );
      expect(_codes(EntityKind.savingsRecurring, {...base, 'dayOfMonth': 32}), [
        'dayOfMonth:validation.invalid_value',
      ]);
    });
    test('goals, templates and targets', () {
      final goal = {
        'type': 'custom',
        'name': 'Trip',
        'target': _m(100).toJson(),
        'current': _m(0).toJson(),
        'status': 'active',
      };
      expect(_codes(EntityKind.savingsGoal, goal), isEmpty);
      expect(
        _codes(EntityKind.savingsGoal, {...goal, 'target': _m(0).toJson()}),
        ['target:validation.not_positive'],
      );
      expect(
        _codes(EntityKind.savingsGoal, {...goal, 'current': _m(-1).toJson()}),
        ['current:validation.negative'],
      );
      expect(_codes(EntityKind.savingsGoal, {...goal, 'type': 'house'}), [
        'type:validation.invalid_value',
      ]);
      final template = {
        'sourceType': 'payroll',
        'label': 'Pay',
        'amount': _m(1).toJson(),
        'active': true,
      };
      expect(_codes(EntityKind.savingsIncomeTemplate, template), isEmpty);
      expect(
        _codes(EntityKind.savingsIncomeTemplate, {
          ...template,
          'sourceType': 'bonus',
        }),
        ['sourceType:validation.invalid_value'],
      );
      expect(
        _codes(EntityKind.savingsTarget, {
          'period': '2026-05',
          'target': _m(-500).toJson(),
        }),
        isEmpty,
        reason: 'a deficit target is allowed',
      );
      expect(
        _codes(EntityKind.savingsTarget, {
          'period': '2026-5',
          'target': _m(1).toJson(),
        }),
        ['period:validation.invalid_value'],
      );
    });
    test(
      'controller rejects invalid writes and leaves the log unchanged',
      () async {
        final c = _controller(1);
        await expectLater(
          c.addSavingsIncome(
            sourceType: 'payroll',
            label: 'Pay',
            amount: _m(0),
            date: '2026-06-01',
          ),
          throwsA(isA<DomainException>()),
        );
        await expectLater(
          c.addSavingsIncome(
            sourceType: 'payroll',
            label: 'Pay',
            amount: const Money(5, currency: 'USD'),
            date: '2026-06-01',
          ),
          throwsA(isA<DomainException>()),
        );
        await expectLater(
          c.addIncomeTemplate(sourceType: 'gift', label: 'G', amount: _m(5)),
          throwsA(isA<DomainException>()),
        );
        await expectLater(
          c.addSavingsGoal(type: 'custom', name: ' ', target: _m(5)),
          throwsA(isA<DomainException>()),
        );
        await expectLater(
          c.applyRecurringPayments([(year: 2026, month: 13)]),
          throwsArgumentError,
        );
        await expectLater(c.deleteSavingsIncome(_id(9)), throwsArgumentError);
        expect(c.operations, isEmpty);
      },
    );
  });

  group('views agree (AC-SAVE-01)', () {
    late BudgetController c;
    late _Budget b;
    setUp(() async {
      c = _controller(1);
      b = _Budget(c);
      await b.setup();
      for (var m = 1; m <= 5; m++) {
        final mm = m.toString().padLeft(2, '0');
        await c.addSavingsIncome(
          sourceType: 'payroll',
          label: 'Pay',
          amount: _m(500000),
          date: '2026-$mm-01',
        );
        await b.expense(b.groceries, 60000 + m * 1000, '2026-$mm-05');
        await b.expense(b.fun, 20000, '2026-$mm-06');
      }
      await b.expense(b.rent, 150000, '2026-03-01');
      await c.addSavingsIncome(
        sourceType: 'gift',
        label: 'Gift',
        amount: _m(30000),
        date: '2026-04-10',
      );
      await c.addSavingsIncome(
        sourceType: 'rrsp_matching',
        label: 'Match',
        amount: _m(10000),
        date: '2026-04-15',
      );
      await c.addRecurringPayment(
        label: 'Mortgage',
        amount: _m(180000),
        dayOfMonth: 1,
        isEssential: true,
      );
      await c.addRecurringPayment(
        label: 'Gym',
        amount: _m(5000),
        groupLabel: 'Health',
        customMonths: true,
        scopeYear: 2026,
        activeMonths: [3, 4, 5, 6, 7, 8, 9],
        nextYearMonths: [1, 2],
      );
    });

    test('overview spending is the dashboard figure; net and YTD add up', () {
      final ledger = c.savings;
      var ytd = 0;
      for (var m = 1; m <= 6; m++) {
        final o = savingsOverview(ledger, 2026, m);
        final period = monthKey(2026, m);
        expect(o.spendings, c.summary(period).totals.spent.minor);
        expect(
          o.monthlyPayments,
          recurringPayments(ledger, year: 2026, month: m).total,
        );
        expect(o.netSavings, o.income.total - o.monthlyPayments - o.spendings);
        ytd += o.netSavings;
        expect(o.ytdNet, ytd, reason: 'YTD through $period');
        final row = yearHistory(ledger, 2026).months[m - 1];
        expect(row.net, o.netSavings);
        expect(row.cashFlow, o.cashFlow);
        expect(
          row.food + row.other + row.monthlyPayments - o.monthlyPayments,
          o.spendings,
        );
        final trend = savingsTrend(ledger, 2026, 6, 6)[m - 1];
        expect(trend.period, period);
        expect(trend.net, o.netSavings);
        expect(trend.cashFlow, o.cashFlow);
      }
      final april = savingsOverview(ledger, 2026, 4);
      expect(april.income.total, 540000);
      expect(april.income.irregular, 30000);
      expect(april.income.regular, 510000);
      expect(april.income.nonCash, 10000, reason: 'RRSP match default');
      expect(april.cashFlow, april.netSavings - 10000);
      expect(april.monthlyPayments, 185000);
      expect(savingsOverview(ledger, 2026, 2).monthlyPayments, 180000);
      final history = yearHistory(ledger, 2026);
      expect(history.months[2].monthlyPayments, 150000 + 185000);
      expect(history.months[0].food, 61000);
      expect(history.months[0].other, 20000);
      expect(
        history.totals.net,
        history.months.fold<int>(0, (s, r) => s + r.net),
      );
      expect(history.monthsWithData, 12, reason: 'recurring runs all year');
      expect(history.average.net, roundDiv(history.totals.net, 12));
      expect(historyYears(ledger), [2026]);
    });

    test('recurring scope, apply, status, history and propagate', () async {
      final ledger = c.savings;
      final gym = ledger.recurring.firstWhere((p) => p.label == 'Gym');
      expect(
        [for (var m = 1; m <= 12; m++) gym.activeIn(2026, m)],
        [
          false, false, true, true, true, true, true, true, true, false, false,
          false, //
        ],
      );
      expect(gym.activeIn(2025, 1), isTrue);
      expect(gym.activeIn(2027, 1), isTrue);
      expect(gym.activeIn(2027, 3), isFalse);
      expect(gym.activeIn(2028, 1), isFalse);
      final view = recurringPayments(ledger, year: 2026, month: 2);
      expect(view.total, 180000);
      expect(view.countsInMonth(gym), isFalse);
      expect([for (final g in view.byGroup) g.label], ['Housing']);
      expect(
        [
          for (final g in recurringPayments(
            ledger,
            year: 2026,
            month: 3,
          ).byGroup)
            g.label,
        ],
        ['Health', 'Housing'],
      );

      final first = await c.applyRecurringPayments([
        (year: 2026, month: 2),
        (year: 2026, month: 3),
      ]);
      expect(first, (created: 3, skipped: 0, months: 2));
      final again = await c.applyRecurringPayments([(year: 2026, month: 3)]);
      expect(again, (created: 0, skipped: 2, months: 1));
      var status = recurringApplyStatus(c.savings, 2026);
      expect(status.months[1].applied, isTrue);
      expect(status.months[1].matchesCurrent, isTrue);
      expect(status.months[2].appliedCents, 185000);
      expect(status.months[3].applied, isFalse);
      final mortgage = c.savings.recurring.firstWhere(
        (p) => p.label == 'Mortgage',
      );
      expect(c.savings.spendingIn('2026-03').map((s) => s.date).toSet(), {
        '2026-03-01',
      });
      await c.editRecurringPayment(
        mortgage.id,
        label: 'Mortgage',
        amount: _m(190000),
        dayOfMonth: 1,
        isEssential: true,
      );
      status = recurringApplyStatus(c.savings, 2026);
      expect(status.months[1].matchesCurrent, isFalse);
      final updated = await c.propagateRecurringPayment(
        mortgage.id,
        year: 2026,
        fromMonth: 3,
        toMonth: 2,
      );
      expect(updated, 2);
      final hist = recurringMonthlyHistory(
        c.savings,
        c.savings.recurringById(mortgage.id)!,
        2026,
      );
      expect(hist[1].appliedCents, 190000);
      expect(hist[3].applied, isFalse);
      expect(
        recurringApplyStatus(c.savings, 2026).months[1].matchesCurrent,
        isTrue,
      );
      final breakdown = recurringYearlyBreakdown(c.savings, 2026);
      expect(breakdown.groups, ['Health', 'Housing']);
      expect(breakdown.months[0].byGroup, [0, 190000]);
      expect(breakdown.months[3].total, 195000);
      // Deleting the payment keeps its applied history (RN parity).
      await c.deleteRecurringPayment(mortgage.id);
      expect(
        c.savings.spending.where((s) => s.recurringId == mortgage.id),
        hasLength(2),
      );
      expect(savingsOverview(c.savings, 2026, 2).monthlyPayments, 0);
    });

    test('income templates apply once per month on a clamped day', () async {
      final t = await c.addIncomeTemplate(
        sourceType: 'payroll',
        label: 'Salary',
        amount: _m(250000),
        dayOfMonth: 31,
      );
      await c.addIncomeTemplate(
        sourceType: 'rental',
        label: 'Basement',
        amount: _m(90000),
        active: false,
      );
      expect(recurringPayments(c.savings).savedMonthlyIncome, 250000);
      expect(await c.applyIncomeTemplates(2026, 2), (created: 1, skipped: 0));
      expect(await c.applyIncomeTemplates(2026, 2), (created: 0, skipped: 1));
      final row = c.savings.income.firstWhere((e) => e.templateId == t);
      expect(row.date, '2026-02-28');
      expect(savingsOverview(c.savings, 2026, 2).income.total, 500000 + 250000);
    });

    test('goals: active goals feed overview, history goals and pace', () async {
      final trip = await c.addSavingsGoal(
        type: 'custom',
        name: 'Trip',
        target: _m(120000),
        current: _m(20000),
        targetDate: '2026-11-30',
        monthlyAllocation: _m(15000),
      );
      final fund = await c.addSavingsGoal(
        type: 'emergency_fund',
        name: ' ',
        target: _m(600000),
        monthsOfExpenses: 6,
      );
      final ledger = c.savings;
      expect(ledger.goalById(fund)!.name, 'Safety pillow');
      expect(ledger.goalById(trip)!.paceCents, 20000); // 100000 / 5 months
      expect(ledger.goalById(fund)!.paceCents, isNull);
      expect(savingsOverview(ledger, 2026, 6).goals, hasLength(2));
      expect(yearHistory(ledger, 2026).goals.savingsMonthly, 15000);
      expect(yearHistory(ledger, 2026).goals.savingsYearly, 720000);
      await c.setSavingsGoalStatus(trip, SavingsGoalStatus.achieved);
      expect(savingsOverview(c.savings, 2026, 6).goals.map((g) => g.id), [
        fund,
      ]);
      expect(yearHistory(c.savings, 2026).goals.savingsMonthly, isNull);
      expect(c.emergencyFundSuggestionFor(6).suggestedTarget, 6 * 180000);
      await c.deleteSavingsGoal(fund);
      expect(c.savings.goals.map((g) => g.id), [trip]);
    });

    test('projection: elapsed months are history; scenarios add up', () {
      final p = c.savingsProjectionFor(2026);
      final history = yearHistory(c.savings, 2026);
      expect(p.currentMonth, 6);
      expect(p.months.map((m) => m.status).toList(), [
        for (var m = 1; m <= 12; m++)
          m < 6
              ? MonthStatus.actual
              : m == 6
              ? MonthStatus.current
              : MonthStatus.future,
      ]);
      for (final s in p.scenarios) {
        for (final m in s.months.take(5)) {
          expect(m.projectedNet, history.months[m.month - 1].net);
        }
        expect(
          s.projectedYearEnd,
          s.months.fold<int>(0, (t, m) => t + m.projectedNet),
        );
        for (final m in s.months.where((m) => m.breakdown != null)) {
          final b = m.breakdown!;
          expect(m.projectedNet, b.income - b.recurring - b.spending);
          expect(
            b.recurring,
            savingsOverview(c.savings, 2026, m.month).monthlyPayments,
          );
        }
      }
      expect(p.sampleMonths, 5);
      expect(
        p.actualToDate,
        [for (var m = 0; m < 6; m++) history.months[m].net]
            .fold<int>(0, (s, v) => s + v),
      );
      // Base: median income of five 500000 months, median spend.
      final july = p.months[6].breakdown!;
      expect(july.income, 500000);
      expect(july.incomeSource, 'history');
      expect(july.spending, 84000); // median of 81k, 82k, 84k, 85k, 233k
      expect(july.recurring, 185000);
      final pess = p.scenarios[Scenario.pessimistic.index].months[6].breakdown!;
      expect(pess.spending, greaterThanOrEqualTo(july.spending));
      final opt = p.scenarios[Scenario.optimistic.index].months[6].breakdown!;
      expect(opt.spending, lessThanOrEqualTo(july.spending));
      // One-off gift and the RRSP match are excluded from the pace.
      expect(p.excludesOneOffIncome, isTrue);
      expect(
        p.paceMonthly,
        roundDiv(
          [3, 4, 5].fold<int>(0, (s, m) => s + history.months[m - 1].net) -
              30000,
          3,
        ),
      );
    });

    test('a Planning month cap anchors Base spending '
        '(scenarioProjection.ts:103-118)', () async {
      final before = c.savingsProjectionFor(2026);
      final future = before.months.firstWhere(
        (m) => m.status == MonthStatus.future,
      );
      expect(future.breakdown!.spendingSource, isNot('budget'));
      await c.setMonthCap(
        '2026-${future.month.toString().padLeft(2, '0')}',
        _m(777700),
      );
      final after = c.savingsProjectionFor(2026);
      final m = after.months[future.month - 1];
      expect(m.breakdown!.spendingSource, 'budget');
      expect(m.breakdown!.spending, 777700);
      expect(
        m.projectedNet,
        m.breakdown!.income - m.breakdown!.recurring - 777700,
      );
      // Other months keep their history-based estimate.
      final other = before.months.firstWhere(
        (x) => x.status == MonthStatus.future && x.month != future.month,
      );
      expect(after.months[other.month - 1].projectedNet, other.projectedNet);
    });

    test('a cleared target or deleted applied row can be set again '
        '(absorbing tombstones)', () async {
      await c.setSavingsTargets(2026, [5], _m(100000));
      await c.setSavingsTargets(2026, [5], null);
      expect(c.savingsProjectionFor(2026).months[4].targetCents, isNull);
      await c.setSavingsTargets(2026, [5], _m(20000));
      expect(c.savingsProjectionFor(2026).months[4].targetCents, 20000);
      await c.setSavingsTargets(2026, [5], null);
      await c.setSavingsTargets(2026, [5], _m(30000));
      expect(c.savingsProjectionFor(2026).months[4].targetCents, 30000);
      expect(
        c.view.of(EntityKind.savingsTarget).where((e) => !e.deleted),
        hasLength(1),
      );
    });

    test('targets grade months and converge per month', () async {
      await c.setSavingsTargets(2026, [5], _m(100000));
      await c.setSavingsTargets(2026, [8, 9], _m(50000));
      var p = c.savingsProjectionFor(2026);
      final may = p.months[4];
      expect(may.targetCents, 100000);
      expect(may.goalDeltaCents, may.actualNet! - 100000);
      expect(may.goalHit, may.actualNet! >= 100000);
      expect(may.goalAttainmentPct, roundDiv(may.actualNet! * 100, 100000));
      expect(p.goalPerformance.monthsTracked, 1);
      expect(p.targetedRemaining, 100000);
      expect(p.monthsWithTarget, 2);
      await c.setSavingsTargets(2026, [5], _m(-5000));
      expect(c.savingsProjectionFor(2026).months[4].targetCents, -5000);
      expect(c.savingsProjectionFor(2026).months[4].goalAttainmentPct, isNull);
      await c.setSavingsTargets(2026, [5, 8], null);
      p = c.savingsProjectionFor(2026);
      expect(p.months[4].targetCents, isNull);
      expect(p.months[7].targetCents, isNull);
      expect(p.months[8].targetCents, 50000);
      expect(
        c.view.of(EntityKind.savingsTarget).where((e) => !e.deleted),
        hasLength(1),
      );
    });

    test('a year goal yields gap and required monthly saving', () async {
      await c.addSavingsGoal(type: 'custom', name: 'Year', target: _m(1000000));
      final p = c.savingsProjectionFor(2026);
      expect(p.yearGoal, 1000000);
      expect(p.goalGap, p.projectedYearEnd - 1000000);
      final open = p.months.where((m) => m.status != MonthStatus.actual).length;
      final need = ceilDiv(1000000 - p.actualToDate, open);
      expect(p.requiredMonthly, need < 0 ? 0 : need);
    });

    test('templates replace history as the income estimate', () async {
      await c.addIncomeTemplate(
        sourceType: 'payroll',
        label: 'Salary',
        amount: _m(700000),
      );
      final p = c.savingsProjectionFor(2026);
      for (final s in p.scenarios) {
        expect(s.months[8].breakdown!.income, 700000);
        expect(s.months[8].breakdown!.incomeSource, 'templates');
      }
      expect(
        p.warnings,
        isNot(contains(startsWith('Scenarios coincide'))),
        reason: 'spending quantiles still vary',
      );
    });
  });

  group('empty ledger forecast', () {
    test(
      'warns about missing estimates; every scenario equals recurring',
      () async {
        final c = _controller(1);
        await c.addRecurringPayment(label: 'Phone', amount: _m(5000));
        final p = c.savingsProjectionFor(2026);
        expect(p.sampleMonths, 0);
        expect(p.months[8].breakdown!.incomeSource, 'missing');
        expect(p.months[8].breakdown!.spendingSource, 'missing');
        expect(p.warnings, contains(startsWith('Limited history')));
        expect(p.warnings, contains(startsWith('Scenarios coincide')));
        expect(p.projectedYearEnd, -5000 * 12);
        // A past year is all actuals; a future year all forecast.
        expect(
          c
              .savingsProjectionFor(2025)
              .months
              .every((m) => m.status == MonthStatus.actual),
          isTrue,
        );
        expect(c.savingsProjectionFor(2027).currentMonth, isNull);
      },
    );
  });

  group('import (draft then confirm)', () {
    test('CSV and line parsing follow the RN rules with exact amounts', () {
      final csv = parseSavingsText(
        'Date,Description,Category,Amount,Type\n'
        '2026-06-01,Salary,,"3,250.10",income\n'
        '2026-06-02,Netflix,Subscriptions,15.999,\n'
        '2026-06-03,Groceries,Food,82.5,\n'
        '2026-06-04,Refund,,-12,\n'
        'bad-date,Coffee,,4.005,\n',
        today: '2026-06-15',
      );
      expect(csv.income.single.amount, 325010);
      expect(csv.income.single.date, '2026-06-01');
      expect(csv.recurring.single.amount, 1600);
      expect(csv.recurring.single.groupLabel, 'Subscriptions');
      expect([for (final s in csv.spending) s.amount], [8250, 401]);
      expect(csv.spending.last.date, '2026-06-15');
      final lines = parseSavingsText(
        'Payroll deposit 2500.00\nRent \$1800\nCoffee 4.50\nnonsense',
        today: '2026-06-15',
      );
      expect(lines.income.single.label, 'Payroll deposit');
      expect(lines.recurring.single.amount, 180000);
      expect(lines.spending.single.amount, 450);
      final onlyIncome = parseSavingsText(
        'Payroll deposit 2500.00\nRent 1800\nCoffee 4.50',
        today: '2026-06-15',
        scope: SavingsImportScope.income,
      );
      expect(onlyIncome.length, 1);
      expect(parseImportAmount('12.3.4'), 1230);
      expect(parseImportAmount('abc'), isNull);
      expect(parseImportAmount('-3'), isNull);
      expect(parseImportAmount('0.005'), 1);
      expect(parseImportAmount('7', exponent: 0), 7);
    });

    test(
      'confirm writes once, shows in every view, and validates first',
      () async {
        final c = _controller(1);
        final draft = c.analyzeSavingsImport(
          'Payroll deposit 2500.00\nRent 1800\nCoffee 4.50',
        );
        expect(c.operations, isEmpty, reason: 'analysis persists nothing');
        final job = c.newId();
        expect(await c.commitSavingsImport(job, draft), (
          income: 1,
          spending: 1,
          recurring: 1,
        ));
        final ops = c.operations.length;
        expect(await c.commitSavingsImport(job, draft), (
          income: 0,
          spending: 0,
          recurring: 0,
        ));
        expect(c.operations.length, ops);
        final ledger = c.savings;
        expect(savingsOverview(ledger, 2026, 6).income.total, 250000);
        expect(recurringPayments(ledger, year: 2026, month: 6).total, 180000);
        expect(ledger.recurring.single.source, 'ai_import');
        expect(ledger.spendingIn('2026-06').single.amount, 450);
        expect(
          c.savingsProjectionFor(2026).months[5].breakdown!.recurring,
          180000,
        );

        final bad = parseSavingsText(
          'Date,Label,Amount\n2026-06-01,Fine,5\n2026-02-30,Broken,5',
          today: '2026-06-15',
        );
        await expectLater(
          c.commitSavingsImport(c.newId(), bad),
          throwsA(isA<DomainException>()),
        );
        expect(c.operations.length, ops, reason: 'nothing written');
      },
    );
  });

  group('persistence and sync', () {
    Future<BudgetController> seeded() async {
      final c = _controller(1);
      final b = _Budget(c);
      await b.setup();
      await b.expense(b.groceries, 12345, '2026-04-02');
      await c.addSavingsIncome(
        sourceType: 'custom:Child benefit',
        label: 'Benefit',
        amount: _m(65000),
        date: '2026-04-20',
      );
      await c.addRecurringPayment(
        label: 'Internet',
        amount: _m(7000),
        customMonths: true,
        scopeYear: 2026,
        activeMonths: [4, 5],
      );
      await c.addSavingsGoal(type: 'custom', name: 'Car', target: _m(900000));
      await c.addIncomeTemplate(
        sourceType: 'payroll',
        label: 'Pay',
        amount: _m(400000),
      );
      await c.setSavingsTargets(2026, [7], _m(30000));
      await c.applyRecurringPayments([(year: 2026, month: 4)]);
      return c;
    }

    test('encrypted-snapshot JSON round-trip keeps every view', () async {
      final c = await seeded();
      final state = BudgetState.fold(c.operations);
      final restored = BudgetState.fromJson(
        Map<String, Object?>.from(
          jsonDecode(jsonEncode(state.toJson())) as Map,
        ),
      );
      expect(restored.fingerprint, state.fingerprint);
      final r = _controller(1, state: restored);
      expect(
        _projectionDigest(r.savingsProjectionFor(2026)),
        _projectionDigest(c.savingsProjectionFor(2026)),
      );
      expect(
        r.savingsOverviewFor(2026, 4).netSavings,
        c.savingsOverviewFor(2026, 4).netSavings,
      );
      expect(r.savings.recurring.single.activeMonths, [4, 5]);
      expect(r.savings.targets, {'2026-07': 30000});
    });

    test('fold is order independent', () async {
      final c = await seeded();
      final ops = c.operations;
      final reversed = BudgetState.fold(ops.reversed);
      final shuffled = BudgetState.fold([...ops]..shuffle());
      expect(reversed.fingerprint, BudgetState.fold(ops).fingerprint);
      expect(shuffled.fingerprint, reversed.fingerprint);
      final a = SavingsLedger.from(reversed.view, currentMonth: '2026-06');
      final b = SavingsLedger.from(shuffled.view, currentMonth: '2026-06');
      expect(
        _projectionDigest(
          savingsProjection(a, 2026, nowYear: 2026, nowMonth: 6),
        ),
        _projectionDigest(
          savingsProjection(b, 2026, nowYear: 2026, nowMonth: 6),
        ),
      );
    });

    test('two devices applying and targeting offline converge', () async {
      final a = await seeded();
      final shared = BudgetState.fold(a.operations);
      final b = _controller(2, state: shared, idBase: 5000);
      // Both apply the same month and set the same target, offline.
      await a.applyRecurringPayments([(year: 2026, month: 5)]);
      await b.applyRecurringPayments([(year: 2026, month: 5)]);
      await a.setSavingsTargets(2026, [8], _m(11100));
      await b.setSavingsTargets(2026, [8], _m(22200));
      await b.addSavingsIncome(
        sourceType: 'bonus',
        label: 'Bonus',
        amount: _m(5000),
        date: '2026-05-03',
      );
      await a.mergeRemote(b.operations);
      await b.mergeRemote(a.operations);
      expect(
        BudgetState.fold(a.operations).fingerprint,
        BudgetState.fold(b.operations).fingerprint,
      );
      for (final c in [a, b]) {
        expect(
          c.savings.spending.where((s) => s.period == '2026-05'),
          hasLength(1),
          reason: 'one applied row per payment and month',
        );
        expect(
          recurringApplyStatus(c.savings, 2026).months[4].matchesCurrent,
          isTrue,
        );
      }
      expect(a.savings.targets['2026-08'], b.savings.targets['2026-08']);
      expect(
        _projectionDigest(a.savingsProjectionFor(2026)),
        _projectionDigest(b.savingsProjectionFor(2026)),
      );
    });
  });
}
