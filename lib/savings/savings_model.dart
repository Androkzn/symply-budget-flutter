import '../domain/budget.dart';

/// Read models for the savings slice (SB-SAVE-1). Behaviour reference: React
/// Native `e112797`, `src/features/budget/local/savings/**`. Every amount is an
/// integer count of minor units in the household currency (SB-BUD-1).

// ------------------------------------------------------------ income sources

const incomeSourceLabels = {
  'payroll': 'Payroll',
  'rental': 'Rental',
  'rrsp_matching': 'RRSP matching',
  'insurance': 'Insurance',
  'other': 'Other',
  'marketplace_sale': 'Marketplace sale',
  'gift': 'Gift',
  'refund': 'Refund',
  'bonus': 'Bonus',
  'freelance': 'Freelance',
  'tax_refund': 'Tax refund',
};

/// One-off income: counted as an actual, never projected forward
/// (incomeSourceMeta.ts:53-56). Unknown values count as regular.
bool isIrregularIncomeSource(String source) =>
    savingsIrregularIncomeSources.contains(source);

bool isCustomIncomeSource(String source) =>
    source.startsWith('custom:') && source.length > 7;

/// incomeSourceMeta.ts:63-68.
bool defaultExcludeFromCashflow(String source) {
  if (source == 'rrsp_matching') return true;
  return source.startsWith('custom:') &&
      RegExp(
        r'\br?rsp\b.*\bmatch',
        caseSensitive: false,
      ).hasMatch(source.substring(7));
}

/// incomeSourceMeta.ts:100-102: label, else the custom name, else the key.
String incomeSourceLabel(String source) => isCustomIncomeSource(source)
    ? source.substring(7)
    : incomeSourceLabels[source] ?? source;

/// incomeSourceMeta.ts:127-137: a typed name resolves to a built-in label or
/// an existing custom type (case-insensitively), else a new custom type.
String? resolveTypedIncomeSource(
  String raw, [
  Iterable<String> existingCustom = const [],
]) {
  var name = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (name.length > 40) name = name.substring(0, 40).trim();
  if (name.isEmpty) return null;
  final key = name.toLowerCase();
  for (final e in incomeSourceLabels.entries) {
    if (e.value.toLowerCase() == key) return e.key;
  }
  for (final c in existingCustom) {
    if (c.substring(7).toLowerCase() == key) return c;
  }
  return 'custom:$name';
}

// -------------------------------------------------------- recurring payments

/// recurringGroups.ts:7-14.
const loansGroupLabel = 'Loans & Debt';
const _loanAliases = {
  'loans & debt',
  'loans and debt',
  'loans',
  'loan',
  'debt',
  'debts',
};
final _housing = RegExp(
  r'(mortgage|strata|\bhoa\b|home\s*owners?\s*association|condo\s*(fee|maintenance)|property\s*tax|land\s*tax|\brent\b)',
  caseSensitive: false,
);

/// localSavingsProjector.ts:99-110 (loan tracking is not part of this slice).
String? resolveRecurringGroupLabel(String label, String? stored) {
  if (_loanAliases.contains((stored ?? '').trim().toLowerCase())) {
    return loansGroupLabel;
  }
  final trimmed = (stored ?? '').trim();
  if (trimmed.isNotEmpty) return trimmed;
  return _housing.hasMatch(label) ? 'Housing' : null;
}

/// Named groups A→Z, the ungrouped (null) bucket last
/// (localSavingsProjector.ts:350-356). Case-insensitive, then code units, as a
/// deterministic stand-in for `localeCompare`.
int compareGroupLabels(String? a, String? b) {
  if (a == b) return 0;
  if (a == null) return 1;
  if (b == null) return -1;
  final folded = a.toLowerCase().compareTo(b.toLowerCase());
  return folded != 0 ? folded : a.compareTo(b);
}

/// recurringScope.ts:139-147: deduped, sorted; all twelve means open-ended.
List<int>? normalizeNextYearMonths(Iterable<int>? months) {
  if (months == null) return null;
  final clean = months.where((m) => m >= 1 && m <= 12).toSet().toList()..sort();
  return clean.length == 12 ? null : List.unmodifiable(clean);
}

// ------------------------------------------------------------------ entities

int _minor(Object? money) => Money.fromJson(money).minor;
List<int>? _months(Object? v) =>
    v == null ? null : List.unmodifiable((v as List).cast<int>());

class SavingsIncome {
  SavingsIncome._(this.entity);
  final BudgetEntity entity;
  String get id => entity.id;
  String get sourceType => entity.fields['sourceType'] as String;
  String get label => entity.fields['label'] as String;
  int get amount => _minor(entity.fields['amount']);
  String get date => entity.fields['date'] as String;
  String get period => date.substring(0, 7);
  String? get memberId => entity.fields['memberId'] as String?;
  String? get notes => entity.fields['notes'] as String?;
  String? get templateId => entity.fields['templateId'] as String?;
  bool? get excludeFromCashflowFlag =>
      entity.fields['excludeFromCashflow'] as bool?;

  /// Explicit choice wins; otherwise the source default
  /// (incomeSourceMeta.ts:76-83).
  bool get excludedFromCashflow =>
      excludeFromCashflowFlag ?? defaultExcludeFromCashflow(sourceType);
  bool get irregular => isIrregularIncomeSource(sourceType);
}

class SavingsSpending {
  SavingsSpending._(this.entity);
  final BudgetEntity entity;
  String get id => entity.id;
  String get label => entity.fields['label'] as String;
  int get amount => _minor(entity.fields['amount']);
  String get date => entity.fields['date'] as String;
  String? get categoryId => entity.fields['categoryId'] as String?;
  String? get notes => entity.fields['notes'] as String?;
  String? get recurringId => entity.fields['recurringId'] as String?;
  String? get period => entity.fields['period'] as String?;
}

enum SavingsGoalStatus { active, achieved, archived }

class SavingsGoal {
  SavingsGoal._(this.entity, this.paceCents);
  final BudgetEntity entity;

  /// Monthly amount still needed to hit the target by its date; set only for
  /// an active goal with a target date (localSavingsProjector.ts:1136-1148).
  final int? paceCents;
  String get id => entity.id;
  String get type => entity.fields['type'] as String;
  String get name => entity.fields['name'] as String;
  int get target => _minor(entity.fields['target']);
  int get current => _minor(entity.fields['current']);
  String? get targetDate => entity.fields['targetDate'] as String?;
  int? get monthsOfExpenses => entity.fields['monthsOfExpenses'] as int?;
  int? get monthlyAllocation => entity.fields['monthlyAllocation'] == null
      ? null
      : _minor(entity.fields['monthlyAllocation']);
  SavingsGoalStatus get status =>
      SavingsGoalStatus.values.byName(entity.fields['status'] as String);
  int get createdAt => entity.createdAt;
}

class RecurringPayment {
  RecurringPayment._(this.entity);
  final BudgetEntity entity;
  String get id => entity.id;
  String get label => entity.fields['label'] as String;
  int get amount => _minor(entity.fields['amount']);
  int? get dayOfMonth => entity.fields['dayOfMonth'] as int?;
  String? get storedGroupLabel => entity.fields['groupLabel'] as String?;
  String? get groupLabel => resolveRecurringGroupLabel(label, storedGroupLabel);
  String? get categoryId => entity.fields['categoryId'] as String?;
  bool get isEssential => entity.fields['isEssential'] as bool;
  bool get active => entity.fields['active'] as bool;
  bool get isAutomated => entity.fields['isAutomated'] as bool;
  bool get customMonths => entity.fields['scopeType'] == 'custom_months';
  int? get scopeYear => entity.fields['scopeYear'] as int?;
  List<int>? get activeMonths => _months(entity.fields['activeMonths']);
  List<int>? get nextYearMonths => _months(entity.fields['nextYearMonths']);
  String get source => entity.fields['source'] as String;
  int get createdAt => entity.createdAt;

  /// recurringScope.ts:27-40. Scope narrows only `scopeYear`; earlier years
  /// run all twelve months, later ones too unless `nextYearMonths` ends it.
  bool activeIn(int year, int month) {
    if (!customMonths || scopeYear == null) return true;
    final scope = scopeYear!;
    if (year == scope) {
      final months = activeMonths;
      return months == null || months.isEmpty || months.contains(month);
    }
    final next = nextYearMonths;
    if (year > scope && next != null) {
      return year == scope + 1 && next.contains(month);
    }
    return true;
  }

  /// Active and in scope: what counts toward a month's total.
  bool countsIn(int year, int month) => active && activeIn(year, month);
}

class IncomeTemplate {
  IncomeTemplate._(this.entity);
  final BudgetEntity entity;
  String get id => entity.id;
  String get sourceType => entity.fields['sourceType'] as String;
  String get label => entity.fields['label'] as String;
  int get amount => _minor(entity.fields['amount']);
  int? get dayOfMonth => entity.fields['dayOfMonth'] as int?;
  bool get active => entity.fields['active'] as bool;
  String? get memberId => entity.fields['memberId'] as String?;
  bool? get excludeFromCashflowFlag =>
      entity.fields['excludeFromCashflow'] as bool?;
  bool get excludedFromCashflow =>
      excludeFromCashflowFlag ?? defaultExcludeFromCashflow(sourceType);
  bool get irregular => isIrregularIncomeSource(sourceType);
  int get createdAt => entity.createdAt;
}

/// The budget's expense side for one month, from the same projection the
/// dashboard renders (`monthSummary`), so Savings "Spendings" can never
/// disagree with Budget "Spent" (localSavingsProjector.ts:119-126).
class MonthSpend {
  const MonthSpend(this.total, this.byCategoryName, this.logged);
  final int total;
  final List<({String name, int spent})> byCategoryName;

  /// At least one expense transaction is dated in the month.
  final bool logged;
}

/// Everything savings needs from one ledger view, materialized once.
class SavingsLedger {
  SavingsLedger._({
    required this.view,
    required this.currency,
    required this.income,
    required this.spending,
    required this.goals,
    required this.recurring,
    required this.templates,
    required this.targets,
  });

  final BudgetView view;
  final String currency;

  /// Newest date first, then id (localSavingsProjector.ts:132-142).
  final List<SavingsIncome> income;
  final List<SavingsSpending> spending;
  final List<SavingsGoal> goals;

  /// Oldest first, then id.
  final List<RecurringPayment> recurring;
  final List<IncomeTemplate> templates;

  /// `YYYY-MM` → target minor units. One entity per period (deterministic id),
  /// so concurrent sets converge by the op log's last-writer-wins.
  final Map<String, int> targets;
  final _spend = <String, MonthSpend>{};

  factory SavingsLedger.from(BudgetView view, {required String currentMonth}) {
    List<BudgetEntity> live(EntityKind k) => [
      for (final e in view.of(k))
        if (!e.deleted) e,
    ];
    int byCreated(BudgetEntity a, BudgetEntity b) {
      final t = a.createdAt.compareTo(b.createdAt);
      return t != 0 ? t : a.id.compareTo(b.id);
    }

    final income = [
      for (final e in live(EntityKind.savingsIncome)) SavingsIncome._(e),
    ]..sort((a, b) => _newestFirst(a.date, a.id, b.date, b.id));
    final spending = [
      for (final e in live(EntityKind.savingsSpending)) SavingsSpending._(e),
    ]..sort((a, b) => _newestFirst(a.date, a.id, b.date, b.id));
    final goals = [
      for (final e in live(EntityKind.savingsGoal)..sort(byCreated))
        SavingsGoal._(e, _pace(e, currentMonth)),
    ];
    return SavingsLedger._(
      view: view,
      currency: view.currency,
      income: List.unmodifiable(income),
      spending: List.unmodifiable(spending),
      goals: List.unmodifiable(goals),
      recurring: List.unmodifiable([
        for (final e in live(EntityKind.savingsRecurring)..sort(byCreated))
          RecurringPayment._(e),
      ]),
      templates: List.unmodifiable([
        for (final e in live(EntityKind.savingsIncomeTemplate)..sort(byCreated))
          IncomeTemplate._(e),
      ]),
      targets: Map.unmodifiable({
        for (final e in live(EntityKind.savingsTarget))
          e.fields['period'] as String: _minor(e.fields['target']),
      }),
    );
  }

  static int _newestFirst(String aDate, String aId, String bDate, String bId) {
    final d = bDate.compareTo(aDate);
    return d != 0 ? d : aId.compareTo(bId);
  }

  /// localSavingsProjector.ts:1136-1148, months counted from [currentMonth].
  static int? _pace(BudgetEntity e, String currentMonth) {
    final date = e.fields['targetDate'] as String?;
    if (date == null || e.fields['status'] != 'active') return null;
    final ty = int.parse(date.substring(0, 4));
    final tm = int.parse(date.substring(5, 7));
    final ny = int.parse(currentMonth.substring(0, 4));
    final nm = int.parse(currentMonth.substring(5, 7));
    final left = (ty - ny) * 12 + (tm - nm);
    final remaining = _minor(e.fields['target']) - _minor(e.fields['current']);
    return roundDiv(remaining < 0 ? 0 : remaining, left < 1 ? 1 : left);
  }

  SavingsIncome? incomeById(String id) =>
      income.where((e) => e.id == id).firstOrNull;
  SavingsSpending? spendingById(String id) =>
      spending.where((e) => e.id == id).firstOrNull;
  SavingsGoal? goalById(String id) =>
      goals.where((e) => e.id == id).firstOrNull;
  RecurringPayment? recurringById(String id) =>
      recurring.where((e) => e.id == id).firstOrNull;
  IncomeTemplate? templateById(String id) =>
      templates.where((e) => e.id == id).firstOrNull;

  List<SavingsIncome> incomeIn(String period) => [
    for (final e in income)
      if (e.period == period) e,
  ];
  List<SavingsSpending> spendingIn(String period) => [
    for (final e in spending)
      if (e.date.startsWith('$period-')) e,
  ];

  /// Budget spending for a month, read from the dashboard's projection.
  MonthSpend spendIn(String period) => _spend.putIfAbsent(period, () {
    final summary = monthSummary(view, period);
    return MonthSpend(
      summary.totals.spent.minor,
      [
        for (final line in summary.categories)
          (name: line.name, spent: line.spent.minor),
      ],
      view.transactions.any(
        (t) => !t.deleted && t.kind == 'expense' && t.date.startsWith(period),
      ),
    );
  });

  /// Active recurring payments due in the month (localSavingsProjector.ts:112-117).
  int monthlyPayments(int year, int month) => recurring
      .where((p) => p.countsIn(year, month))
      .fold(0, (s, p) => s + p.amount);
}

// ------------------------------------------------------------ integer maths

/// Integer floor division for a positive divisor.
int floorDiv(int a, int b) => (a - a % b) ~/ b;

/// JavaScript `Math.round(a / b)` evaluated exactly on integers: the nearest
/// integer, ties toward +infinity (so 2.5 → 3 and −2.5 → −2). This is the
/// single rounding rule of the savings projections.
int roundDiv(int a, int b) {
  if (b == 0) throw ArgumentError('division by zero');
  if (b < 0) return roundDiv(-a, -b);
  return floorDiv(2 * a + b, 2 * b);
}

/// `Math.ceil(a / b)` for a positive divisor.
int ceilDiv(int a, int b) => -floorDiv(-a, b);

String monthKey(int year, int month) =>
    '${year.toString().padLeft(4, '0')}-${month.toString().padLeft(2, '0')}';

/// localSavingsProjector.ts:1074-1079: the due day clamped to the month.
String dateForDay(int year, int month, int? day) {
  final last = DateTime.utc(year, month + 1, 0).day;
  final raw = day != null && day >= 1 ? day : 1;
  return '${monthKey(year, month)}-${(raw < last ? raw : last).toString().padLeft(2, '0')}';
}

/// Deterministic v4-shaped UUID from a seed (four 32-bit FNV-1a lanes; safe on
/// Dart Web). Used where every device must name the same entity: an applied
/// recurring payment for one month, a monthly target, an imported row.
String seededUuid(String seed) {
  final units = seed.codeUnits;
  final hex = StringBuffer();
  for (var lane = 0; lane < 4; lane++) {
    var h = 2166136261 ^ (lane * 0x9e3779b1 % 4294967296);
    for (final u in units) {
      h ^= u;
      h = (h * 0x193 + (h & 0xff) * 0x1000000) % 4294967296;
    }
    hex.write(h.toRadixString(16).padLeft(8, '0'));
  }
  final s = hex.toString().split('');
  s[12] = '4';
  s[16] = '89ab'[int.parse(s[16], radix: 16) & 3];
  final v = s.join();
  return '${v.substring(0, 8)}-${v.substring(8, 12)}-${v.substring(12, 16)}-'
      '${v.substring(16, 20)}-${v.substring(20)}';
}

/// [seededUuid] for a new row of [kind], skipping ids already tombstoned.
/// Tombstones are absorbing (domain/state.dart, RN projection.ts:28-32), so a
/// row re-created after a delete needs a new id, as RN's random ids give it.
/// Devices that know the same deletes still converge on one id.
String freshSeededUuid(BudgetView view, EntityKind kind, String seed) {
  var id = seededUuid(seed);
  for (var generation = 1; view.isTombstoned(kind, id); generation++) {
    id = seededUuid('$seed|$generation');
  }
  return id;
}
