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

bool isEntityId(EntityKind kind, String id) {
  if (kind == EntityKind.settings) return id == 'settings';
  if (kind != EntityKind.monthBudget) return isUuid(id);
  final parts = id.split(':');
  return parts.length == 2 && isUuid(parts[0]) && isMonth(parts[1]);
}

// Values describe field rules; optional fields alone may be cleared with null.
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
  EntityKind.settings: {
    'name': 'name',
    'currency': 'currency',
    'monthStartDay': 'startDay',
  },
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
