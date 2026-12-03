import 'money.dart';

enum EntityKind {
  account,
  categoryGroup,
  category,
  monthBudget,
  transaction,
  settings,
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
  },
  EntityKind.settings: {
    'name': 'name',
    'currency': 'currency',
    'monthStartDay': 'startDay',
  },
};
const _optional = {'toAccountId', 'categoryId', 'payee', 'note'};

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
      if (!(kind == EntityKind.transaction && _optional.contains(field))) {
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
  }
  return List.unmodifiable(errors);
}
