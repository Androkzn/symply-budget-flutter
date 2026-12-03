/// Money is represented as integer minor units to avoid floating point drift.
class Money {
  const Money(this.minorUnits, {this.currency = 'CAD'});

  final int minorUnits;
  final String currency;

  Money operator +(Money other) {
    _checkCurrency(other);
    return Money(minorUnits + other.minorUnits, currency: currency);
  }

  Money operator -(Money other) {
    _checkCurrency(other);
    return Money(minorUnits - other.minorUnits, currency: currency);
  }

  Money get absolute => Money(minorUnits.abs(), currency: currency);

  void _checkCurrency(Money other) {
    if (currency != other.currency) {
      throw ArgumentError('Cannot combine $currency and ${other.currency}.');
    }
  }

  @override
  bool operator ==(Object other) =>
      other is Money &&
      other.minorUnits == minorUnits &&
      other.currency == currency;

  @override
  int get hashCode => Object.hash(minorUnits, currency);

  @override
  String toString() => '$currency $minorUnits';
}

enum EntryKind { income, expense, transfer }

class LedgerEntry {
  const LedgerEntry({
    required this.id,
    required this.accountId,
    required this.amount,
    required this.kind,
    this.transferAccountId,
  });

  final String id;
  final String accountId;
  final Money amount;
  final EntryKind kind;
  final String? transferAccountId;

  bool get isTransfer => kind == EntryKind.transfer;
}

class AccountBalance {
  const AccountBalance({required this.accountId, required this.balance});

  final String accountId;
  final Money balance;
}

class BudgetSnapshot {
  const BudgetSnapshot({
    required this.accounts,
    required this.income,
    required this.spending,
  });

  final List<AccountBalance> accounts;
  final Money income;
  final Money spending;

  AccountBalance account(String id) =>
      accounts.firstWhere((item) => item.accountId == id);
}

BudgetSnapshot calculateBudget({
  required List<String> accountIds,
  required List<LedgerEntry> entries,
  String currency = 'CAD',
}) {
  final balances = {
    for (final id in accountIds) id: Money(0, currency: currency),
  };
  var income = Money(0, currency: currency);
  var spending = Money(0, currency: currency);

  for (final entry in entries) {
    if (entry.amount.currency != currency) {
      throw ArgumentError(
        'Entry ${entry.id} uses ${entry.amount.currency}, expected $currency.',
      );
    }
    if (!balances.containsKey(entry.accountId)) {
      throw ArgumentError('Unknown account ${entry.accountId}.');
    }

    switch (entry.kind) {
      case EntryKind.income:
        balances[entry.accountId] = balances[entry.accountId]! + entry.amount;
        income += entry.amount;
      case EntryKind.expense:
        balances[entry.accountId] = balances[entry.accountId]! - entry.amount;
        spending += entry.amount.absolute;
      case EntryKind.transfer:
        final destination = entry.transferAccountId;
        if (destination == null || !balances.containsKey(destination)) {
          throw ArgumentError(
            'Transfer ${entry.id} has an unknown destination.',
          );
        }
        balances[entry.accountId] = balances[entry.accountId]! - entry.amount;
        balances[destination] = balances[destination]! + entry.amount;
    }
  }

  return BudgetSnapshot(
    accounts: [
      for (final id in accountIds)
        AccountBalance(accountId: id, balance: balances[id]!),
    ],
    income: income,
    spending: spending,
  );
}
