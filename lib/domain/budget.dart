import 'money.dart';
import 'projections.dart';

export 'money.dart';
export 'operations.dart';
export 'projections.dart';
export 'state.dart';
export 'validation.dart';

// Compatibility adapter for existing callers. All balance/actual arithmetic is
// delegated to the same projections as the operation-log domain.
enum EntryKind { income, expense, transfer }

class LedgerEntry {
  const LedgerEntry({
    required this.id,
    required this.accountId,
    required this.amount,
    required this.kind,
    this.transferAccountId,
  });
  final String id, accountId;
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
  final Money income, spending;
  AccountBalance account(String id) =>
      accounts.firstWhere((a) => a.accountId == id);
}

BudgetSnapshot calculateBudget({
  required List<String> accountIds,
  required List<LedgerEntry> entries,
  String currency = 'CAD',
}) {
  final zero = Money(0, currency: currency)..validate();
  final unique = <String, LedgerEntry>{};
  for (final entry in entries) {
    entry.amount.validate();
    if (entry.amount.currency != currency ||
        entry.amount.minor <= 0 ||
        !accountIds.contains(entry.accountId)) {
      throw ArgumentError('invalid entry ${entry.id}');
    }
    if (entry.isTransfer &&
        (entry.transferAccountId == entry.accountId ||
            !accountIds.contains(entry.transferAccountId))) {
      throw ArgumentError('invalid transfer ${entry.id}');
    }
    final previous = unique[entry.id];
    if (previous != null &&
        (previous.accountId != entry.accountId ||
            previous.amount != entry.amount ||
            previous.kind != entry.kind ||
            previous.transferAccountId != entry.transferAccountId)) {
      throw ArgumentError('conflicting entry id ${entry.id}');
    }
    unique[entry.id] = entry;
  }
  final actuals = projectActuals(
    unique.values.map((e) => (kind: e.kind.name, amount: e.amount)),
    currency,
  );
  return BudgetSnapshot(
    accounts: [
      for (final id in accountIds)
        AccountBalance(
          accountId: id,
          balance: projectAccountBalance(
            accountId: id,
            openingBalance: zero,
            entries: unique.values.map(
              (e) => (
                kind: e.kind.name,
                amount: e.amount,
                accountId: e.accountId,
                toAccountId: e.transferAccountId,
              ),
            ),
          ),
        ),
    ],
    income: actuals.income,
    spending: actuals.spent,
  );
}
