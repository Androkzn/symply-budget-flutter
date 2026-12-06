import 'dart:async';

import 'package:flutter/foundation.dart';

import '../domain/budget_controller.dart';
import 'relay_engine.dart';

/// Resolves the engine for the household the vault currently binds, or null
/// when the budget is unbound (personal) or sync cannot be composed yet.
/// A null result is not cached: the next trigger asks again.
typedef SyncEngineFactory = Future<RelayEngine?> Function(
  BudgetController budget,
);

enum SyncPhase {
  idle,
  unbound,
  syncing,
  failed,

  /// The owner reported that this budget's household membership ended.
  /// No further round runs until a different budget is attached.
  stopped,
}

/// What the owner decided about a failed round.
enum SyncRecovery {
  /// Report the failure; the next trigger tries again.
  none,

  /// Something was repaired (e.g. a newer key epoch installed): run the
  /// round once more now.
  retry,

  /// Membership ended: stop syncing this budget.
  stop,
}

/// Runs before each round (e.g. finishing an interrupted key rotation).
/// Best effort: a failure here never blocks the round.
typedef SyncPrepare = Future<void> Function(BudgetController budget);

/// Runs one whole round (prepare + recover + synchronize) under an exclusion
/// shared with other engines on the same vault (AC-BG-01). Throws (for example
/// `VaultBusy`) when the round could not start; the failure path handles it.
typedef SyncExclusive = Future<void> Function(Future<void> Function() round);

/// Classifies a failed round. Called at most once per round.
typedef SyncFailureHandler = Future<SyncRecovery> Function(
  BudgetController budget,
  Object error,
);

/// Schedules relay rounds for the unlocked budget (SB-SYNC-1, SB-SYNC-3).
///
/// * [attach] on unlock / controller rebuild: recover, then synchronize.
/// * [resumed] on app resume: recover, then synchronize.
/// * A durable local edit (a new own operation on the controller): recover
///   (queues it from the durable ledger, idempotently), then synchronize.
/// * `moreWork` rounds repeat at most [maxRounds] times per trigger; the rest
///   waits for the next trigger.
/// * Failures never touch local data and are never retried in a loop: the
///   next trigger tries again. [onFailure] may ask for exactly one immediate
///   retry (after repairing keys) or [SyncRecovery.stop] (membership ended).
/// * A locked controller (or [attach] with null) stops everything; an unbound
///   budget is a no-op.
class SyncScheduler extends ChangeNotifier {
  SyncScheduler({
    required this.engineFor,
    this.prepare,
    this.onFailure,
    this.exclusive,
    this.maxRounds = 4,
    this.editDelay = const Duration(milliseconds: 300),
  }) : assert(maxRounds > 0);

  final SyncEngineFactory engineFor;
  final SyncPrepare? prepare;
  final SyncFailureHandler? onFailure;
  final SyncExclusive? exclusive;
  final int maxRounds;
  final Duration editDelay;

  BudgetController? _budget;
  RelayEngine? _engine;
  int _generation = 0;
  int _ownOps = 0;
  Future<void>? _flight;
  bool _again = false;
  Timer? _editTimer;
  bool _disposed = false;
  bool _stopped = false;

  SyncPhase _phase = SyncPhase.idle;
  SyncPhase get phase => _phase;
  Object? _lastError;
  Object? get lastError => _lastError;

  /// The last trigger stopped at [maxRounds] with work left.
  bool _moreWork = false;
  bool get moreWork => _moreWork;

  /// Whether a round is in flight right now (foreground or background).
  bool get inFlight => _flight != null;

  /// Completes when the current round (if any) has finished.
  Future<void> get settled => _flight ?? Future<void>.value();
  BudgetController? get budget => _budget;

  void attach(BudgetController? budget) {
    if (_disposed || identical(budget, _budget)) return;
    _detach();
    if (budget == null || budget.locked) return;
    _budget = budget;
    _ownOps = _countOwn(budget);
    budget.addListener(_budgetChanged);
    unawaited(trigger());
  }

  void resumed() => unawaited(trigger());

  /// Detach and wait for an in-flight round to finish, so the caller can
  /// change the household binding without a round racing it. Re-[attach] a
  /// budget to sync again.
  Future<void> stop() async {
    final flight = _flight;
    _detach();
    if (flight != null) await flight;
  }

  void _detach() {
    _budget?.removeListener(_budgetChanged);
    _budget = null;
    _engine = null;
    _generation++;
    _again = false;
    _editTimer?.cancel();
    _editTimer = null;
    _stopped = false;
    _setPhase(SyncPhase.idle);
  }

  int _countOwn(BudgetController budget) {
    if (budget.locked) return 0;
    return budget.operations
        .where((op) => op.deviceId == budget.deviceId)
        .length;
  }

  void _budgetChanged() {
    final budget = _budget;
    if (budget == null) return;
    if (budget.locked) {
      _detach();
      return;
    }
    if (budget.saving) return;
    final own = _countOwn(budget);
    final edited = own > _ownOps;
    _ownOps = own;
    if (!edited) return;
    _editTimer?.cancel();
    _editTimer = Timer(editDelay, () {
      _editTimer = null;
      unawaited(trigger());
    });
  }

  /// Recover then synchronize. Coalesces: a trigger during a round schedules
  /// exactly one more round after it.
  Future<void> trigger() {
    if (_disposed || _budget == null || _stopped) return Future<void>.value();
    final running = _flight;
    if (running != null) {
      _again = true;
      return running;
    }
    final generation = _generation;
    late Future<void> flight;
    flight = _run(generation).whenComplete(() {
      if (identical(_flight, flight)) _flight = null;
      if (_again && !_disposed) {
        _again = false;
        unawaited(trigger());
      }
    });
    return _flight = flight;
  }

  bool _stale(int generation, BudgetController budget) =>
      _disposed || generation != _generation || budget.locked;

  Future<void> _run(int generation) async {
    final budget = _budget;
    if (budget == null || budget.locked) return;
    var retried = false;
    while (true) {
      try {
        final guard = exclusive;
        if (guard == null) {
          await _round(generation, budget);
        } else {
          await guard(() => _round(generation, budget));
        }
        return;
      } catch (error) {
        if (_stale(generation, budget)) return;
        final handler = onFailure;
        var recovery = SyncRecovery.none;
        if (handler != null && !retried) {
          try {
            recovery = await handler(budget, error);
          } catch (_) {
            recovery = SyncRecovery.none;
          }
          if (_stale(generation, budget)) return;
        }
        switch (recovery) {
          case SyncRecovery.retry:
            retried = true;
            continue;
          case SyncRecovery.stop:
            _stopped = true;
            _engine = null;
            _again = false;
            _editTimer?.cancel();
            _editTimer = null;
            _lastError = error;
            _setPhase(SyncPhase.stopped);
            return;
          case SyncRecovery.none:
            // Local data is untouched by a failed round; wait for the next
            // trigger.
            _lastError = error;
            _setPhase(SyncPhase.failed);
            return;
        }
      }
    }
  }

  Future<void> _round(int generation, BudgetController budget) async {
    var engine = _engine;
    if (engine == null) {
      engine = await engineFor(budget);
      if (_stale(generation, budget)) return;
      if (engine == null) {
        _setPhase(SyncPhase.unbound);
        return;
      }
      _engine = engine;
    }
    final before = prepare;
    if (before != null) {
      try {
        await before(budget);
      } catch (_) {
        // Best effort; the round itself reports what still fails.
      }
      if (_stale(generation, budget)) return;
    }
    _setPhase(SyncPhase.syncing);
    await engine.recover();
    var more = false;
    for (var round = 0; round < maxRounds; round++) {
      if (_stale(generation, budget)) return;
      final result = await engine.synchronize();
      more = result.moreWork;
      if (!more) break;
    }
    if (_stale(generation, budget)) return;
    _moreWork = more;
    _lastError = null;
    _setPhase(SyncPhase.idle);
  }

  void _setPhase(SyncPhase phase) {
    if (_phase == phase && phase != SyncPhase.failed) return;
    _phase = phase;
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _detach();
    _disposed = true;
    super.dispose();
  }
}
