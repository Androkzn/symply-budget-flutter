// Planning writes (SB-PLAN-1). Every change is an operation in the same
// encrypted, syncable log as the rest of the budget; nothing is stored aside.
import '../domain/budget.dart';
import '../domain/budget_controller.dart';
import 'planning_model.dart';

export 'planning_model.dart';

typedef _Edit = ({
  EntityKind entity,
  String id,
  Map<String, Object?>? fields,
  bool delete,
});

extension PlanningActions on BudgetController {
  /// Without a settings record the ledger cannot enforce a currency, so the
  /// action layer pins money to the household currency.
  Money _money(Money value, String field) {
    value.validate();
    if (value.currency != view.currency) {
      throw DomainException([
        ValidationError('validation.currency_mismatch', field),
      ]);
    }
    if (value.minor < 0) {
      throw DomainException([ValidationError('validation.negative', field)]);
    }
    return value;
  }

  // Clearing writes `plannedBudget: null` rather than deleting: RN keeps the
  // goal row and nulls planned_budget (localBudgetApi.ts:1565-1589), and the
  // id is per month, so a tombstone would absorb every later set (state.dart).
  _Edit _capEdit(String month, Money? cap) => (
    entity: EntityKind.monthGoal,
    id: monthGoalId(month),
    fields: {
      'plannedBudget': cap == null
          ? null
          : _money(cap, 'plannedBudget').toJson(),
    },
    delete: false,
  );

  /// Set or clear (null) one month's total cap (RN setMonthlyGoal,
  /// localBudgetApi.ts:1564-1589).
  Future<void> setMonthCap(String month, Money? cap) async {
    if (!isMonth(month)) throw ArgumentError('invalid month $month');
    if (cap == null && monthCap(view, month) == null) return;
    await editMany([_capEdit(month, cap)]);
  }

  /// Saves several months of one year in one atomic write: the Monthly Budget
  /// editor's "Save" of every pending month (BudgetMonthlyCapsScreen.tsx:192-241)
  /// and Year setup's "Save all" (BudgetYearSetupScreen.tsx:39-68).
  Future<void> setYearCaps(int year, Map<int, Money?> caps) async {
    for (final m in caps.keys) {
      if (m < 1 || m > 12) throw ArgumentError('invalid month $m');
    }
    final months = caps.keys.toList()..sort();
    await editMany([
      for (final m in months)
        if (caps[m] != null || monthCap(view, monthKey(year, m)) != null)
          _capEdit(monthKey(year, m), caps[m]),
    ]);
  }

  /// "Same for rest of year": [month] and every later uncapped month get
  /// [cap], in one write; returns the months written (localBudgetApi.ts:1591-1634).
  Future<List<int>> applyCapToYear(int year, int month, Money cap) async {
    final months = applyToYearMonths(view, year, month);
    await editMany([for (final m in months) _capEdit(monthKey(year, m), cap)]);
    return months;
  }

  /// Year setup: months after [fromMonth] prefilled with [prefill]; [amounts]
  /// overrides per month and a null entry leaves that month unset
  /// (BudgetYearSetupScreen.tsx:35-58).
  Future<List<int>> saveYearSetup(
    int year,
    int fromMonth,
    Money prefill, {
    Map<int, Money?> amounts = const {},
  }) async {
    if (fromMonth < 1 || fromMonth > 12) {
      throw ArgumentError('invalid month $fromMonth');
    }
    final caps = <int, Money>{
      for (var m = fromMonth + 1; m <= 12; m++)
        if ((amounts.containsKey(m) ? amounts[m] : prefill) case final Money v)
          m: v,
    };
    await setYearCaps(year, caps);
    return caps.keys.toList();
  }

  void _requireCategory(String categoryId) {
    if (!view.categories.any((c) => c.id == categoryId && !c.deleted)) {
      throw ArgumentError('Choose a category');
    }
  }

  /// Create or replace one category's cap for a scope: [month] null is the
  /// yearly default, 1-12 a single-month override. Exactly one of [amount] /
  /// [percentBps] (0-10000) per [limitType] (budget-service.ts:868-882).
  Future<void> upsertSubBudget({
    required String categoryId,
    required int year,
    int? month,
    required String limitType,
    Money? amount,
    int? percentBps,
  }) async {
    _requireCategory(categoryId);
    final isAmount = limitType == 'amount';
    if (!isAmount && limitType != 'percent') {
      throw DomainException([
        const ValidationError('validation.invalid_value', 'limitType'),
      ]);
    }
    if (isAmount ? amount == null : percentBps == null) {
      throw DomainException([
        ValidationError(
          'validation.required',
          isAmount ? 'amount' : 'percentBps',
        ),
      ]);
    }
    // Every field is written so the latest write wins as a whole on merge.
    await editMany([
      (
        entity: EntityKind.subBudget,
        id: subBudgetId(categoryId, year, month: month),
        fields: {
          'limitType': limitType,
          'amount': isAmount ? _money(amount!, 'amount').toJson() : null,
          'percentBps': isAmount ? null : percentBps,
        },
        delete: false,
      ),
    ]);
  }

  Future<void> deleteSubBudget({
    required String categoryId,
    required int year,
    int? month,
  }) async {
    final id = subBudgetId(categoryId, year, month: month);
    if (!subBudgetRows(view, year).any((r) => r.id == id)) {
      throw ArgumentError('Sub-budget not found');
    }
    // RN deletes the row and a later set creates a fresh one
    // (localBudgetApi.ts:1762-1785). The id here is per scope, and tombstones
    // are absorbing (state.dart), so clearing every field is the delete.
    await editMany([
      (
        entity: EntityKind.subBudget,
        id: id,
        fields: {'limitType': null, 'amount': null, 'percentBps': null},
        delete: false,
      ),
    ]);
  }

  static String? _clean(String? v) {
    final t = v?.trim();
    return t == null || t.isEmpty ? null : t;
  }

  Map<String, Object?> _itemFields({
    required String title,
    String? description,
    String? categoryId,
    required String priority,
    Money? estimatedMin,
    Money? estimatedMax,
    String? targetDate,
  }) {
    if (categoryId != null) _requireCategory(categoryId);
    final min = estimatedMin == null
        ? null
        : _money(estimatedMin, 'estimatedMin');
    // An exact cost is a range of one (BudgetItemFormScreen.tsx:1128-1135).
    final max = estimatedMax == null
        ? min
        : _money(estimatedMax, 'estimatedMax');
    return {
      'title': title.trim(),
      'description': _clean(description),
      'categoryId': categoryId,
      'priority': priority,
      'estimatedMin': min?.toJson(),
      'estimatedMax': max?.toJson(),
      'targetDate': targetDate,
    };
  }

  String _today() => DateTime.now().toUtc().toIso8601String().substring(0, 10);

  /// New planned spending, status `planned`; the horizon is derived from the
  /// target date unless given (localBudgetApi.ts:1358-1413,
  /// budget-service.ts:68-85).
  Future<String> addPlannedItem({
    required String title,
    String? description,
    String? categoryId,
    String priority = 'medium',
    Money? estimatedMin,
    Money? estimatedMax,
    String? targetDate,
    String? timeframe,
    String? today,
  }) async {
    final fields = _itemFields(
      title: title,
      description: description,
      categoryId: categoryId,
      priority: priority,
      estimatedMin: estimatedMin,
      estimatedMax: estimatedMax,
      targetDate: targetDate,
    )..removeWhere((_, v) => v == null);
    final id = newId();
    await editMany([
      (
        entity: EntityKind.plannedItem,
        id: id,
        fields: {
          ...fields,
          'timeframe':
              timeframe ?? timeframeForDate(targetDate, today ?? _today()),
          'status': 'planned',
        },
        delete: false,
      ),
    ]);
    return id;
  }

  PlannedItem _requireItem(String id) {
    for (final item in plannedItems(view)) {
      if (item.id == id) return item;
    }
    throw ArgumentError('Planned item not found');
  }

  /// Replaces the editable fields; null clears an optional one, so clearing the
  /// date makes the item undated (localBudgetApi.ts:1422-1460).
  Future<void> updatePlannedItem(
    String id, {
    required String title,
    String? description,
    String? categoryId,
    required String priority,
    Money? estimatedMin,
    Money? estimatedMax,
    String? targetDate,
    String? timeframe,
    String? today,
  }) async {
    _requireItem(id);
    await editMany([
      (
        entity: EntityKind.plannedItem,
        id: id,
        fields: {
          ..._itemFields(
            title: title,
            description: description,
            categoryId: categoryId,
            priority: priority,
            estimatedMin: estimatedMin,
            estimatedMax: estimatedMax,
            targetDate: targetDate,
          ),
          'timeframe':
              timeframe ?? timeframeForDate(targetDate, today ?? _today()),
        },
        delete: false,
      ),
    ]);
  }

  Future<void> setPlannedItemStatus(String id, String status) async {
    _requireItem(id);
    await editMany([
      (
        entity: EntityKind.plannedItem,
        id: id,
        fields: {'status': status},
        delete: false,
      ),
    ]);
  }

  Future<void> deletePlannedItem(String id) async {
    _requireItem(id);
    await editMany([
      (entity: EntityKind.plannedItem, id: id, fields: null, delete: true),
    ]);
  }
}
