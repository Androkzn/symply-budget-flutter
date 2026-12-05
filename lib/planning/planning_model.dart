// Planning read models (SB-PLAN-1, AC-PLAN-01). Pure functions over the same
// folded BudgetView the dashboard uses: every "spent" figure here comes from
// `monthSummary`, so dashboard and planning totals cannot drift.
//
// Behavior reference: RN e112797
//   src/features/budget/local/localBudgetApi.ts  (goals, sub-budgets, timeline)
//   backend/src/services/budget-service.ts       (sub-budget precedence/order,
//                                                 timeframe buckets + labels)
//   src/screens/budget/budgetAllPlanningUtils.ts (ranges, filters, summaries)
//   src/screens/budget/BudgetMonthlyCapsScreen.tsx (year grid summary)
import '../domain/budget.dart';

// ------------------------------------------------------------ month caps --

/// The month's total cap ("planned budget", RN `budget_goals.planned_budget`),
/// or null when unset. RN localBudgetApi.ts:119-135 (`resolveGoal`).
Money? monthCap(BudgetView view, String month) {
  for (final goal in view.of(EntityKind.monthGoal)) {
    if (!goal.deleted && goal.id == month) {
      final planned = goal.fields['plannedBudget'];
      return planned == null ? null : Money.fromJson(planned);
    }
  }
  return null;
}

String monthKey(int year, int month) =>
    '${year.toString().padLeft(4, '0')}-${month.toString().padLeft(2, '0')}';

/// One row of the 12-month cap grid. `spent`/`budgeted` are the dashboard's
/// own `monthSummary` totals for that month.
class YearPlanMonth {
  const YearPlanMonth({
    required this.month,
    required this.cap,
    required this.spent,
    required this.budgeted,
  });
  final int month;
  final Money? cap;
  final Money spent, budgeted;
}

class YearPlan {
  YearPlan._(this.year, this.currency, List<YearPlanMonth> months)
    : months = List.unmodifiable(months);
  final int year;
  final String currency;
  final List<YearPlanMonth> months;

  /// "N of 12 months set" (BudgetMonthlyCapsScreen.tsx:174-177).
  int get setCount => months.where((m) => m.cap != null).length;

  /// Sum of every month that has a cap (BudgetMonthlyCapsScreen.tsx:179-183).
  Money get annualCap => months.fold(
    Money(0, currency: currency),
    (sum, m) => m.cap == null ? sum : sum + m.cap!,
  );
  Money get annualSpent =>
      months.fold(Money(0, currency: currency), (sum, m) => sum + m.spent);
  Money get annualBudgeted =>
      months.fold(Money(0, currency: currency), (sum, m) => sum + m.budgeted);
  Money get annualRemaining => annualCap - annualSpent;
}

YearPlan yearPlan(BudgetView view, int year) {
  if (year < 1 || year > 9999) throw ArgumentError('invalid year $year');
  return YearPlan._(year, view.currency, [
    for (var m = 1; m <= 12; m++)
      () {
        final summary = monthSummary(view, monthKey(year, m));
        return YearPlanMonth(
          month: m,
          cap: monthCap(view, monthKey(year, m)),
          spent: summary.totals.spent,
          budgeted: summary.totals.budgeted,
        );
      }(),
  ]);
}

/// True when no month of [year] has a cap yet: the backend's `isFirstForYear`
/// that gates the "apply to the rest of the year" prompt (api/budget.ts:869-873,
/// BudgetMonthlyCapsScreen.tsx:228-233).
bool isFirstCapForYear(BudgetView view, int year) =>
    yearPlan(view, year).setCount == 0;

/// Months "apply to the rest of the year" writes: [month] itself always, then
/// every later month of the year that has no cap yet (localBudgetApi.ts:1600-1605).
List<int> applyToYearMonths(BudgetView view, int year, int month) {
  if (month < 1 || month > 12) throw ArgumentError('invalid month $month');
  return [
    for (var m = month; m <= 12; m++)
      if (m == month || monthCap(view, monthKey(year, m)) == null) m,
  ];
}

// ----------------------------------------------------------- sub-budgets --

/// A stored sub-budget row (RN `SubBudget`, api/budget.ts:215-229).
class SubBudgetRow {
  SubBudgetRow._(this.entity);
  final BudgetEntity entity;
  String get id => entity.id;
  String get categoryId => id.split(':')[0];
  int get year => int.parse(id.split(':')[1].substring(0, 4));

  /// null = recurring default for the year; 1-12 = single-month override.
  int? get month {
    final scope = id.split(':')[1];
    return scope.length == 4 ? null : int.parse(scope.substring(5));
  }

  String get limitType => entity.fields['limitType'] as String;
  Money? get amount => entity.fields['amount'] == null
      ? null
      : Money.fromJson(entity.fields['amount']);
  int? get percentBps => entity.fields['percentBps'] as int?;
}

List<SubBudgetRow> subBudgetRows(BudgetView view, int year) => [
  for (final e in view.of(EntityKind.subBudget))
    if (!e.deleted &&
        e.fields['limitType'] != null &&
        SubBudgetRow._(e).year == year)
      SubBudgetRow._(e),
];

/// A resolved cap joined with its category and this month's spend
/// (RN `SubBudgetProgress`, api/budget.ts:231-246).
class ResolvedSubBudget {
  const ResolvedSubBudget({
    required this.row,
    required this.name,
    required this.cap,
    required this.spent,
  });
  final SubBudgetRow row;
  final String name;
  final Money cap, spent;
  String get categoryId => row.categoryId;
  String get limitType => row.limitType;
  int? get percentBps => row.percentBps;
  String get scope => row.month == null ? 'default' : 'month';
  Money get remaining => cap - spent;
  bool get over => spent.minor > cap.minor;
}

class SubBudgetSummary {
  SubBudgetSummary._(
    List<ResolvedSubBudget> entries,
    this.totalCap,
    this.plannedBudget,
  ) : entries = List.unmodifiable(entries);
  final List<ResolvedSubBudget> entries;
  final Money totalCap, plannedBudget;

  /// How far the caps exceed the month's total, never negative
  /// (localBudgetApi.ts:460, SubBudgetTotals.overAllocatedBy).
  Money get overAllocatedBy => totalCap.minor > plannedBudget.minor
      ? totalCap - plannedBudget
      : Money(0, currency: totalCap.currency);
}

/// round(planned × bps / 10000), half away from zero for these non-negative
/// inputs, in exact integers (localBudgetApi.ts:436-438).
Money percentCap(Money planned, int bps) {
  final scaled = BigInt.from(planned.minor) * BigInt.from(bps);
  final rounded =
      (scaled * BigInt.two + BigInt.from(10000)) ~/ BigInt.from(20000);
  return Money(rounded.toInt(), currency: planned.currency)..validate();
}

SubBudgetSummary _subBudgets(
  BudgetView view,
  String month,
  Money plannedBudget,
  MonthSummary summary,
) {
  final year = int.parse(month.substring(0, 4));
  final m = int.parse(month.substring(5));
  // Month override beats the yearly default (budget-service.ts:766-773).
  final byCategory = <String, SubBudgetRow>{};
  for (final row in subBudgetRows(view, year)) {
    if (row.month != null && row.month != m) continue;
    final existing = byCategory[row.categoryId];
    if (existing == null || (existing.month == null && row.month != null)) {
      byCategory[row.categoryId] = row;
    }
  }
  final categories = {
    for (final c in view.categories)
      if (!c.deleted) c.id: c,
  };
  final spent = {for (final l in summary.categories) l.categoryId: l.spent};
  final zero = Money(0, currency: view.currency);
  final entries = <ResolvedSubBudget>[];
  for (final row in byCategory.values) {
    final category = categories[row.categoryId];
    // A cap with no live category is dropped (localBudgetApi.ts:432-433).
    if (category == null) continue;
    entries.add(
      ResolvedSubBudget(
        row: row,
        name: category.name,
        cap: row.limitType == 'amount'
            ? row.amount!
            : percentCap(plannedBudget, row.percentBps!),
        spent: spent[row.categoryId] ?? zero,
      ),
    );
  }
  // Over-cap first, then largest cap (budget-service.ts:1048-1049); name/id
  // tie-breaks keep merged devices identical.
  entries.sort((a, b) {
    if (a.over != b.over) return a.over ? -1 : 1;
    final cap = b.cap.minor.compareTo(a.cap.minor);
    if (cap != 0) return cap;
    final name = a.name.compareTo(b.name);
    return name != 0 ? name : a.categoryId.compareTo(b.categoryId);
  });
  return SubBudgetSummary._(
    entries,
    entries.fold(zero, (sum, e) => sum + e.cap),
    plannedBudget,
  );
}

// ---------------------------------------------------------- planned items --

const plannedPriorities = ['critical', 'high', 'medium', 'low'];
const plannedStatuses = [
  'planned',
  'in_progress',
  'completed',
  'deferred',
  'cancelled',
];

/// Statuses that still count as planned (budgetAllPlanningUtils.ts:23-24).
const openPlannedStatuses = {'planned', 'in_progress', 'deferred'};

/// Timeline section labels (budget-service.ts:1225-1234).
const timeframeLabels = {
  'immediate': 'Immediate (0-30 days)',
  '1_month': '1 Month',
  '3_months': '3 Months',
  '6_months': '6 Months',
  '1_year': '1 Year',
  '2_years': '2-3 Years',
  '5_years': '5 Years',
  '10_years': '5-10 Years',
};

/// Bucket a target date by how far out it is; no date → 'immediate'
/// (budget-service.ts:68-85). [today] is `YYYY-MM-DD`.
String timeframeForDate(String? targetDate, String today) {
  if (targetDate == null || !isIsoDate(targetDate)) return 'immediate';
  final days = DateTime.parse('${targetDate}T00:00:00Z')
      .difference(DateTime.parse('${today}T00:00:00Z'))
      .inDays;
  if (days <= 30) return 'immediate';
  if (days <= 45) return '1_month';
  if (days <= 135) return '3_months';
  if (days <= 270) return '6_months';
  if (days <= 545) return '1_year';
  if (days <= 1095) return '2_years';
  if (days <= 2555) return '5_years';
  return '10_years';
}

/// Read model of a planned spending (RN `BudgetItem`, api/budget.ts:50-75).
class PlannedItem {
  PlannedItem._(this.entity);
  final BudgetEntity entity;
  String get id => entity.id;
  String get title => entity.fields['title'] as String;
  String? get description => entity.fields['description'] as String?;
  String? get categoryId => entity.fields['categoryId'] as String?;
  String get timeframe => entity.fields['timeframe'] as String;
  String get priority => entity.fields['priority'] as String;
  String get status => entity.fields['status'] as String;
  Money? get estimatedMin => _money('estimatedMin');
  Money? get estimatedMax => _money('estimatedMax');
  Money? get actualCost => _money('actualCost');
  String? get targetDate => entity.fields['targetDate'] as String?;
  bool get open => openPlannedStatuses.contains(status);

  /// UTC calendar date of creation, from the authoring HLC.
  String get createdDate => DateTime.fromMillisecondsSinceEpoch(
    entity.createdAt,
    isUtc: true,
  ).toIso8601String().substring(0, 10);

  /// Upper estimate: max, else min, else zero (localBudgetApi.ts:589-592).
  Money committed(String currency) =>
      estimatedMax ?? estimatedMin ?? Money(0, currency: currency);

  Money? _money(String field) => entity.fields[field] == null
      ? null
      : Money.fromJson(entity.fields[field]);
}

List<PlannedItem> plannedItems(BudgetView view) {
  final items = [
    for (final e in view.of(EntityKind.plannedItem))
      if (!e.deleted) PlannedItem._(e),
  ];
  // Dated first by date, then by creation, then id: identical on every device.
  items.sort((a, b) {
    final ad = a.targetDate ?? '9999-99-99', bd = b.targetDate ?? '9999-99-99';
    final date = ad.compareTo(bd);
    if (date != 0) return date;
    final created = a.entity.createdAt.compareTo(b.entity.createdAt);
    return created != 0 ? created : a.id.compareTo(b.id);
  });
  return List.unmodifiable(items);
}

// --------------------------------------------------------- month planning --

/// Everything the planning view shows for one month, built on the dashboard's
/// own [MonthSummary] (RN `MonthlyOverview`, localBudgetApi.ts:557-611).
class PlanningMonth {
  PlanningMonth._({
    required this.month,
    required this.dashboard,
    required this.cap,
    required this.subBudgets,
    required List<PlannedItem> openItems,
  }) : openItems = List.unmodifiable(openItems);
  final String month;

  /// Exactly `monthSummary(view, month)`: the figures the dashboard renders.
  final MonthSummary dashboard;
  final Money? cap;
  final SubBudgetSummary subBudgets;

  /// Open planned spendings dated in this month (localBudgetApi.ts:397-408).
  final List<PlannedItem> openItems;
  String get currency => dashboard.currency;
  Money get plannedBudget => cap ?? Money(0, currency: currency);
  Money get spent => dashboard.totals.spent;
  Money get budgeted => dashboard.totals.budgeted;
  Money get income => dashboard.totals.income;

  /// plannedBudget − actualSpent (localBudgetApi.ts:567).
  Money get remaining => plannedBudget - spent;
  Money get committed => openItems.fold(
    Money(0, currency: currency),
    (sum, i) => sum + i.committed(currency),
  );
}

PlanningMonth planningMonth(BudgetView view, String month) {
  final summary = monthSummary(view, month);
  final cap = monthCap(view, month);
  final planned = cap ?? Money(0, currency: view.currency);
  return PlanningMonth._(
    month: month,
    dashboard: summary,
    cap: cap,
    subBudgets: _subBudgets(view, month, planned, summary),
    openItems: [
      for (final item in plannedItems(view))
        if (item.open && (item.targetDate?.startsWith('$month-') ?? false))
          item,
    ],
  );
}

// --------------------------------------------------------------- timeline --

class TimelineSection {
  TimelineSection._(this.timeframe, List<PlannedItem> items, String currency)
    : items = List.unmodifiable(items),
      totalMin = items.fold(
        Money(0, currency: currency),
        (s, i) => s + (i.estimatedMin ?? Money(0, currency: currency)),
      ),
      totalMax = items.fold(
        Money(0, currency: currency),
        (s, i) => s + i.committed(currency),
      ),
      totalActual = items.fold(
        Money(0, currency: currency),
        (s, i) => s + (i.actualCost ?? Money(0, currency: currency)),
      );
  final String timeframe;
  final List<PlannedItem> items;
  final Money totalMin, totalMax, totalActual;
  String get label => timeframeLabels[timeframe]!;
  int get itemCount => items.length;
}

class CategoryPlanStats {
  const CategoryPlanStats({
    required this.categoryId,
    required this.name,
    required this.itemCount,
    required this.totalEstimated,
    required this.totalSpent,
  });
  final String categoryId, name;
  final int itemCount;
  final Money totalEstimated, totalSpent;
}

/// Months with any transaction, so all-time spend is the sum of the dashboard's
/// own month totals.
List<String> _activeMonths(BudgetView view) => ({
  for (final t in view.transactions)
    if (!t.deleted) t.date.substring(0, 7),
}.toList()..sort());

class PlanningTimeline {
  PlanningTimeline._(
    List<TimelineSection> sections,
    List<CategoryPlanStats> categories,
    this.totalSpent,
  ) : sections = List.unmodifiable(sections),
      categories = List.unmodifiable(categories);
  final List<TimelineSection> sections;
  final List<CategoryPlanStats> categories;

  /// All-time spend: Σ of each month's dashboard `totals.spent`.
  final Money totalSpent;
  Money get totalMin =>
      sections.skip(1).fold(sections.first.totalMin, (s, x) => s + x.totalMin);
  Money get totalMax =>
      sections.skip(1).fold(sections.first.totalMax, (s, x) => s + x.totalMax);
  int get itemCount => sections.fold(0, (n, s) => n + s.itemCount);
}

/// Items grouped by horizon in the backend's fixed order with every section
/// present (budget-service.ts:1224-1265); totals as localBudgetApi.ts:1510-1555,
/// except a section's max also uses `max ?? min` so Σ sections == totals.
PlanningTimeline planningTimeline(BudgetView view) {
  final currency = view.currency;
  final zero = Money(0, currency: currency);
  final items = plannedItems(view);
  final summaries = [
    for (final m in _activeMonths(view)) monthSummary(view, m),
  ];
  final spentByCategory = <String, Money>{};
  var totalSpent = zero;
  for (final s in summaries) {
    totalSpent += s.totals.spent;
    for (final line in s.categories) {
      spentByCategory[line.categoryId] =
          (spentByCategory[line.categoryId] ?? zero) + line.spent;
    }
  }
  final categories = view.categories.where((c) => !c.deleted).toList()
    ..sort((a, b) {
      final name = a.name.compareTo(b.name);
      return name != 0 ? name : a.id.compareTo(b.id);
    });
  return PlanningTimeline._(
    [
      for (final tf in plannedTimeframes)
        TimelineSection._(tf, [
          for (final i in items)
            if (i.timeframe == tf) i,
        ], currency),
    ],
    [
      for (final c in categories)
        () {
          final own = items.where((i) => i.categoryId == c.id).toList();
          return CategoryPlanStats(
            categoryId: c.id,
            name: c.name,
            itemCount: own.length,
            totalEstimated: own.fold(zero, (s, i) => s + i.committed(currency)),
            totalSpent: spentByCategory[c.id] ?? zero,
          );
        }(),
    ],
    totalSpent,
  );
}

// ------------------------------------------------------- all-planned view --

/// Range windows anchored at the selected month (budgetAllPlanningUtils.ts:14-32).
enum PlanningRange {
  month('This month'),
  threeMonths('3 months'),
  sixMonths('6 months'),
  year('This year'),
  all('All time');

  const PlanningRange(this.label);
  final String label;
}

enum PlanningSort { recent, amount }

/// Sentinel category key for uncategorized items (budgetAllPlanningUtils.ts:20).
const uncategorizedId = 'uncategorized';

/// Midpoint of the estimated range: round((lo + hi) / 2) || lo || hi || 0
/// (budgetAllPlanningUtils.ts:49-57), in exact integers.
Money plannedAmount(Money? min, Money? max, String currency) {
  final lo = min?.minor ?? 0;
  final hi = max?.minor ?? lo;
  final mid = ((BigInt.from(lo) + BigInt.from(hi) + BigInt.one) ~/ BigInt.two)
      .toInt();
  return Money(
    mid != 0
        ? mid
        : lo != 0
        ? lo
        : hi,
    currency: currency,
  )..validate();
}

class PlannedEntry {
  const PlannedEntry({
    required this.item,
    required this.amount,
    required this.date,
  });
  final PlannedItem item;
  final Money amount;

  /// targetDate ?? creation date, `YYYY-MM-DD`.
  final String date;
  bool get scheduled => item.targetDate != null;
  String get categoryKey => item.categoryId ?? uncategorizedId;
}

/// Open items only, each with a date and midpoint (budgetAllPlanningUtils.ts:82-104).
List<PlannedEntry> toPlannedEntries(BudgetView view) => [
  for (final item in plannedItems(view))
    if (item.open)
      PlannedEntry(
        item: item,
        amount: plannedAmount(
          item.estimatedMin,
          item.estimatedMax,
          view.currency,
        ),
        date: item.targetDate ?? item.createdDate,
      ),
];

(int, int) _shift(int year, int month, int back) {
  final total = year * 12 + (month - 1) - back;
  return (total ~/ 12, total % 12 + 1);
}

/// Inclusive start / exclusive end (budgetAllPlanningUtils.ts:111-127).
({String? start, String? end}) planningDateRange(
  int year,
  int month,
  PlanningRange range,
) {
  if (range == PlanningRange.all) return (start: null, end: null);
  if (range == PlanningRange.year) {
    return (
      start: '${monthKey(year, 1)}-01',
      end: '${monthKey(year + 1, 1)}-01',
    );
  }
  final back = range == PlanningRange.month
      ? 0
      : range == PlanningRange.threeMonths
      ? 2
      : 5;
  final s = _shift(year, month, back), e = _shift(year, month, -1);
  return (
    start: '${monthKey(s.$1, s.$2)}-01',
    end: '${monthKey(e.$1, e.$2)}-01',
  );
}

List<PlannedEntry> filterPlannedByRange(
  List<PlannedEntry> entries,
  int year,
  int month,
  PlanningRange range,
) {
  final r = planningDateRange(year, month, range);
  return [
    for (final e in entries)
      if ((r.start == null || e.date.compareTo(r.start!) >= 0) &&
          (r.end == null || e.date.compareTo(r.end!) < 0))
        e,
  ];
}

/// Category (`all`/null = every) and case-insensitive title/description query
/// (budgetAllPlanningUtils.ts:154-168).
List<PlannedEntry> filterPlanned(
  List<PlannedEntry> entries, {
  String? categoryId,
  String? query,
}) {
  final q = query?.trim().toLowerCase() ?? '';
  final cat = categoryId != null && categoryId != 'all' ? categoryId : null;
  return [
    for (final e in entries)
      if ((cat == null || e.categoryKey == cat) &&
          (q.isEmpty ||
              '${e.item.title} ${e.item.description ?? ''}'
                  .toLowerCase()
                  .contains(q)))
        e,
  ];
}

/// Newest date first, or highest amount first; stable (budgetAllPlanningUtils.ts:171-179).
List<PlannedEntry> sortPlanned(List<PlannedEntry> entries, PlanningSort sort) {
  final indexed = entries.indexed.toList();
  indexed.sort((a, b) {
    final c = sort == PlanningSort.amount
        ? b.$2.amount.minor.compareTo(a.$2.amount.minor)
        : b.$2.date.compareTo(a.$2.date);
    return c != 0 ? c : a.$1.compareTo(b.$1);
  });
  return [for (final e in indexed) e.$2];
}

class PlanBucket {
  const PlanBucket(this.label, this.value);
  final String label;
  final Money value;
}

const _monthAbbr = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

/// Trend buckets: five weeks for `month`, else one per calendar month, oldest
/// first (budgetAllPlanningUtils.ts:217-243). Values stay in minor units.
List<PlanBucket> buildPlanBuckets(
  List<PlannedEntry> entries,
  PlanningRange range,
  int year,
  int month,
  String currency,
) {
  final zero = Money(0, currency: currency);
  if (range == PlanningRange.month) {
    final weeks = List.filled(5, zero);
    for (final e in entries) {
      final day = int.parse(e.date.substring(8, 10));
      final w = ((day - 1) ~/ 7).clamp(0, 4);
      weeks[w] += e.amount;
    }
    return [for (var i = 0; i < 5; i++) PlanBucket('W${i + 1}', weeks[i])];
  }
  final List<String> keys;
  if (range == PlanningRange.year) {
    keys = [for (var m = 1; m <= 12; m++) monthKey(year, m)];
  } else if (range == PlanningRange.all) {
    keys = {for (final e in entries) e.date.substring(0, 7)}.toList()..sort();
  } else {
    final count = range == PlanningRange.threeMonths ? 3 : 6;
    keys = [
      for (var i = count - 1; i >= 0; i--)
        () {
          final s = _shift(year, month, i);
          return monthKey(s.$1, s.$2);
        }(),
    ];
  }
  final totals = <String, Money>{};
  for (final e in entries) {
    final k = e.date.substring(0, 7);
    totals[k] = (totals[k] ?? zero) + e.amount;
  }
  return [
    for (final k in keys)
      PlanBucket(
        _monthAbbr[int.parse(k.substring(5, 7)) - 1],
        totals[k] ?? zero,
      ),
  ];
}

class PlanningStats {
  const PlanningStats({
    required this.total,
    required this.count,
    required this.average,
    required this.scheduled,
  });
  final Money total, average;
  final int count, scheduled;
}

/// Total / count / rounded average / scheduled count (budgetAllPlanningUtils.ts:254-264).
PlanningStats summarizePlanned(List<PlannedEntry> entries, String currency) {
  final total = entries.fold(
    Money(0, currency: currency),
    (s, e) => s + e.amount,
  );
  final count = entries.length;
  return PlanningStats(
    total: total,
    count: count,
    average: count == 0
        ? Money(0, currency: currency)
        : Money(
            ((BigInt.from(total.minor) * BigInt.two + BigInt.from(count)) ~/
                    BigInt.from(2 * count))
                .toInt(),
            currency: currency,
          ),
    scheduled: entries.where((e) => e.scheduled).length,
  );
}
