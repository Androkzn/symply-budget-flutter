// SyncScheduler failure recovery: membership loss stops sync (RN e112797
// membershipWatch), a repaired stale epoch retries exactly once (TRD §8
// Revoke), prepare runs before each round, and stop() waits for a round.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/domain/budget_controller.dart';
import 'package:symply_budget_flutter/sync/relay_api.dart';
import 'package:symply_budget_flutter/sync/sync_scheduler.dart';

import 'sync_scheduler_test.dart' show FakeEngine, device, member, settle;

BudgetController controller() => BudgetController(
  state: BudgetState.fold([]),
  deviceId: device,
  memberId: member,
  persist: (_) async {},
);

class Rig {
  Rig({this.recovery = SyncRecovery.none}) {
    scheduler = SyncScheduler(
      engineFor: (b) async {
        factoryCalls++;
        return engine;
      },
      prepare: (b) async {
        engine.log.add('prepare');
        final error = prepareError;
        if (error != null) throw error;
      },
      onFailure: (b, error) async {
        failures.add(error);
        engine.log.add('onFailure');
        return recovery;
      },
      maxRounds: 2,
      editDelay: Duration.zero,
    );
    addTearDown(scheduler.dispose);
  }

  SyncRecovery recovery;
  final engine = FakeEngine();
  late final SyncScheduler scheduler;
  final failures = <Object>[];
  Object? prepareError;
  int factoryCalls = 0;
}

void main() {
  test('membership loss stops the scheduler until another budget is '
      'attached', () async {
    final rig = Rig(recovery: SyncRecovery.stop);
    final budget = controller();
    addTearDown(budget.dispose);
    rig.engine.failSync = const RelayFailure(RelayFailureKind.notFound);
    rig.scheduler.attach(budget);
    await settle();
    expect(rig.engine.log, ['prepare', 'recover', 'sync', 'onFailure']);
    expect(rig.scheduler.phase, SyncPhase.stopped);

    rig.scheduler.resumed();
    await rig.scheduler.trigger();
    await settle();
    expect(rig.engine.log, hasLength(4), reason: 'no round after the stop');
    expect(rig.factoryCalls, 1);

    rig.engine.failSync = null;
    final next = controller();
    addTearDown(next.dispose);
    rig.scheduler.attach(next);
    await settle();
    expect(rig.scheduler.phase, SyncPhase.idle);
    expect(rig.factoryCalls, 2);
  });

  test('a repaired stale epoch retries the round exactly once', () async {
    final rig = Rig(recovery: SyncRecovery.retry);
    final budget = controller();
    addTearDown(budget.dispose);
    var attempts = 0;
    rig.engine.onSync = () {
      if (++attempts == 1) {
        rig.engine.failSync = const RelayFailure(RelayFailureKind.conflict);
      } else {
        rig.engine.failSync = null;
      }
    };
    rig.scheduler.attach(budget);
    await settle();
    expect(rig.engine.log, [
      'prepare',
      'recover',
      'sync',
      'onFailure',
      'prepare',
      'recover',
      'sync',
    ]);
    expect(rig.scheduler.phase, SyncPhase.idle);

    // Still failing after the retry: reported, handler not asked again.
    rig.engine
      ..log.clear()
      ..onSync = null
      ..failSync = const RelayFailure(RelayFailureKind.conflict);
    await rig.scheduler.trigger();
    expect(rig.engine.log.where((e) => e == 'onFailure'), hasLength(1));
    expect(rig.engine.log.where((e) => e == 'sync'), hasLength(2));
    expect(rig.scheduler.phase, SyncPhase.failed);
  });

  test('a failed prepare never blocks the round', () async {
    final rig = Rig();
    final budget = controller();
    addTearDown(budget.dispose);
    rig.prepareError = StateError('synthetic');
    rig.scheduler.attach(budget);
    await settle();
    expect(rig.engine.log, ['prepare', 'recover', 'sync']);
    expect(rig.scheduler.phase, SyncPhase.idle);
  });

  test('stop() waits for the in-flight round and runs no more', () async {
    final rig = Rig();
    final budget = controller();
    addTearDown(budget.dispose);
    final hold = Completer<void>();
    rig.engine.holdSync = hold;
    rig.scheduler.attach(budget);
    await settle();
    var stopped = false;
    final stop = rig.scheduler.stop().then((_) => stopped = true);
    await settle();
    expect(stopped, isFalse);
    hold.complete();
    await stop;
    rig.engine.holdSync = null;
    rig.scheduler.resumed();
    await settle();
    expect(rig.engine.log, ['prepare', 'recover', 'sync']);
    expect(rig.scheduler.budget, isNull);
  });
}
