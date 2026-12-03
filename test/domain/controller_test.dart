import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/domain/budget_controller.dart';

String _id(int value) =>
    '00000000-0000-4000-8000-${value.toRadixString(16).padLeft(12, '0')}';

final _deviceId = _id(1);
final _memberId = _id(2);
final _accountId = _id(3);

BudgetState _initialState() => BudgetState.fold([
  BudgetOp(
    opId: _id(4),
    hlc: HlcClock(_deviceId, wallMs: 1700000000000).stamp,
    deviceId: _deviceId,
    memberId: _memberId,
    entity: EntityKind.account,
    entityId: _accountId,
    action: OpAction.upsert,
    fields: {
      'name': 'Original account',
      'type': 'chequing',
      'openingBalance': const Money(12345),
      'archived': false,
    },
  ),
]);

class _PendingWrite {
  _PendingWrite(this.snapshot);

  final Map<String, Object?> snapshot;
  final completion = Completer<void>();

  BudgetState get ledger => BudgetState.fromJson(
    Map<String, Object?>.from(snapshot['ledger'] as Map),
  );
}

class _Harness {
  _Harness() {
    controller = BudgetController(
      state: _initialState(),
      deviceId: _deviceId,
      memberId: _memberId,
      persist: (snapshot) {
        final write = _PendingWrite(snapshot);
        writes.add(write);
        return write.completion.future;
      },
      now: () => DateTime.utc(2026, 12, 3),
      nextId: () => _id(_nextId++),
    );
  }

  var _nextId = 100;
  late final BudgetController controller;
  final writes = <_PendingWrite>[];

  Future<void> rename(String name) => controller.edit(
    entity: EntityKind.account,
    id: _accountId,
    fields: {'name': name},
  );

  String get name => controller.view.accounts.single.name;
}

void main() {
  test(
    'candidate is persisted before its plaintext view is published',
    () async {
      final h = _Harness();
      addTearDown(h.controller.dispose);
      final notifications = <({bool saving, String name})>[];
      h.controller.addListener(() {
        notifications.add((saving: h.controller.saving, name: h.name));
      });

      final pending = h.rename('Persisted account');

      expect(h.controller.saving, isTrue);
      expect(h.name, 'Original account');
      expect(notifications, [(saving: true, name: 'Original account')]);
      final write = h.writes.single;
      expect(write.snapshot['version'], 1);
      expect(write.snapshot['deviceId'], _deviceId);
      expect(write.snapshot['memberId'], _memberId);
      expect(write.ledger.view.accounts.single.name, 'Persisted account');
      expect(write.ledger.operations, hasLength(2));
      expect(accountBalance(h.controller.view, _accountId), const Money(12345));

      write.completion.complete();
      await pending;

      expect(h.controller.saving, isFalse);
      expect(h.name, 'Persisted account');
      expect(notifications, [
        (saving: true, name: 'Original account'),
        (saving: false, name: 'Persisted account'),
      ]);
    },
  );

  test(
    'failed write preserves the view and next edit excludes failed op',
    () async {
      final h = _Harness();
      addTearDown(h.controller.dispose);
      final before = canonicalJson(h.controller.view.accounts.single.toJson());
      final notifications = <String>[];
      h.controller.addListener(() => notifications.add(h.name));
      final failure = StateError('Synthetic disk failure');
      final pending = h.rename('Must not publish');
      final rejected = expectLater(pending, throwsA(same(failure)));

      h.writes.single.completion.completeError(failure);
      await rejected;

      expect(h.controller.saving, isFalse);
      expect(canonicalJson(h.controller.view.accounts.single.toJson()), before);
      expect(notifications, ['Original account', 'Original account']);
      final failedOpId = h.writes.first.ledger.operations
          .singleWhere((op) => op.fields?['name'] == 'Must not publish')
          .opId;

      final retry = h.rename('Retry saved');
      expect(h.controller.saving, isTrue);
      expect(h.name, 'Original account');
      final retryWrite = h.writes.last;
      expect(retryWrite.ledger.operations, hasLength(2));
      expect(
        retryWrite.ledger.operations.any((op) => op.opId == failedOpId),
        isFalse,
      );
      retryWrite.completion.complete();
      await retry;

      expect(h.name, 'Retry saved');
      expect(h.controller.saving, isFalse);
    },
  );

  test(
    'synchronously throwing persistence also permits a future edit',
    () async {
      var attempt = 0;
      var nextId = 100;
      final failure = StateError('Synthetic synchronous write failure');
      final controller = BudgetController(
        state: _initialState(),
        deviceId: _deviceId,
        memberId: _memberId,
        now: () => DateTime.utc(2026, 12, 3),
        nextId: () => _id(nextId++),
        persist: (_) {
          if (attempt++ == 0) throw failure;
          return Future<void>.value();
        },
      );
      addTearDown(controller.dispose);

      await expectLater(
        controller.edit(
          entity: EntityKind.account,
          id: _accountId,
          fields: {'name': 'Failed'},
        ),
        throwsA(same(failure)),
      );
      expect(controller.saving, isFalse);
      expect(controller.view.accounts.single.name, 'Original account');

      await controller.edit(
        entity: EntityKind.account,
        id: _accountId,
        fields: {'name': 'Saved later'},
      );
      expect(controller.view.accounts.single.name, 'Saved later');
      expect(controller.saving, isFalse);
      expect(attempt, 2);
    },
  );

  for (final dispose in [false, true]) {
    for (final writeFails in [false, true]) {
      final lifecycle = dispose ? 'dispose' : 'lock';
      final outcome = writeFails ? 'fails' : 'succeeds';
      test(
        '$lifecycle during pending write cannot republish when write $outcome',
        () async {
          final h = _Harness();
          if (!dispose) addTearDown(h.controller.dispose);
          var notifications = 0;
          final publishedNames = <String>[];
          h.controller.addListener(() {
            notifications++;
            if (!h.controller.locked) publishedNames.add(h.name);
          });
          final pending = h.rename('Late plaintext');
          final failure = StateError('Synthetic late write failure');
          // Attach the error expectation before completing the pending write.
          final settled = writeFails
              ? expectLater(pending, throwsA(same(failure)))
              : pending;
          expect(h.writes, hasLength(1));
          expect(h.controller.saving, isTrue);

          if (dispose) {
            h.controller.dispose();
          } else {
            h.controller.lock();
          }
          final countAfterLifecycle = notifications;
          expect(h.controller.locked, isTrue);
          expect(() => h.controller.view, throwsStateError);

          if (writeFails) {
            h.writes.single.completion.completeError(failure);
          } else {
            h.writes.single.completion.complete();
          }
          await settled;

          expect(h.controller.locked, isTrue);
          expect(h.controller.saving, isFalse);
          expect(() => h.controller.view, throwsStateError);
          expect(() => h.controller.summary('2026-12'), throwsStateError);
          expect(publishedNames, ['Original account']);
          expect(notifications, countAfterLifecycle + (dispose ? 0 : 1));
          await expectLater(
            h.rename('Forbidden after lifecycle'),
            throwsStateError,
          );
          expect(h.writes, hasLength(1));
        },
      );
    }
  }

  test(
    'concurrent duplicate submit is rejected without blocking later edits',
    () async {
      final h = _Harness();
      addTearDown(h.controller.dispose);
      var notifications = 0;
      h.controller.addListener(() => notifications++);

      final first = h.rename('First saved');
      await expectLater(h.rename('First saved'), throwsStateError);
      expect(h.writes, hasLength(1));
      expect(notifications, 1);
      expect(h.controller.saving, isTrue);
      expect(h.name, 'Original account');

      h.writes.first.completion.complete();
      await first;
      expect(h.name, 'First saved');
      expect(h.controller.saving, isFalse);

      final later = h.rename('Later saved');
      expect(h.writes, hasLength(2));
      expect(h.name, 'First saved');
      expect(h.writes.last.ledger.operations, hasLength(3));
      h.writes.last.completion.complete();
      await later;

      expect(h.name, 'Later saved');
      expect(h.controller.saving, isFalse);
      expect(notifications, 4);
    },
  );
}
