import 'dart:async';

import 'sync_scheduler.dart';

/// OS-scheduled background sync entry (AC-BG-01, SB-NATIVE-3).
///
/// RN reference (e112797): `backgroundTasks.ts:12-95` registers a periodic
/// task with `minimumInterval: 15` (minutes) and the task body calls
/// `runBudgetBackgroundSync` (`backgroundSync.ts:35-127`). That body: reads
/// connectivity bounded to 1.5 s, where unknown connectivity still tries the
/// sync (`backgroundSync.ts:20-33`); returns no-data when offline
/// (`:48`); returns no-data when there is no authenticated user or tokens
/// (`:50-58`); never creates a household or signs out (`:35`, `:62-64`); and
/// maps a thrown error to `failed` (`:97-108`). RN's background task does not
/// run a backup: auto-backup is a foreground setting/reminder
/// (`autoBackup.ts:276-313`), so none is run here.
///
/// The entry runs the SAME recover()/synchronize() path as the foreground
/// ([SyncScheduler]); it holds no state of its own, so a process kill
/// mid-round is retried by the next run from the durable outbox/inbox
/// (`DurableOutbox`/`DurableInbox` + `RelayEngine.recover`).
class BackgroundSyncTask {
  BackgroundSyncTask({
    required this.scheduler,
    required this.hasSession,
    required this.isOnline,
    this.connectivityTimeout = const Duration(milliseconds: 1500),
  });

  /// Periodic cadence, matching RN `minimumInterval: 15` (backgroundTasks.ts:89).
  static const interval = Duration(minutes: 15);

  /// Task identity (backgroundTasks.ts:8).
  static const taskName = 'symply-budget.background-sync';

  final SyncScheduler scheduler;

  /// True while an authenticated account session exists.
  final bool Function() hasSession;

  /// True/false when known; null when unknown (RN still attempts the sync).
  final Future<bool?> Function() isOnline;
  final Duration connectivityTimeout;

  Future<BackgroundSyncResult>? _flight;

  /// Run one background wake. Concurrent calls share the same run
  /// (idempotent, single-flight). Never throws.
  ///
  /// With [joinInFlight] an already-running scheduler round is awaited and
  /// reported instead of skipped as busy. The cold-start entry uses it: the
  /// attach of a freshly unlocked budget IS the single round of that wake.
  Future<BackgroundSyncResult> run({bool joinInFlight = false}) {
    final running = _flight;
    if (running != null) return running;
    late Future<BackgroundSyncResult> flight;
    flight = _run(joinInFlight).whenComplete(() {
      if (identical(_flight, flight)) _flight = null;
    });
    return _flight = flight;
  }

  Future<bool?> _connectivity() async {
    try {
      return await isOnline().timeout(connectivityTimeout);
    } catch (_) {
      return null; // unknown: try the sync anyway
    }
  }

  Future<BackgroundSyncResult> _run(bool joinInFlight) async {
    try {
      final budget = scheduler.budget;
      if (budget == null || budget.locked) {
        return const BackgroundSyncResult.skipped(BackgroundSkip.locked);
      }
      if (!hasSession()) {
        return const BackgroundSyncResult.skipped(BackgroundSkip.noSession);
      }
      if (await _connectivity() == false) {
        return const BackgroundSyncResult.skipped(BackgroundSkip.offline);
      }
      // Re-check: the state can change while connectivity was read.
      if (scheduler.budget == null || scheduler.budget!.locked) {
        return const BackgroundSyncResult.skipped(BackgroundSkip.locked);
      }
      if (!hasSession()) {
        return const BackgroundSyncResult.skipped(BackgroundSkip.noSession);
      }
      // A foreground round is already doing this work; never start a second.
      if (scheduler.inFlight) {
        if (!joinInFlight) {
          return const BackgroundSyncResult.skipped(BackgroundSkip.busy);
        }
        await scheduler.settled;
      } else {
        await scheduler.trigger();
      }
      switch (scheduler.phase) {
        case SyncPhase.failed:
        case SyncPhase.stopped:
          return const BackgroundSyncResult.failed();
        case SyncPhase.unbound:
          return const BackgroundSyncResult.skipped(BackgroundSkip.noHousehold);
        case SyncPhase.idle:
        case SyncPhase.syncing:
          if (scheduler.budget == null) {
            return const BackgroundSyncResult.skipped(BackgroundSkip.locked);
          }
          return const BackgroundSyncResult.synced();
      }
    } catch (_) {
      return const BackgroundSyncResult.failed();
    }
  }
}

enum BackgroundSkip { locked, noSession, offline, busy, noHousehold }

enum BackgroundSyncStatus { synced, skipped, failed }

class BackgroundSyncResult {
  const BackgroundSyncResult.synced()
      : status = BackgroundSyncStatus.synced,
        skip = null;
  const BackgroundSyncResult.skipped(BackgroundSkip this.skip)
      : status = BackgroundSyncStatus.skipped;
  const BackgroundSyncResult.failed()
      : status = BackgroundSyncStatus.failed,
        skip = null;

  final BackgroundSyncStatus status;
  final BackgroundSkip? skip;

  /// OS retry hint: only a failure asks for a retry (RN maps failed to
  /// `BackgroundTaskResult.Failed`, backgroundTasks.ts:60-61).
  bool get shouldRetry => status == BackgroundSyncStatus.failed;
}
