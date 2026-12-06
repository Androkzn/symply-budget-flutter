import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:workmanager/workmanager.dart';

import '../auth/auth.dart';
import '../auth/auth_bootstrap.dart';
import '../households/household_runtime.dart';
import '../vault/encrypted_vault.dart';
import '../vault/vault_access.dart';
import 'background_sync.dart';
import 'sync_scheduler.dart';

/// Android WorkManager wiring for [BackgroundSyncTask] (AC-BG-01, SB-NATIVE-3).
///
/// RN reference (e112797): `backgroundTasks.ts:67-95` registers the periodic
/// task with a 15 minute minimum interval and only when the local-first flag
/// and TaskManager are available. WorkManager's own minimum periodic interval
/// is also 15 minutes. iOS is not wired here (plugin scope is Android).
const _endpoint = String.fromEnvironment('SYMPLY_AUTH_API_BASE_URL');

/// File (app support dir) with one JSON line per background wake. Holds no
/// secrets: only status, skip reason, round count, pid and time.
const backgroundLogName = 'background-sync.jsonl';

/// Register the periodic wake (Android only; a no-op elsewhere or when no
/// backend is configured). Idempotent: an existing schedule is kept.
Future<void> registerBackgroundSync() async {
  if (kIsWeb ||
      defaultTargetPlatform != TargetPlatform.android ||
      _endpoint.isEmpty) {
    return;
  }
  try {
    await Workmanager().initialize(backgroundDispatcher);
    await Workmanager().registerPeriodicTask(
      BackgroundSyncTask.taskName,
      BackgroundSyncTask.taskName,
      frequency: BackgroundSyncTask.interval,
      existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
      constraints: Constraints(networkType: NetworkType.connected),
    );
  } catch (_) {
    // Scheduling is best effort; the foreground scheduler still syncs.
  }
}

@pragma('vm:entry-point')
void backgroundDispatcher() {
  Workmanager().executeTask((task, input) async {
    if (task != BackgroundSyncTask.taskName) return true;
    final result = await runColdBackgroundSync(_endpoint);
    return !result.shouldRetry;
  });
}

/// TCP reachability of the configured backend, bounded by the task's own
/// timeout. Stand-in for RN's NetInfo check (backgroundSync.ts:20-33).
Future<bool?> backendReachable(String endpoint) async {
  final uri = Uri.tryParse(endpoint);
  if (uri == null || !uri.hasAuthority) return null;
  try {
    final socket = await Socket.connect(
      uri.host,
      uri.hasPort ? uri.port : (uri.scheme == 'https' ? 443 : 80),
      timeout: const Duration(milliseconds: 1500),
    );
    socket.destroy();
    return true;
  } catch (_) {
    return false;
  }
}

/// Cold-start entry: compose the session and vault in this isolate, then run
/// one sync wake. A vault that does not open on its own is `locked`; a missing
/// session is `noSession`. Never signs out and never creates a household.
Future<BackgroundSyncResult> runColdBackgroundSync(
  String endpoint, {
  @visibleForTesting VaultLock? exclusion,
}) async {
  WidgetsFlutterBinding.ensureInitialized();
  var rounds = 0;
  var result = const BackgroundSyncResult.failed();
  AuthRuntime? runtime;
  VaultAccessController? access;
  HouseholdRuntime? households;
  try {
    runtime = await openAuthRuntime(endpoint);
    final backend = runtime.backend;
    final relay = runtime.relay;
    await runtime.controller.restore();
    if (backend == null ||
        relay == null ||
        runtime.controller.status != AuthStatus.signedIn) {
      return result = const BackgroundSyncResult.skipped(
        BackgroundSkip.noSession,
      );
    }
    // Offline is decided before the vault opens so a skip does no work.
    if (await _bounded(() => backendReachable(endpoint)) == false) {
      return result = const BackgroundSyncResult.skipped(
        BackgroundSkip.offline,
      );
    }
    // The foreground engine (or another wake) owns the vault: never wait or
    // interleave with it. Held for the whole wake, so this round and its
    // writes re-enter it and the foreground waits for the round to end.
    final lock = exclusion ?? await EncryptedVault.productionExclusion();
    return result = await runHoldingVault(lock, () async {
      final opened = access = VaultAccessController(
        onReauthenticate: () async {},
      );
      await opened.restore(configuredBackend: backend);
      if (opened.phase != VaultAccessPhase.unlocked || opened.budget == null) {
        return const BackgroundSyncResult.skipped(BackgroundSkip.locked);
      }
      // Attaching the unlocked budget starts the wake's single round.
      final runtimeNow = households = HouseholdRuntime(
        auth: runtime!.controller,
        access: opened,
        backend: backend,
        relay: relay,
      );
      final scheduler = runtimeNow.scheduler;
      var last = scheduler.phase;
      scheduler.addListener(() {
        final now = scheduler.phase;
        if (now == SyncPhase.syncing && last != SyncPhase.syncing) rounds++;
        last = now;
      });
      final task = BackgroundSyncTask(
        scheduler: scheduler,
        hasSession: () => runtime!.controller.status == AuthStatus.signedIn,
        isOnline: () => backendReachable(endpoint),
      );
      return task.run(joinInFlight: true);
    });
  } catch (_) {
    return result = const BackgroundSyncResult.failed();
  } finally {
    await _log(result, rounds);
    households?.dispose();
    access?.dispose();
    runtime?.dispose();
  }
}

/// Skip as `busy` when another engine holds [lock]; otherwise run [wake]
/// holding it, and release it however the wake ends.
@visibleForTesting
Future<BackgroundSyncResult> runHoldingVault(
  VaultLock lock,
  Future<BackgroundSyncResult> Function() wake,
) async {
  if (!await lock.tryAcquire()) {
    return const BackgroundSyncResult.skipped(BackgroundSkip.busy);
  }
  try {
    return await wake();
  } finally {
    await lock.release();
  }
}

Future<T?> _bounded<T>(Future<T> Function() body) async {
  try {
    return await body().timeout(const Duration(milliseconds: 1500));
  } catch (_) {
    return null;
  }
}

Future<void> _log(BackgroundSyncResult result, int rounds) async {
  try {
    final dir = await getApplicationSupportDirectory();
    final line = jsonEncode({
      'at': DateTime.now().toUtc().toIso8601String(),
      'pid': pid,
      'status': result.status.name,
      'skip': result.skip?.name,
      'rounds': rounds,
    });
    await File('${dir.path}/$backgroundLogName')
        .writeAsString('$line\n', mode: FileMode.append, flush: true);
  } catch (_) {}
}
