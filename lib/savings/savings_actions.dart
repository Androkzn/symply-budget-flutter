import '../domain/budget.dart';
import '../domain/budget_controller.dart';
import 'savings_import.dart';
import 'savings_model.dart';
import 'savings_projections.dart';

export 'savings_import.dart';
export 'savings_model.dart';
export 'savings_projections.dart';

/// Savings writes and reads over the shared operation log. Every write is a
/// normal `BudgetOp` of a savings entity kind, so it is encrypted, persisted,
/// synced, backed up and merged exactly like budget data. Behaviour reference:
/// RN `e112797` `src/features/budget/local/savings/localSavingsApi.ts`.
extension SavingsActions on BudgetController {
  SavingsLedger get savings =>
      SavingsLedger.from(view, currentMonth: currentMonth);
  int get _nowYear => int.parse(currentMonth.substring(0, 4));
  int get _nowMonth => int.parse(currentMonth.substring(5, 7));

  SavingsOverview savingsOverviewFor(int year, int month) =>
      savingsOverview(savings, year, month);

  SavingsProjection savingsProjectionFor(
    int year, {
    Scenario scenario = Scenario.base,
  }) => savingsProjection(
    savings,
    year,
    nowYear: _nowYear,
    nowMonth: _nowMonth,
    scenario: scenario,
  );

  ({int suggestedTarget, int essentialMonthly, int months})
  emergencyFundSuggestionFor(int months) =>
      emergencyFundSuggestion(savings, _nowYear, _nowMonth, months);

  Map<String, Object> _money(Money m, String field) {
    if (m.currency != view.currency) {
      throw DomainException([
        ValidationError('validation.currency_mismatch', field),
      ]);
    }
    return m.toJson();
  }

  static String? _clean(String? v) {
    final t = v?.trim();
    return t == null || t.isEmpty ? null : t;
  }

  T _require<T>(T? row, String what) =>
      row ?? (throw ArgumentError('$what not found'));

  static void _checkMonth(int year, int month) {
    if (month < 1 || month > 12 || year < 1900 || year > 9999) {
      throw ArgumentError('invalid month $year-$month');
    }
  }

  // ------------------------------------------------------------------ income

  Map<String, Object?> _incomeFields({
    required String sourceType,
    required String label,
    required Money amount,
    required String date,
    String? memberId,
    String? notes,
    bool? excludeFromCashflow,
  }) => {
    'sourceType': sourceType,
    'label': label.trim(),
    'amount': _money(amount, 'amount'),
    'date': date,
    'memberId': memberId,
    'notes': _clean(notes),
    // The source default is stored explicitly (localSavingsApi.ts:218-219).
    'excludeFromCashflow':
        excludeFromCashflow ?? defaultExcludeFromCashflow(sourceType),
  };

  /// localSavingsApi.ts:200-235; the author is the default member.
  Future<String> addSavingsIncome({
    required String sourceType,
    required String label,
    required Money amount,
    required String date,
    String? memberId,
    String? notes,
    bool? excludeFromCashflow,
  }) async {
    final id = newId();
    final fields = _incomeFields(
      sourceType: sourceType,
      label: label,
      amount: amount,
      date: date,
      memberId: memberId ?? this.memberId,
      notes: notes,
      excludeFromCashflow: excludeFromCashflow,
    )..removeWhere((_, v) => v == null);
    await edit(entity: EntityKind.savingsIncome, id: id, fields: fields);
    return id;
  }

  /// Replaces every editable field, like the RN entry form
  /// (SavingsEntryForm.tsx:461-472). Null clears an optional field.
  Future<void> editSavingsIncome(
    String id, {
    required String sourceType,
    required String label,
    required Money amount,
    required String date,
    String? memberId,
    String? notes,
    bool? excludeFromCashflow,
  }) async {
    _require(savings.incomeById(id), 'Income entry');
    await edit(
      entity: EntityKind.savingsIncome,
      id: id,
      fields: _incomeFields(
        sourceType: sourceType,
        label: label,
        amount: amount,
        date: date,
        memberId: memberId,
        notes: notes,
        excludeFromCashflow: excludeFromCashflow,
      ),
    );
  }

  Future<void> deleteSavingsIncome(String id) async {
    _require(savings.incomeById(id), 'Income entry');
    await edit(entity: EntityKind.savingsIncome, id: id, delete: true);
  }

  // ---------------------------------------------------------------- spending

  /// localSavingsApi.ts:324-352: a dated savings spending row.
  Future<String> addSavingsSpending({
    required String label,
    required Money amount,
    required String date,
    String? categoryId,
    String? notes,
  }) async {
    final id = newId();
    await edit(
      entity: EntityKind.savingsSpending,
      id: id,
      fields: {
        'label': label.trim(),
        'amount': _money(amount, 'amount'),
        'date': date,
        'categoryId': ?categoryId,
        'notes': ?_clean(notes),
      },
    );
    return id;
  }

  Future<void> editSavingsSpending(
    String id, {
    required String label,
    required Money amount,
    required String date,
    String? categoryId,
    String? notes,
  }) async {
    _require(savings.spendingById(id), 'Spending entry');
    await edit(
      entity: EntityKind.savingsSpending,
      id: id,
      fields: {
        'label': label.trim(),
        'amount': _money(amount, 'amount'),
        'date': date,
        'categoryId': categoryId,
        'notes': _clean(notes),
      },
    );
  }

  Future<void> deleteSavingsSpending(String id) async {
    _require(savings.spendingById(id), 'Spending entry');
    await edit(entity: EntityKind.savingsSpending, id: id, delete: true);
  }

  // ------------------------------------------------------------------- goals

  Map<String, Object?> _goalFields({
    required String type,
    required String name,
    required Money target,
    Money? current,
    String? targetDate,
    int? monthsOfExpenses,
    Money? monthlyAllocation,
  }) {
    final trimmed = name.trim();
    return {
      // An unnamed emergency fund is "Safety pillow" (SavingsGoalForm.tsx:257).
      'name': type == 'emergency_fund' && trimmed.isEmpty
          ? 'Safety pillow'
          : trimmed,
      'target': _money(target, 'target'),
      'current': _money(
        current ?? Money(0, currency: view.currency),
        'current',
      ),
      'targetDate': targetDate,
      // Months of expenses belong to the emergency fund only (:283).
      'monthsOfExpenses': type == 'emergency_fund' ? monthsOfExpenses : null,
      'monthlyAllocation': monthlyAllocation == null
          ? null
          : _money(monthlyAllocation, 'monthlyAllocation'),
    };
  }

  /// localSavingsApi.ts:456-483: new goals are active.
  Future<String> addSavingsGoal({
    required String type,
    required String name,
    required Money target,
    Money? current,
    String? targetDate,
    int? monthsOfExpenses,
    Money? monthlyAllocation,
  }) async {
    final id = newId();
    await edit(
      entity: EntityKind.savingsGoal,
      id: id,
      fields: {
        'type': type,
        ..._goalFields(
          type: type,
          name: name,
          target: target,
          current: current,
          targetDate: targetDate,
          monthsOfExpenses: monthsOfExpenses,
          monthlyAllocation: monthlyAllocation,
        ),
        'status': 'active',
      }..removeWhere((_, v) => v == null),
    );
    return id;
  }

  /// localSavingsApi.ts:485-505 with the form's full field set.
  Future<void> editSavingsGoal(
    String id, {
    required String name,
    required Money target,
    Money? current,
    String? targetDate,
    int? monthsOfExpenses,
    Money? monthlyAllocation,
  }) async {
    final goal = _require(savings.goalById(id), 'Savings goal');
    await edit(
      entity: EntityKind.savingsGoal,
      id: id,
      fields: _goalFields(
        type: goal.type,
        name: name,
        target: target,
        current: current,
        targetDate: targetDate,
        monthsOfExpenses: monthsOfExpenses,
        monthlyAllocation: monthlyAllocation,
      ),
    );
  }

  Future<void> setSavingsGoalStatus(String id, SavingsGoalStatus status) async {
    _require(savings.goalById(id), 'Savings goal');
    await edit(
      entity: EntityKind.savingsGoal,
      id: id,
      fields: {'status': status.name},
    );
  }

  Future<void> deleteSavingsGoal(String id) async {
    _require(savings.goalById(id), 'Savings goal');
    await edit(entity: EntityKind.savingsGoal, id: id, delete: true);
  }

  // ------------------------------------------------- recurring income sources

  Map<String, Object?> _templateFields({
    required String sourceType,
    required String label,
    required Money amount,
    int? dayOfMonth,
    bool active = true,
    bool? excludeFromCashflow,
    String? memberId,
  }) => {
    'sourceType': sourceType,
    'label': label.trim(),
    'amount': _money(amount, 'amount'),
    'dayOfMonth': dayOfMonth,
    'active': active,
    'excludeFromCashflow':
        excludeFromCashflow ?? defaultExcludeFromCashflow(sourceType),
    'memberId': memberId,
  };

  /// localSavingsApi.ts:532-564. Irregular sources are rejected
  /// (incomeSourceMeta.ts:18-20).
  Future<String> addIncomeTemplate({
    required String sourceType,
    required String label,
    required Money amount,
    int? dayOfMonth,
    bool active = true,
    bool? excludeFromCashflow,
    String? memberId,
  }) async {
    final id = newId();
    await edit(
      entity: EntityKind.savingsIncomeTemplate,
      id: id,
      fields: _templateFields(
        sourceType: sourceType,
        label: label,
        amount: amount,
        dayOfMonth: dayOfMonth,
        active: active,
        excludeFromCashflow: excludeFromCashflow,
        memberId: memberId ?? this.memberId,
      )..removeWhere((_, v) => v == null),
    );
    return id;
  }

  Future<void> editIncomeTemplate(
    String id, {
    required String sourceType,
    required String label,
    required Money amount,
    int? dayOfMonth,
    bool active = true,
    bool? excludeFromCashflow,
    String? memberId,
  }) async {
    _require(savings.templateById(id), 'Income template');
    await edit(
      entity: EntityKind.savingsIncomeTemplate,
      id: id,
      fields: _templateFields(
        sourceType: sourceType,
        label: label,
        amount: amount,
        dayOfMonth: dayOfMonth,
        active: active,
        excludeFromCashflow: excludeFromCashflow,
        memberId: memberId,
      ),
    );
  }

  Future<void> deleteIncomeTemplate(String id) async {
    _require(savings.templateById(id), 'Income template');
    await edit(entity: EntityKind.savingsIncomeTemplate, id: id, delete: true);
  }

  /// localSavingsApi.ts:611-673: one income row per active template not yet
  /// applied to the month, dated on its day (clamped). The row id is derived
  /// from template + month, so two devices applying offline converge on one row.
  Future<({int created, int skipped})> applyIncomeTemplates(
    int year,
    int month,
  ) async {
    _checkMonth(year, month);
    final ledger = savings;
    final period = monthKey(year, month);
    final applied = {
      for (final e in ledger.income)
        if (e.templateId != null && e.period == period) e.templateId,
    };
    var created = 0, skipped = 0;
    for (final t in ledger.templates.where((t) => t.active)) {
      if (applied.contains(t.id)) {
        skipped++;
        continue;
      }
      await edit(
        entity: EntityKind.savingsIncome,
        id: freshSeededUuid(
          view,
          EntityKind.savingsIncome,
          'savings-template|${t.id}|$period',
        ),
        fields: {
          'sourceType': t.sourceType,
          'label': t.label,
          'amount': Money(t.amount, currency: view.currency).toJson(),
          'date': dateForDay(year, month, t.dayOfMonth),
          'memberId': t.memberId,
          'notes': null,
          'templateId': t.id,
          'excludeFromCashflow': t.excludedFromCashflow,
        },
      );
      created++;
    }
    return (created: created, skipped: skipped);
  }

  // ------------------------------------------------------ recurring payments

  Map<String, Object?> _recurringFields({
    required String label,
    required Money amount,
    int? dayOfMonth,
    String? groupLabel,
    String? categoryId,
    bool isEssential = false,
    bool active = true,
    bool isAutomated = false,
    bool customMonths = false,
    int? scopeYear,
    List<int>? activeMonths,
    List<int>? nextYearMonths,
  }) => {
    'label': label.trim(),
    'amount': _money(amount, 'amount'),
    // localSavingsApi.ts:683-700: autopay drops the due day; an all-year scope
    // drops the scope fields; next-year months are normalized.
    'dayOfMonth': isAutomated ? null : dayOfMonth,
    'groupLabel': _clean(groupLabel),
    'categoryId': categoryId,
    'isEssential': isEssential,
    'active': active,
    'isAutomated': isAutomated,
    'scopeType': customMonths ? 'custom_months' : 'all_year',
    'scopeYear': customMonths ? scopeYear : null,
    'activeMonths': customMonths
        ? List<int>.unmodifiable(({...?activeMonths}.toList()..sort()))
        : null,
    'nextYearMonths': customMonths
        ? normalizeNextYearMonths(nextYearMonths)
        : null,
  };

  Future<String> addRecurringPayment({
    required String label,
    required Money amount,
    int? dayOfMonth,
    String? groupLabel,
    String? categoryId,
    bool isEssential = false,
    bool active = true,
    bool isAutomated = false,
    bool customMonths = false,
    int? scopeYear,
    List<int>? activeMonths,
    List<int>? nextYearMonths,
  }) async {
    final id = newId();
    await edit(
      entity: EntityKind.savingsRecurring,
      id: id,
      fields: {
        ..._recurringFields(
          label: label,
          amount: amount,
          dayOfMonth: dayOfMonth,
          groupLabel: groupLabel,
          categoryId: categoryId,
          isEssential: isEssential,
          active: active,
          isAutomated: isAutomated,
          customMonths: customMonths,
          scopeYear: scopeYear,
          activeMonths: activeMonths,
          nextYearMonths: nextYearMonths,
        ),
        'source': 'manual',
      }..removeWhere((_, v) => v == null),
    );
    return id;
  }

  /// localSavingsApi.ts:722-769 with the form's full field set.
  Future<void> editRecurringPayment(
    String id, {
    required String label,
    required Money amount,
    int? dayOfMonth,
    String? groupLabel,
    String? categoryId,
    bool isEssential = false,
    bool active = true,
    bool isAutomated = false,
    bool customMonths = false,
    int? scopeYear,
    List<int>? activeMonths,
    List<int>? nextYearMonths,
  }) async {
    _require(savings.recurringById(id), 'Recurring payment');
    await edit(
      entity: EntityKind.savingsRecurring,
      id: id,
      fields: _recurringFields(
        label: label,
        amount: amount,
        dayOfMonth: dayOfMonth,
        groupLabel: groupLabel,
        categoryId: categoryId,
        isEssential: isEssential,
        active: active,
        isAutomated: isAutomated,
        customMonths: customMonths,
        scopeYear: scopeYear,
        activeMonths: activeMonths,
        nextYearMonths: nextYearMonths,
      ),
    );
  }

  /// localSavingsApi.ts:771-786: applied rows already in the history stay.
  Future<void> deleteRecurringPayment(String id) async {
    _require(savings.recurringById(id), 'Recurring payment');
    await edit(entity: EntityKind.savingsRecurring, id: id, delete: true);
  }

  /// localSavingsApi.ts:841-902: one spending row per active, in-scope payment
  /// per month, skipping (payment, month) pairs already applied.
  Future<({int created, int skipped, int months})> applyRecurringPayments(
    List<({int year, int month})> months,
  ) async {
    for (final m in months) {
      _checkMonth(m.year, m.month);
    }
    final ledger = savings;
    final applied = {
      for (final s in ledger.spending)
        if (s.recurringId != null && s.period != null)
          '${s.recurringId}|${s.period}',
    };
    var created = 0, skipped = 0;
    for (final (:year, :month) in months) {
      final period = monthKey(year, month);
      for (final p in ledger.recurring.where((p) => p.active)) {
        if (!p.activeIn(year, month)) continue;
        if (!applied.add('${p.id}|$period')) {
          skipped++;
          continue;
        }
        await edit(
          entity: EntityKind.savingsSpending,
          id: freshSeededUuid(
            view,
            EntityKind.savingsSpending,
            'savings-applied|${p.id}|$period',
          ),
          fields: {
            'label': p.label,
            'amount': Money(p.amount, currency: view.currency).toJson(),
            'date': dateForDay(year, month, p.dayOfMonth),
            'categoryId': p.categoryId,
            'notes': null,
            'recurringId': p.id,
            'period': period,
          },
        );
        created++;
      }
    }
    return (created: created, skipped: skipped, months: months.length);
  }

  /// localSavingsApi.ts:794-833: copy the payment's current amount, label and
  /// category onto its applied rows for the in-scope months of a range.
  Future<int> propagateRecurringPayment(
    String id, {
    required int year,
    required int fromMonth,
    required int toMonth,
  }) async {
    final ledger = savings;
    final p = _require(ledger.recurringById(id), 'Recurring payment');
    final lo = fromMonth < toMonth ? fromMonth : toMonth;
    final hi = fromMonth < toMonth ? toMonth : fromMonth;
    final periods = {
      for (var m = lo; m <= hi; m++)
        if (m >= 1 && m <= 12 && p.activeIn(year, m)) monthKey(year, m),
    };
    var updated = 0;
    for (final s in ledger.spending) {
      if (s.recurringId != id || !periods.contains(s.period)) continue;
      await edit(
        entity: EntityKind.savingsSpending,
        id: s.id,
        fields: {
          'amount': Money(p.amount, currency: view.currency).toJson(),
          'label': p.label,
          'categoryId': p.categoryId,
        },
      );
      updated++;
    }
    return updated;
  }

  // ----------------------------------------------------------------- targets

  /// localSavingsProjector.ts:1033-1072: set (any sign) or clear (null) a
  /// monthly target. One entity per month, so concurrent sets converge.
  Future<void> setSavingsTargets(
    int year,
    Iterable<int> months,
    Money? target,
  ) async {
    for (final m in {
      ...months,
    }.where((m) => m >= 1 && m <= 12).toList()..sort()) {
      _checkMonth(year, m);
      final period = monthKey(year, m);
      // Every live row for the period, as RN filters/patches by period: a
      // cleared month's tombstone is absorbing, so a later set needs a new id.
      final rows = [
        for (final e in view.of(EntityKind.savingsTarget))
          if (!e.deleted && e.fields['period'] == period) e.id,
      ];
      if (target == null) {
        for (final id in rows) {
          await edit(entity: EntityKind.savingsTarget, id: id, delete: true);
        }
      } else {
        for (final id
            in rows.isEmpty
                ? [
                    freshSeededUuid(
                      view,
                      EntityKind.savingsTarget,
                      'savings-target|$period',
                    ),
                  ]
                : rows) {
          await edit(
            entity: EntityKind.savingsTarget,
            id: id,
            fields: {'period': period, 'target': _money(target, 'target')},
          );
        }
      }
    }
  }

  // ------------------------------------------------------------------ import

  SavingsImportDraft analyzeSavingsImport(
    String text, {
    SavingsImportScope scope = SavingsImportScope.all,
  }) => parseSavingsText(
    text,
    today: today,
    scope: scope,
    exponent: Money.exponents[view.currency]!,
  );

  /// Confirms a reviewed draft (confirmSavingsImport.ts:132-313): income →
  /// savings income, spending → savings spending, recurring → monthly payments
  /// marked `ai_import`. Row ids derive from [jobId], so confirming the same
  /// job twice writes nothing new. Every row is validated before the first
  /// write; one invalid row rejects the whole import.
  Future<({int income, int spending, int recurring})> commitSavingsImport(
    String jobId,
    SavingsImportDraft draft,
  ) async {
    final currency = view.currency;
    Map<String, Object> money(int minor) =>
        Money(minor, currency: currency).toJson();
    final writes = <(EntityKind, String, Map<String, Object?>)>[
      for (final (i, r) in draft.income.indexed)
        (
          EntityKind.savingsIncome,
          seededUuid('savings-import|$jobId|income|$i'),
          {
            'sourceType': r.sourceType,
            'label': r.label,
            'amount': money(r.amount),
            'date': r.date,
            'memberId': memberId,
          },
        ),
      for (final (i, r) in draft.spending.indexed)
        (
          EntityKind.savingsSpending,
          seededUuid('savings-import|$jobId|spending|$i'),
          {'label': r.label, 'amount': money(r.amount), 'date': r.date},
        ),
      for (final (i, r) in draft.recurring.indexed)
        (
          EntityKind.savingsRecurring,
          seededUuid('savings-import|$jobId|recurring|$i'),
          {
            'label': r.label,
            'amount': money(r.amount),
            'groupLabel': ?_clean(r.groupLabel),
            'isEssential': false,
            'active': true,
            'isAutomated': false,
            'scopeType': 'all_year',
            'source': 'ai_import',
          },
        ),
    ];
    final errors = [
      for (final (kind, _, fields) in writes)
        ...validateEntityData(kind, fields, currency: currency),
    ];
    if (errors.isNotEmpty) throw DomainException(errors);
    // Any history for the id (even a later deletion) means it was imported.
    final existing = {
      for (final op in operations) '${op.entity.name}|${op.entityId}',
    };
    var income = 0, spending = 0, recurring = 0;
    for (final (kind, id, fields) in writes) {
      if (existing.contains('${kind.name}|$id')) continue;
      await edit(entity: kind, id: id, fields: fields);
      switch (kind) {
        case EntityKind.savingsIncome:
          income++;
        case EntityKind.savingsSpending:
          spending++;
        default:
          recurring++;
      }
    }
    return (income: income, spending: spending, recurring: recurring);
  }
}
