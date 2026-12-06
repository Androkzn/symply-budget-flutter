// AC-BG-01 / SB-NATIVE-3: background sync entry (pure Dart layer, fakes).
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/domain/budget_controller.dart';
import 'package:symply_budget_flutter/sync/background_sync.dart';
import 'package:symply_budget_flutter/sync/relay_engine.dart';
import 'package:symply_budget_flutter/sync/sync_scheduler.dart';

const device = '00000000-0000-4000-8000-000000000001';
const member = '00000000-0000-4000-8000-000000000002';

class FakeEngine extends Fake implements RelayEngine {
  final log = <String>[];
  Object? failSync;
  Completer<void>? holdSync;

  @override
  Future<int> recover() async {
    log.add('recover');
    return 0;
  }

  @override
  Future<RelaySyncResult> synchronize() async {
    log.add('sync');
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
      moreWork: false,
    );
  }
}

class H {
  H({this.bound = true}) {
    budget = BudgetController(
      state: BudgetState.fold([]),
      deviceId: device,
      memberId: member,
      persist: (s) async => jsonEncode(s),
    );
    scheduler = SyncScheduler(
      engineFor: (_) async => bound ? engine : null,
      editDelay: Duration.zero,
    );
    addTearDown(scheduler.dispose);
    task = BackgroundSyncTask(
      scheduler: scheduler,
      hasSession: () => session,
      isOnline: () async => online,
      connectivityTimeout: const Duration(milliseconds: 50),
    );
  }
  final bool bound;
  final engine = FakeEngine();
  late final BudgetController budget;
  late final SyncScheduler scheduler;
  late final BackgroundSyncTask task;
  bool session = true;
  bool? online = true;
}

void main() {
  test('constants mirror RN (15 min periodic, task name)', () {
    expect(BackgroundSyncTask.interval, const Duration(minutes: 15));
    expect(BackgroundSyncTask.taskName, 'symply-budget.background-sync');
  });

  test('unlocked + session + online: one recover then sync round', () async {
    final h = H();
    h.scheduler.attach(h.budget);
    await pumpEventQueue();
    h.engine.log.clear();
    final r = await h.task.run();
    expect(r.status, BackgroundSyncStatus.synced);
    expect(h.engine.log, ['recover', 'sync']);
    expect(r.shouldRetry, isFalse);
  });

  test('skips when vault locked / never attached', () async {
    final h = H();
    final r = await h.task.run();
    expect(r.skip, BackgroundSkip.locked);
    expect(h.engine.log, isEmpty);
  });

  test('skips when budget is locked after attach', () async {
    final h = H();
    h.scheduler.attach(h.budget);
    await pumpEventQueue();
    h.engine.log.clear();
    h.budget.lock();
    final r = await h.task.run();
    expect(r.skip, BackgroundSkip.locked);
    expect(h.engine.log, isEmpty);
  });

  test('skips without session', () async {
    final h = H()..session = false;
    h.scheduler.attach(h.budget);
    await pumpEventQueue();
    h.engine.log.clear();
    final r = await h.task.run();
    expect(r.skip, BackgroundSkip.noSession);
    expect(h.engine.log, isEmpty);
  });

  test('skips offline; no engine work', () async {
    final h = H()..online = false;
    h.scheduler.attach(h.budget);
    await pumpEventQueue();
    h.engine.log.clear();
    final r = await h.task.run();
    expect(r.skip, BackgroundSkip.offline);
    expect(r.shouldRetry, isFalse);
    expect(h.engine.log, isEmpty);
  });

  test('unknown or hung connectivity still attempts the sync', () async {
    final h = H()..online = null;
    h.scheduler.attach(h.budget);
    await pumpEventQueue();
    h.engine.log.clear();
    expect((await h.task.run()).status, BackgroundSyncStatus.synced);

    final hung = BackgroundSyncTask(
      scheduler: h.scheduler,
      hasSession: () => true,
      isOnline: () => Completer<bool?>().future,
      connectivityTimeout: const Duration(milliseconds: 20),
    );
    h.engine.log.clear();
    expect((await hung.run()).status, BackgroundSyncStatus.synced);
    expect(h.engine.log, ['recover', 'sync']);
  });

  test('concurrent background wakes share one round (single-flight)', () async {
    final h = H();
    h.scheduler.attach(h.budget);
    await pumpEventQueue();
    h.engine.log.clear();
    h.engine.holdSync = Completer<void>();
    final a = h.task.run();
    final b = h.task.run();
    expect(identical(a, b), isTrue);
    await pumpEventQueue();
    h.engine.holdSync!.complete();
    await Future.wait([a, b]);
    expect(h.engine.log, ['recover', 'sync']);
  });

  test(
    'never overlaps a foreground round: skips busy, no extra round',
    () async {
      final h = H();
      h.engine.holdSync = Completer<void>();
      h.scheduler.attach(h.budget); // foreground round starts and holds
      await pumpEventQueue();
      expect(h.scheduler.inFlight, isTrue);
      final r = await h.task.run();
      expect(r.skip, BackgroundSkip.busy);
      h.engine.holdSync!.complete();
      await pumpEventQueue();
      expect(h.engine.log, ['recover', 'sync']);
    },
  );

  test(
    'joinInFlight reports the already-running round without a second',
    () async {
      final h = H();
      h.engine.holdSync = Completer<void>();
      h.scheduler.attach(h.budget);
      await pumpEventQueue();
      final run = h.task.run(joinInFlight: true);
      h.engine.holdSync!.complete();
      expect((await run).status, BackgroundSyncStatus.synced);
      expect(h.engine.log, ['recover', 'sync']);
    },
  );

  test('kill mid-round then retry: next run re-runs recover+sync', () async {
    final h = H();
    h.scheduler.attach(h.budget);
    await pumpEventQueue();
    h.engine.log.clear();
    h.engine.failSync = StateError('process killed mid-round');
    final first = await h.task.run();
    expect(first.status, BackgroundSyncStatus.failed);
    expect(first.shouldRetry, isTrue);
    h.engine.failSync = null;
    final second = await h.task.run();
    expect(second.status, BackgroundSyncStatus.synced);
    expect(h.engine.log, ['recover', 'sync', 'recover', 'sync']);
  });

  test('repeated runs are idempotent (each a fresh bounded round)', () async {
    final h = H();
    h.scheduler.attach(h.budget);
    await pumpEventQueue();
    h.engine.log.clear();
    await h.task.run();
    await h.task.run();
    expect(h.engine.log, ['recover', 'sync', 'recover', 'sync']);
  });

  test('no bound household is a skip, not a failure', () async {
    final h = H(bound: false);
    h.scheduler.attach(h.budget);
    await pumpEventQueue();
    final r = await h.task.run();
    expect(r.skip, BackgroundSkip.noHousehold);
    expect(r.shouldRetry, isFalse);
  });

  group('vault exclusion around the round (AC-BG-01)', () {
    SyncScheduler withExclusive(FakeEngine engine, SyncExclusive exclusive) {
      final scheduler = SyncScheduler(
        engineFor: (_) async => engine,
        exclusive: exclusive,
        editDelay: Duration.zero,
      );
      addTearDown(scheduler.dispose);
      return scheduler;
    }

    test(
      'the whole round (recover + sync) runs inside the exclusion',
      () async {
        final engine = FakeEngine();
        final scheduler = withExclusive(engine, (round) async {
          engine.log.add('lock');
          await round();
          engine.log.add('unlock');
        });
        final h = H();
        scheduler.attach(h.budget);
        await scheduler.settled;
        expect(engine.log, ['lock', 'recover', 'sync', 'unlock']);
        expect(scheduler.phase, SyncPhase.idle);
      },
    );

    test('a busy vault fails the round without engine work; next trigger '
        'retries', () async {
      final engine = FakeEngine();
      var busy = true;
      final scheduler = withExclusive(engine, (round) async {
        if (busy) throw StateError('VaultBusy');
        await round();
      });
      final h = H();
      scheduler.attach(h.budget);
      await scheduler.settled;
      expect(scheduler.phase, SyncPhase.failed);
      expect(engine.log, isEmpty);
      busy = false;
      await scheduler.trigger();
      expect(scheduler.phase, SyncPhase.idle);
      expect(engine.log, ['recover', 'sync']);
    });
  });
}
