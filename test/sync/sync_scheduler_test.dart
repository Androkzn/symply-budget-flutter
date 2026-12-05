// SyncScheduler orchestration (SB-SYNC-1 offline ops sync, SB-SYNC-3 history
// via pulled rounds). The engine is a recording fake; RelayEngine itself is
// covered by test/sync_engine/relay_engine_test.dart.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/domain/budget_controller.dart';
import 'package:symply_budget_flutter/sync/relay_api.dart';
import 'package:symply_budget_flutter/sync/relay_engine.dart';
import 'package:symply_budget_flutter/sync/sync_scheduler.dart';

const device = '00000000-0000-4000-8000-000000000001';
const member = '00000000-0000-4000-8000-000000000002';

class FakeEngine extends Fake implements RelayEngine {
  final log = <String>[];
  bool more = false;
  Object? failSync;
  Completer<void>? holdSync;
  void Function()? onSync;

  @override
  Future<int> recover() async {
    log.add('recover');
    return 0;
  }

  @override
  Future<RelaySyncResult> synchronize() async {
    log.add('sync');
    onSync?.call();
    final hold = holdSync;
    if (hold != null) await hold.future;
    final failure = failSync;
    if (failure != null) throw failure;
    return RelaySyncResult(
      received: 0,
      applied: 0,
      quarantined: 0,
      deferred: 0,
      sent: 0,
      moreWork: more,
    );
  }
}

class Harness {
  Harness({this.bound = true}) {
    budget = BudgetController(
      state: BudgetState.fold([]),
      deviceId: device,
      memberId: member,
      persist: (snapshot) async => persisted = jsonEncode(snapshot),
    );
    scheduler = SyncScheduler(
      engineFor: (b) async {
        factoryCalls++;
        expect(b, same(budget));
        return bound ? engine : null;
      },
      maxRounds: 3,
      editDelay: Duration.zero,
    );
    addTearDown(scheduler.dispose);
  }

  bool bound;
  final engine = FakeEngine();
  late final BudgetController budget;
  late final SyncScheduler scheduler;
  int factoryCalls = 0;
  String? persisted;
}

Future<void> settle() => pumpEventQueue(times: 50);

void main() {
  test('startup/unlock: recover runs before synchronize', () async {
    final h = Harness();
    h.scheduler.attach(h.budget);
    await settle();
    expect(h.engine.log, ['recover', 'sync']);
    expect(h.scheduler.phase, SyncPhase.idle);
  });

  test('app resume triggers recover then synchronize again', () async {
    final h = Harness();
    h.scheduler.attach(h.budget);
    await settle();
    h.scheduler.resumed();
    await settle();
    expect(h.engine.log, ['recover', 'sync', 'recover', 'sync']);
    expect(h.factoryCalls, 1, reason: 'engine is reused for the same budget');
  });

  test('a durable local edit queues (recover) and schedules a sync', () async {
    final h = Harness();
    h.scheduler.attach(h.budget);
    await settle();
    h.engine.log.clear();
    await h.budget.addAccount('Synthetic', const Money(100));
    expect(h.persisted, isNotNull, reason: 'edit is durable before sync');
    await settle();
    expect(h.engine.log, ['recover', 'sync']);
  });

  test(
    'a remote merge (no new own op) does not schedule another round',
    () async {
      final h = Harness();
      h.scheduler.attach(h.budget);
      await settle();
      h.engine.log.clear();
      await h.budget.mergeRemote([
        BudgetOp(
          opId: '00000000-0000-4000-8000-000000000050',
          hlc: HlcClock(
            '00000000-0000-4000-8000-000000000009',
            wallMs: 1700000000000,
            counter: 1,
          ).stamp,
          deviceId: '00000000-0000-4000-8000-000000000009',
          memberId: '00000000-0000-4000-8000-000000000008',
          entity: EntityKind.account,
          entityId: '00000000-0000-4000-8000-000000000020',
          action: OpAction.upsert,
          fields: {
            'name': 'Remote',
            'type': 'chequing',
            'openingBalance': const Money(1),
            'archived': false,
          },
        ),
      ]);
      await settle();
      expect(h.engine.log, isEmpty);
    },
  );

  test('moreWork repeats rounds up to the bound, then waits', () async {
    final h = Harness();
    h.engine.more = true;
    h.scheduler.attach(h.budget);
    await settle();
    expect(h.engine.log, ['recover', 'sync', 'sync', 'sync']);
    expect(h.scheduler.moreWork, isTrue);
    await settle();
    expect(h.engine.log, hasLength(4), reason: 'no unbounded loop');
    h.engine.more = false;
    h.scheduler.resumed();
    await settle();
    expect(h.engine.log.skip(4), ['recover', 'sync']);
    expect(h.scheduler.moreWork, isFalse);
  });

  test('relay failure keeps local data and is not retried in a loop', () async {
    final h = Harness();
    await h.budget.addAccount('Kept', const Money(500));
    final ledger = h.persisted;
    final ops = h.budget.operations.length;
    h.engine.failSync = const RelayFailure(RelayFailureKind.unavailable);
    h.scheduler.attach(h.budget);
    await settle();
    expect(h.engine.log, ['recover', 'sync']);
    expect(h.scheduler.phase, SyncPhase.failed);
    expect(h.scheduler.lastError, isA<RelayFailure>());
    await settle();
    expect(h.engine.log, hasLength(2), reason: 'no tight retry loop');
    expect(h.persisted, ledger);
    expect(h.budget.operations, hasLength(ops));
    expect(h.budget.locked, isFalse);

    h.engine.failSync = null;
    h.scheduler.resumed();
    await settle();
    expect(h.engine.log.skip(2), ['recover', 'sync']);
    expect(h.scheduler.phase, SyncPhase.idle);
    expect(h.scheduler.lastError, isNull);
  });

  test('a locked budget stops the loop and ignores later triggers', () async {
    final h = Harness();
    h.engine.more = true;
    h.engine.onSync = () {
      if (!h.budget.locked) h.budget.lock();
    };
    h.scheduler.attach(h.budget);
    await settle();
    expect(h.engine.log, ['recover', 'sync'], reason: 'stops after lock');
    expect(h.scheduler.budget, isNull);
    h.scheduler.resumed();
    await settle();
    expect(h.engine.log, hasLength(2));
  });

  test('attach(null) (vault locked) detaches and stops scheduling', () async {
    final h = Harness();
    h.scheduler.attach(h.budget);
    await settle();
    h.scheduler.attach(null);
    h.scheduler.resumed();
    await h.budget.addAccount('After lock', const Money(1));
    await settle();
    expect(h.engine.log, ['recover', 'sync']);
  });

  test(
    'unbound budget is a no-op and asks again on the next trigger',
    () async {
      final h = Harness(bound: false);
      h.scheduler.attach(h.budget);
      await settle();
      expect(h.engine.log, isEmpty);
      expect(h.scheduler.phase, SyncPhase.unbound);
      expect(h.factoryCalls, 1);
      h.bound = true; // e.g. after provisioning
      h.scheduler.resumed();
      await settle();
      expect(h.factoryCalls, 2);
      expect(h.engine.log, ['recover', 'sync']);
    },
  );

  test(
    'triggers during a round coalesce into exactly one more round',
    () async {
      final h = Harness();
      h.engine.holdSync = Completer<void>();
      h.scheduler.attach(h.budget);
      await settle();
      h.scheduler.resumed();
      h.scheduler.resumed();
      h.scheduler.resumed();
      final hold = h.engine.holdSync!;
      h.engine.holdSync = null;
      hold.complete();
      await settle();
      expect(h.engine.log, ['recover', 'sync', 'recover', 'sync']);
    },
  );

  test('a rebuilt controller re-attaches with a fresh engine; the old one '
      'is never synced again', () async {
    final h = Harness();
    h.scheduler.attach(h.budget);
    await settle();
    final rebuilt = BudgetController(
      state: BudgetState.fold([]),
      deviceId: device,
      memberId: member,
      persist: (_) async {},
    );
    final second = FakeEngine();
    final scheduler = SyncScheduler(
      engineFor: (b) async => identical(b, rebuilt) ? second : h.engine,
      editDelay: Duration.zero,
    );
    addTearDown(scheduler.dispose);
    scheduler.attach(h.budget);
    await settle();
    h.budget.lock();
    scheduler.attach(rebuilt);
    await settle();
    expect(second.log, ['recover', 'sync']);
    final before = h.engine.log.length;
    scheduler.resumed();
    await settle();
    expect(h.engine.log, hasLength(before));
    expect(second.log, ['recover', 'sync', 'recover', 'sync']);
  });
}
