import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/domain/budget_controller.dart';
import 'package:symply_budget_flutter/wishes/wish_actions.dart';

String _id(int v) =>
    '00000000-0000-4000-8000-${v.toRadixString(16).padLeft(12, '0')}';

BudgetController _controller(
  int device, {
  BudgetState? state,
  int idBase = 1000,
  int? clockMs,
}) => BudgetController(
  state: state ?? BudgetState.fold([]),
  deviceId: _id(device),
  memberId: _id(device + 50),
  persist: (_) async {},
  now: () => DateTime.utc(2026, 12, 3, 0, 0, 0, clockMs ?? 0),
  nextId: (() {
    var n = idBase;
    return () => _id(n++);
  })(),
);

Map<String, Object?> _wishFields([Map<String, Object?>? over]) => {
  'title': 'Bike',
  'status': 'active',
  'order': 0,
  ...?over,
};

List<String> _codes(Map<String, Object?> f, {bool patch = false}) =>
    validateEntityData(
      EntityKind.wish,
      f,
      currency: 'CAD',
      patch: patch,
    ).map((e) => '${e.field}:${e.code}').toList();

void main() {
  group('validation (SB-WISH-1)', () {
    test('accepts a complete wish with optional fields', () {
      expect(
        _codes(
          _wishFields({
            'notes': 'n',
            'estimate': const Money(0).toJson(),
            'targetDate': '2027-02-28',
          }),
        ),
        isEmpty,
      );
    });
    test('title boundaries', () {
      expect(_codes(_wishFields({'title': 'x' * 120})), isEmpty);
      expect(_codes(_wishFields({'title': 'x' * 121})), [
        'title:validation.invalid_value',
      ]);
      expect(_codes(_wishFields({'title': '   '})), [
        'title:validation.invalid_value',
      ]);
      expect(_codes(_wishFields({'title': null})), [
        'title:validation.required',
      ]);
    });
    test('notes, estimate, date, status, order invalid inputs', () {
      expect(_codes(_wishFields({'notes': 'x' * 1001})), isNotEmpty);
      expect(_codes(_wishFields({'notes': 'x' * 1000})), isEmpty);
      expect(_codes(_wishFields({'estimate': const Money(-1).toJson()})), [
        'estimate:validation.negative',
      ]);
      expect(
        _codes(
          _wishFields({'estimate': const Money(1, currency: 'USD').toJson()}),
        ),
        ['estimate:validation.currency_mismatch'],
      );
      expect(_codes(_wishFields({'estimate': 12})), isNotEmpty);
      expect(_codes(_wishFields({'targetDate': '2027-02-30'})), isNotEmpty);
      expect(_codes(_wishFields({'status': 'done'})), isNotEmpty);
      expect(_codes(_wishFields({'order': -1})), isNotEmpty);
      expect(_codes(_wishFields({'bogus': 1})), [
        'bogus:validation.unknown_field',
      ]);
      expect(_codes({'status': 'archived'}, patch: true), isEmpty);
    });
    test('entry rules: note needs body, link needs http(s) url', () {
      List<String> entry(Map<String, Object?> f) => validateEntityData(
        EntityKind.wishEntry,
        {'wishId': _id(9), ...f},
        currency: 'CAD',
      ).map((e) => '${e.field}:${e.code}').toList();
      expect(entry({'kind': 'note', 'body': 'hi'}), isEmpty);
      expect(entry({'kind': 'note', 'body': '  '}), [
        'body:validation.required',
      ]);
      expect(entry({'kind': 'note', 'body': 'x', 'url': 'https://a.co'}), [
        'url:validation.not_allowed',
      ]);
      expect(entry({'kind': 'link', 'url': 'https://a.co/x?y=1'}), isEmpty);
      expect(entry({'kind': 'link'}), ['url:validation.required']);
      for (final bad in [
        'javascript:alert(1)',
        'ftp://a.co',
        'https://',
        ' https://a.co',
        'not a url',
      ]) {
        expect(entry({'kind': 'link', 'url': bad}), isNotEmpty, reason: bad);
      }
    });
    test('controller rejects invalid input without changing state', () async {
      final c = _controller(1);
      await expectLater(
        c.addWish(title: '  '),
        throwsA(isA<DomainException>()),
      );
      await expectLater(
        c.addWish(title: 'a', targetDate: '2027-13-01'),
        throwsA(isA<DomainException>()),
      );
      await expectLater(
        c.addWish(
          title: 'a',
          estimate: const Money(5, currency: 'USD'),
        ),
        throwsA(isA<DomainException>()),
      );
      expect(c.wishes.active, isEmpty);
      await expectLater(c.completeWish(_id(77)), throwsArgumentError);
      await expectLater(c.deleteWish(_id(77)), throwsArgumentError);
    });
  });

  group('projection and lifecycle', () {
    test(
      'create, edit (including clearing optionals), complete, reopen',
      () async {
        final c = _controller(1);
        final id = await c.addWish(
          title: ' Bike ',
          notes: ' red ',
          estimate: const Money(45000),
          targetDate: '2027-05-01',
        );
        var w = c.wishes.wish(id)!;
        expect(
          [w.title, w.notes, w.estimate, w.targetDate, w.status, w.order],
          [
            'Bike',
            'red',
            const Money(45000),
            '2027-05-01',
            WishStatus.active,
            0,
          ],
        );
        await c.editWish(id, title: 'E-bike');
        w = c.wishes.wish(id)!;
        expect(
          [w.title, w.notes, w.estimate, w.targetDate],
          ['E-bike', null, null, null],
        );
        await c.completeWish(id);
        expect(c.wishes.active, isEmpty);
        expect(c.wishes.achieved.single.id, id);
        await c.reopenWish(id);
        expect(c.wishes.active.single.id, id);
        await c.setWishStatus(id, WishStatus.archived);
        expect(c.wishes.archived.single.id, id);
      },
    );

    test(
      'ordering: order asc, newest first on ties, reorder rewrites',
      () async {
        var ms = 0;
        final c = BudgetController(
          state: BudgetState.fold([]),
          deviceId: _id(1),
          memberId: _id(2),
          persist: (_) async {},
          now: () => DateTime.utc(2026, 12, 3, 0, 0, 0, ms += 10),
          nextId: (() {
            var n = 500;
            return () => _id(n++);
          })(),
        );
        final a = await c.addWish(title: 'A');
        final b = await c.addWish(title: 'B');
        final d = await c.addWish(title: 'C');
        expect(c.wishes.active.map((w) => w.title), ['C', 'B', 'A']);
        await c.reorderWishes([a, b, d]);
        expect(c.wishes.active.map((w) => w.title), ['A', 'B', 'C']);
        await c.moveWish(d, -2);
        expect(c.wishes.active.map((w) => w.title), ['C', 'A', 'B']);
        await c.moveWish(d, -5); // clamped
        expect(c.wishes.active.map((w) => w.title), ['C', 'A', 'B']);
        await expectLater(c.reorderWishes([a, a]), throwsArgumentError);
        await expectLater(c.reorderWishes([_id(1)]), throwsArgumentError);
      },
    );

    test('links and notes feed, reply parent, cascade on delete', () async {
      final c = _controller(1);
      final id = await c.addWish(title: 'Laptop');
      final n = await c.addWishNote(id, ' hi ');
      final l = await c.addWishLink(
        id,
        url: 'https://shop.example/x',
        title: 'Shop',
        price: const Money(99900),
        parentId: n,
      );
      final orphan = await c.addWishNote(id, 'r', parentId: _id(88));
      var entries = c.wishes.entries(id);
      expect(entries.map((e) => e.id), [n, l, orphan]);
      expect(entries[0].body, 'hi');
      expect(entries[1].parentId, n);
      expect(entries[1].price, const Money(99900));
      expect(entries[2].parentId, isNull);
      expect(c.wishes.wish(id)!.entryCount, 3);
      expect(c.wishes.wish(id)!.linkCount, 1);
      await c.editWishLink(l, url: 'https://b.example', title: null);
      expect(c.wishes.entry(l)!.linkTitle, isNull);
      expect(c.wishes.entry(l)!.price, isNull);
      await expectLater(c.editWishNote(l, 'x'), throwsArgumentError);
      await expectLater(
        c.editWishLink(n, url: 'https://a.co'),
        throwsArgumentError,
      );
      await c.editWishNote(n, 'edited');
      expect(c.wishes.entry(n)!.body, 'edited');
      await expectLater(c.editWishNote(n, ''), throwsA(isA<DomainException>()));
      await c.deleteWishEntry(orphan);
      expect(c.wishes.entries(id).length, 2);
      await c.deleteWish(id);
      expect(c.wishes.wish(id), isNull);
      expect(c.wishes.entries(id), isEmpty);
      expect(c.wishes.entry(n), isNull);
      expect(c.view.invalid, isEmpty);
    });

    test('delete removes only the target wish', () async {
      final c = _controller(1);
      final a = await c.addWish(title: 'A');
      final b = await c.addWish(title: 'B');
      await c.deleteWish(a);
      expect(c.wishes.active.map((w) => w.id), [b]);
    });
  });

  group('two-device convergence (AC-WISH-01 domain layer)', () {
    BudgetState fingerprintOf(BudgetController c) =>
        BudgetState.fold(c.operations);

    // Ledger order is canonical, not chronological: newest own op by HLC.
    BudgetOp latestOwn(BudgetController c) => c.operations
        .where((op) => op.deviceId == c.deviceId)
        .reduce((x, y) => x.hlc.compareTo(y.hlc) >= 0 ? x : y);

    Future<void> exchange(
      BudgetController a,
      BudgetController b, {
      required bool aFirst,
    }) async {
      final fromA = a.operations.toList(), fromB = b.operations.toList();
      if (aFirst) {
        await a.mergeRemote(fromB);
        await b.mergeRemote(fromA);
      } else {
        await b.mergeRemote(fromA);
        await a.mergeRemote(fromB);
      }
    }

    Future<(BudgetController, BudgetController, String)> seeded() async {
      final a = _controller(1, idBase: 1000, clockMs: 5);
      final id = await a.addWish(title: 'Bike', notes: 'base');
      final b = _controller(
        2,
        idBase: 2000,
        clockMs: 5,
        state: BudgetState.fromJson(
          jsonDecode(jsonEncode(BudgetState.fold(a.operations).toJson()))
              as Map<String, Object?>,
        ),
      );
      return (a, b, id);
    }

    for (final aFirst in [true, false]) {
      test(
        'concurrent field edits, status and feed converge (aFirst=$aFirst)',
        () async {
          final (a, b, id) = await seeded();
          // Concurrent: both edit title; A completes, B adds link and note.
          await a.editWish(id, title: 'Bike A', notes: 'base');
          await a.completeWish(id);
          await b.editWish(id, title: 'Bike B', notes: 'base');
          await b.addWishLink(id, url: 'https://b.example');
          await a.addWishNote(id, 'from a');
          await exchange(a, b, aFirst: aFirst);
          expect(fingerprintOf(a).fingerprint, fingerprintOf(b).fingerprint);
          expect(a.view.invalid, isEmpty);
          expect(a.wishes.wish(id)!.title, b.wishes.wish(id)!.title);
          expect(a.wishes.wish(id)!.status, WishStatus.achieved);
          expect(a.wishes.entries(id).length, 2);
          expect(
            a.wishes.entries(id).map((e) => e.id).toList(),
            b.wishes.entries(id).map((e) => e.id).toList(),
          );
        },
      );

      test(
        'concurrent delete vs edit converges identically (aFirst=$aFirst)',
        () async {
          final (a, b, id) = await seeded();
          await a.deleteWish(id);
          await b.editWish(id, title: 'Edited later');
          await b.addWishNote(id, 'late note');
          await exchange(a, b, aFirst: aFirst);
          expect(fingerprintOf(a).fingerprint, fingerprintOf(b).fingerprint);
          expect(a.wishes.wish(id)?.title, b.wishes.wish(id)?.title);
          expect(a.wishes.entries(id).length, b.wishes.entries(id).length);
          expect(a.view.invalid, isEmpty);
          expect(b.view.invalid, isEmpty);
        },
      );

      test(
        'concurrent reorders converge to one order (aFirst=$aFirst)',
        () async {
          final a = _controller(1, idBase: 1000, clockMs: 5);
          final x = await a.addWish(title: 'X');
          final y = await a.addWish(title: 'Y');
          final b = _controller(
            2,
            idBase: 2000,
            clockMs: 5,
            state: BudgetState.fold(a.operations),
          );
          await a.reorderWishes([x, y]);
          await b.reorderWishes([y, x]);
          await exchange(a, b, aFirst: aFirst);
          expect(
            a.wishes.active.map((w) => w.id).toList(),
            b.wishes.active.map((w) => w.id).toList(),
          );
          expect(fingerprintOf(a).fingerprint, fingerprintOf(b).fingerprint);
        },
      );
    }

    // RN e112797 packages/local-first/src/projection/projection.ts:25-27:
    // deltas carry only changed fields, so concurrent edits of different
    // fields of one wish both survive. The form always passes every field.
    for (final aFirst in [true, false]) {
      test(
        'form edits of different fields both survive (aFirst=$aFirst)',
        () async {
          final (a, b, id) = await seeded();
          final cad = a.view.currency;
          await a.editWish(
            id,
            title: 'Bike',
            notes: 'base',
            estimate: Money.parse('450.00', cad),
          );
          await b.editWish(id, title: 'Road bike', notes: 'base');
          final upserts = [
            for (final c in [a, b]) latestOwn(c).fields,
          ];
          expect(upserts[0]!.keys, ['estimate']);
          expect(upserts[1]!.keys, ['title']);
          await exchange(a, b, aFirst: aFirst);
          for (final c in [a, b]) {
            final wish = c.wishes.wish(id)!;
            expect(wish.title, 'Road bike');
            expect(wish.estimate, Money.parse('450.00', cad));
            expect(wish.notes, 'base');
          }
          expect(fingerprintOf(a).fingerprint, fingerprintOf(b).fingerprint);
        },
      );
    }

    test('an edit that changes nothing writes no op', () async {
      final (a, _, id) = await seeded();
      final before = a.operations.length;
      await a.editWish(id, title: ' Bike ', notes: 'base');
      expect(a.operations.length, before);
      await a.editWish(id, title: 'Bike', notes: null);
      expect(a.operations.length, before + 1);
      expect(latestOwn(a).fields, {'notes': null});
      expect(a.wishes.wish(id)!.notes, isNull);
    });

    test('merge result is the same for both exchange orders', () async {
      Future<String> run(bool aFirst) async {
        final (a, b, id) = await seeded();
        await a.editWish(id, title: 'A', notes: 'n1');
        await b.editWish(id, title: 'B', notes: 'n2');
        await exchange(a, b, aFirst: aFirst);
        return fingerprintOf(a).fingerprint;
      }

      expect(await run(true), await run(false));
    });
  });

  group('persisted ledger compatibility', () {
    test('pre-wish ledger JSON round-trips and accepts wishes', () async {
      final legacy = {
        'schemaVersion': 1,
        'ops': [
          BudgetOp(
            opId: _id(4),
            hlc: HlcClock(_id(1), wallMs: 1700000000000).stamp,
            deviceId: _id(1),
            memberId: _id(2),
            entity: EntityKind.account,
            entityId: _id(3),
            action: OpAction.upsert,
            fields: {
              'name': 'Main',
              'type': 'chequing',
              'openingBalance': const Money(100),
              'archived': false,
            },
          ).toJson(),
        ],
      };
      final decoded = BudgetState.fromJson(
        Map<String, Object?>.from(jsonDecode(jsonEncode(legacy)) as Map),
      );
      expect(jsonDecode(jsonEncode(decoded.toJson())), legacy);
      expect(decoded.view.accounts.single.name, 'Main');
      expect(WishBoard.from(decoded.view).active, isEmpty);
      // Enum order of existing members is persisted by name; names unchanged.
      expect(EntityKind.values.take(6).map((k) => k.name), [
        'account',
        'categoryGroup',
        'category',
        'monthBudget',
        'transaction',
        'settings',
      ]);
      final c = _controller(1, state: decoded);
      final id = await c.addWish(title: 'New');
      final back = BudgetState.fromJson(
        Map<String, Object?>.from(
          jsonDecode(jsonEncode(BudgetState.fold(c.operations).toJson()))
              as Map,
        ),
      );
      expect(WishBoard.from(back.view).wish(id)!.title, 'New');
      expect(back.view.accounts.single.name, 'Main');
    });
  });
}
