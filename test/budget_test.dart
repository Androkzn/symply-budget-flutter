import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/domain/budget.dart';

void main() {
  const cad = Money(0);

  test('transfers preserve income and spending totals', () {
    final snapshot = calculateBudget(
      accountIds: ['checking', 'savings'],
      entries: [
        const LedgerEntry(
          id: 'salary',
          accountId: 'checking',
          amount: Money(1000_00),
          kind: EntryKind.income,
        ),
        const LedgerEntry(
          id: 'transfer',
          accountId: 'checking',
          amount: Money(100_00),
          kind: EntryKind.transfer,
          transferAccountId: 'savings',
        ),
        const LedgerEntry(
          id: 'groceries',
          accountId: 'checking',
          amount: Money(25_00),
          kind: EntryKind.expense,
        ),
      ],
    );

    expect(snapshot.account('checking').balance, const Money(875_00));
    expect(snapshot.account('savings').balance, const Money(100_00));
    expect(snapshot.income, const Money(1000_00));
    expect(snapshot.spending, const Money(25_00));
  });

  test('rejects currency mixing', () {
    expect(
      () => calculateBudget(
        accountIds: ['checking'],
        entries: [
          const LedgerEntry(
            id: 'usd',
            accountId: 'checking',
            amount: Money(1, currency: 'USD'),
            kind: EntryKind.income,
          ),
        ],
      ),
      throwsArgumentError,
    );
    expect(cad.currency, 'CAD');
  });

  test('rejects transfers without a valid destination', () {
    expect(
      () => calculateBudget(
        accountIds: ['checking'],
        entries: [
          const LedgerEntry(
            id: 'bad-transfer',
            accountId: 'checking',
            amount: Money(100),
            kind: EntryKind.transfer,
          ),
        ],
      ),
      throwsArgumentError,
    );
  });
}
