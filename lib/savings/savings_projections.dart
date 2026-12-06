import '../planning/planning_model.dart' show monthCap;
import 'savings_model.dart';

/// Pure savings projections over one [SavingsLedger]. Ports of RN `e112797`
/// `src/features/budget/local/savings/localSavingsProjector.ts` (overview,
/// trend, monthly payments, history, comparison, apply status) and
/// `scenarioProjection.ts` (the forecast the local app serves:
/// `localSavingsApi.ts:58`). Integer minor units throughout; every division
/// uses [roundDiv] (JavaScript `Math.round`: nearest, ties toward +infinity)
/// except `requiredMonthly`, which uses [ceilDiv] like RN.

// ------------------------------------------------------------------ overview

class IncomeTotals {
  const IncomeTotals({
    required this.total,
    required this.regular,
    required this.irregular,
    required this.nonCash,
    required this.bySource,
  });
  final int total, regular, irregular, nonCash;

  /// Source → total, in first-seen order of the newest-first entry list.
  final Map<String, int> bySource;

  /// localSavingsProjector.ts:144-161.
  factory IncomeTotals.of(Iterable<SavingsIncome> entries) {
    var total = 0, regular = 0, irregular = 0, nonCash = 0;
    final bySource = <String, int>{};
    for (final e in entries) {
      total += e.amount;
      if (e.irregular) {
        irregular += e.amount;
      } else {
        regular += e.amount;
      }
      if (e.excludedFromCashflow) nonCash += e.amount;
      bySource[e.sourceType] = (bySource[e.sourceType] ?? 0) + e.amount;
    }
    return IncomeTotals(
      total: total,
      regular: regular,
      irregular: irregular,
      nonCash: nonCash,
      bySource: Map.unmodifiable(bySource),
    );
  }
}

class SavingsOverview {
  const SavingsOverview({
    required this.year,
    required this.month,
    required this.income,
    required this.entries,
    required this.monthlyPayments,
    required this.spendings,
    required this.ytdNet,
    required this.ytdCashFlow,
    required this.goals,
  });
  final int year, month;
  final IncomeTotals income;
  final List<SavingsIncome> entries;

  /// Active recurring payments due this month.
  final int monthlyPayments;

  /// Budget "Spent" for the month (the dashboard's own figure).
  final int spendings;
  final int ytdNet, ytdCashFlow;
  final List<SavingsGoal> goals;
  int get spendingTotal => monthlyPayments + spendings;
  int get netSavings => income.total - spendingTotal;
  int get cashFlow => netSavings - income.nonCash;
}

/// localSavingsProjector.ts:200-234 (`getOverview`) and 163-186 (`computeYtd`).
SavingsOverview savingsOverview(SavingsLedger l, int year, int month) {
  final entries = l.incomeIn(monthKey(year, month));
  var ytdNet = 0, nonCash = 0;
  for (var m = 1; m <= month; m++) {
    final p = monthKey(year, m);
    final t = IncomeTotals.of(l.incomeIn(p));
    nonCash += t.nonCash;
    ytdNet += t.total - l.monthlyPayments(year, m) - l.spendIn(p).total;
  }
  return SavingsOverview(
    year: year,
    month: month,
    income: IncomeTotals.of(entries),
    entries: List.unmodifiable(entries),
    monthlyPayments: l.monthlyPayments(year, month),
    spendings: l.spendIn(monthKey(year, month)).total,
    ytdNet: ytdNet,
    ytdCashFlow: ytdNet - nonCash,
    goals: List.unmodifiable(
      l.goals.where((g) => g.status == SavingsGoalStatus.active),
    ),
  );
}

class TrendPoint {
  const TrendPoint(
    this.period, {
    required this.income,
    required this.monthlyPayments,
    required this.spendings,
    required this.nonCash,
    required this.hasExpenseData,
  });
  final String period;
  final int income, monthlyPayments, spendings, nonCash;
  final bool hasExpenseData;
  int get spending => monthlyPayments + spendings;
  int get net => income - spending;
  int get cashFlow => net - nonCash;
}

/// localSavingsProjector.ts:236-270: [months] (1..60) ending at year/month.
List<TrendPoint> savingsTrend(
  SavingsLedger l,
  int year,
  int month,
  int months,
) {
  final span = months.clamp(1, 60);
  final start = year * 12 + (month - 1) - (span - 1);
  return [
    for (var i = 0; i < span; i++)
      () {
        final y = floorDiv(start + i, 12), m = (start + i) % 12 + 1;
        final p = monthKey(y, m);
        final t = IncomeTotals.of(l.incomeIn(p));
        final spend = l.spendIn(p);
        return TrendPoint(
          p,
          income: t.total,
          monthlyPayments: l.monthlyPayments(y, m),
          spendings: spend.total,
          nonCash: t.nonCash,
          hasExpenseData: spend.logged,
        );
      }(),
  ];
}

// ------------------------------------------------------- recurring payments

class RecurringGroup {
  const RecurringGroup(this.label, this.subtotal);
  final String? label;
  final int subtotal;
}

class RecurringPaymentsView {
  const RecurringPaymentsView({
    required this.items,
    required this.total,
    required this.byGroup,
    required this.savedMonthlyIncome,
    this.year,
    this.month,
  });
  final List<RecurringPayment> items;
  final int? year, month;
  final int total, savedMonthlyIncome;
  final List<RecurringGroup> byGroup;
  bool countsInMonth(RecurringPayment p) =>
      year == null || month == null ? p.active : p.countsIn(year!, month!);
}

/// localSavingsProjector.ts:294-366. With a month, only payments due in it
/// count toward the total and the group subtotals.
RecurringPaymentsView recurringPayments(
  SavingsLedger l, {
  int? year,
  int? month,
}) {
  var total = 0;
  final groups = <String?, int>{};
  for (final p in l.recurring) {
    if (!p.active) continue;
    if (year != null && month != null && !p.activeIn(year, month)) continue;
    total += p.amount;
    groups[p.groupLabel] = (groups[p.groupLabel] ?? 0) + p.amount;
  }
  final keys = groups.keys.toList()..sort(compareGroupLabels);
  return RecurringPaymentsView(
    items: l.recurring,
    year: year,
    month: month,
    total: total,
    byGroup: List.unmodifiable([
      for (final k in keys) RecurringGroup(k, groups[k]!),
    ]),
    savedMonthlyIncome: l.templates
        .where((t) => t.active)
        .fold(0, (s, t) => s + t.amount),
  );
}

class ApplyMonthStatus {
  const ApplyMonthStatus(
    this.month, {
    required this.appliedCents,
    required this.appliedCount,
    required this.matchesCurrent,
  });
  final int month, appliedCents, appliedCount;
  final bool matchesCurrent;
  bool get applied => appliedCount > 0;
}

/// localSavingsProjector.ts:588-618.
({int currentCount, int currentTotal, List<ApplyMonthStatus> months})
recurringApplyStatus(SavingsLedger l, int year) {
  final active = l.recurring.where((p) => p.active).toList();
  final byPeriod = <String, ({int cents, int count})>{};
  for (final s in l.spending) {
    final period = s.period;
    if (s.recurringId == null || period == null) continue;
    if (!period.startsWith('$year-')) continue;
    final hit = byPeriod[period] ?? (cents: 0, count: 0);
    byPeriod[period] = (cents: hit.cents + s.amount, count: hit.count + 1);
  }
  return (
    currentCount: active.length,
    currentTotal: active.fold(0, (s, p) => s + p.amount),
    months: List.unmodifiable([
      for (var m = 1; m <= 12; m++)
        () {
          final scoped = active.where((p) => p.activeIn(year, m)).toList();
          final total = scoped.fold(0, (s, p) => s + p.amount);
          final hit = byPeriod[monthKey(year, m)] ?? (cents: 0, count: 0);
          return ApplyMonthStatus(
            m,
            appliedCents: hit.cents,
            appliedCount: hit.count,
            matchesCurrent:
                hit.count > 0 &&
                scoped.isNotEmpty &&
                hit.count == scoped.length &&
                hit.cents == total,
          );
        }(),
    ]),
  );
}

/// localSavingsProjector.ts:620-646: per month, in scope / applied / amount.
List<({int month, bool inScope, bool applied, int? appliedCents})>
recurringMonthlyHistory(SavingsLedger l, RecurringPayment p, int year) {
  final byPeriod = <String, int>{};
  for (final s in l.spending) {
    final period = s.period;
    if (s.recurringId != p.id || period == null) continue;
    if (!period.startsWith('$year-')) continue;
    byPeriod[period] = (byPeriod[period] ?? 0) + s.amount;
  }
  return [
    for (var m = 1; m <= 12; m++)
      (
        month: m,
        inScope: p.activeIn(year, m),
        applied: byPeriod.containsKey(monthKey(year, m)),
        appliedCents: byPeriod[monthKey(year, m)],
      ),
  ];
}

/// localSavingsProjector.ts:648-688: per month, each group's subtotal in a
/// stable group order (named A→Z, ungrouped last).
({
  List<String?> groups,
  List<({int month, int total, List<int> byGroup})> months,
})
recurringYearlyBreakdown(SavingsLedger l, int year) {
  final items = l.recurring.where((p) => p.active).toList();
  final groups = {for (final p in items) p.groupLabel}.toList()
    ..sort(compareGroupLabels);
  return (
    groups: List.unmodifiable(groups),
    months: List.unmodifiable([
      for (var m = 1; m <= 12; m++)
        () {
          final totals = <String?, int>{};
          var total = 0;
          for (final p in items.where((p) => p.activeIn(year, m))) {
            total += p.amount;
            totals[p.groupLabel] = (totals[p.groupLabel] ?? 0) + p.amount;
          }
          return (
            month: m,
            total: total,
            byGroup: List<int>.unmodifiable([
              for (final g in groups) totals[g] ?? 0,
            ]),
          );
        }(),
    ]),
  );
}

/// Essential recurring payments due this month × [months]
/// (localSavingsProjector.ts:368-394). Zero means no history to suggest from.
({int suggestedTarget, int essentialMonthly, int months})
emergencyFundSuggestion(SavingsLedger l, int year, int month, int months) {
  final count = months < 1 ? 1 : months;
  final essential = l.recurring
      .where((p) => p.isEssential && p.countsIn(year, month))
      .fold(0, (s, p) => s + p.amount);
  return (
    suggestedTarget: essential * count,
    essentialMonthly: essential,
    months: count,
  );
}

// ------------------------------------------------------------------- history

const _food = {'food', 'groceries'};
const _pay = {'monthly payments', 'rent & mortgage', 'rent', 'mortgage'};

/// localSavingsProjector.ts:396-401.
String expenseBucket(String categoryName) {
  final n = categoryName.trim().toLowerCase();
  if (_food.contains(n)) return 'food';
  if (_pay.contains(n)) return 'pay';
  return 'other';
}

class HistoryRow {
  const HistoryRow({
    required this.month,
    required this.income,
    required this.monthlyPayments,
    required this.food,
    required this.other,
    required this.nonCash,
  });
  final int month, income, monthlyPayments, food, other, nonCash;
  int get net => income - (monthlyPayments + food + other);
  int get cashFlow => net - nonCash;
  bool get hasData =>
      income != 0 || monthlyPayments != 0 || food != 0 || other != 0;
}

class ColumnTotals {
  const ColumnTotals({
    required this.income,
    required this.monthlyPayments,
    required this.food,
    required this.other,
    required this.net,
    required this.cashFlow,
  });
  final int income, monthlyPayments, food, other, net, cashFlow;
}

class YearGoals {
  const YearGoals({
    this.foodMonthly,
    this.otherMonthly,
    this.savingsMonthly,
    this.savingsYearly,
  });
  final int? foodMonthly, otherMonthly, savingsMonthly, savingsYearly;
}

class YearHistory {
  const YearHistory({
    required this.year,
    required this.months,
    required this.totals,
    required this.average,
    required this.monthsWithData,
    required this.goals,
  });
  final int year;
  final List<HistoryRow> months;
  final ColumnTotals totals, average;
  final int monthsWithData;
  final YearGoals goals;
}

/// localSavingsProjector.ts:480-541. The food/monthly-payments/other columns
/// split the dashboard's "Spent" by category name, so they always sum to it.
YearHistory yearHistory(SavingsLedger l, int year) {
  final rows = <HistoryRow>[];
  var income = 0, pay = 0, food = 0, other = 0, net = 0, cash = 0, withData = 0;
  for (var m = 1; m <= 12; m++) {
    final p = monthKey(year, m);
    final t = IncomeTotals.of(l.incomeIn(p));
    final buckets = {'food': 0, 'pay': 0, 'other': 0};
    for (final line in l.spendIn(p).byCategoryName) {
      final b = expenseBucket(line.name);
      buckets[b] = buckets[b]! + line.spent;
    }
    final row = HistoryRow(
      month: m,
      income: t.total,
      monthlyPayments: buckets['pay']! + l.monthlyPayments(year, m),
      food: buckets['food']!,
      other: buckets['other']!,
      nonCash: t.nonCash,
    );
    rows.add(row);
    income += row.income;
    pay += row.monthlyPayments;
    food += row.food;
    other += row.other;
    net += row.net;
    cash += row.cashFlow;
    if (row.hasData) withData++;
  }
  final d = withData < 1 ? 1 : withData;
  return YearHistory(
    year: year,
    months: List.unmodifiable(rows),
    totals: ColumnTotals(
      income: income,
      monthlyPayments: pay,
      food: food,
      other: other,
      net: net,
      cashFlow: cash,
    ),
    average: ColumnTotals(
      income: roundDiv(income, d),
      monthlyPayments: roundDiv(pay, d),
      food: roundDiv(food, d),
      other: roundDiv(other, d),
      net: roundDiv(net, d),
      cashFlow: roundDiv(cash, d),
    ),
    monthsWithData: withData,
    goals: _yearGoals(l, year),
  );
}

/// localSavingsProjector.ts:420-478. Category caps are this app's per-category
/// monthly budgets; the RN "planned budget" (Planning tab) has no counterpart
/// in this ledger yet, so no planned spending is assumed.
YearGoals _yearGoals(SavingsLedger l, int year) {
  final active = l.goals.where((g) => g.status == SavingsGoalStatus.active);
  int? positive(int v) => v > 0 ? v : null;
  final caps = <String, int>{
    for (final b in l.view.monthBudgets)
      if (!b.deleted && b.month.startsWith('$year-'))
        '${b.categoryId}:${b.month}': b.amount.minor,
  };
  final foodValues = <int>[], otherValues = <int>[];
  for (var m = 1; m <= 12; m++) {
    for (final c in l.view.categories.where((c) => !c.deleted)) {
      final bucket = expenseBucket(c.name);
      if (bucket == 'pay') continue;
      final cap = caps['${c.id}:${monthKey(year, m)}'];
      if (cap == null || cap <= 0) continue;
      (bucket == 'food' ? foodValues : otherValues).add(cap);
    }
  }
  int? avg(List<int> v) =>
      v.isEmpty ? null : roundDiv(v.fold(0, (s, x) => s + x), v.length);
  return YearGoals(
    foodMonthly: avg(foodValues),
    otherMonthly: avg(otherValues),
    savingsMonthly: active.isEmpty
        ? null
        : positive(active.fold(0, (s, g) => s + (g.monthlyAllocation ?? 0))),
    savingsYearly: active.isEmpty
        ? null
        : positive(active.fold(0, (s, g) => s + g.target)),
  );
}

/// Years with income or expenses, newest first (localSavingsProjector.ts:543-560).
List<int> historyYears(SavingsLedger l) {
  final years = <int>{
    for (final e in l.income) int.parse(e.date.substring(0, 4)),
    for (final t in l.view.transactions)
      if (!t.deleted && t.kind == 'expense') int.parse(t.date.substring(0, 4)),
  };
  return years.toList()..sort((a, b) => b.compareTo(a));
}

class YearDelta {
  const YearDelta({
    required this.fromYear,
    required this.toYear,
    required this.income,
    required this.monthlyPayments,
    required this.food,
    required this.other,
    required this.net,
    required this.cashFlow,
    required this.netPct,
  });
  final int fromYear, toYear, income, monthlyPayments, food, other, net;
  final int cashFlow;
  final int? netPct;
}

/// localSavingsProjector.ts:562-605: up to the five latest distinct years.
({List<YearHistory> years, List<YearDelta> deltas}) compareYears(
  SavingsLedger l,
  Iterable<int> years,
) {
  final unique = years.toSet().toList()..sort();
  final picked = unique.length > 5 ? unique.sublist(unique.length - 5) : unique;
  final histories = [for (final y in picked) yearHistory(l, y)];
  return (
    years: List.unmodifiable(histories),
    deltas: List.unmodifiable([
      for (var i = 1; i < histories.length; i++)
        () {
          final a = histories[i - 1].totals, b = histories[i].totals;
          return YearDelta(
            fromYear: histories[i - 1].year,
            toYear: histories[i].year,
            income: b.income - a.income,
            monthlyPayments: b.monthlyPayments - a.monthlyPayments,
            food: b.food - a.food,
            other: b.other - a.other,
            net: b.net - a.net,
            cashFlow: b.cashFlow - a.cashFlow,
            netPct: a.net == 0
                ? null
                : roundDiv((b.net - a.net) * 100, a.net.abs()),
          );
        }(),
    ]),
  );
}

// ---------------------------------------------------------------- projection

enum MonthStatus { actual, current, future }

/// The four scenarios, keyed by RN's method tokens (scenarioProjection.ts:14-19).
/// Quantiles are in quarters: 1 = 25th, 2 = median, 3 = 75th percentile.
enum Scenario {
  cautious('historical_average', 'Cautious', 1, 2),
  base('hybrid', 'Base', 2, 2),
  optimistic('trend', 'Optimistic', 2, 1),
  pessimistic('pessimistic', 'Pessimistic', 1, 3);

  const Scenario(this.method, this.label, this.incomeQ, this.spendQ);
  final String method, label;
  final int incomeQ, spendQ;

  /// A legacy `planned_budget` choice maps to Base (scenarioProjection.ts:36).
  static Scenario fromMethod(String method) =>
      values.firstWhere((s) => s.method == method, orElse: () => Scenario.base);
}

class ForecastBreakdown {
  const ForecastBreakdown({
    required this.income,
    required this.recurring,
    required this.spending,
    required this.incomeSource,
    required this.spendingSource,
    required this.recordedNet,
  });
  final int income, recurring, spending, recordedNet;

  /// entries | templates | history | missing; and budget | history | missing.
  final String incomeSource, spendingSource;
}

class ProjectionMonth {
  const ProjectionMonth({
    required this.month,
    required this.status,
    required this.actualNet,
    required this.targetCents,
    required this.projectedNet,
    required this.projectionSource,
    required this.hasData,
    required this.spendingLogged,
    required this.oneOffIncome,
    required this.nonCashIncome,
    required this.goalDeltaCents,
    required this.goalAttainmentPct,
    required this.goalHit,
    this.breakdown,
  });
  final int month;
  final MonthStatus status;
  final int? actualNet, targetCents;
  final int projectedNet;
  final String? projectionSource;
  final bool hasData, spendingLogged;
  final int oneOffIncome, nonCashIncome;
  final int? goalDeltaCents, goalAttainmentPct;
  final bool? goalHit;
  final ForecastBreakdown? breakdown;
}

class ScenarioResult {
  const ScenarioResult({
    required this.scenario,
    required this.months,
    required this.projectedYearEnd,
    required this.projectedCashFlowYearEnd,
  });
  final Scenario scenario;
  final List<ProjectionMonth> months;
  final int projectedYearEnd, projectedCashFlowYearEnd;

  /// Future net plus only the unrecorded part of the current month.
  List<({int month, int netChange})> get remainingMonths => [
    for (final m in months)
      if (m.status != MonthStatus.actual)
        (
          month: m.month,
          netChange:
              m.projectedNet -
              (m.status == MonthStatus.current ? m.actualNet ?? 0 : 0),
        ),
  ];
}

class GoalPerformance {
  const GoalPerformance({
    required this.monthsTracked,
    required this.monthsHit,
    this.hitRatePct,
    this.avgAttainmentPct,
    this.medianAttainmentPct,
  });
  final int monthsTracked, monthsHit;
  final int? hitRatePct, avgAttainmentPct, medianAttainmentPct;
}

class SavingsProjection {
  const SavingsProjection({
    required this.year,
    required this.currentMonth,
    required this.scenario,
    required this.scenarios,
    required this.actualToDate,
    required this.actualCashFlowToDate,
    required this.targetedRemaining,
    required this.monthsRemaining,
    required this.monthsWithTarget,
    required this.paceMonthly,
    required this.paceYearEnd,
    required this.bestMonth,
    required this.potentialMonthly,
    required this.potentialYearEnd,
    required this.excludesOneOffIncome,
    required this.yearGoal,
    required this.monthlyGoal,
    required this.goalPerformance,
    required this.sampleMonths,
    required this.warnings,
    required this.goalGap,
    required this.requiredMonthly,
  });
  final int year;
  final int? currentMonth;
  final Scenario scenario;
  final List<ScenarioResult> scenarios;
  final int actualToDate, actualCashFlowToDate;
  final int targetedRemaining, monthsRemaining, monthsWithTarget;
  final int paceMonthly, paceYearEnd, potentialMonthly, potentialYearEnd;
  final ({int month, int net})? bestMonth;
  final bool excludesOneOffIncome;
  final int? yearGoal, monthlyGoal, goalGap, requiredMonthly;
  final GoalPerformance goalPerformance;
  final int sampleMonths;
  final List<String> warnings;
  ScenarioResult get selected => scenarios[Scenario.values.indexOf(scenario)];
  List<ProjectionMonth> get months => selected.months;
  int get projectedYearEnd => selected.projectedYearEnd;
  int get projectedCashFlowYearEnd => selected.projectedCashFlowYearEnd;
}

/// Linear-interpolated quantile at q = [quarters]/4, rounded with [roundDiv]
/// (scenarioProjection.ts:21-27), exact on integers.
int quantile(List<int> values, int quarters) {
  if (values.isEmpty) return 0;
  final sorted = [...values]..sort();
  final scaled = (sorted.length - 1) * quarters;
  final lo = scaled ~/ 4, r = scaled % 4;
  final hi = r == 0 ? lo : lo + 1;
  return roundDiv(4 * sorted[lo] + (sorted[hi] - sorted[lo]) * r, 4);
}

int? _median(List<int> v) {
  if (v.isEmpty) return null;
  final s = [...v]..sort();
  final mid = s.length ~/ 2;
  return s.length.isOdd ? s[mid] : roundDiv(s[mid - 1] + s[mid], 2);
}

int _max0(int v) => v < 0 ? 0 : v;

/// Deterministic cash-flow forecast for [year] as seen from `nowYear`/`nowMonth`
/// (scenarioProjection.ts:30-191 over localSavingsProjector.ts:690-1031).
SavingsProjection savingsProjection(
  SavingsLedger l,
  int year, {
  required int nowYear,
  required int nowMonth,
  Scenario scenario = Scenario.base,
}) {
  final history = yearHistory(l, year);

  // ---- legacy month grid: status, data flags, targets, grades, pace ----
  final targetBy = <int, int>{
    for (final e in l.targets.entries)
      if (e.key.startsWith('$year-')) int.parse(e.key.substring(5)): e.value,
  };
  final oneOffBy = <int, int>{};
  final entered = <int>{}, spendLogged = <int>{};
  for (final e in l.income.where((e) => e.date.startsWith('$year-'))) {
    final m = int.parse(e.date.substring(5, 7));
    entered.add(m);
    if (e.irregular) oneOffBy[m] = (oneOffBy[m] ?? 0) + e.amount;
  }
  for (final t in l.view.transactions) {
    if (t.deleted || t.kind != 'expense' || !t.date.startsWith('$year-')) {
      continue;
    }
    final m = int.parse(t.date.substring(5, 7));
    entered.add(m);
    spendLogged.add(m);
  }
  MonthStatus statusOf(int m) => year < nowYear
      ? MonthStatus.actual
      : year > nowYear
      ? MonthStatus.future
      : m < nowMonth
      ? MonthStatus.actual
      : m == nowMonth
      ? MonthStatus.current
      : MonthStatus.future;

  final rows = [
    for (final row in history.months)
      () {
        final status = statusOf(row.month);
        final oneOff = oneOffBy[row.month] ?? 0;
        return (
          row: row,
          status: status,
          hasData: status == MonthStatus.actual
              ? row.monthlyPayments != 0 || row.food != 0 || row.other != 0
              : row.hasData,
          oneOff: oneOff,
          repeatable: row.net - oneOff,
        );
      }(),
  ];
  final completed = [
    for (final r in rows)
      if (r.status == MonthStatus.actual && r.hasData) r,
  ];
  final paceAll = completed.isNotEmpty
      ? completed
      : [
          for (final r in rows)
            if (r.status == MonthStatus.current && r.hasData) r,
        ];
  final pace = paceAll.length > 3
      ? paceAll.sublist(paceAll.length - 3)
      : paceAll;
  final paceMonthly = pace.isEmpty
      ? 0
      : roundDiv(pace.fold(0, (s, r) => s + r.repeatable), pace.length);
  ({int month, int net})? best;
  for (final r in completed) {
    if (best == null || r.repeatable > best.net) {
      best = (month: r.row.month, net: r.repeatable);
    }
  }

  final grades =
      <int, ({int? delta, int? pct, bool? hit})>{}; // per month 1..12
  for (final r in rows) {
    final target = targetBy[r.row.month];
    grades[r.row.month] = r.status != MonthStatus.future && target != null
        ? (
            delta: r.row.net - target,
            hit: r.row.net >= target,
            pct: target > 0 ? roundDiv(r.row.net * 100, target) : null,
          )
        : (delta: null, pct: null, hit: null);
  }
  final tracked = grades.values.where((g) => g.hit != null).toList();
  final hits = tracked.where((g) => g.hit!).length;
  final attain = [
    for (final g in tracked)
      if (g.pct != null) g.pct!,
  ];
  final performance = GoalPerformance(
    monthsTracked: tracked.length,
    monthsHit: hits,
    hitRatePct: tracked.isEmpty ? null : roundDiv(hits * 100, tracked.length),
    avgAttainmentPct: attain.isEmpty
        ? null
        : roundDiv(attain.fold(0, (s, v) => s + v), attain.length),
    medianAttainmentPct: _median(attain),
  );

  // ---- scenario inputs (scenarioProjection.ts:40-76) ----
  List<SavingsIncome> incomeFor(String p) => l.incomeIn(p);
  int nonCashSum(Iterable<SavingsIncome> rows) =>
      rows.where((e) => e.excludedFromCashflow).fold(0, (s, e) => s + e.amount);
  final now = nowYear * 12 + nowMonth - 1;
  final anchor = year * 12 < now ? year * 12 : now;
  final end = year == nowYear ? now : anchor;
  final samples = <({int income, int nonCash, int spending})>[];
  for (var i = end - 12; i < end; i++) {
    final p = monthKey(floorDiv(i, 12), i % 12 + 1);
    final entries = incomeFor(p);
    if (entries.isEmpty || !l.spendIn(p).logged) continue;
    final regular = entries.where((e) => !e.irregular).toList();
    samples.add((
      income: regular.fold(0, (s, e) => s + e.amount),
      nonCash: nonCashSum(regular),
      spending: l.spendIn(p).total,
    ));
  }
  final recent = samples.length > 6
      ? samples.sublist(samples.length - 6)
      : samples;
  final incomeHistory = [for (final s in recent) s.income];
  final nonCashHistory = [for (final s in recent) s.nonCash];
  final spendHistory = [for (final s in recent) s.spending];
  final templates = l.templates.where((t) => t.active && !t.irregular).toList();
  final templateIncome = templates.fold(0, (s, t) => s + t.amount);
  final templateNonCash = templates
      .where((t) => t.excludedFromCashflow)
      .fold(0, (s, t) => s + t.amount);
  final warnings = <String>{};
  if (recent.length < 3) {
    warnings.add(
      'Limited history: fewer than 3 completed months with income and spending.',
    );
  }

  ScenarioResult run(Scenario sc) {
    final months = <ProjectionMonth>[];
    for (final r in rows) {
      final m = r.row.month;
      final p = monthKey(year, m);
      final entries = incomeFor(p);
      final g = grades[m]!;
      final target = targetBy[m];
      // Legacy actualNet: real for elapsed/current months and for future
      // months the member already filled in (localSavingsProjector.ts:962-967).
      final legacyActual = r.status != MonthStatus.future || entered.contains(m)
          ? r.row.net
          : null;
      if (r.status == MonthStatus.actual) {
        months.add(
          ProjectionMonth(
            month: m,
            status: r.status,
            actualNet: legacyActual,
            targetCents: target,
            projectedNet: legacyActual ?? 0,
            projectionSource: null,
            hasData: r.hasData || entries.isNotEmpty,
            spendingLogged: spendLogged.contains(m),
            oneOffIncome: r.oneOff,
            nonCashIncome: nonCashSum(entries),
            goalDeltaCents: g.delta,
            goalAttainmentPct: g.pct,
            goalHit: g.hit,
          ),
        );
        continue;
      }
      final regular = entries.where((e) => !e.irregular).toList();
      final logged = regular.fold(0, (s, e) => s + e.amount);
      final oneOff = entries
          .where((e) => e.irregular)
          .fold(0, (s, e) => s + e.amount);
      final typical = templates.isNotEmpty
          ? templateIncome
          : quantile(incomeHistory, sc.incomeQ);
      final current = r.status == MonthStatus.current;
      final income =
          (current
              ? (logged > typical ? logged : typical)
              : regular.isNotEmpty
              ? logged
              : typical) +
          oneOff;
      final typicalNonCash = templates.isNotEmpty
          ? templateNonCash
          : quantile(nonCashHistory, sc.incomeQ);
      final loggedNonCash = nonCashSum(regular);
      final regularNonCash = current
          ? (typical > logged
                ? (loggedNonCash > typicalNonCash
                      ? loggedNonCash
                      : typicalNonCash)
                : loggedNonCash)
          : regular.isNotEmpty
          ? loggedNonCash
          : typicalNonCash;
      final estimate = regular.isEmpty || (current && typical > logged);
      final incomeSource = !estimate
          ? 'entries'
          : templates.isNotEmpty
          ? 'templates'
          : recent.isNotEmpty
          ? 'history'
          : 'missing';
      if (incomeSource == 'missing') {
        warnings.add(
          'Some months have no income estimate. Add income or a recurring income source.',
        );
      }
      if (regular.isNotEmpty && r.status == MonthStatus.future) {
        warnings.add(
          'Future income entries are treated as that month’s full income plan; check that all paychecks are entered.',
        );
      }
      // The month's Planning cap anchors Base; history dispersion supplies
      // the scenario spread (scenarioProjection.ts:103-118).
      final planned = monthCap(l.view, monthKey(year, m))?.minorUnits;
      final medianSpend = quantile(spendHistory, 2);
      final estimatedSpend = planned != null
          ? _max0(planned + quantile(spendHistory, sc.spendQ) - medianSpend)
          : quantile(spendHistory, sc.spendQ);
      final floor = l.spendIn(p).total;
      final spending = floor > estimatedSpend ? floor : estimatedSpend;
      final spendingSource = planned != null
          ? 'budget'
          : recent.isNotEmpty
          ? 'history'
          : 'missing';
      if (spendingSource == 'missing') {
        warnings.add(
          'Some months have no variable-spending estimate. The forecast may overstate savings.',
        );
      }
      final recurring = l.monthlyPayments(year, m);
      months.add(
        ProjectionMonth(
          month: m,
          status: r.status,
          actualNet: legacyActual,
          targetCents: target,
          projectedNet: income - recurring - spending,
          projectionSource: r.status == MonthStatus.future ? 'pace' : null,
          hasData: r.hasData,
          spendingLogged: spendLogged.contains(m),
          oneOffIncome: oneOff,
          nonCashIncome:
              regularNonCash + nonCashSum(entries.where((e) => e.irregular)),
          goalDeltaCents: g.delta,
          goalAttainmentPct: g.pct,
          goalHit: g.hit,
          breakdown: ForecastBreakdown(
            income: income,
            recurring: recurring,
            spending: spending,
            incomeSource: incomeSource,
            spendingSource: spendingSource,
            recordedNet:
                entries.fold(0, (s, e) => s + e.amount) - recurring - floor,
          ),
        ),
      );
    }
    return ScenarioResult(
      scenario: sc,
      months: List.unmodifiable(months),
      projectedYearEnd: months.fold(0, (s, m) => s + m.projectedNet),
      projectedCashFlowYearEnd: months.fold(
        0,
        (s, m) => s + m.projectedNet - m.nonCashIncome,
      ),
    );
  }

  final results = [for (final sc in Scenario.values) run(sc)];
  final chosen = results[Scenario.values.indexOf(scenario)];
  final open = chosen.months.where((m) => m.status != MonthStatus.actual);
  final elapsed = chosen.months.where((m) => m.status != MonthStatus.future);
  final actualToDate = elapsed.fold(0, (s, m) => s + (m.actualNet ?? 0));
  final ends = {for (final r in results) r.projectedYearEnd};
  if (open.isNotEmpty && ends.length == 1) {
    warnings.add(
      'Scenarios coincide: the available income and spending assumptions have no remaining variation.',
    );
  }
  if (open.isNotEmpty &&
      results[0].projectedYearEnd == results[1].projectedYearEnd &&
      ends.length > 1) {
    warnings.add(
      'Cautious and Base match: entered or recurring income, or steady income history, leaves no lower-income difference. Both use the same spending plan.',
    );
  }

  // Legacy figures kept by the scenario model (localSavingsProjector.ts:986-1031).
  final legacyToDate = [
    for (final r in rows)
      if (r.status == MonthStatus.current ||
          (r.status == MonthStatus.actual && r.hasData))
        r.row.net,
  ].fold(0, (s, v) => s + v);
  final remaining = chosen.months
      .where((m) => m.status == MonthStatus.future)
      .length;
  final potential = best != null && best.net > paceMonthly
      ? best.net
      : paceMonthly;
  final yearGoal = history.goals.savingsYearly;
  return SavingsProjection(
    year: year,
    currentMonth: year == nowYear ? nowMonth : null,
    scenario: scenario,
    scenarios: List.unmodifiable(results),
    actualToDate: actualToDate,
    actualCashFlowToDate: elapsed.fold(
      0,
      (s, m) =>
          s +
          (m.actualNet ?? 0) -
          nonCashSum(incomeFor(monthKey(year, m.month))),
    ),
    targetedRemaining: open.fold(0, (s, m) => s + (m.targetCents ?? 0)),
    monthsRemaining: remaining,
    monthsWithTarget: open.where((m) => m.targetCents != null).length,
    paceMonthly: paceMonthly,
    paceYearEnd: legacyToDate + paceMonthly * remaining,
    bestMonth: best,
    potentialMonthly: potential,
    potentialYearEnd: legacyToDate + potential * remaining,
    excludesOneOffIncome: completed.any((r) => r.oneOff != 0),
    yearGoal: yearGoal,
    monthlyGoal: history.goals.savingsMonthly,
    goalPerformance: performance,
    sampleMonths: recent.length,
    warnings: List.unmodifiable(warnings),
    goalGap: yearGoal == null ? null : chosen.projectedYearEnd - yearGoal,
    requiredMonthly: yearGoal == null || open.isEmpty
        ? null
        : () {
            final need = ceilDiv(yearGoal - actualToDate, open.length);
            return need < 0 ? 0 : need;
          }(),
  );
}
