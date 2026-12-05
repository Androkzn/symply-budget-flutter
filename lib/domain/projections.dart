import 'money.dart';
import 'spending.dart';
import 'state.dart';
import 'validation.dart';

/// One balance implementation shared by the op-log core and scaffold adapter.
Money projectAccountBalance({
  required String accountId,
  required Money openingBalance,
  required Iterable<
    ({String kind, Money amount, String accountId, String? toAccountId})
  >
  entries,
}) {
  openingBalance.validate();
  var balance = openingBalance;
  for (final entry in entries) {
    if (entry.accountId == accountId) {
      balance = entry.kind == 'income'
          ? balance + entry.amount
          : balance - entry.amount;
    } else if (entry.kind == 'transfer' && entry.toAccountId == accountId) {
      balance += entry.amount;
    }
  }
  return balance;
}

Money accountBalance(BudgetView view, String accountId) {
  final account = view.accounts
      .where((a) => a.id == accountId && !a.deleted)
      .firstOrNull;
  if (account == null) throw ArgumentError('unknown account $accountId');
  return projectAccountBalance(
    accountId: accountId,
    openingBalance: account.openingBalance,
    entries: view.transactions
        .where((t) => !t.deleted)
        .map(
          (t) => (
            kind: t.kind,
            // A claim costs paid − reimbursed (AC-BUD-04, spending.dart).
            amount: t.netAmount,
            accountId: t.accountId,
            toAccountId: t.toAccountId,
          ),
        ),
  );
}

class CategoryLine {
  const CategoryLine({
    required this.categoryId,
    required this.groupId,
    required this.name,
    required this.budgeted,
    required this.spent,
  });
  final String categoryId, groupId, name;
  final Money budgeted, spent;
  Money get remaining => budgeted - spent;
  bool get overBudget => spent.minor > budgeted.minor;
}

class BudgetTotals {
  const BudgetTotals({
    required this.budgeted,
    required this.spent,
    required this.income,
  });
  final Money budgeted, spent, income;
  Money get remaining => budgeted - spent;
}

class MonthSummary {
  MonthSummary({
    required this.month,
    required this.currency,
    required Iterable<CategoryLine> categories,
    required this.totals,
    required this.transfers,
  }) : categories = List.unmodifiable(categories);
  final String month, currency;
  final List<CategoryLine> categories;
  final BudgetTotals totals;
  final Money transfers;
}

/// Shared transaction classification: transfers are informational, never actuals.
({Money spent, Money income, Money transfers}) projectActuals(
  Iterable<({String kind, Money amount})> entries,
  String currency,
) {
  var spent = Money(0, currency: currency);
  var income = Money(0, currency: currency);
  var transfers = Money(0, currency: currency);
  for (final entry in entries) {
    switch (entry.kind) {
      case 'expense':
        spent += entry.amount;
      case 'income':
        income += entry.amount;
      case 'transfer':
        transfers += entry.amount;
      default:
        throw ArgumentError('unknown transaction kind');
    }
  }
  return (spent: spent, income: income, transfers: transfers);
}

MonthSummary monthSummary(BudgetView view, String month) {
  if (!isMonth(month)) throw ArgumentError('invalid month $month');
  final zero = Money(0, currency: view.currency);
  final budgets = <String, Money>{};
  for (final budget in view.monthBudgets) {
    if (!budget.deleted && budget.month == month) {
      budgets[budget.categoryId!] = budget.amount;
    }
  }
  final transactions = view.transactions
      .where((t) => !t.deleted && t.date.startsWith('$month-'))
      .toList();
  final actuals = projectActuals(
    transactions.map((t) => (kind: t.kind, amount: t.netAmount)),
    view.currency,
  );
  final spent = <String, Money>{};
  for (final t in transactions.where((t) => t.kind == 'expense')) {
    spent[t.categoryId!] = (spent[t.categoryId!] ?? zero) + t.netAmount;
  }
  final groupOrder = {
    for (final g in view.categoryGroups.where((g) => !g.deleted)) g.id: g.order,
  };
  final categories =
      view.categories
          .where(
            (c) =>
                !c.deleted &&
                (!c.archived ||
                    budgets.containsKey(c.id) ||
                    spent.containsKey(c.id)),
          )
          .toList()
        ..sort((a, b) {
          final group = (groupOrder[a.groupId] ?? Money.maxMinor).compareTo(
            groupOrder[b.groupId] ?? Money.maxMinor,
          );
          if (group != 0) return group;
          final order = a.order.compareTo(b.order);
          if (order != 0) return order;
          final name = a.name.compareTo(b.name);
          return name != 0 ? name : a.id.compareTo(b.id);
        });
  var totalBudgeted = zero;
  var totalSpent = zero;
  final lines = <CategoryLine>[];
  for (final c in categories) {
    final line = CategoryLine(
      categoryId: c.id,
      groupId: c.groupId,
      name: c.name,
      budgeted: budgets[c.id] ?? zero,
      spent: spent[c.id] ?? zero,
    );
    lines.add(line);
    totalBudgeted += line.budgeted;
    totalSpent += line.spent;
  }
  return MonthSummary(
    month: month,
    currency: view.currency,
    categories: lines,
    totals: BudgetTotals(
      budgeted: totalBudgeted,
      spent: totalSpent,
      income: actuals.income,
    ),
    transfers: actuals.transfers,
  );
}
