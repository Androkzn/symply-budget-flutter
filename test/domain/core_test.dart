import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/domain/budget.dart';

String uuid(int value) =>
    '00000000-0000-4000-8000-${value.toRadixString(16).padLeft(12, '0')}';
final device = uuid(1), member = uuid(2);
final account = uuid(3),
    target = uuid(4),
    categoryGroup = uuid(5),
    category = uuid(6);

class Fixture {
  var next = 100;
  var clock = HlcClock(device);
  final ops = <BudgetOp>[];
  BudgetOp put(
    EntityKind kind,
    String id,
    Map<String, Object?> fields, {
    OpAction action = OpAction.upsert,
    String? by,
  }) {
    clock = clock.send(1700000000000);
    final op = BudgetOp(
      opId: uuid(next++),
      hlc: clock.stamp,
      deviceId: device,
      memberId: by ?? member,
      entity: kind,
      entityId: id,
      action: action,
      fields: action == OpAction.delete ? null : fields,
    );
    ops.add(op);
    return op;
  }

  void remove(EntityKind kind, String id) =>
      put(kind, id, {}, action: OpAction.delete);
  void transaction(
    String id,
    String kind,
    int minor, {
    String date = '2026-11-02',
    String? source,
    String? destination,
    String? categoryId,
  }) {
    put(EntityKind.transaction, id, {
      'kind': kind,
      'amount': Money(minor),
      'date': date,
      'accountId': source ?? account,
      if (kind == 'transfer')
        'toAccountId': destination ?? target
      else
        'categoryId': categoryId ?? category,
    });
  }

  BudgetState get state => BudgetState.fold(ops);
  BudgetView get view => state.view;
  void household() {
    put(EntityKind.settings, 'settings', {
      'name': 'Home',
      'currency': 'CAD',
      'monthStartDay': 1,
    });
    for (final id in [account, target]) {
      put(EntityKind.account, id, {
        'name': id == account ? 'Chequing' : 'Savings',
        'type': id == account ? 'chequing' : 'savings',
        'openingBalance': Money(id == account ? 100000 : 50000),
        'archived': false,
      });
    }
    put(EntityKind.categoryGroup, categoryGroup, {
      'name': 'Everyday',
      'order': 0,
    });
    put(EntityKind.category, category, {
      'name': 'Food',
      'groupId': categoryGroup,
      'order': 0,
      'archived': false,
    });
    put(EntityKind.monthBudget, monthBudgetId(category, '2026-11'), {
      'amount': Money(40000),
    });
  }
}

void main() {
  group('money / AC-BUD-03 / TR-MONEY', () {
    test('exact parsing, grouping and currency exponents', () {
      expect(Money.parse('1,234.56', 'CAD'), Money(123456));
      expect(
        Money.parse('-1.234,5', 'EUR', decimalSeparator: ','),
        Money(-123450, currency: 'EUR'),
      );
      expect(
        Money.parse('1\u202f234,56', 'CAD', decimalSeparator: ','),
        Money(123456),
      );
      expect(Money.parse('12', 'JPY').toDecimalString(), '12');
      expect(Money.parse('-0.01', 'CAD').toDecimalString(), '-0.01');
      expect(Money.parse('90071992547409.91', 'CAD').minor, Money.maxMinor);
    });
    for (final input in [
      '12.345',
      '1e3',
      '.50',
      '50.',
      '1,23.45',
      '\$12',
      '',
    ]) {
      test(
        'rejects invalid input $input',
        () => expect(() => Money.parse(input, 'CAD'), throwsFormatException),
      );
    }
    test('half-even handles positive and negative ties', () {
      for (final (input, expected) in [
        (10, 2),
        (14, 4),
        (-10, -2),
        (-14, -4),
        (11, 3),
      ]) {
        expect(Money(input).divideHalfEven(4).minor, expected);
      }
      expect(() => Money(10).divideHalfEven(0), throwsArgumentError);
    });
    test('checked overflow and currency boundaries', () {
      expect(() => Money(Money.maxMinor) + Money(1), throwsRangeError);
      expect(() => Money(-Money.maxMinor) - Money(1), throwsRangeError);
      expect(() => Money.parse('90071992547409.92', 'CAD'), throwsRangeError);
      expect(() => Money(1) + Money(1, currency: 'USD'), throwsArgumentError);
      expect(
        () => Money.fromJson({'minor': 1.5, 'currency': 'CAD'}),
        throwsArgumentError,
      );
      expect(() => Money(1, currency: 'NOPE').validate(), throwsArgumentError);
    });
    test('1000 seeded exact arithmetic results agree with BigInt', () {
      final random = Random(17);
      var actual = Money(0);
      var expected = BigInt.zero;
      for (var i = 0; i < 1000; i++) {
        final amount = random.nextInt(500000) - 250000;
        actual += Money(amount);
        expected += BigInt.from(amount);
        expect(actual.minor, expected.toInt());
        expect(Money.parse(actual.toDecimalString(), 'CAD'), actual);
      }
    });
  });

  group('projections / AC-BUD-01,02', () {
    test(
      '100.00 transfer moves opposite balances without changing actuals',
      () {
        final f = Fixture()..household();
        f.transaction(uuid(20), 'expense', 2500);
        f.transaction(uuid(21), 'income', 300000);
        final before = monthSummary(f.view, '2026-11');
        final a = accountBalance(f.view, account),
            b = accountBalance(f.view, target);
        f.transaction(uuid(22), 'transfer', 10000);
        final after = monthSummary(f.view, '2026-11');
        expect(accountBalance(f.view, account), a - Money(10000));
        expect(accountBalance(f.view, target), b + Money(10000));
        expect(after.totals.spent, before.totals.spent);
        expect(after.totals.income, before.totals.income);
        expect(after.totals.remaining, before.totals.remaining);
        expect(after.transfers, Money(10000));
      },
    );
    test('edits and deletes affect balances and summary from one log', () {
      final f = Fixture()..household();
      final expense = uuid(20), income = uuid(21);
      f.transaction(expense, 'expense', 2500);
      f.transaction(income, 'income', 300000);
      f.put(EntityKind.transaction, expense, {
        'amount': Money(45000),
      }, by: uuid(30));
      var summary = monthSummary(f.view, '2026-11');
      expect(summary.totals.spent, Money(45000));
      expect(summary.totals.remaining, Money(-5000));
      expect(summary.categories.single.overBudget, isTrue);
      final record = f.view.transactions.firstWhere((t) => t.id == expense);
      expect(record.createdBy, member);
      expect(record.updatedBy, uuid(30));
      f.remove(EntityKind.transaction, expense);
      f.remove(EntityKind.transaction, income);
      summary = monthSummary(f.view, '2026-11');
      expect(summary.totals.spent, Money(0));
      expect(summary.totals.income, Money(0));
      expect(accountBalance(f.view, account), Money(100000));
    });
    test(
      'calendar boundaries, account scoping and archived category rules',
      () {
        final f = Fixture()..household();
        f.transaction(uuid(20), 'expense', 100, date: '2026-10-31');
        f.transaction(
          uuid(21),
          'expense',
          200,
          date: '2026-11-30',
          source: target,
        );
        f.transaction(uuid(22), 'expense', 300, date: '2026-12-01');
        expect(monthSummary(f.view, '2026-11').totals.spent, Money(200));
        expect(accountBalance(f.view, account), Money(99600));
        expect(accountBalance(f.view, target), Money(49800));
        f.put(EntityKind.category, category, {'archived': true});
        expect(monthSummary(f.view, '2026-11').categories, hasLength(1));
        expect(monthSummary(f.view, '2027-01').categories, isEmpty);
        expect(() => monthSummary(f.view, '2026-13'), throwsArgumentError);
        expect(() => accountBalance(f.view, uuid(99)), throwsArgumentError);
      },
    );
    test('1000 mixed seeded transactions conserve household balance', () {
      final f = Fixture()..household();
      final random = Random(99);
      var spent = BigInt.zero, income = BigInt.zero;
      for (var i = 0; i < 1000; i++) {
        final minor = random.nextInt(250000) + 1;
        final kind = ['expense', 'income', 'transfer'][random.nextInt(3)];
        f.transaction(uuid(10000 + i), kind, minor);
        if (kind == 'expense') spent += BigInt.from(minor);
        if (kind == 'income') income += BigInt.from(minor);
      }
      final view = f.view;
      final summary = monthSummary(view, '2026-11');
      expect(summary.totals.spent.minor, spent.toInt());
      expect(summary.totals.income.minor, income.toInt());
      expect(
        (accountBalance(view, account) + accountBalance(view, target)).minor,
        (BigInt.from(150000) + income - spent).toInt(),
      );
    });
  });

  group('merge, idempotency and serialization / TR-OP-1', () {
    test('per-field edits, absorbing tombstones and permutations converge', () {
      final f = Fixture()..household();
      f.put(EntityKind.account, account, {'name': 'Renamed'});
      f.put(EntityKind.account, account, {'archived': true});
      f.remove(EntityKind.account, account);
      expect(f.view.accounts.any((a) => a.id == account), isFalse);
      // Stamped after the delete: RN projection.ts:28-32 / :1070-1084 keep the
      // delete, so the record never comes back.
      f.put(EntityKind.account, account, {'name': 'Revived'});
      final expected = f.state.fingerprint;
      final rng = Random(17);
      for (var i = 0; i < 40; i++) {
        final shuffled = [...f.ops, ...f.ops]..shuffle(rng);
        final state = BudgetState.fold(shuffled);
        expect(state.fingerprint, expected);
        expect(state.view.accounts.any((a) => a.id == account), isFalse);
        expect(state.view.isTombstoned(EntityKind.account, account), isTrue);
        final a = state
            .materialize(includeDeleted: true)
            .accounts
            .firstWhere((a) => a.id == account);
        expect(a.deleted, isTrue);
      }
    });
    test('delete wins over a concurrent edit stamped later, both arrival '
        'orders (delete-vs-concurrent-edit-divergence)', () {
      final f = Fixture()..household();
      f.transaction(uuid(20), 'expense', 200);
      final base = f.state;
      // Device A deletes; device B, whose clock runs ahead, edits concurrently.
      final delete = deleteEntityOp(
        clock: HlcClock(device),
        opId: uuid(500),
        memberId: member,
        nowMs: 1700000000100,
        entity: EntityKind.transaction,
        entityId: uuid(20),
      ).op;
      final edit = BudgetOp(
        opId: uuid(501),
        hlc: HlcClock(uuid(9)).send(1700000009999).stamp,
        deviceId: uuid(9),
        memberId: uuid(8),
        entity: EntityKind.transaction,
        entityId: uuid(20),
        action: OpAction.upsert,
        fields: {'amount': Money(300)},
      );
      expect(edit.hlc.compareTo(delete.hlc), greaterThan(0));
      final deleteFirst = base.apply(delete).apply(edit);
      final editFirst = base.apply(edit).apply(delete);
      expect(deleteFirst.fingerprint, editFirst.fingerprint);
      // Idempotent: re-delivery of either op changes nothing.
      expect(deleteFirst.apply(edit).fingerprint, deleteFirst.fingerprint);
      expect(editFirst.apply(delete).fingerprint, editFirst.fingerprint);
      for (final state in [deleteFirst, editFirst]) {
        expect(state.view.transactions, isEmpty);
        expect(monthSummary(state.view, '2026-11').totals.spent, Money(0));
        final t = state.materialize(includeDeleted: true).transactions.single;
        expect(t.deleted, isTrue);
        // The tombstone is the last effective write, not the absorbed edit.
        expect(t.updatedBy, member);
      }
    });
    test('JSON roundtrip preserves history, metadata and future merge', () {
      final f = Fixture()..household();
      f.transaction(uuid(20), 'expense', 200);
      f.remove(EntityKind.transaction, uuid(20));
      final original = f.state;
      final restored = BudgetState.fromJson(
        jsonDecode(jsonEncode(original.toJson())) as Map<String, dynamic>,
      );
      expect(restored.fingerprint, original.fingerprint);
      expect(
        restored.materialize(includeDeleted: true).transactions.single.deleted,
        isTrue,
      );
      final edit = f.put(EntityKind.transaction, uuid(20), {
        'amount': Money(300),
      });
      expect(restored.apply(edit).fingerprint, f.state.fingerprint);
      // The later edit is absorbed by the tombstone (RN projection.ts:1070).
      expect(restored.apply(edit).view.transactions, isEmpty);
      expect(
        monthSummary(restored.apply(edit).view, '2026-11').totals.spent,
        Money(0),
      );
      expect(original.view.transactions, isEmpty);
    });
    test(
      'invalid partial records are reported until missing fields arrive',
      () {
        final f = Fixture();
        f.put(EntityKind.transaction, uuid(20), {'amount': Money(100)});
        expect(f.view.transactions, isEmpty);
        expect(f.view.invalid.single.id, uuid(20));
        f.transaction(uuid(20), 'expense', 200);
        expect(f.view.invalid, isEmpty);
        expect(f.view.transactions.single.amount, Money(200));
      },
    );
    test('household currency mismatch is excluded and reported', () {
      final f = Fixture()..household();
      f.put(EntityKind.account, account, {
        'openingBalance': Money(10, currency: 'USD'),
      });
      expect(f.view.accounts.any((a) => a.id == account), isFalse);
      expect(
        f.view.invalid.single.errors.single.code,
        'validation.currency_mismatch',
      );
    });
    test('optional null clearing and changed-kind cross-validation', () {
      final f = Fixture()..household();
      f.transaction(uuid(20), 'expense', 100);
      f.put(EntityKind.transaction, uuid(20), {'note': 'Coffee'});
      f.put(EntityKind.transaction, uuid(20), {
        'kind': 'transfer',
        'toAccountId': target,
      });
      expect(f.view.invalid.single.id, uuid(20));
      f.put(EntityKind.transaction, uuid(20), {
        'categoryId': null,
        'note': null,
      });
      expect(f.view.invalid, isEmpty);
      expect(f.view.transactions.single.fields.containsKey('note'), isFalse);
      expect(monthSummary(f.view, '2026-11').totals.spent, Money(0));
    });
    test('same stamp/value conflicts use canonical value ordering', () {
      final f = Fixture()..household();
      final op = f.put(EntityKind.account, account, {'name': 'Alpha'});
      final other = BudgetOp(
        opId: op.opId,
        hlc: op.hlc,
        deviceId: device,
        memberId: member,
        entity: op.entity,
        entityId: account,
        action: OpAction.upsert,
        fields: {'name': 'Zulu'},
      );
      final a = BudgetState.fold([...f.ops, other]);
      final b = BudgetState.fold([other, ...f.ops.reversed]);
      expect(a.fingerprint, b.fingerprint);
      expect(a.view.accounts.firstWhere((a) => a.id == account).name, 'Zulu');
    });
    test(
      'untrusted op/state input fails and fields are defensively copied',
      () {
        final f = Fixture();
        final nested = <String, Object?>{'minor': 100, 'currency': 'CAD'};
        final fields = <String, Object?>{'amount': nested};
        final op = f.put(EntityKind.transaction, uuid(20), fields);
        nested['minor'] = 999;
        fields['amount'] = Money(999);
        expect(Money.fromJson(op.fields!['amount']), Money(100));
        expect(
          () => BudgetOp.fromJson({...op.toJson(), 'unexpected': true}),
          throwsFormatException,
        );
        expect(
          () => BudgetOp.fromJson({...op.toJson(), 'opId': 'bad'}),
          throwsA(isA<DomainException>()),
        );
        expect(
          () => BudgetOp.fromJson({...op.toJson(), 'deviceId': uuid(50)}),
          throwsA(isA<DomainException>()),
        );
        expect(
          () => BudgetState.fromJson({'schemaVersion': 2, 'ops': []}),
          throwsFormatException,
        );
        // A ledger written by a newer build (op with a field this build does
        // not know) is rejected whole, never loaded with the field dropped.
        final future = {
          'schemaVersion': 1,
          'ops': [
            {
              ...op.toJson(),
              'fields': {...?op.fields, 'futureField': 1},
            },
          ],
        };
        expect(
          () => BudgetState.fromJson(future),
          throwsA(isA<DomainException>()),
        );
        expect(
          () => BudgetState.fromJson({
            'schemaVersion': 1,
            'ops': [
              {...op.toJson(), 'futureEnvelope': 1},
            ],
          }),
          throwsFormatException,
        );
      },
    );
  });

  test(
    'two devices merge concurrent independent fields and a conflicting field',
    () {
      final f = Fixture()..household();
      final a = BudgetOp(
        opId: uuid(500),
        hlc: HlcClock(device, wallMs: 1700000000010).stamp,
        deviceId: device,
        memberId: member,
        entity: EntityKind.account,
        entityId: account,
        action: OpAction.upsert,
        fields: {'name': 'Device A', 'archived': true},
      );
      final otherDevice = uuid(51);
      final b = BudgetOp(
        opId: uuid(501),
        hlc: HlcClock(otherDevice, wallMs: 1700000000010).stamp,
        deviceId: otherDevice,
        memberId: uuid(52),
        entity: EntityKind.account,
        entityId: account,
        action: OpAction.upsert,
        fields: {'name': 'Device B', 'type': 'cash'},
      );
      final left = f.state.apply(a).apply(b);
      final right = f.state.apply(b).apply(a).apply(a);
      expect(left.fingerprint, right.fingerprint);
      final merged = left.view.accounts.firstWhere((a) => a.id == account);
      expect(merged.name, 'Device B');
      expect(merged.archived, isTrue);
      expect(merged.type, 'cash');
      expect(merged.updatedBy, uuid(52));
    },
  );

  test('scaffold adapter deduplicates IDs and shares checked projections', () {
    const entry = LedgerEntry(
      id: 'repeat',
      accountId: 'cash',
      amount: Money(100),
      kind: EntryKind.expense,
    );
    expect(
      calculateBudget(accountIds: ['cash'], entries: [entry, entry]).spending,
      Money(100),
    );
    expect(
      () => calculateBudget(
        accountIds: ['cash'],
        entries: [
          entry,
          const LedgerEntry(
            id: 'repeat',
            accountId: 'cash',
            amount: Money(200),
            kind: EntryKind.expense,
          ),
        ],
      ),
      throwsArgumentError,
    );
    expect(
      () => calculateBudget(
        accountIds: ['cash'],
        entries: [
          const LedgerEntry(
            id: 'negative',
            accountId: 'cash',
            amount: Money(-1),
            kind: EntryKind.expense,
          ),
        ],
      ),
      throwsArgumentError,
    );
  });

  group('validation and deterministic operation builders', () {
    test('transaction invariants and date validation', () {
      final base = <String, Object?>{
        'kind': 'expense',
        'amount': Money(1),
        'accountId': account,
        'categoryId': category,
        'date': '2028-02-29',
      };
      expect(validateEntityData(EntityKind.transaction, base), isEmpty);
      for (final patch in [
        {'amount': Money(0)},
        {'amount': Money(-1)},
        {'categoryId': null},
        {'date': '2026-02-29'},
        {'toAccountId': target},
        {'amount': Money(1, currency: 'USD')},
        {'bogus': 1},
      ]) {
        expect(
          validateEntityData(EntityKind.transaction, {
            ...base,
            ...patch,
          }, currency: 'CAD'),
          isNotEmpty,
        );
      }
      expect(
        validateEntityData(EntityKind.transaction, {
          ...base,
          'kind': 'transfer',
          'categoryId': null,
          'toAccountId': account,
        }).map((e) => e.code),
        contains('validation.same_account'),
      );
      expect(isIsoDate('2026-11-31'), isFalse);
      expect(isIsoDate('2028-02-29'), isTrue);
    });
    test('builders inject IDs/time and budgets derive identity', () {
      var id = 100;
      final result = createEntityOp(
        clock: HlcClock(device),
        nowMs: 1700000000000,
        memberId: member,
        newId: () => uuid(id++),
        entity: EntityKind.monthBudget,
        data: {
          'categoryId': category,
          'month': '2026-11',
          'amount': Money(100),
        },
        currency: 'CAD',
      );
      expect(result.op.entityId, '$category:2026-11');
      expect(result.op.fields!.keys, ['amount']);
      expect(result.op.hlc, result.clock.stamp);
      expect(
        () => updateEntityOp(
          clock: result.clock,
          nowMs: 1700000000000,
          memberId: member,
          opId: uuid(200),
          entity: EntityKind.monthBudget,
          entityId: result.op.entityId,
          fields: {'amount': Money(-1)},
        ),
        throwsA(isA<DomainException>()),
      );
      final deleted = deleteEntityOp(
        clock: result.clock,
        nowMs: 1700000000000,
        memberId: member,
        opId: uuid(201),
        entity: EntityKind.monthBudget,
        entityId: result.op.entityId,
      );
      expect(deleted.op.fields, isNull);
      expect(deleted.op.hlc.compareTo(result.op.hlc), greaterThan(0));
    });
    test('HLC monotonicity, carry and skew guard', () {
      final clock = HlcClock(device, wallMs: 1000, counter: 9999).send(999);
      expect(clock.wallMs, 1001);
      expect(clock.counter, 0);
      final remote = HlcClock(uuid(50), wallMs: 1100, counter: 3);
      final received = clock.receive(remote.stamp, 1000);
      expect(received.adopted, isTrue);
      expect(received.clock.wallMs, 1100);
      expect(received.clock.counter, 4);
      final skewed = clock.receive(
        HlcClock(uuid(50), wallMs: 301001).stamp,
        1000,
      );
      expect(skewed.adopted, isFalse);
      expect(skewed.clock, same(clock));
    });
  });
}
