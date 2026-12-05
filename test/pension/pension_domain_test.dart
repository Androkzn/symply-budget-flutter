import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/domain/budget_controller.dart';
import 'package:symply_budget_flutter/pension/pension_actions.dart';

// AC-PENSION-01 (SB-PENSION-1, SB-BUD-1). Behaviour reference: RN e112797
// localRegisteredApi.ts, localRegisteredProjector.ts, savingsLimits.ts.

String _id(int v) =>
    '00000000-0000-4000-8000-${v.toRadixString(16).padLeft(12, '0')}';

final _alice = _id(51);
final _bob = _id(52);

BudgetController _controller(
  int device, {
  BudgetState? state,
  int idBase = 1000,
  DateTime? now,
}) {
  var ms = 0;
  var n = idBase;
  return BudgetController(
    state: state ?? BudgetState.fold([]),
    deviceId: _id(device),
    memberId: _id(device + 50),
    persist: (_) async {},
    now: () =>
        (now ?? DateTime.utc(2026, 6, 15)).add(Duration(milliseconds: ms++)),
    nextId: () => _id(n++),
  );
}

Money _m(int minor) => Money(minor);

/// Two members with TFSA/RRSP lines, a real RRSP account with an opening
/// balance, and a household (unowned) FHSA.
Future<BudgetController> _seeded() async {
  final c = _controller(1);
  await c.setMemberLine(
    memberId: _alice,
    accountType: 'tfsa',
    room: _m(1500000),
    goal: _m(600000),
  );
  await c.addMemberContribution(
    memberId: _alice,
    accountType: 'tfsa',
    amount: _m(100000),
    employerAmount: _m(25000),
    date: '2026-02-10',
  );
  await c.addMemberContribution(
    memberId: _bob,
    accountType: 'rrsp',
    amount: _m(50000),
    date: '2026-03-01',
  );
  final real = await c.createPensionAccount(
    accountType: 'rrsp',
    memberId: _alice,
    institution: 'Bank',
    balance: _m(1000000),
    priorEarnedIncome: _m(9000050),
  );
  await c.addPensionTransaction(
    real,
    type: 'contribution',
    amount: _m(20000),
    date: '2026-04-01',
  );
  await c.addPensionTransaction(
    real,
    type: 'withdrawal',
    amount: _m(5000),
    date: '2025-11-01',
  );
  await c.createPensionAccount(accountType: 'fhsa', balance: _m(300000));
  return c;
}

String _digest(PensionOverview o) => canonicalJson({
  'totals': [
    o.totals.balance,
    o.totals.roomRemaining,
    o.totals.contributedSelf,
    o.totals.contributedEmployer,
    o.totals.goal,
    o.totals.goalContributed,
    o.totals.goalPct,
  ],
  'groups': [
    for (final g in o.groups)
      [
        g.memberId,
        g.totals.balance,
        g.totals.contributed,
        for (final r in g.accounts)
          [
            r.account.id,
            r.balance,
            r.result.roomRemaining,
            r.result.used,
            r.result.goalPct,
          ],
      ],
  ],
  'warnings': o.warnings,
});

void _expectTotalsAgree(BudgetController c, int year) {
  final l = c.pension;
  final o = projectOverview(l, year);
  var balance = 0, contributed = 0;
  for (final g in o.groups) {
    expect(
      g.totals.balance,
      g.accounts.fold(0, (s, r) => s + r.balance),
      reason: 'member balance is the sum of its accounts',
    );
    expect(
      g.totals.contributed,
      g.accounts.fold(
        0,
        (s, r) => s + r.result.usedSelf + r.result.usedEmployer,
      ),
    );
    for (final r in g.accounts) {
      expect(r.account.memberId, g.memberId, reason: 'grouped by owner');
      expect(
        r.balance,
        l
            .transactionsOf(r.account.id)
            .fold(r.account.balanceBase, (s, t) => s + t.signed),
      );
    }
    balance += g.totals.balance;
    contributed += g.totals.contributed;
  }
  expect(o.totals.balance, balance);
  expect(o.totals.contributed, contributed);
  final byMember = contributionsByMember(l, year);
  for (final g in o.groups) {
    expect(byMember[g.memberId] ?? 0, g.totals.contributed);
  }
  expect(byMember.values.fold(0, (s, v) => s + v), contributed);
}

void main() {
  group('room maths (savingsLimits.ts, integer)', () {
    test('TFSA: starting room plus prior withdrawals less this year', () {
      final r = tfsaRoom(
        const RoomInputs(
          year: 2026,
          startingRoom: 100000,
          priorYearWithdrawals: 5000,
          usedThisYear: 110000,
          annualGoal: 300000,
        ),
      );
      expect(r.roomRemaining, -5000);
      expect(r.warnings, [roomOverContribution]);
      expect(r.goalPct, 37, reason: 'round(110000/300000*100)');
      expect(r.goalRemaining, 190000);
      expect(tfsaRoom(const RoomInputs(year: 2026)).roomRemaining, 700000);
    });

    test('RRSP: 18% is exact and capped; buffer before the warning', () {
      // 18% of 9000050 = 1620009 exactly.
      final r = rrspRoom(
        const RoomInputs(
          year: 2026,
          priorEarnedIncome: 9000050,
          pensionAdjustment: 9,
          usedThisYear: 1000,
        ),
      );
      expect(r.roomRemaining, 1620009 - 9 - 1000);
      // 18% of 2.5 cents = 0.45 -> 0; of 25 cents = 4.5 -> 5 (ties up).
      expect(
        rrspRoom(const RoomInputs(year: 2026, priorEarnedIncome: 25))
            .roomRemaining,
        5,
      );
      expect(
        rrspRoom(const RoomInputs(year: 2026, priorEarnedIncome: 900000000))
            .roomRemaining,
        3381000,
      );
      final buffer = rrspRoom(
        const RoomInputs(year: 2026, startingRoom: 0, usedThisYear: 200000),
      );
      expect(buffer.warnings, isEmpty);
      final over = rrspRoom(
        const RoomInputs(year: 2026, startingRoom: 0, usedThisYear: 200001),
      );
      expect(over.warnings, [roomOverContribution]);
      final asOf = rrspRoom(
        const RoomInputs(
          year: 2026,
          startingRoom: 50000,
          roomAsOfDate: '2026-03-01',
          contributionsSinceAsOf: 7000,
          usedThisYear: 99999,
        ),
      );
      expect(asOf.roomRemaining, 43000);
    });

    test('FHSA lifetime and DC pension limits; unknown years throw', () {
      expect(
        fhsaRoom(
          const RoomInputs(year: 2025, totalLifetimeContributions: 4000001),
        ).warnings,
        [roomOverContribution],
      );
      expect(
        dcPensionRoom(const RoomInputs(year: 2026, usedThisYear: 5))
            .roomRemaining,
        3520500 - 5,
      );
      expect(pensionAdjustmentFromDc(2025, 9999999), 3381000);
      expect(pensionAdjustmentFromDc(2030, 12), 12);
      expect(
        () => tfsaRoom(const RoomInputs(year: 2027)),
        throwsA(isA<LimitsNotConfigured>()),
      );
    });
  });

  group('validation (invalid input rejected, nothing written)', () {
    test('bad contributions, members, types and goals', () async {
      final c = await _seeded();
      final before = c.operations.length;
      Future<void> rejects(Future<Object?> Function() write) async {
        await expectLater(write(), throwsA(isA<DomainException>()));
        expect(c.operations.length, before, reason: 'nothing written');
      }

      await rejects(
        () => c.addMemberContribution(
          memberId: _alice,
          accountType: 'tfsa',
          amount: _m(0),
        ),
      );
      await rejects(
        () => c.addMemberContribution(
          memberId: _alice,
          accountType: 'tfsa',
          amount: _m(10),
          employerAmount: _m(-1),
        ),
      );
      await rejects(
        () => c.addMemberContribution(
          memberId: 'not-a-member-uuid',
          accountType: 'rrsp',
          amount: _m(10),
        ),
      );
      await rejects(
        () => c.addMemberContribution(
          memberId: _alice,
          accountType: 'fhsa',
          amount: _m(10),
        ),
      );
      await rejects(
        () => c.addMemberContribution(
          memberId: _alice,
          accountType: 'tfsa',
          amount: const Money(10, currency: 'USD'),
        ),
      );
      await rejects(
        () => c.addMemberContribution(
          memberId: _alice,
          accountType: 'tfsa',
          amount: _m(10),
          date: '2026-02-30',
        ),
      );
      await rejects(() => c.createPensionAccount(accountType: 'roth'));
      await rejects(
        () => c.backfillMemberContributions(
          memberId: _bob,
          accountType: 'rrsp',
          year: 20260,
          entries: [(month: 1, self: 1, employer: 0)],
        ),
      );
      final line = c.pension.memberLine(_alice, 'tfsa')!;
      await rejects(
        () => c.edit(
          entity: EntityKind.pensionAccount,
          id: line.id,
          fields: {'annualGoalPct': 40},
        ),
      );
      await rejects(
        () => c.edit(
          entity: EntityKind.pensionTransaction,
          id: _id(9000),
          fields: {
            'accountId': line.id,
            'type': 'contribution',
            'kind': 'regular',
            'contributor': 'self',
            'amount': _m(10).toJson(),
            'date': '2026-01-01',
            'source': 'manual',
          },
        ),
      );
      await rejects(
        () => c.addPensionTransaction(
          line.id,
          type: 'contribution',
          amount: _m(-3),
          date: '2026-01-01',
        ),
      );
    });
  });

  group('totals and ownership agree across views (AC-PENSION-01)', () {
    test('overview, member groups, rows and transactions add up', () async {
      final c = await _seeded();
      _expectTotalsAgree(c, 2026);
      _expectTotalsAgree(c, 2025);
      final o = c.pensionOverviewFor(2026);
      expect(o.groups.map((g) => g.memberId), [_alice, _bob, null]);
      final alice = o.group(_alice)!;
      final tfsa = alice.accounts.firstWhere(
        (r) => r.account.accountType == 'tfsa',
      );
      expect(tfsa.balance, 125000);
      expect(tfsa.result.usedSelf, 100000);
      expect(tfsa.result.usedEmployer, 25000);
      expect(tfsa.result.roomRemaining, 1500000 - 125000);
      expect(tfsa.result.goalPct, 21, reason: 'round(125000/600000*100)');
      final real = alice.accounts.firstWhere(
        (r) => r.account.institution == 'Bank',
      );
      expect(real.balance, 1000000 + 20000 - 5000);
      expect(real.result.roomRemaining, 1620009 - 20000);
      expect(alice.totals.balance, 125000 + 1015000);
      expect(o.group(_bob)!.totals.contributed, 50000);
      expect(o.group(null)!.totals.balance, 300000);
      expect(o.totals.balance, 125000 + 1015000 + 50000 + 300000);
      // Member line lookup prefers the real account (localRegisteredApi.ts:96).
      expect(c.pension.memberLine(_alice, 'rrsp')!.isRoomOnly, isFalse);
      // DC pension: no room in the household total (projector.ts:312-314).
      expect(
        o.totals.roomRemaining,
        o
            .lines()
            .where((r) => !isDcPension(r.account.accountType))
            .fold(0, (s, r) => s + r.result.roomRemaining),
      );
      expect(contributionLines(o).map((r) => r.account.memberId).toSet(), {
        _alice,
        _bob,
      });
      expect(contributionLines(o, memberId: _bob, all: false), hasLength(1));
    });

    test(
      'moving an account moves its contributions to the new member',
      () async {
        final c = await _seeded();
        final line = c.pension.memberLine(_bob, 'rrsp')!;
        await c.updatePensionAccount(line.id, memberId: _alice);
        final o = c.pensionOverviewFor(2026);
        expect(o.group(_bob), isNull);
        expect(
          contributionsByMember(c.pension, 2026)[_alice],
          125000 + 20000 + 50000,
        );
        _expectTotalsAgree(c, 2026);
      },
    );

    test('setting a balance keeps later contributions on top', () async {
      final c = await _seeded();
      final real = c.pension.memberLine(_alice, 'rrsp')!.id;
      await c.updatePensionAccount(real, balance: _m(777777));
      expect(c.pension.balanceOf(real), 777777);
      await c.addPensionTransaction(
        real,
        type: 'contribution',
        amount: _m(23),
        date: '2026-06-01',
      );
      expect(c.pension.balanceOf(real), 777800);
    });

    test('member line: room/goal set, percent goal, clear removes empty line', () async {
      final c = _controller(1);
      final id = await c.setMemberLine(
        memberId: _alice,
        accountType: 'rrsp',
        room: _m(1000001),
        goalPct: 150,
      );
      final line = c.pension.accountById(id!)!;
      expect(line.annualGoalPct, 100, reason: 'capped (:367)');
      expect(effectiveGoal(line, 2026), 1000001);
      await c.setMemberLine(memberId: _alice, accountType: 'rrsp', goalPct: 33);
      expect(
        effectiveGoal(c.pension.accountById(id)!, 2026),
        330000,
        reason: 'round(1000001*33/100) = 330000.33',
      );
      await c.setMemberLine(memberId: _alice, accountType: 'rrsp', goal: _m(5));
      expect(c.pension.accountById(id)!.annualGoalPct, isNull);
      expect(c.pension.accountById(id)!.annualGoal, 5);
      await c.setMemberLine(
        memberId: _alice,
        accountType: 'rrsp',
        room: null,
        goal: null,
        goalPct: null,
      );
      expect(c.pension.accounts, isEmpty, reason: 'MEMBER_LINE_CLEAR');
      // The cleared line's tombstone is absorbing: re-creating it takes a
      // fresh id, as RN's random reg_acct id does (localRegisteredApi.ts:459).
      final again = await c.setMemberLine(
        memberId: _alice,
        accountType: 'rrsp',
        room: _m(700),
      );
      expect(again, isNot(id));
      expect(c.pension.accountById(again!)!.startingRoom, 700);
    });
  });

  group('recurring and backfill', () {
    test('recurring legs count before and after they are written', () async {
      final c = _controller(1, now: DateTime.utc(2026, 3, 20));
      await c.setMemberLine(
        memberId: _alice,
        accountType: 'rrsp',
        regularContribution: _m(10000),
        employerMatch: _m(5000),
      );
      final line = c.pension.memberLine(_alice, 'rrsp')!;
      expect(line.recurringStartMonth, '2026-03');
      final virtual = c.pensionOverviewFor(2026);
      expect(virtual.totals.contributed, 15000);
      expect(await c.materializePensionRecurring(), 2);
      expect(await c.materializePensionRecurring(), 0);
      expect(_digest(c.pensionOverviewFor(2026)), _digest(virtual));
      final months = c.pensionMemberMonthly(_alice, 'rrsp', 2026);
      expect(months[2], (month: 3, self: 10000, employer: 5000));
      expect(
        await c.applyRegularContribution(line.id, year: 2026, month: 3),
        isFalse,
      );
      expect(
        await c.applyRegularContribution(line.id, year: 2026, month: 1),
        isTrue,
      );
      expect(c.pension.balanceOf(line.id), 25000);
    });

    test('backfill replaces one year of regular legs; delete clears', () async {
      final c = await _seeded();
      await c.addMemberContribution(
        memberId: _bob,
        accountType: 'rrsp',
        amount: _m(777),
        date: '2025-05-05',
      );
      await c.backfillMemberContributions(
        memberId: _bob,
        accountType: 'rrsp',
        year: 2026,
        entries: [
          (month: 1, self: 1000, employer: 500),
          (month: 2, self: 1000, employer: 0),
          (month: 13, self: 9, employer: 9),
        ],
      );
      await c.backfillMemberContributions(
        memberId: _bob,
        accountType: 'rrsp',
        year: 2026,
        entries: [
          (month: 1, self: 1000, employer: 0),
          (month: 4, self: 2000, employer: 300),
        ],
      );
      final months = c.pensionMemberMonthly(_bob, 'rrsp', 2026);
      expect(months[0], (month: 1, self: 1000, employer: 0));
      expect(months[1], (month: 2, self: 0, employer: 0));
      expect(months[3], (month: 4, self: 2000, employer: 300));
      final line = c.pension.memberLine(_bob, 'rrsp')!;
      // Manual rows stay; regular legs replaced.
      expect(c.pension.balanceOf(line.id), 50000 + 777 + 3300);
      _expectTotalsAgree(c, 2026);
      expect(
        await c.deleteMemberContributions(
          memberId: _bob,
          accountType: 'rrsp',
          year: 2026,
        ),
        isTrue,
        reason: 'the 2025 row remains',
      );
      expect(c.pension.balanceOf(line.id), 777);
      expect(
        await c.deleteMemberContributions(
          memberId: _bob,
          accountType: 'rrsp',
          year: 2025,
        ),
        isFalse,
      );
      expect(c.pension.memberLine(_bob, 'rrsp'), isNull);
    });

    test(
      'RRSP pension adjustment comes from last year\'s DC contributions',
      () async {
        final c = _controller(1);
        final dc = await c.createPensionAccount(
          accountType: 'dpsp',
          memberId: _alice,
        );
        await c.addPensionTransaction(
          dc,
          type: 'contribution',
          amount: _m(400000),
          date: '2025-07-01',
        );
        final rrsp = await c.createPensionAccount(
          accountType: 'rrsp',
          memberId: _alice,
          priorEarnedIncome: _m(10000000),
        );
        expect(
          c.pensionRoomFor(rrsp, 2026).result.roomRemaining,
          1800000 - 400000,
        );
      },
    );
  });

  group('import (draft then confirm)', () {
    test('text rung finds typed lines with exact balances', () {
      final c = _controller(1);
      final drafts = c.analyzeRegisteredImport(
        'Statement\nRRSP balance \$12,345.675\nGroup pension 1,000\nTFSA, 5.5\nchequing 9',
      );
      expect(drafts.map((d) => d.accountType), ['rrsp', 'rpp', 'tfsa']);
      expect(drafts.map((d) => d.balance), [1234567, 100000, 500]);
      // RN's money regex keeps two decimals, else the integer part.
      expect(drafts.map((d) => d.isEmployerPlan), [false, true, false]);
      expect(drafts.every((d) => d.contributions.isEmpty), isTrue);
      expect(c.operations, isEmpty, reason: 'analysis persists nothing');
    });

    test(
      'commit assigns owners, keeps totals, repeats nothing, undoes',
      () async {
        final c = await _seeded();
        final batch = _id(7777);
        final existing = c.pension.memberLine(_bob, 'rrsp')!.id;
        final input = [
          RegisteredImportAccount(
            accountType: 'tfsa',
            memberId: _bob,
            institution: 'Broker',
            balance: 999999,
            contributions: const [
              DraftContribution(amount: 40000, date: '2026-01-15'),
              DraftContribution(
                amount: 10000,
                date: '2026-01-15',
                contributor: 'employer',
              ),
              DraftContribution(amount: 0, date: '2026-01-15'),
            ],
          ),
          RegisteredImportAccount(
            accountType: 'rrsp',
            existingAccountId: existing,
            contributions: const [
              DraftContribution(amount: 3000, date: '2025-12-01'),
            ],
          ),
          const RegisteredImportAccount(accountType: null, balance: 1),
        ];
        final r = await c.commitRegisteredImport(batch, input);
        expect(r.transactionCount, 3);
        expect(r.createdAccountIds, hasLength(1));
        final created = c.pension.accountById(r.createdAccountIds.single)!;
        expect(created.memberId, _bob);
        expect(
          c.pension.balanceOf(created.id),
          999999,
          reason: 'stated balance',
        );
        expect(c.pension.balanceOf(existing), 53000);
        _expectTotalsAgree(c, 2026);
        expect(contributionsByMember(c.pension, 2026)[_bob], 50000 + 50000);
        final ops = c.operations.length;
        final again = await c.commitRegisteredImport(batch, input);
        expect(again.transactionCount, 0);
        expect(
          c.operations.length,
          ops + 1,
          reason: 'only the unchanged merge of the existing account',
        );
        expect(c.pension.balanceOf(created.id), 999999);
        expect(await c.undoRegisteredImport(batch), 3);
        expect(
          c.pension.balanceOf(created.id),
          0,
          reason: 'recomputed (:1167)',
        );
        expect(c.pension.balanceOf(existing), 50000);
        _expectTotalsAgree(c, 2026);
      },
    );

    test('one invalid row rejects the whole import', () async {
      final c = await _seeded();
      final before = c.operations.length;
      await expectLater(
        c.commitRegisteredImport(_id(7778), [
          const RegisteredImportAccount(
            accountType: 'tfsa',
            contributions: [DraftContribution(amount: 5, date: '2026-01-01')],
          ),
          RegisteredImportAccount(
            accountType: 'rrsp',
            memberId: _bob,
            contributions: const [
              DraftContribution(amount: 5, date: '01/02/2026'),
            ],
          ),
        ]),
        throwsA(isA<DomainException>()),
      );
      await expectLater(
        c.commitRegisteredImport('batch-1', const []),
        throwsA(isA<DomainException>()),
      );
      expect(c.operations.length, before);
    });
  });

  group('persistence and sync', () {
    test('encrypted-snapshot JSON round-trip keeps every view', () async {
      final c = await _seeded();
      final state = BudgetState.fold(c.operations);
      final restored = BudgetState.fromJson(
        Map<String, Object?>.from(
          jsonDecode(jsonEncode(state.toJson())) as Map,
        ),
      );
      expect(restored.fingerprint, state.fingerprint);
      final r = _controller(1, state: restored);
      for (final year in pensionYears) {
        expect(
          _digest(r.pensionOverviewFor(year)),
          _digest(c.pensionOverviewFor(year)),
        );
      }
      expect(
        r.pensionMemberMonthly(_alice, 'tfsa', 2026),
        c.pensionMemberMonthly(_alice, 'tfsa', 2026),
      );
    });

    test('fold is order independent', () async {
      final c = await _seeded();
      final ops = c.operations;
      final reversed = BudgetState.fold(ops.reversed);
      final shuffled = BudgetState.fold([...ops]..shuffle());
      expect(reversed.fingerprint, BudgetState.fold(ops).fingerprint);
      expect(shuffled.fingerprint, reversed.fingerprint);
      String d(BudgetState s) => _digest(
        projectOverview(
          PensionLedger.from(s.view, currentMonth: '2026-06'),
          2026,
        ),
      );
      expect(d(shuffled), d(reversed));
    });

    test('two devices contributing and recurring offline converge', () async {
      final a = await _seeded();
      final b = _controller(
        2,
        state: BudgetState.fold(a.operations),
        idBase: 5000,
      );
      // Both add contributions to the same member line concurrently.
      await a.addMemberContribution(
        memberId: _bob,
        accountType: 'rrsp',
        amount: _m(111),
        date: '2026-06-01',
      );
      await b.addMemberContribution(
        memberId: _bob,
        accountType: 'rrsp',
        amount: _m(222),
        date: '2026-06-02',
      );
      // Both create Bob's TFSA line and turn on the same recurring amount.
      await a.setMemberLine(
        memberId: _bob,
        accountType: 'tfsa',
        regularContribution: _m(1000),
      );
      await b.setMemberLine(
        memberId: _bob,
        accountType: 'tfsa',
        regularContribution: _m(1000),
      );
      await a.materializePensionRecurring();
      await b.materializePensionRecurring();
      await a.mergeRemote(b.operations);
      await b.mergeRemote(a.operations);
      expect(
        BudgetState.fold(a.operations).fingerprint,
        BudgetState.fold(b.operations).fingerprint,
      );
      expect(
        _digest(a.pensionOverviewFor(2026)),
        _digest(b.pensionOverviewFor(2026)),
      );
      final line = a.pension.memberLine(_bob, 'rrsp')!;
      expect(
        a.pension.balanceOf(line.id),
        50000 + 111 + 222,
        reason: 'both contributions count (derived balance)',
      );
      expect(
        a.pension.accounts.where(
          (x) => x.memberId == _bob && x.accountType == 'tfsa',
        ),
        hasLength(1),
        reason: 'seeded member line id',
      );
      expect(a.pensionMemberMonthly(_bob, 'tfsa', 2026)[5], (
        month: 6,
        self: 1000,
        employer: 0,
      ), reason: 'one leg per month, not one per device');
      _expectTotalsAgree(a, 2026);
    });
  });
}
