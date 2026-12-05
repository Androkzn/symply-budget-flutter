// AC-BUD-01 / AC-BUD-02 (SB-BUD-1, SB-BUD-2, SB-BUD-3, SB-DASH-1): the domain
// mirror of the Android offline budget journey
// (integration_test/android_offline_budget_test.dart). Every step goes through
// BudgetController (the app's only write path) with an offline persist, and
// every projection is checked twice: from the controller's view and from a
// fresh fold of the operations in the persisted snapshot.
import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/domain/budget_controller.dart';

String _id(int value) =>
    '00000000-0000-4000-8000-${value.toRadixString(16).padLeft(12, '0')}';

final _device = _id(1), _member = _id(2);
const _month = '2026-12';

class _Offline {
  _Offline() {
    final settings = BudgetOp(
      opId: _id(3),
      hlc: HlcClock(_device, wallMs: 1764547200000).stamp,
      deviceId: _device,
      memberId: _member,
      entity: EntityKind.settings,
      entityId: 'settings',
      action: OpAction.upsert,
      fields: {'name': 'Journey', 'currency': 'CAD', 'monthStartDay': 1},
    );
    persisted = {
      'ledger': BudgetState.fold([settings]).toJson(),
    };
    controller = BudgetController(
      state: BudgetState.fold([settings]),
      deviceId: _device,
      memberId: _member,
      // No network: the only side effect of an edit is the local snapshot.
      persist: (snapshot) async => persisted = snapshot,
      now: () => DateTime.utc(2026, 12, 5, 12, _tick++),
      nextId: () => _id(_next++),
    );
  }

  var _next = 100;
  var _tick = 0;
  late Map<String, Object?> persisted;
  late final BudgetController controller;

  /// Projection rebuilt only from the persisted operation log.
  BudgetState get stored => BudgetState.fold(
    BudgetState.fromJson(Map<String, Object?>.from(persisted['ledger']! as Map))
        .operations,
  );
}

typedef _Values = ({
  int spent,
  int income,
  int budgeted,
  int remaining,
  int categorySpent,
  int chequing,
  int savings,
  int transfers,
  int live,
});

_Values _values(BudgetView view, String chequing, String savings) {
  final summary = monthSummary(view, _month);
  return (
    spent: summary.totals.spent.minor,
    income: summary.totals.income.minor,
    budgeted: summary.totals.budgeted.minor,
    remaining: summary.totals.remaining.minor,
    categorySpent: summary.categories.single.spent.minor,
    chequing: accountBalance(view, chequing).minor,
    savings: accountBalance(view, savings).minor,
    transfers: summary.transfers.minor,
    live: view.transactions.length,
  );
}

/// The controller's projection and the persisted log's fold agree exactly.
_Values _check(_Offline o, String chequing, String savings) {
  final stored = o.stored;
  expect(
    stored.fingerprint,
    BudgetState.fold(o.controller.operations).fingerprint,
  );
  expect(
    canonicalJson([for (final e in stored.view.entities) e.toJson()]),
    canonicalJson([for (final e in o.controller.view.entities) e.toJson()]),
  );
  final live = _values(o.controller.view, chequing, savings);
  expect(_values(stored.view, chequing, savings), live);
  expect(o.controller.view.invalid, isEmpty);
  return live;
}

void main() {
  test('AC-BUD-01/02 offline create/edit/delete expense and income, then a '
      '100.00 transfer, all projected from one persisted operation log', () async {
    final o = _Offline();
    addTearDown(o.controller.dispose);
    final c = o.controller;
    await c.addAccount('Chequing', Money.parse('1000.00', 'CAD'));
    await c.addAccount('Savings', Money.parse('0.00', 'CAD'), type: 'savings');
    final chequing = c.view.accounts.firstWhere((a) => a.name == 'Chequing').id;
    final savings = c.view.accounts.firstWhere((a) => a.name == 'Savings').id;
    final group = c.newId(), category = c.newId();
    await c.edit(
      entity: EntityKind.categoryGroup,
      id: group,
      fields: {'name': 'Everyday', 'order': 0},
    );
    await c.edit(
      entity: EntityKind.category,
      id: category,
      fields: {
        'name': 'Groceries',
        'groupId': group,
        'order': 0,
        'archived': false,
      },
    );

    // Step 1: create an expense and an income.
    await c.addTransaction(
      kind: 'expense',
      amount: Money.parse('25.00', 'CAD'),
      accountId: chequing,
      date: '$_month-01',
      categoryId: category,
      payee: 'Grocer',
    );
    final expense = c.view.transactions.single.id;
    await c.addTransaction(
      kind: 'income',
      amount: Money.parse('200.00', 'CAD'),
      accountId: chequing,
      date: '$_month-01',
      categoryId: category,
      payee: 'Payroll',
    );
    final income = c.view.transactions.firstWhere((t) => t.id != expense).id;
    expect(_check(o, chequing, savings), (
      spent: 2500,
      income: 20000,
      budgeted: 0,
      remaining: -2500,
      categorySpent: 2500,
      chequing: 117500,
      savings: 0,
      transfers: 0,
      live: 2,
    ));

    // Step 2: edit both (full-field edits, as the editor sends), delete income.
    Future<void> amend(String id, String kind, String amount, String payee) =>
        c.edit(
          entity: EntityKind.transaction,
          id: id,
          fields: {
            'kind': kind,
            'amount': Money.parse(amount, 'CAD').toJson(),
            'accountId': chequing,
            'date': '$_month-01',
            'categoryId': category,
            'toAccountId': null,
            'payee': payee,
            'note': null,
          },
        );
    await amend(expense, 'expense', '40.00', 'Grocer');
    expect(_check(o, chequing, savings).spent, 4000);
    expect(_check(o, chequing, savings).chequing, 116000);
    await amend(income, 'income', '150.00', 'Payroll');
    expect(_check(o, chequing, savings), (
      spent: 4000,
      income: 15000,
      budgeted: 0,
      remaining: -4000,
      categorySpent: 4000,
      chequing: 111000,
      savings: 0,
      transfers: 0,
      live: 2,
    ));
    await c.edit(entity: EntityKind.transaction, id: income, delete: true);
    final beforeTransfer = _check(o, chequing, savings);
    expect(beforeTransfer, (
      spent: 4000,
      income: 0,
      budgeted: 0,
      remaining: -4000,
      categorySpent: 4000,
      chequing: 96000,
      savings: 0,
      transfers: 0,
      live: 1,
    ));

    // Step 3: a 100.00 transfer moves exactly 100.00 between the balances and
    // leaves spending, income, remaining and category progress unchanged.
    await c.addTransaction(
      kind: 'transfer',
      amount: Money.parse('100.00', 'CAD'),
      accountId: chequing,
      toAccountId: savings,
      date: '$_month-01',
    );
    final after = _check(o, chequing, savings);
    expect(after.chequing - beforeTransfer.chequing, -10000);
    expect(after.savings - beforeTransfer.savings, 10000);
    expect(
      after.chequing + after.savings,
      beforeTransfer.chequing + beforeTransfer.savings,
    );
    expect(
      (after.spent, after.income, after.remaining, after.categorySpent),
      (
        beforeTransfer.spent,
        beforeTransfer.income,
        beforeTransfer.remaining,
        beforeTransfer.categorySpent,
      ),
    );
    expect(after.transfers, 10000);

    // Step 4: a cold restart is a fold of the persisted log alone.
    final restarted = BudgetController(
      state: BudgetState.fromJson(
        Map<String, Object?>.from(o.persisted['ledger']! as Map),
      ),
      deviceId: _device,
      memberId: _member,
      persist: (_) async {},
    );
    addTearDown(restarted.dispose);
    expect(_values(restarted.view, chequing, savings), after);
    // The log is stored in canonical order; causal order is the HLC order.
    List<OpAction> actions(String id) => [
      for (final op
          in restarted.operations.where((op) => op.entityId == id).toList()
            ..sort((a, b) => a.hlc.compareTo(b.hlc)))
        op.action,
    ];
    expect(actions(expense), [OpAction.upsert, OpAction.upsert]);
    expect(actions(income), [
      OpAction.upsert,
      OpAction.upsert,
      OpAction.delete,
    ]);
    // settings + 2 accounts + group/category + expense 2 + income 3 + transfer.
    expect(restarted.operations, hasLength(1 + 2 + 2 + 2 + 3 + 1));
  });

  test('income edit alone moves income and balance, never spending', () async {
    final o = _Offline();
    addTearDown(o.controller.dispose);
    final c = o.controller;
    await c.addAccount('Chequing', Money.parse('10.00', 'CAD'));
    await c.addAccount('Savings', Money.parse('0.00', 'CAD'), type: 'savings');
    final chequing = c.view.accounts.firstWhere((a) => a.name == 'Chequing').id;
    final savings = c.view.accounts.firstWhere((a) => a.name == 'Savings').id;
    final group = c.newId(), category = c.newId();
    await c.edit(
      entity: EntityKind.categoryGroup,
      id: group,
      fields: {'name': 'Everyday', 'order': 0},
    );
    await c.edit(
      entity: EntityKind.category,
      id: category,
      fields: {'name': 'Pay', 'groupId': group, 'order': 0, 'archived': false},
    );
    await c.addTransaction(
      kind: 'income',
      amount: Money.parse('0.01', 'CAD'),
      accountId: savings,
      date: '$_month-15',
      categoryId: category,
    );
    final income = c.view.transactions.single.id;
    await c.edit(
      entity: EntityKind.transaction,
      id: income,
      fields: {'amount': Money.parse('99.99', 'CAD').toJson()},
    );
    final values = _check(o, chequing, savings);
    expect(values.income, 9999);
    expect(values.spent, 0);
    expect(values.categorySpent, 0);
    expect(values.savings, 9999);
    expect(values.chequing, 1000);
  });
}
