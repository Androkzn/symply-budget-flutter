// AC-BUD-04: returns, tags, claims, tax, discounts, dates, bulk actions and
// filters at their boundaries and with invalid inputs (SB-BUD-2, SB-BUD-4).
import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/domain/budget_controller.dart';

String _id(int value) =>
    '00000000-0000-4000-8000-${value.toRadixString(16).padLeft(12, '0')}';

final _device = _id(1);
final _member = _id(2);
final _account = _id(3);
final _group = _id(4);
final _food = _id(5);
final _home = _id(6);
final _archived = _id(7);

Money cad(int minor) => Money(minor);

class _Harness {
  _Harness() {
    controller = BudgetController(
      state: BudgetState.fold([]),
      deviceId: _device,
      memberId: _member,
      persist: (snapshot) async => writes.add(snapshot),
      now: () => DateTime.utc(2026, 12, 3, 12, 0, tick++),
      nextId: () => _id(next++),
    );
  }
  late final BudgetController controller;
  final writes = <Map<String, Object?>>[];
  int next = 100;
  int tick = 0;

  BudgetState get persisted => BudgetState.fromJson(
    Map<String, Object?>.from(writes.last['ledger'] as Map),
  );

  Future<void> seed() async {
    await controller.edit(
      entity: EntityKind.settings,
      id: 'settings',
      fields: {'name': 'Home', 'currency': 'CAD', 'monthStartDay': 1},
    );
    await controller.edit(
      entity: EntityKind.account,
      id: _account,
      fields: {
        'name': 'Chequing',
        'type': 'chequing',
        'openingBalance': cad(100000).toJson(),
        'archived': false,
      },
    );
    await controller.edit(
      entity: EntityKind.categoryGroup,
      id: _group,
      fields: {'name': 'Everyday', 'order': 0},
    );
    for (final (id, name, archived) in [
      (_food, 'Groceries', false),
      (_home, 'Home', false),
      (_archived, 'Old', true),
    ]) {
      await controller.edit(
        entity: EntityKind.category,
        id: id,
        fields: {
          'name': name,
          'groupId': _group,
          'order': 0,
          'archived': archived,
        },
      );
    }
  }

  Future<String> expense(
    int minor, {
    String date = '2026-12-02',
    String? payee,
    String? note,
    String? category,
    Map<String, Object?> detail = const {},
  }) async {
    final id = _id(next++);
    await controller.edit(
      entity: EntityKind.transaction,
      id: id,
      fields: {
        'kind': 'expense',
        'amount': cad(minor).toJson(),
        'date': date,
        'accountId': _account,
        'categoryId': category ?? _food,
        'payee': ?payee,
        'note': ?note,
        ...detail,
      },
    );
    return id;
  }

  BudgetEntity row(String id) =>
      controller.view.transactions.firstWhere((t) => t.id == id);
}

Matcher _domainError(String code, String field) =>
    isA<DomainException>().having(
      (e) => e.errors.map((x) => '$field:${x.code}'),
      'errors',
      contains('$field:validation.$code'),
    );

void main() {
  group('tags (tags.ts)', () {
    test('normalises hashtags, whitespace, case and length', () {
      expect(normalizeTagName('  #bath   room '), 'bath room');
      expect(normalizeTagName('##  Roof'), 'Roof');
      expect(normalizeTagName(42), '');
      expect(normalizeTagName('   #  '), '');
      expect(normalizeTagName('a' * 32), 'a' * 32);
      expect(normalizeTagName('a' * 33), 'a' * 32);
      // Caps by code point: an emoji is never split into a lone surrogate.
      expect(normalizeTagName('😀' * 40).runes.length, 32);
      expect(tagKey('#Bathroom '), 'bathroom');
      expect(tagKey('Café'), isNot(tagKey('Cafe')));
    });

    test('lists keep first spelling, drop duplicates and cap at 10', () {
      expect(normalizeTags(['Roof', 'roof', '#ROOF', '', 3, 'Deck']), [
        'Roof',
        'Deck',
      ]);
      expect(normalizeTags([for (var i = 0; i < 12; i++) 't$i']).length, 10);
      expect(normalizeTags('Roof'), isEmpty);
      expect(parseTagInput('Bathroom, #roof ,, bathroom'), [
        'Bathroom',
        'roof',
      ]);
      expect(addTag(['Roof'], 'bathroom', known: {'bathroom': 'Bathroom'}), [
        'Roof',
        'Bathroom',
      ]);
      expect(addTag(['Roof'], ' #roof'), ['Roof']);
      expect(addTag(['Roof'], '  '), ['Roof']);
      expect(removeTag(['Roof', 'Deck'], '#ROOF'), ['Deck']);
    });

    test('stored tag lists must already be canonical', () {
      List<String> errors(Object? tags) => [
        for (final e in validateEntityData(EntityKind.transaction, {
          'tags': tags,
        }, patch: true))
          e.code,
      ];
      expect(errors(['Roof', 'Deck']), isEmpty);
      expect(errors(<String>[]), ['validation.invalid_value']);
      expect(errors([' Roof']), ['validation.invalid_value']);
      expect(errors(['#Roof']), ['validation.invalid_value']);
      expect(errors(['Roof', 'roof']), ['validation.invalid_value']);
      expect(errors([for (var i = 0; i < 11; i++) 't$i']), [
        'validation.invalid_value',
      ]);
      expect(errors(['a' * 33]), ['validation.invalid_value']);
      expect(errors('Roof'), ['validation.invalid_value']);
      expect(errors([1]), ['validation.invalid_value']);
    });

    test('summaries and selection counts are deterministic', () async {
      final h = _Harness();
      await h.seed();
      final a = await h.expense(
        1000,
        date: '2026-11-30',
        detail: {
          'tags': ['Bathroom'],
        },
      );
      await h.expense(
        2000,
        date: '2026-12-01',
        detail: {
          'tags': ['bathroom', 'Roof'],
        },
      );
      final c = await h.expense(
        500,
        date: '2026-12-01',
        detail: {
          'tags': ['Roof'],
        },
      );
      final usage = summarizeTags(h.controller.view.transactions);
      expect(
        [for (final u in usage) '${u.name}:${u.count}:${u.total.minor}'],
        // Same last date and count: A–Z; the latest spelling wins.
        ['bathroom:2:3000', 'Roof:2:2500'],
      );
      expect(usage.first.firstDate, '2026-11-30');
      expect(
        tagsOnSelection(h.controller.view.transactions, {
          a,
          c,
        }).map((t) => '${t.name}:${t.count}'),
        ['Bathroom:1', 'Roof:1'],
      );
    });
  });

  group('spending write rules', () {
    test('detail fields are expense-only and claim fields claim-only', () {
      List<String> codes(Map<String, Object?> data) => [
        for (final e in validateSpendingWrite(data)) '${e.field}:${e.code}',
      ];
      expect(
        codes({
          'kind': 'income',
          'amount': cad(100).toJson(),
          'tags': ['x'],
          'saved': cad(1).toJson(),
        }),
        ['tags:validation.not_allowed', 'saved:validation.not_allowed'],
      );
      expect(
        codes({
          'kind': 'expense',
          'amount': cad(100).toJson(),
          'reimbursed': cad(10).toJson(),
          'claimSettled': true,
        }),
        [
          'reimbursed:validation.not_allowed',
          'claimSettled:validation.not_allowed',
        ],
      );
      final base = {'kind': 'expense', 'amount': cad(100).toJson()};
      expect(codes({...base, 'tax': cad(100).toJson()}), isEmpty);
      expect(codes({...base, 'tax': cad(101).toJson()}), [
        'tax:validation.exceeds_amount',
      ]);
      expect(
        codes({...base, 'claimType': 'pet', 'reimbursed': cad(100).toJson()}),
        isEmpty,
      );
      expect(
        codes({...base, 'claimType': 'pet', 'reimbursed': cad(101).toJson()}),
        ['reimbursed:validation.exceeds_amount'],
      );
    });

    test('field shapes reject negatives, unknown claims and bad dates', () {
      List<String> codes(Map<String, Object?> data) => [
        for (final e in validateEntityData(
          EntityKind.transaction,
          data,
          patch: true,
        ))
          '${e.field}:${e.code}',
      ];
      expect(codes({'saved': cad(-1).toJson()}), ['saved:validation.negative']);
      expect(codes({'tax': cad(-1).toJson()}), ['tax:validation.negative']);
      expect(codes({'saved': cad(0).toJson()}), isEmpty);
      expect(codes({'claimType': 'dental'}), [
        'claimType:validation.invalid_value',
      ]);
      expect(codes({'claimFollowUpDate': '2026-02-30'}), [
        'claimFollowUpDate:validation.invalid_value',
      ]);
      expect(codes({'claimSettled': 'yes'}), [
        'claimSettled:validation.invalid_value',
      ]);
      expect(
        codes({
          'reimbursed': {'minor': 1.5, 'currency': 'CAD'},
        }),
        ['reimbursed:validation.invalid_money'],
      );
    });

    test('controller refuses violating local writes and keeps state', () async {
      final h = _Harness();
      await h.seed();
      final id = await h.expense(1000);
      final writes = h.writes.length;
      await expectLater(
        h.controller.edit(
          entity: EntityKind.transaction,
          id: id,
          fields: {'tax': cad(1001).toJson()},
        ),
        throwsA(_domainError('exceeds_amount', 'tax')),
      );
      await expectLater(
        h.controller.edit(
          entity: EntityKind.transaction,
          id: id,
          fields: {'saved': cad(-5).toJson()},
        ),
        throwsA(isA<DomainException>()),
      );
      expect(h.writes.length, writes);
      expect(h.row(id).fields.containsKey('tax'), isFalse);
      // Currency must match the budget currency.
      await expectLater(
        h.controller.edit(
          entity: EntityKind.transaction,
          id: id,
          fields: {'saved': const Money(5, currency: 'USD').toJson()},
        ),
        throwsA(_domainError('currency_mismatch', 'saved')),
      );
    });

    test('a violation merged from a peer does not block other edits', () async {
      final h = _Harness();
      await h.seed();
      final id = await h.expense(
        1000,
        detail: {'claimType': 'health', 'reimbursed': cad(800).toJson()},
      );
      // A peer lowered the amount while this device recorded a reimbursement.
      final peer = _id(900);
      await h.controller.mergeRemote([
        BudgetOp(
          opId: _id(901),
          hlc: HlcClock(peer, wallMs: 1900000000000).stamp,
          deviceId: peer,
          memberId: _member,
          entity: EntityKind.transaction,
          entityId: id,
          action: OpAction.upsert,
          fields: {'amount': cad(500).toJson()},
        ),
      ]);
      final row = h.row(id);
      expect(row.reimbursed.minor, 800);
      // Readers cap the reimbursement at what was paid (claims.ts:169-171).
      expect(row.reimbursedCapped.minor, 500);
      expect(row.netAmount.minor, 0);
      expect(claimStatus(row), ClaimStatus.reimbursed);
      await h.controller.edit(
        entity: EntityKind.transaction,
        id: id,
        fields: {'payee': 'Clinic'},
      );
      expect(h.row(id).fields['payee'], 'Clinic');
    });
  });

  group('claims (claims.ts)', () {
    test('status and percent boundaries', () async {
      final h = _Harness();
      await h.seed();
      Future<BudgetEntity> claim(
        int paid,
        int back, {
        bool settled = false,
      }) async => h.row(
        await h.expense(
          paid,
          detail: {
            'claimType': 'health',
            if (back != 0) 'reimbursed': cad(back).toJson(),
            if (settled) 'claimSettled': true,
          },
        ),
      );
      expect(claimStatus(await claim(1000, 0)), ClaimStatus.pending);
      expect(
        claimStatus(await claim(1000, 0, settled: true)),
        ClaimStatus.denied,
      );
      expect(claimStatus(await claim(1000, 1)), ClaimStatus.partial);
      expect(
        claimStatus(await claim(1000, 400, settled: true)),
        ClaimStatus.partial,
      );
      expect(claimStatus(await claim(1000, 1000)), ClaimStatus.reimbursed);
      expect(claimStatus(h.row(await h.expense(10))), ClaimStatus.pending);

      expect(reimbursedPercent(0, 10), isNull);
      expect(reimbursedPercent(1000, 0), isNull);
      expect(reimbursedPercent(1000, 1), 1); // 0.1 % clamps up to 1
      expect(reimbursedPercent(1000, 995), 99); // 99.5 % clamps down to 99
      expect(reimbursedPercent(200, 1), 1); // 0.5 % rounds half up
      expect(reimbursedPercent(1000, 625), 63); // 62.5 % rounds half up
      expect(reimbursedPercent(1000, 1000), 100);
      expect(reimbursedPercent(1000, 2000), 100);
      expect(reimbursedPercent(Money.maxMinor, Money.maxMinor - 1), 99);
      expect(formatReimbursedPercent(100), 'Fully reimbursed');
      expect(formatReimbursedPercent(62), '62% reimbursed');
    });

    test('follow-up date default crosses month, year and leap day', () {
      expect(defaultClaimFollowUpDate(DateTime(2026, 12, 20)), '2027-01-03');
      expect(defaultClaimFollowUpDate(DateTime(2028, 2, 20)), '2028-03-05');
      expect(defaultClaimFollowUpDate(DateTime(2028, 2, 15)), '2028-02-29');
      expect(defaultClaimFollowUpDate(DateTime(2027, 2, 15)), '2027-03-01');
    });

    test('follow-up is kept only on a still-pending claim', () {
      final amount = cad(1000);
      Map<String, Object?> write({
        String? type = 'pet',
        int back = 0,
        bool settled = false,
      }) => expenseDetailFields(
        amount: amount,
        claimType: type,
        reimbursed: cad(back),
        claimSettled: settled,
        claimFollowUpDate: '2026-12-17',
      );
      expect(write()['claimFollowUpDate'], '2026-12-17');
      expect(write(back: 999)['claimFollowUpDate'], '2026-12-17');
      expect(write(back: 1000)['claimFollowUpDate'], isNull);
      expect(write(settled: true)['claimFollowUpDate'], isNull);
      expect(write(settled: true)['claimSettled'], isTrue);
      expect(write()['claimSettled'], isNull);
      final notClaim = write(type: null, back: 300);
      expect(notClaim['reimbursed'], isNull);
      expect(notClaim['claimFollowUpDate'], isNull);
      expect(notClaim.keys.toSet(), spendingDetailFields);
      expect(
        () => expenseDetailFields(
          amount: amount,
          claimType: 'pet',
          claimFollowUpDate: '2026-13-01',
        ),
        throwsA(_domainError('invalid_value', 'claimFollowUpDate')),
      );
      expect(
        () => expenseDetailFields(amount: amount, claimType: 'boat'),
        throwsA(_domainError('invalid_value', 'claimType')),
      );
    });

    test('net cost drives totals, balances and claim stats', () async {
      final h = _Harness();
      await h.seed();
      final vet = await h.expense(
        10000,
        detail: {
          'claimType': 'pet',
          'reimbursed': cad(6000).toJson(),
          'claimFollowUpDate': '2026-12-17',
        },
      );
      await h.expense(
        5000,
        detail: {'claimType': 'health', 'claimSettled': true},
      );
      await h.expense(2500);
      final view = h.controller.view;
      final summary = monthSummary(view, '2026-12');
      expect(summary.totals.spent.minor, 4000 + 5000 + 2500);
      expect(accountBalance(view, _account).minor, 100000 - 11500);
      expect(effectiveClaimFollowUpDate(h.row(vet)), '2026-12-17');
      final stats = calculateClaimStats(view.transactions, 'CAD');
      expect(stats.count, 2);
      expect(stats.spent.minor, 15000);
      expect(stats.reimbursed.minor, 6000);
      expect(stats.outstanding.minor, 4000); // settled claim owes nothing
      expect(stats.pendingCount, 0);
      expect(stats.deniedCount, 1);
      expect(stats.byType.map((t) => '${t.type}:${t.count}'), [
        'health:1',
        'pet:1',
      ]);
    });
  });

  group('tax (budgetTaxEntry.ts)', () {
    test('rate parsing boundaries', () {
      expect(parseTaxPercent('0'), 0);
      expect(parseTaxPercent('5'), 5000);
      expect(parseTaxPercent('9.975'), 9975);
      expect(parseTaxPercent('8.875'), 8875);
      expect(parseTaxPercent('30'), 30000);
      expect(parseTaxPercent(' 13.0 '), 13000);
      for (final bad in ['', '-5', '+5', '30.025', '31', '5.01', '9.9751']) {
        expect(
          () => parseTaxPercent(bad),
          throwsA(isA<FormatException>()),
          reason: bad,
        );
      }
      for (final bad in ['1e2', '5%', '5,5', '100']) {
        expect(() => parseTaxPercent(bad), throwsFormatException, reason: bad);
      }
      expect(formatTaxPercent(5000), '5%');
      expect(formatTaxPercent(9975), '9.975%');
      expect(formatTaxPercent(12500), '12.5%');
      expect(formatTaxPercent(0), '0%');
    });

    test('lines round half up on the pre-tax subtotal', () {
      expect(taxLineAmount(const TaxLine.percent(50000 ~/ 2), cad(2)).minor, 1);
      expect(taxLineAmount(const TaxLine.percent(5000), cad(10)).minor, 1);
      expect(taxLineAmount(const TaxLine.percent(5000), cad(9)).minor, 0);
      expect(taxLineAmount(const TaxLine.percent(13000), cad(999)).minor, 130);
      expect(taxLineAmount(const TaxLine.percent(5000), cad(0)).minor, 0);
      expect(taxLineAmount(TaxLine.amount(cad(-5)), cad(1000)).minor, 0);
      expect(
        () => taxLineAmount(
          const TaxLine.amount(Money(5, currency: 'USD')),
          cad(1000),
        ),
        throwsArgumentError,
      );
      final bc = applyTax(cad(10000), const [
        TaxLine.percent(5000),
        TaxLine.percent(7000),
      ]);
      expect((bc.amount.minor, bc.tax.minor), (11200, 1200));
      final qc = applyTax(cad(1999), const [
        TaxLine.percent(5000),
        TaxLine.percent(9975),
      ]);
      expect((qc.amount.minor, qc.tax.minor), (1999 + 100 + 199, 299));
      final yen = applyTax(const Money(999, currency: 'JPY'), const [
        TaxLine.percent(10000),
      ]);
      expect(yen.tax, const Money(100, currency: 'JPY'));
      expect(
        () => applyTax(cad(Money.maxMinor), const [TaxLine.percent(5000)]),
        throwsRangeError,
      );
    });

    test('an edited row reopens with subtotal = amount − tax', () async {
      final h = _Harness();
      await h.seed();
      final id = await h.expense(11200, detail: {'tax': cad(1200).toJson()});
      expect(h.row(id).subtotal.minor, 10000);
      expect(spendingExtras(h.controller.view, '2026-12').tax.minor, 1200);
    });
  });

  group('discounts', () {
    test('saved totals per month ignore other months and kinds', () async {
      final h = _Harness();
      await h.seed();
      await h.expense(1000, detail: {'saved': cad(250).toJson()});
      await h.expense(
        1000,
        date: '2026-11-30',
        detail: {'saved': cad(999).toJson()},
      );
      // A discount may exceed what was paid (70 % off): only >= 0 is checked.
      await h.expense(300, detail: {'saved': cad(700).toJson()});
      final extras = spendingExtras(h.controller.view, '2026-12');
      expect(extras.saved.minor, 950);
      expect(extras.tax.minor, 0);
      expect(
        () => spendingExtras(h.controller.view, '2026-13'),
        throwsA(anything),
      );
      expect(
        expenseDetailFields(amount: cad(10), saved: cad(0))['saved'],
        isNull,
      );
    });
  });

  group('returns (localBudgetApi.returnExpense)', () {
    test(
      'full or larger refunds remove; partial reduces and scales tax',
      () async {
        final h = _Harness();
        await h.seed();
        final full = await h.expense(1000);
        final over = await h.expense(1000);
        final part = await h.expense(
          11300,
          detail: {
            'tax': cad(1300).toJson(),
            'saved': cad(500).toJson(),
            'tags': ['Lamp'],
          },
        );
        final removed = await h.controller.returnTransaction(
          full,
          cad(1000),
          '2026-12-03',
        );
        expect(removed.outcome, ReturnOutcome.removed);
        expect(removed.returned.minor, 1000);
        final capped = await h.controller.returnTransaction(
          over,
          cad(1500),
          '2026-12-03',
        );
        expect(capped.outcome, ReturnOutcome.removed);
        expect(capped.returned.minor, 1000);
        final reduced = await h.controller.returnTransaction(
          part,
          cad(5650),
          '2026-12-03',
        );
        expect(reduced.outcome, ReturnOutcome.reduced);
        final row = h.row(part);
        expect(row.amount.minor, 5650);
        expect(row.tax.minor, 650); // 1300 * 5650 / 11300
        expect(row.saved.minor, 500); // the discount happened
        expect(row.tags, ['Lamp']);
        final ids = h.controller.view.transactions.map((t) => t.id);
        expect(ids, isNot(contains(full)));
        expect(ids, isNot(contains(over)));
        final ops = h.controller.operations.where((o) => o.entityId == full);
        expect(ops.map((o) => o.action), contains(OpAction.delete));
      },
    );

    test('tax scaling rounds half up and drops to nothing at zero', () async {
      final h = _Harness();
      await h.seed();
      final a = await h.expense(3, detail: {'tax': cad(1).toJson()});
      await h.controller.returnTransaction(a, cad(1), '2026-12-03');
      expect(h.row(a).tax.minor, 1); // 1 * 2 / 3 = 0.67 -> 1
      final b = await h.expense(4, detail: {'tax': cad(1).toJson()});
      await h.controller.returnTransaction(b, cad(3), '2026-12-03');
      expect(h.row(b).fields.containsKey('tax'), isFalse); // 0.25 -> 0
      final c = await h.expense(4, detail: {'tax': cad(1).toJson()});
      await h.controller.returnTransaction(c, cad(2), '2026-12-03');
      expect(h.row(c).tax.minor, 1); // 0.5 rounds half up
    });

    test('invalid returns are refused without a write', () async {
      final h = _Harness();
      await h.seed();
      final id = await h.expense(1000);
      final claim = await h.expense(1000, detail: {'claimType': 'car'});
      final income = _id(950);
      await h.controller.edit(
        entity: EntityKind.transaction,
        id: income,
        fields: {
          'kind': 'income',
          'amount': cad(1000).toJson(),
          'date': '2026-12-01',
          'accountId': _account,
          'categoryId': _food,
        },
      );
      final writes = h.writes.length;
      Future<void> refused(
        String target,
        Money refund,
        String date,
        String code,
        String field,
      ) => expectLater(
        h.controller.returnTransaction(target, refund, date),
        throwsA(_domainError(code, field)),
      );
      await refused(id, cad(0), '2026-12-03', 'not_positive', 'amount');
      await refused(id, cad(-1), '2026-12-03', 'not_positive', 'amount');
      await refused(id, cad(1), '2026-02-30', 'invalid_value', 'returnDate');
      await refused(id, cad(1), '2026-12-3', 'invalid_value', 'returnDate');
      await refused(
        id,
        const Money(1, currency: 'USD'),
        '2026-12-03',
        'currency_mismatch',
        'amount',
      );
      await refused(claim, cad(1), '2026-12-03', 'not_allowed', 'claimType');
      await refused(income, cad(1), '2026-12-03', 'not_allowed', 'kind');
      await refused(_id(999), cad(1), '2026-12-03', 'not_found', 'transaction');
      expect(h.writes.length, writes);
    });

    test(
      'candidates rank text, amount and age; future buys excluded',
      () async {
        final h = _Harness();
        await h.seed();
        final drill = await h.expense(
          8999,
          date: '2026-11-01',
          payee: 'Cordless drill',
        );
        final lamp = await h.expense(4500, date: '2026-11-20', payee: 'Lamp');
        await h.expense(8999, date: '2026-12-05', payee: 'Cordless drill');
        await h.expense(
          8999,
          date: '2026-11-02',
          payee: 'Drill claim',
          detail: {'claimType': 'property'},
        );
        final rows = h.controller.view.transactions;
        expect(findReturnCandidates(rows), isEmpty);
        final exact = findReturnCandidates(
          rows,
          text: 'drill',
          amountMinor: 9000,
          date: '2026-12-03',
        );
        expect(exact.map((c) => c.transaction.id), [drill]);
        expect(exact.single.exact, isTrue);
        final byAmount = findReturnCandidates(
          rows,
          amountMinor: 4501,
          date: '2026-12-03',
        );
        expect(byAmount.map((c) => c.transaction.id), [lamp]);
        expect(byAmount.single.exact, isFalse);
        expect(
          findReturnCandidates(rows, amountMinor: 4502, date: '2026-12-03'),
          isEmpty,
        );
        expect(
          findReturnCandidates(
            rows,
            text: 'DRÍLL',
            date: '2026-12-03',
          ).map((c) => c.transaction.id),
          [drill],
        );
      },
    );
  });

  group('filters (spendingFilters.ts)', () {
    late _Harness h;
    late String milk, vet, mirror, orphan;
    setUp(() async {
      h = _Harness();
      await h.seed();
      milk = await h.expense(
        499,
        date: '2026-12-01',
        payee: 'Costco',
        note: 'Milk',
        detail: {
          'tags': ['Kitchen'],
        },
      );
      vet = await h.expense(
        12000,
        date: '2026-12-02',
        payee: 'Vet clinic',
        detail: {'claimType': 'pet', 'reimbursed': cad(11000).toJson()},
      );
      mirror = await h.expense(
        4500,
        date: '2026-12-02',
        payee: 'Mirror café',
        category: _home,
        detail: {
          'tags': ['Bathroom', 'Kitchen'],
        },
      );
      orphan = _id(960);
      await h.controller.edit(
        entity: EntityKind.transaction,
        id: orphan,
        fields: {
          'kind': 'expense',
          'amount': cad(100).toJson(),
          'date': '2026-11-30',
          'accountId': _account,
          'categoryId': _id(961), // never synced here
        },
      );
    });

    List<String> run(SpendingFilter filter) => [
      for (final t in applySpendingFilter(
        h.controller.view.transactions,
        filter,
        knownCategoryIds: {_food, _home},
        categoryNames: {_food: 'Groceries', _home: 'Home'},
      ))
        t.id,
    ];

    test('search needs every word, folds case and accents', () {
      expect(run(const SpendingFilter(query: 'costco milk')), [milk]);
      expect(run(const SpendingFilter(query: 'COSTCO bread')), isEmpty);
      expect(run(const SpendingFilter(query: 'mirror cafe')), [mirror]);
      expect(run(const SpendingFilter(query: 'pets')), [vet]);
      expect(run(const SpendingFilter(query: 'insurance')), [vet]);
      expect(run(const SpendingFilter(query: 'home')), [mirror]);
      expect(run(const SpendingFilter(query: 'kitchen')), [mirror, milk]);
      expect(run(const SpendingFilter(query: '   ')).length, 4);
    });

    test('categories, tags and claims match any selected value', () {
      expect(run(const SpendingFilter(categoryIds: {uncategorizedKey})), [
        orphan,
      ]);
      expect(run(SpendingFilter(categoryIds: {_home, uncategorizedKey})), [
        mirror,
        orphan,
      ]);
      expect(run(const SpendingFilter(tagKeys: {'bathroom', 'nothing'})), [
        mirror,
      ]);
      expect(run(const SpendingFilter(claimTypes: {'pet', 'car'})), [vet]);
      expect(run(const SpendingFilter(claimTypes: {'car'})), isEmpty);
      expect(spendingCategoryKey(null), uncategorizedKey);
      expect(spendingCategoryKey(''), uncategorizedKey);
      expect(spendingCategoryKey('x', const {}), 'x');
    });

    test('sorts are total and use net claim cost', () {
      final newest = run(const SpendingFilter());
      expect(newest.first, isIn([vet, mirror]));
      expect(newest.last, orphan);
      expect(run(const SpendingFilter(sort: SpendingSort.oldest)), [
        ...newest.reversed,
      ]);
      expect(run(const SpendingFilter(sort: SpendingSort.amountDesc)), [
        mirror,
        vet, // 120.00 paid, 10.00 net
        milk,
        orphan,
      ]);
      expect(run(const SpendingFilter(sort: SpendingSort.amountAsc)), [
        orphan,
        milk,
        vet,
        mirror,
      ]);
      expect(run(const SpendingFilter(sort: SpendingSort.name)), [
        orphan, // no payee sorts first
        milk,
        mirror,
        vet,
      ]);
    });

    test('active filter count matches the badge rules', () {
      expect(activeFilterCount(const SpendingFilter()), 0);
      expect(activeFilterCount(const SpendingFilter(query: '  ')), 0);
      expect(
        activeFilterCount(
          const SpendingFilter(
            query: 'x',
            categoryIds: {'a'},
            tagKeys: {'b'},
            claimTypes: {'pet'},
            sort: SpendingSort.name,
          ),
        ),
        5,
      );
    });
  });

  group('bulk actions (bulkEditSpendings.ts, tagExpenses)', () {
    test('tags merge per row with household spelling in one write', () async {
      final h = _Harness();
      await h.seed();
      final a = await h.expense(
        100,
        detail: {
          'tags': ['Bathroom'],
        },
      );
      final b = await h.expense(
        200,
        detail: {
          'tags': ['Roof', 'Deck'],
        },
      );
      final c = await h.expense(300);
      final writes = h.writes.length;
      final changed = await h.controller.bulkEditSpendings({
        a,
        b,
        c,
      }, const BulkTags(add: ['bathroom'], remove: ['roof']));
      expect(changed, 2); // a already had it
      expect(h.writes.length, writes + 1);
      expect(h.row(a).tags, ['Bathroom']);
      expect(h.row(b).tags, ['Deck', 'Bathroom']);
      expect(h.row(c).tags, ['Bathroom']);
      await h.controller.bulkEditSpendings({
        b,
      }, const BulkTags(remove: ['deck', 'BATHROOM']));
      expect(h.row(b).fields.containsKey('tags'), isFalse);
      expect(
        await h.controller.bulkEditSpendings({
          a,
        }, const BulkTags(add: [' # ', ''])),
        0,
      );
    });

    test('field edits apply to every row and skip unchanged ones', () async {
      final h = _Harness();
      await h.seed();
      final a = await h.expense(100, payee: 'A');
      final b = await h.expense(200, payee: 'B', category: _home);
      final writes = h.writes.length;
      expect(
        await h.controller.bulkEditSpendings({a, b}, BulkCategory(_home)),
        1,
      );
      expect(h.row(a).categoryId, _home);
      expect(
        await h.controller.bulkEditSpendings({a, b}, const BulkRename('  ')),
        0,
      );
      expect(
        await h.controller.bulkEditSpendings({
          a,
          b,
        }, const BulkRename(' Hardware ')),
        2,
      );
      expect(h.row(b).fields['payee'], 'Hardware');
      expect(h.writes.length, writes + 2);
    });

    test('bulk date moves rows across the year boundary', () async {
      final h = _Harness();
      await h.seed();
      final a = await h.expense(100, date: '2026-12-31');
      final b = await h.expense(200, date: '2026-12-01');
      expect(
        monthSummary(h.controller.view, '2026-12').totals.spent.minor,
        300,
      );
      await h.controller.bulkEditSpendings({
        a,
        b,
      }, const BulkDate('2027-01-01'));
      expect(monthSummary(h.controller.view, '2026-12').totals.spent.minor, 0);
      expect(
        monthSummary(h.controller.view, '2027-01').totals.spent.minor,
        300,
      );
    });

    test('invalid bulk input is refused atomically', () async {
      final h = _Harness();
      await h.seed();
      final a = await h.expense(100);
      final income = _id(970);
      await h.controller.edit(
        entity: EntityKind.transaction,
        id: income,
        fields: {
          'kind': 'income',
          'amount': cad(100).toJson(),
          'date': '2026-12-01',
          'accountId': _account,
          'categoryId': _food,
        },
      );
      final writes = h.writes.length;
      for (final date in ['2026-02-29', '2026-12-32', '20261201', '']) {
        await expectLater(
          h.controller.bulkEditSpendings({a}, BulkDate(date)),
          throwsA(_domainError('invalid_value', 'date')),
          reason: date,
        );
      }
      await expectLater(
        h.controller.bulkEditSpendings({a}, BulkCategory(_archived)),
        throwsA(_domainError('invalid_value', 'categoryId')),
      );
      await expectLater(
        h.controller.bulkEditSpendings({a}, BulkCategory(_id(999))),
        throwsA(_domainError('invalid_value', 'categoryId')),
      );
      await expectLater(
        h.controller.bulkEditSpendings({a, income}, BulkCategory(_home)),
        throwsA(_domainError('not_found', 'transaction')),
      );
      await expectLater(
        h.controller.bulkDeleteSpendings({a, _id(999)}),
        throwsA(_domainError('not_found', 'transaction')),
      );
      expect(await h.controller.bulkDeleteSpendings({}), 0);
      expect(await h.controller.bulkEditSpendings({}, BulkCategory(_home)), 0);
      expect(h.writes.length, writes);
      expect(h.row(a).categoryId, _food);
    });

    test('bulk delete removes every selected row in one write', () async {
      final h = _Harness();
      await h.seed();
      final a = await h.expense(100);
      final b = await h.expense(200);
      final c = await h.expense(300);
      final writes = h.writes.length;
      expect(await h.controller.bulkDeleteSpendings({a, b}), 2);
      expect(h.writes.length, writes + 1);
      expect(h.controller.view.transactions.map((t) => t.id), [c]);
      expect(
        monthSummary(h.controller.view, '2026-12').totals.spent.minor,
        300,
      );
    });

    test('a failed batch write publishes nothing', () async {
      var fail = false;
      final writes = <Map<String, Object?>>[];
      var next = 100;
      final controller = BudgetController(
        state: BudgetState.fold([]),
        deviceId: _device,
        memberId: _member,
        persist: (s) async {
          if (fail) throw StateError('disk full');
          writes.add(s);
        },
        now: () => DateTime.utc(2026, 12, 3),
        nextId: () => _id(next++),
      );
      addTearDown(controller.dispose);
      await controller.edit(
        entity: EntityKind.account,
        id: _account,
        fields: {
          'name': 'A',
          'type': 'cash',
          'openingBalance': cad(0).toJson(),
          'archived': false,
        },
      );
      final before = controller.operations.length;
      fail = true;
      await expectLater(
        controller.editBatch([
          (
            entity: EntityKind.categoryGroup,
            id: _group,
            fields: {'name': 'G', 'order': 0},
            delete: false,
          ),
          (
            entity: EntityKind.category,
            id: _food,
            fields: {
              'name': 'F',
              'groupId': _group,
              'order': 0,
              'archived': false,
            },
            delete: false,
          ),
        ]),
        throwsStateError,
      );
      expect(controller.operations.length, before);
      expect(controller.view.categories, isEmpty);
    });
  });

  group('dates and month boundaries', () {
    test('calendar validity and month membership are exact', () async {
      expect(isIsoDate('2028-02-29'), isTrue);
      expect(isIsoDate('2027-02-29'), isFalse);
      expect(isIsoDate('2026-04-31'), isFalse);
      expect(isIsoDate('2026-12-31'), isTrue);
      expect(isIsoDate('2026-1-01'), isFalse);
      expect(isIsoDate('2026-12-01T00:00'), isFalse);
      final h = _Harness();
      await h.seed();
      await h.expense(100, date: '2026-11-30');
      await h.expense(200, date: '2026-12-01');
      await h.expense(400, date: '2026-12-31');
      await h.expense(800, date: '2027-01-01');
      final view = h.controller.view;
      expect(monthSummary(view, '2026-11').totals.spent.minor, 100);
      expect(monthSummary(view, '2026-12').totals.spent.minor, 600);
      expect(monthSummary(view, '2027-01').totals.spent.minor, 800);
      await expectLater(h.expense(1, date: '2027-02-29'), throwsA(anything));
    });
  });

  group('persistence', () {
    test(
      'detail fields survive the vault round trip and fold deterministically',
      () async {
        final h = _Harness();
        await h.seed();
        final id = await h.expense(
          11300,
          payee: 'Hardware',
          detail: {
            'tags': ['Bathroom', 'Roof'],
            'saved': cad(700).toJson(),
            'tax': cad(1300).toJson(),
            'claimType': 'property',
            'reimbursed': cad(3000).toJson(),
            'reimbursedDate': '2026-12-02',
            'claimFollowUpDate': '2026-12-17',
          },
        );
        await h.controller.bulkEditSpendings({
          id,
        }, const BulkTags(add: ['Deck']));
        final restored = h.persisted;
        expect(
          restored.fingerprint,
          BudgetState.fold(h.controller.operations).fingerprint,
        );
        final row = restored.view.transactions.single;
        expect(row.tags, ['Bathroom', 'Roof', 'Deck']);
        expect(row.saved.minor, 700);
        expect(row.tax.minor, 1300);
        expect(row.claimType, 'property');
        expect(row.reimbursed.minor, 3000);
        expect(row.reimbursedDate, '2026-12-02');
        expect(effectiveClaimFollowUpDate(row), '2026-12-17');
        expect(row.netAmount.minor, 8300);
        // Reverse and duplicated delivery folds to the same bytes.
        final ops = h.controller.operations;
        final shuffled = BudgetState.fold([...ops.reversed, ...ops]);
        expect(shuffled.fingerprint, restored.fingerprint);
        expect(
          canonicalJson([for (final e in shuffled.view.entities) e.toJson()]),
          canonicalJson([for (final e in restored.view.entities) e.toJson()]),
        );
      },
    );

    test('op tag lists are frozen against caller mutation', () {
      final tags = ['Roof'];
      final op = BudgetOp(
        opId: _id(10),
        hlc: HlcClock(_device, wallMs: 1).stamp,
        deviceId: _device,
        memberId: _member,
        entity: EntityKind.transaction,
        entityId: _id(11),
        action: OpAction.upsert,
        fields: {'tags': tags},
      );
      tags.add('Deck');
      expect(op.fields!['tags'], ['Roof']);
      expect(
        () => (op.fields!['tags']! as List).add('x'),
        throwsUnsupportedError,
      );
      final json = BudgetOp.fromJson(op.toJson());
      expect(json.fields!['tags'], ['Roof']);
    });
  });
}
