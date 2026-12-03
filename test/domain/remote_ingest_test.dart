import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/domain/budget_controller.dart';

String id(int n) => '00000000-0000-4000-8000-${n.toString().padLeft(12, '0')}';
const nowMs = 1796256000000;

BudgetOp op(int n, Map<String, Object?> fields, {int? wall}) => BudgetOp(
  opId: id(n),
  hlc: HlcClock(id(9), wallMs: wall ?? nowMs, counter: n).stamp,
  deviceId: id(9),
  memberId: id(2),
  entity: EntityKind.account,
  entityId: id(3),
  action: OpAction.upsert,
  fields: fields,
);

BudgetState initial() => BudgetState.fold([
  op(4, {
    'name': 'Original',
    'type': 'chequing',
    'openingBalance': const Money(10000),
    'archived': false,
  }, wall: nowMs - 1000),
]);

class Harness {
  Harness() {
    controller = BudgetController(
      state: initial(),
      deviceId: id(1),
      memberId: id(2),
      now: () => DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true),
      nextId: () => id(_next++),
      persist: (snapshot) {
        snapshots.add(snapshot);
        final write = Completer<void>();
        writes.add(write);
        return write.future;
      },
    );
  }
  late final BudgetController controller;
  int _next = 100;
  final snapshots = <Map<String, Object?>>[];
  final writes = <Completer<void>>[];
  Future<void> local() => controller.edit(
    entity: EntityKind.account,
    id: id(3),
    fields: {'name': 'Local'},
  );
  BudgetState saved(int n) => BudgetState.fromJson(
    Map<String, Object?>.from(snapshots[n]['ledger'] as Map),
  );
}

Future<void> flush() => Future<void>.delayed(Duration.zero);

void main() {
  test(
    'remote ledger and checkpoint commit before plaintext publication',
    () async {
      final h = Harness();
      addTearDown(h.controller.dispose);
      final pending = h.controller.mergeRemote(
        [
          op(5, {'name': 'Remote'}),
        ],
        extraSnapshot: {
          'relayInbox': {'after': 12},
        },
      );
      expect(h.controller.view.accounts.single.name, 'Original');
      expect(h.controller.saving, isTrue);
      expect(h.saved(0).view.accounts.single.name, 'Remote');
      expect(h.snapshots.single['relayInbox'], {'after': 12});
      expect(h.snapshots.single['deviceId'], id(1));
      h.writes.single.complete();
      await pending;
      expect(h.controller.view.accounts.single.name, 'Remote');
      expect(h.controller.operations, hasLength(2));
      expect(() => h.controller.operations.clear(), throwsUnsupportedError);
    },
  );

  test('remote waits for local save and retains both operations', () async {
    final h = Harness();
    addTearDown(h.controller.dispose);
    final local = h.local();
    final input = [
      op(5, {'archived': true}),
    ];
    final metadata = {
      'relayInbox': {'after': 3},
    };
    final remote = h.controller.mergeRemote(input, extraSnapshot: metadata);
    input.clear();
    metadata['relayInbox']!['after'] = 999;
    expect(h.writes, hasLength(1));
    h.writes.first.complete();
    await local;
    await flush();
    expect(h.writes, hasLength(2));
    expect(h.saved(1).view.accounts.single.name, 'Local');
    expect(h.saved(1).view.accounts.single.archived, isTrue);
    expect(h.snapshots.last['relayInbox'], {'after': 3});
    h.writes.last.complete();
    await remote;
    expect(h.controller.operations, hasLength(3));
  });

  test('two remote writers serialize and never replace each other', () async {
    final h = Harness();
    addTearDown(h.controller.dispose);
    final first = h.controller.mergeRemote([
      op(5, {'name': 'Remote'}),
    ]);
    final second = h.controller.mergeRemote([
      op(6, {'archived': true}),
    ]);
    final third = h.controller.mergeRemote([
      op(7, {'type': 'savings'}),
    ]);
    expect(h.writes, hasLength(1));
    h.writes.first.complete();
    await first;
    await flush();
    expect(h.writes, hasLength(2));
    h.writes[1].complete();
    await second;
    await flush();
    expect(h.writes, hasLength(3));
    h.writes[2].complete();
    await third;
    expect(h.controller.operations, hasLength(4));
    expect(h.controller.view.accounts.single.name, 'Remote');
    expect(h.controller.view.accounts.single.archived, isTrue);
    expect(
      h.saved(2).fingerprint,
      BudgetState.fold([
        ...initial().operations,
        op(5, {'name': 'Remote'}),
        op(6, {'archived': true}),
        op(7, {'type': 'savings'}),
      ]).fingerprint,
    );
  });

  test(
    'failed remote write preserves view and clock; later local edit works',
    () async {
      final h = Harness();
      final control = Harness();
      addTearDown(h.controller.dispose);
      addTearDown(control.controller.dispose);
      final failed = h.controller.mergeRemote([
        op(500, {'name': 'Unsaved'}),
      ]);
      final rejected = expectLater(failed, throwsStateError);
      h.writes.single.completeError(StateError('Synthetic write failure'));
      await rejected;
      expect(h.controller.view.accounts.single.name, 'Original');
      final local = h.local();
      final controlLocal = control.local();
      expect(h.saved(1).fingerprint, control.saved(0).fingerprint);
      h.writes.last.complete();
      control.writes.single.complete();
      await Future.wait([local, controlLocal]);
    },
  );

  test(
    'queued remote can proceed after failed local commit without retaining it',
    () async {
      final h = Harness();
      addTearDown(h.controller.dispose);
      final local = expectLater(h.local(), throwsStateError);
      final remote = h.controller.mergeRemote([
        op(5, {'archived': true}),
      ]);
      h.writes.first.completeError(StateError('Synthetic local failure'));
      await local;
      await flush();
      expect(h.saved(1).view.accounts.single.name, 'Original');
      expect(h.saved(1).operations, hasLength(2));
      h.writes.last.complete();
      await remote;
    },
  );

  for (final dispose in [false, true]) {
    test(
      '${dispose ? 'dispose' : 'lock'} denies queued merge and late publication',
      () async {
        final h = Harness();
        if (!dispose) addTearDown(h.controller.dispose);
        final first = h.controller.mergeRemote([
          op(5, {'name': 'Late'}),
        ]);
        final queued = expectLater(
          h.controller.mergeRemote([
            op(6, {'archived': true}),
          ]),
          throwsStateError,
        );
        if (dispose) {
          h.controller.dispose();
        } else {
          h.controller.lock();
        }
        h.writes.single.complete();
        await first;
        await queued;
        expect(h.writes, hasLength(1));
        expect(h.controller.locked, isTrue);
        expect(() => h.controller.operations, throwsStateError);
      },
    );
  }

  test(
    'canonical duplicates commit checkpoint without advancing HLC again',
    () async {
      final h = Harness();
      final control = Harness();
      addTearDown(h.controller.dispose);
      addTearDown(control.controller.dispose);
      final remote = op(5, {'name': 'Remote'});
      for (final harness in [h, control]) {
        final saved = harness.controller.mergeRemote([remote]);
        harness.writes.last.complete();
        await saved;
      }
      final replay = h.controller.mergeRemote(
        [remote, remote],
        extraSnapshot: {
          'relayInbox': {'after': 20},
        },
      );
      h.writes.last.complete();
      await replay;
      expect(h.controller.operations, hasLength(2));
      expect(h.snapshots.last['relayInbox'], {'after': 20});
      final local = h.local();
      final controlLocal = control.local();
      expect(h.saved(2).fingerprint, control.saved(1).fingerprint);
      h.writes.last.complete();
      control.writes.last.complete();
      await Future.wait([local, controlLocal]);
    },
  );

  test(
    'future HLC uses existing non-adoption rule for the local clock',
    () async {
      final h = Harness();
      addTearDown(h.controller.dispose);
      final remote = h.controller.mergeRemote([
        op(5, {'archived': true}, wall: nowMs + 300001),
      ]);
      h.writes.single.complete();
      await remote;
      final local = h.local();
      final localOp = h
          .saved(1)
          .operations
          .singleWhere((op) => op.deviceId == id(1));
      expect(HlcClock.parse(localOp.hlc).wallMs, nowMs);
      h.writes.last.complete();
      await local;
    },
  );

  test(
    'invalid partial projection and protected snapshot fields never persist',
    () async {
      final h = Harness();
      addTearDown(h.controller.dispose);
      for (final key in ['version', 'deviceId', 'memberId', 'ledger']) {
        await expectLater(
          h.controller.mergeRemote([], extraSnapshot: {key: 'bad'}),
          throwsArgumentError,
        );
      }
      final partial = BudgetOp(
        opId: id(20),
        hlc: HlcClock(id(9), wallMs: nowMs).stamp,
        deviceId: id(9),
        memberId: id(2),
        entity: EntityKind.account,
        entityId: id(21),
        action: OpAction.upsert,
        fields: {'name': 'Partial'},
      );
      await expectLater(
        h.controller.mergeRemote([partial]),
        throwsA(isA<DomainException>()),
      );
      expect(h.writes, isEmpty);
      expect(h.controller.view.accounts.single.name, 'Original');
      expect(h.controller.saving, isFalse);
    },
  );
}
