import 'money.dart';
import 'tags.dart';

enum EntityKind {
  account,
  categoryGroup,
  category,
  monthBudget,
  transaction,
  settings,
  // Appended after existing members: persisted ledgers name kinds by string.
  wish,
  wishEntry,
  // Planning (SB-PLAN-1). Appended; persisted by name.
  monthGoal,
  subBudget,
  plannedItem,
  // Savings (SB-SAVE-1), appended for the same reason.
  savingsIncome,
  savingsSpending,
  savingsGoal,
  savingsRecurring,
  savingsIncomeTemplate,
  savingsTarget,
  // Pension / registered accounts (SB-PENSION-1), appended likewise.
  pensionAccount,
  pensionTransaction,
}

/// Savings income source types: RN e112797 `src/api/savings.ts:30-51` and
/// `src/screens/budget/savings/incomeSourceMeta.ts:21-45`. Regular first.
const savingsRegularIncomeSources = [
  'payroll',
  'rental',
  'rrsp_matching',
  'insurance',
  'other',
];
const savingsIrregularIncomeSources = [
  'marketplace_sale',
  'gift',
  'refund',
  'bonus',
  'freelance',
  'tax_refund',
];

/// Built-in source, or `custom:<Name>` with a 1..40 character trimmed name
/// (incomeSourceMeta.ts:119-137).
bool isSavingsIncomeSource(Object? value) {
  if (value is! String) return false;
  if (savingsRegularIncomeSources.contains(value) ||
      savingsIrregularIncomeSources.contains(value)) {
    return true;
  }
  if (!value.startsWith('custom:')) return false;
  final name = value.substring(7);
  return name.isNotEmpty && name.length <= 40 && name == name.trim();
}

bool _isMonthList(Object? value) {
  if (value is! List) return false;
  final seen = <int>{};
  for (final m in value) {
    if (m is! int || m < 1 || m > 12 || !seen.add(m)) return false;
  }
  return true;
}

class ValidationError {
  const ValidationError(this.code, this.field);
  final String code;
  final String field;
  @override
  String toString() => '$field: $code';
}

bool isUuid(Object? value) =>
    value is String &&
    RegExp(
      r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
    ).hasMatch(value);
bool isMonth(Object? value) =>
    value is String && RegExp(r'^\d{4}-(0[1-9]|1[0-2])$').hasMatch(value);
bool isIsoDate(Object? value) {
  if (value is! String || !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value)) {
    return false;
  }
  final date = DateTime.tryParse(value);
  return date != null && date.toIso8601String().substring(0, 10) == value;
}

bool isHttpUrl(Object? value) {
  if (value is! String || value.length > 2048 || value != value.trim()) {
    return false;
  }
  final uri = Uri.tryParse(value);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}

String monthBudgetId(String categoryId, String month) {
  if (!isUuid(categoryId) || !isMonth(month)) {
    throw ArgumentError('invalid month budget id');
  }
  return '$categoryId:$month';
}

/// Planning month cap ("goal") key: one record per calendar month, `YYYY-MM`.
String monthGoalId(String month) {
  if (!isMonth(month)) throw ArgumentError('invalid month goal id');
  return month;
}

/// Sub-budget key: `<categoryId>:YYYY` is the recurring yearly default and
/// `<categoryId>:YYYY-MM` a single-month override, one record per scope like
/// the RN unique index (household, year, month|default, category).
String subBudgetId(String categoryId, int year, {int? month}) {
  if (!isUuid(categoryId) ||
      year < 1 ||
      year > 9999 ||
      (month != null && (month < 1 || month > 12))) {
    throw ArgumentError('invalid sub-budget id');
  }
  final y = year.toString().padLeft(4, '0');
  return month == null
      ? '$categoryId:$y'
      : '$categoryId:$y-${month.toString().padLeft(2, '0')}';
}

bool isSubBudgetId(String id) {
  final parts = id.split(':');
  return parts.length == 2 &&
      isUuid(parts[0]) &&
      (RegExp(r'^\d{4}$').hasMatch(parts[1]) || isMonth(parts[1])) &&
      !parts[1].startsWith('0000');
}

bool isEntityId(EntityKind kind, String id) {
  if (kind == EntityKind.settings) return id == 'settings';
  if (kind == EntityKind.monthGoal) return isMonth(id);
  if (kind == EntityKind.subBudget) return isSubBudgetId(id);
  if (kind != EntityKind.monthBudget) return isUuid(id);
  final parts = id.split(':');
  return parts.length == 2 && isUuid(parts[0]) && isMonth(parts[1]);
}

// Values describe field rules; optional fields alone may be cleared with null.
/// RN timeline horizons, in display order (budget-service getTimeline).
const plannedTimeframes = [
  'immediate',
  '1_month',
  '3_months',
  '6_months',
  '1_year',
  '2_years',
  '5_years',
  '10_years',
];

const _schemas = <EntityKind, Map<String, String>>{
  EntityKind.account: {
    'name': 'name',
    'type': 'accountType',
    'openingBalance': 'money',
    'archived': 'bool',
  },
  EntityKind.categoryGroup: {'name': 'name', 'order': 'order'},
  EntityKind.category: {
    'groupId': 'uuid',
    'name': 'name',
    'order': 'order',
    'archived': 'bool',
  },
  EntityKind.monthBudget: {'amount': 'nonNegative'},
  EntityKind.transaction: {
    'kind': 'transactionKind',
    'amount': 'positive',
    'date': 'date',
    'accountId': 'uuid',
    'toAccountId': 'uuid',
    'categoryId': 'uuid',
    'payee': 'payee',
    'note': 'note',
    // AC-BUD-04 spending detail (RN e112797 src/api/budget.ts:480-530).
    'tags': 'tags',
    'saved': 'nonNegative',
    'tax': 'nonNegative',
    'claimType': 'claimType',
    'reimbursed': 'nonNegative',
    'reimbursedDate': 'date',
    'claimFollowUpDate': 'date',
    'claimSettled': 'bool',
  },
  EntityKind.wish: {
    'title': 'title',
    'notes': 'wishNotes',
    'estimate': 'nonNegative',
    'targetDate': 'date',
    'status': 'wishStatus',
    'order': 'order',
  },
  EntityKind.wishEntry: {
    'wishId': 'uuid',
    'kind': 'wishEntryKind',
    'body': 'wishNotes',
    'url': 'url',
    'linkTitle': 'title',
    'price': 'nonNegative',
    'parentId': 'uuid',
  },
  EntityKind.savingsIncome: {
    'sourceType': 'incomeSource',
    'label': 'title',
    'amount': 'positive',
    'date': 'date',
    'memberId': 'uuid',
    'notes': 'note',
    'templateId': 'uuid',
    'excludeFromCashflow': 'bool',
  },
  EntityKind.savingsSpending: {
    'label': 'title',
    'amount': 'positive',
    'date': 'date',
    'categoryId': 'uuid',
    'notes': 'note',
    'recurringId': 'uuid',
    'period': 'month',
  },
  EntityKind.savingsGoal: {
    'type': 'goalType',
    'name': 'title',
    'target': 'positive',
    'current': 'nonNegative',
    'targetDate': 'date',
    'monthsOfExpenses': 'monthsOfExpenses',
    'monthlyAllocation': 'nonNegative',
    'status': 'wishStatus',
  },
  EntityKind.savingsRecurring: {
    'label': 'title',
    'amount': 'positive',
    'dayOfMonth': 'dayOfMonth',
    'groupLabel': 'name',
    'categoryId': 'uuid',
    'isEssential': 'bool',
    'active': 'bool',
    'isAutomated': 'bool',
    'scopeType': 'scopeType',
    'scopeYear': 'year',
    'activeMonths': 'monthList',
    'nextYearMonths': 'monthList',
    'source': 'recurringSource',
  },
  EntityKind.savingsIncomeTemplate: {
    'sourceType': 'incomeSource',
    'label': 'title',
    'amount': 'positive',
    'dayOfMonth': 'dayOfMonth',
    'active': 'bool',
    'excludeFromCashflow': 'bool',
    'memberId': 'uuid',
  },
  EntityKind.savingsTarget: {'period': 'month', 'target': 'money'},
  EntityKind.settings: {
    'name': 'name',
    'currency': 'currency',
    'monthStartDay': 'startDay',
  },
  EntityKind.monthGoal: {'plannedBudget': 'nonNegative'},
  EntityKind.subBudget: {
    'limitType': 'limitType',
    'amount': 'nonNegative',
    'percentBps': 'bps',
  },
  EntityKind.plannedItem: {
    'title': 'itemTitle',
    'description': 'wishNotes',
    'categoryId': 'uuid',
    'timeframe': 'timeframe',
    'priority': 'priority',
    'status': 'itemStatus',
    'estimatedMin': 'nonNegative',
    'estimatedMax': 'nonNegative',
    'actualCost': 'nonNegative',
    'targetDate': 'date',
  },
  // RN e112797 src/api/savings.ts RegisteredAccount; balance is derived
  // (lib/pension/pension_model.dart), so only its base is stored.
  EntityKind.pensionAccount: {
    'memberId': 'uuid',
    'accountType': 'registeredType',
    'institution': 'name',
    'isEmployerPlan': 'bool',
    'employerName': 'name',
    'balanceBase': 'money',
    'startingRoom': 'nonNegative',
    'annualLimitOverride': 'nonNegative',
    'regularContribution': 'positive',
    'annualGoal': 'positive',
    'annualGoalPct': 'goalPct',
    'isRoomOnly': 'bool',
    'employerMatch': 'positive',
    'recurringStartMonth': 'month',
    'roomAsOfDate': 'date',
    'priorEarnedIncome': 'nonNegative',
    'pensionAdjustment': 'nonNegative',
  },
  // RN e112797 src/api/savings.ts RegisteredTransaction.
  EntityKind.pensionTransaction: {
    'accountId': 'uuid',
    'type': 'registeredTxType',
    'kind': 'registeredTxKind',
    'contributor': 'contributor',
    'amount': 'positive',
    'date': 'date',
    'taxYear': 'year',
    'period': 'month',
    'notes': 'note',
    'source': 'recurringSource',
    'importBatchId': 'uuid',
  },
};

/// Persisted field names of [kind] in schema order, each mapped to whether it
/// holds a Money value. Lets export prove it covers every field (SB-DATA-1).
Map<String, bool> entityFieldSchema(EntityKind kind) => {
  for (final field in _schemas[kind]!.entries)
    field.key: const {'money', 'positive', 'nonNegative'}.contains(field.value),
};

const _optional = <EntityKind, Set<String>>{
  EntityKind.transaction: {
    'toAccountId',
    'categoryId',
    'payee',
    'note',
    ...spendingDetailFields,
  },
  EntityKind.wish: {'notes', 'estimate', 'targetDate'},
  EntityKind.wishEntry: {'body', 'url', 'linkTitle', 'price', 'parentId'},
  // A cleared (deleted) sub-budget or month cap is a row with its limit nulled:
  // their ids are per scope and tombstones are absorbing (state.dart).
  EntityKind.subBudget: {'limitType', 'amount', 'percentBps'},
  EntityKind.monthGoal: {'plannedBudget'},
  EntityKind.plannedItem: {
    'description',
    'categoryId',
    'estimatedMin',
    'estimatedMax',
    'actualCost',
    'targetDate',
  },
  EntityKind.savingsIncome: {
    'memberId',
    'notes',
    'templateId',
    'excludeFromCashflow',
  },
  EntityKind.savingsSpending: {'categoryId', 'notes', 'recurringId', 'period'},
  EntityKind.savingsGoal: {
    'targetDate',
    'monthsOfExpenses',
    'monthlyAllocation',
  },
  EntityKind.savingsRecurring: {
    'dayOfMonth',
    'groupLabel',
    'categoryId',
    'scopeYear',
    'activeMonths',
    'nextYearMonths',
  },
  EntityKind.savingsIncomeTemplate: {
    'dayOfMonth',
    'excludeFromCashflow',
    'memberId',
  },
  EntityKind.pensionAccount: {
    'memberId',
    'institution',
    'employerName',
    'startingRoom',
    'annualLimitOverride',
    'regularContribution',
    'annualGoal',
    'annualGoalPct',
    'employerMatch',
    'recurringStartMonth',
    'roomAsOfDate',
    'priorEarnedIncome',
    'pensionAdjustment',
  },
  EntityKind.pensionTransaction: {
    'taxYear',
    'period',
    'notes',
    'importBatchId',
  },
};

/// Complete entities enforce cross-field rules; patches validate only supplied fields.
List<ValidationError> validateEntityData(
  EntityKind kind,
  Map<String, Object?> data, {
  String? currency,
  bool patch = false,
}) {
  final errors = <ValidationError>[];
  final schema = _schemas[kind]!;
  void error(String code, String field) =>
      errors.add(ValidationError('validation.$code', field));
  for (final field in (patch ? data.keys : schema.keys)) {
    final rule = schema[field];
    if (rule == null) {
      error('unknown_field', field);
      continue;
    }
    final value = data[field];
    if (value == null) {
      if (!(_optional[kind]?.contains(field) ?? false)) {
        error('required', field);
      }
      continue;
    }
    if (rule == 'money' || rule == 'positive' || rule == 'nonNegative') {
      Money amount;
      try {
        amount = value is Money ? value : Money.fromJson(value);
        amount.validate();
      } catch (_) {
        error('invalid_money', field);
        continue;
      }
      if (currency != null && amount.currency != currency) {
        error('currency_mismatch', field);
      }
      if (rule == 'positive' && amount.minor <= 0) error('not_positive', field);
      if (rule == 'nonNegative' && amount.minor < 0) error('negative', field);
      continue;
    }
    final valid = switch (rule) {
      'name' =>
        value is String && value.trim().isNotEmpty && value.length <= 60,
      'payee' => value is String && value.length <= 100,
      'note' => value is String && value.length <= 500,
      'title' =>
        value is String && value.trim().isNotEmpty && value.length <= 120,
      'wishNotes' => value is String && value.length <= 1000,
      'wishStatus' => ['active', 'achieved', 'archived'].contains(value),
      'wishEntryKind' => ['note', 'link'].contains(value),
      'tags' => isStoredTagList(value),
      'claimType' => claimTypes.contains(value),
      'url' => isHttpUrl(value),
      'uuid' => isUuid(value),
      'date' => isIsoDate(value),
      'order' => value is int && value >= 0 && value <= Money.maxMinor,
      'bool' => value is bool,
      'accountType' => [
        'chequing',
        'savings',
        'credit',
        'cash',
      ].contains(value),
      'transactionKind' => ['expense', 'income', 'transfer'].contains(value),
      'currency' => Money.exponents.containsKey(value),
      'startDay' => value == 1,
      'itemTitle' =>
        value is String && value.trim().isNotEmpty && value.length <= 200,
      'limitType' => ['amount', 'percent'].contains(value),
      'bps' => value is int && value >= 0 && value <= 10000,
      'timeframe' => plannedTimeframes.contains(value),
      'priority' => ['critical', 'high', 'medium', 'low'].contains(value),
      'itemStatus' => [
        'planned',
        'in_progress',
        'completed',
        'deferred',
        'cancelled',
      ].contains(value),
      'incomeSource' => isSavingsIncomeSource(value),
      'month' => isMonth(value),
      'goalType' => ['emergency_fund', 'custom'].contains(value),
      'monthsOfExpenses' => value is int && value >= 1 && value <= 60,
      'dayOfMonth' => value is int && value >= 1 && value <= 31,
      'scopeType' => ['all_year', 'custom_months'].contains(value),
      'year' => value is int && value >= 1900 && value <= 9999,
      'monthList' => _isMonthList(value),
      'recurringSource' => ['manual', 'ai_import'].contains(value),
      'registeredType' => registeredAccountTypes.contains(value),
      'goalPct' => value is int && value >= 1 && value <= 100,
      'registeredTxType' => ['contribution', 'withdrawal'].contains(value),
      'registeredTxKind' => ['regular', 'manual'].contains(value),
      'contributor' => ['self', 'employer'].contains(value),
      _ => false,
    };
    if (!valid) error('invalid_value', field);
  }
  if (!patch) {
    for (final field in data.keys) {
      if (!schema.containsKey(field)) error('unknown_field', field);
    }
    if (kind == EntityKind.transaction) {
      if (data['kind'] == 'transfer') {
        if (data['toAccountId'] == null) {
          error('required', 'toAccountId');
        } else if (data['toAccountId'] == data['accountId']) {
          error('same_account', 'toAccountId');
        }
        if (data['categoryId'] != null) error('not_allowed', 'categoryId');
      } else if (['expense', 'income'].contains(data['kind'])) {
        if (data['categoryId'] == null) error('required', 'categoryId');
        if (data['toAccountId'] != null) error('not_allowed', 'toAccountId');
      }
    }
    if (kind == EntityKind.wishEntry) {
      final isLink = data['kind'] == 'link';
      if (data['kind'] == 'note') {
        if (data['body'] == null || '${data['body']}'.trim().isEmpty) {
          error('required', 'body');
        }
        for (final f in ['url', 'linkTitle', 'price']) {
          if (data[f] != null) error('not_allowed', f);
        }
      } else if (isLink && data['url'] == null) {
        error('required', 'url');
      }
    }
    if (kind == EntityKind.subBudget) {
      // Exactly one limit matching limitType (RN budget-service upsertSubBudget).
      final isAmount = data['limitType'] == 'amount';
      if (data['limitType'] == 'percent' || isAmount) {
        final used = isAmount ? 'amount' : 'percentBps';
        final other = isAmount ? 'percentBps' : 'amount';
        if (data[used] == null) error('required', used);
        if (data[other] != null) error('not_allowed', other);
      }
    }
    // An applied recurring row names the month it was applied to (RN
    // localSavingsApi.ts:869-879); a plain entry has neither.
    if (kind == EntityKind.savingsSpending &&
        (data['recurringId'] == null) != (data['period'] == null)) {
      error('required', data['period'] == null ? 'period' : 'recurringId');
    }
    if (kind == EntityKind.savingsRecurring) {
      // Autopay never carries a due day (localSavingsApi.ts:692, 743).
      if (data['isAutomated'] == true && data['dayOfMonth'] != null) {
        error('not_allowed', 'dayOfMonth');
      }
      // All-year scope has no year or month lists (localSavingsApi.ts:697-700).
      if (data['scopeType'] == 'all_year') {
        for (final f in ['scopeYear', 'activeMonths', 'nextYearMonths']) {
          if (data[f] != null) error('not_allowed', f);
        }
      }
    }
    // Templates back predictable income only (incomeSourceMeta.ts:18-20).
    if (kind == EntityKind.savingsIncomeTemplate &&
        savingsIrregularIncomeSources.contains(data['sourceType'])) {
      error('invalid_value', 'sourceType');
    }
    if (kind == EntityKind.pensionAccount) {
      // A goal is an amount or a percent of room, never both
      // (localRegisteredApi.ts:366-375).
      if (data['annualGoal'] != null && data['annualGoalPct'] != null) {
        error('not_allowed', 'annualGoalPct');
      }
      // Room-only member lines exist for TFSA/RRSP only (:83-97, :186-213).
      if (data['isRoomOnly'] == true &&
          !['tfsa', 'rrsp'].contains(data['accountType'])) {
        error('invalid_value', 'accountType');
      }
    }
    if (kind == EntityKind.pensionTransaction) {
      // Regular rows name their month; manual and imported rows have none
      // (localRegisteredApi.ts:548-563, 672-687; localRegisteredProjector.ts:238-253).
      if ((data['kind'] == 'regular') != (data['period'] != null)) {
        error(data['period'] == null ? 'required' : 'not_allowed', 'period');
      }
      // Imported rows carry their batch (localRegisteredApi.ts:1069-1070).
      if ((data['source'] == 'ai_import') != (data['importBatchId'] != null)) {
        error(
          data['importBatchId'] == null ? 'required' : 'not_allowed',
          'importBatchId',
        );
      }
    }
  }
  return List.unmodifiable(errors);
}

/// Insurance claim kinds (RN e112797 src/features/budget/claims/claims.ts:3).
const claimTypes = ['health', 'pet', 'car', 'property'];

/// Optional transaction fields that only an expense may carry: RN keeps them
/// on the Expense row (src/api/budget.ts:480-530); income and transfers have
/// none of them.
const spendingDetailFields = {
  'tags',
  'saved',
  'tax',
  'claimType',
  'reimbursed',
  'reimbursedDate',
  'claimFollowUpDate',
  'claimSettled',
};

/// Claim-only fields; RN clears them when a row stops being a claim
/// (src/features/budget/local/localBudgetApi.ts:1039-1048).
const claimDetailFields = {
  'reimbursed',
  'reimbursedDate',
  'claimFollowUpDate',
  'claimSettled',
};

/// Relational rules for a complete transaction as a local write leaves it.
///
/// They are checked when this device writes, not when a remote patch merges:
/// concurrent field-level edits can legitimately combine (for example a
/// reimbursement recorded while another device lowers the amount), and readers
/// cap such values instead (claims.ts:169-171).
List<ValidationError> validateSpendingWrite(Map<String, Object?> data) {
  final errors = <ValidationError>[];
  void error(String code, String field) =>
      errors.add(ValidationError('validation.$code', field));
  if (data['kind'] != 'expense') {
    for (final field in spendingDetailFields) {
      if (data[field] != null) error('not_allowed', field);
    }
    return List.unmodifiable(errors);
  }
  if (data['claimType'] == null) {
    for (final field in claimDetailFields) {
      if (data[field] != null) error('not_allowed', field);
    }
  }
  int? minor(String field) {
    try {
      return data[field] == null ? null : Money.fromJson(data[field]).minor;
    } catch (_) {
      return null;
    }
  }

  final amount = minor('amount');
  if (amount != null) {
    // Tax is included in the tax-inclusive amount (api/budget.ts:487-489).
    if ((minor('tax') ?? 0) > amount) error('exceeds_amount', 'tax');
    // "Reimbursed can't be more than you paid" (BudgetItemFormScreen.tsx:1019).
    if ((minor('reimbursed') ?? 0) > amount) {
      error('exceeds_amount', 'reimbursed');
    }
  }
  return List.unmodifiable(errors);
}

/// Registered account types (RN e112797 normalizeRegisteredDraftLocal.ts:8).
const registeredAccountTypes = ['tfsa', 'rrsp', 'fhsa', 'dpsp', 'rpp'];
