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

enum SyncPhase { idle, unbound, syncing, failed }

/// Schedules relay rounds for the unlocked budget (SB-SYNC-1, SB-SYNC-3).
///
/// * [attach] on unlock / controller rebuild: recover, then synchronize.
/// * [resumed] on app resume: recover, then synchronize.
/// * A durable local edit (a new own operation on the controller): recover
///   (queues it from the durable ledger, idempotently), then synchronize.
/// * `moreWork` rounds repeat at most [maxRounds] times per trigger; the rest
///   waits for the next trigger.
/// * Failures never touch local data and are never retried in a loop: the
///   next trigger tries again.
/// * A locked controller (or [attach] with null) stops everything; an unbound
///   budget is a no-op.
class SyncScheduler extends ChangeNotifier {
  SyncScheduler({
    required this.engineFor,
    this.maxRounds = 4,
    this.editDelay = const Duration(milliseconds: 300),
  }) : assert(maxRounds > 0);

  final SyncEngineFactory engineFor;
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

  SyncPhase _phase = SyncPhase.idle;
  SyncPhase get phase => _phase;
  Object? _lastError;
  Object? get lastError => _lastError;

  /// The last trigger stopped at [maxRounds] with work left.
  bool _moreWork = false;
  bool get moreWork => _moreWork;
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

  void _detach() {
    _budget?.removeListener(_budgetChanged);
    _budget = null;
    _engine = null;
    _generation++;
    _again = false;
    _editTimer?.cancel();
    _editTimer = null;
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
    if (_disposed || _budget == null) return Future<void>.value();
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
    try {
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
    } catch (error) {
      if (_stale(generation, budget)) return;
      // Local data is untouched by a failed round; wait for the next trigger.
      _lastError = error;
      _setPhase(SyncPhase.failed);
    }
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
