import 'dart:async';

import 'package:flutter/widgets.dart';

import '../auth/auth.dart';
import '../domain/budget_controller.dart';
import '../sync/crypto.dart';
import '../sync/durable_inbox.dart';
import '../sync/durable_outbox.dart';
import '../sync/native_crypto.dart';
import '../sync/relay_api.dart';
import '../sync/relay_engine.dart';
import '../sync/sync_scheduler.dart';
import '../vault/encrypted_vault.dart';
import '../vault/vault_access.dart';
import 'household_service.dart';

/// App-composition owner of household services and relay sync scheduling.
///
/// Follows [VaultAccessController]: an unlocked budget is attached to the
/// [SyncScheduler] (startup/unlock trigger), a rebuilt controller re-attaches
/// it, and any other phase detaches it (locked stops sync). App resume
/// triggers a round. Native callbacks come from [NativeSyncCrypto]; they are
/// resolved lazily because the session (and so the account email that scopes
/// the native identity) may be restored after the vault opens.
class HouseholdRuntime with WidgetsBindingObserver {
  HouseholdRuntime({
    required this.auth,
    required this.access,
    required this.backend,
    required this.relay,
  }) {
    scheduler = SyncScheduler(
      engineFor: _engineFor,
      prepare: _prepare,
      onFailure: _recoverFrom,
      exclusive: _exclusive,
    );
    access.addListener(_accessChanged);
    WidgetsBinding.instance.addObserver(this);
    _accessChanged();
  }

  final AuthController auth;
  final VaultAccessController access;
  final Uri backend;
  final AuthenticatedRelay relay;
  late final SyncScheduler scheduler;

  HouseholdService? _service;
  EncryptedVault? _serviceVault;
  String? _serviceDevice;

  void _accessChanged() {
    scheduler.attach(
      access.phase == VaultAccessPhase.unlocked ? access.budget : null,
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) scheduler.resumed();
  }

  /// The household service for the unlocked vault, or null while locked.
  HouseholdService? service() {
    final vault = access.vault;
    final budget = access.budget;
    final account = access.account;
    if (vault == null || budget == null || account == null) return null;
    if (_service != null &&
        identical(_serviceVault, vault) &&
        _serviceDevice == budget.deviceId) {
      return _service;
    }
    final deviceId = budget.deviceId;
    _serviceVault = vault;
    _serviceDevice = deviceId;
    return _service = HouseholdService(
      vault: vault,
      relay: relay,
      deviceId: deviceId,
      memberId: account.userId,
      agree: (handle, peer) async {
        final crypto = await _crypto(deviceId);
        if (crypto == null) throw const CryptoError('key.unavailable');
        return crypto.agree(handle, peer);
      },
    );
  }

  /// Rebuild the budget from the vault (after switch/join/provision); the
  /// scheduler re-attaches through [_accessChanged].
  Future<void> ledgerChanged() => access.reloadBudget();

  /// Stop sync and wait for an in-flight round before a household binding is
  /// erased (leave). Pair with [ledgerChanged] on success or [resumeSync].
  Future<void> stopSync() => scheduler.stop();

  /// Re-attach the current budget after [stopSync] when nothing changed.
  void resumeSync() => _accessChanged();

  Future<String?> _activeHousehold(BudgetController budget) async {
    final households = service();
    if (households == null || !identical(access.budget, budget)) return null;
    return (await households.localState()).activeHouseholdId;
  }

  /// A round holds the vault lock end to end, so a background wake and this
  /// engine never interleave rounds or writes (AC-BG-01). Under the lock the
  /// budget first adopts operations another engine wrote to the vault, so the
  /// round and later edits start from the durable ledger, never an older view.
  Future<void> _exclusive(Future<void> Function() round) async {
    final lock = access.vault?.exclusion;
    if (lock == null) return round();
    await lock.guard(() async {
      await access.adoptExternalChanges();
      await round();
    }, wait: EncryptedVault.writeWait);
  }

  /// Finish an interrupted owner removal/rotation before the round, then (on
  /// an owner device) rotate after a device revocation (SB-HH-5), so new
  /// operations are sealed under the confirmed epoch.
  Future<void> _prepare(BudgetController budget) async {
    final householdId = await _activeHousehold(budget);
    if (householdId == null) return;
    final state = await service()!.localState();
    if (state.rotationsPending.contains(householdId)) {
      await service()!.resumeRotation(householdId);
    }
    if (state.households[householdId] == HouseholdRole.owner) {
      await service()!.rotateAfterDeviceRevocation(householdId);
    }
  }

  /// * 409 (stale epoch): another device rotated; install the delivered newer
  ///   epoch and retry once (old-epoch pending ops are resealed by recover).
  /// * 403/404 on the bound household: only a successful listing decides
  ///   (RN membershipWatch.ts:49-77). When the membership ended, the budget is
  ///   locked before the erase, sync stops and the budget is rebuilt.
  Future<SyncRecovery> _recoverFrom(
    BudgetController budget,
    Object error,
  ) async {
    if (error is! RelayFailure) return SyncRecovery.none;
    final households = service();
    final householdId = await _activeHousehold(budget);
    if (households == null || householdId == null) return SyncRecovery.none;
    switch (error.kind) {
      case RelayFailureKind.conflict:
        return await households.refreshKeys(householdId)
            ? SyncRecovery.retry
            : SyncRecovery.none;
      case RelayFailureKind.forbidden || RelayFailureKind.notFound:
        final lost = await households.reconcileMemberships(
          beforeErase: () async {
            if (!budget.locked) budget.lock();
          },
        );
        if (!lost.contains(householdId)) {
          if (lost.isNotEmpty) unawaited(ledgerChanged());
          return SyncRecovery.none;
        }
        unawaited(ledgerChanged());
        return SyncRecovery.stop;
      default:
        return SyncRecovery.none;
    }
  }

  Future<NativeSyncCrypto?> _crypto(String deviceId) async {
    if (auth.user == null) await auth.ensureOnlineSession();
    final user = auth.user;
    if (user == null || user.id != access.account?.userId) return null;
    return NativeSyncCrypto(
      backend: backend,
      email: user.email,
      deviceId: deviceId,
    );
  }

  Future<RelayEngine?> _engineFor(BudgetController budget) async {
    final vault = access.vault;
    final account = access.account;
    final households = service();
    if (vault == null ||
        account == null ||
        households == null ||
        !identical(access.budget, budget)) {
      return null;
    }
    final householdId = (await households.localState()).activeHouseholdId;
    if (householdId == null) return null; // Unbound budget: no sync.
    final crypto = await _crypto(budget.deviceId);
    if (crypto == null || budget.locked) return null;
    final outbox = DurableOutbox(
      vault: vault,
      householdId: householdId,
      deviceId: budget.deviceId,
      memberId: account.userId,
    );
    final inbox = DurableInbox(
      vault: vault,
      householdId: householdId,
      deviceId: budget.deviceId,
      memberId: account.userId,
    );
    return RelayEngine(
      budget: budget,
      vault: vault,
      inbox: inbox,
      outbox: outbox,
      relay: relay,
      keyring: outbox.keyring,
      sign: crypto.sign,
      verify: crypto.verify,
      onStorageUnavailable: access.lock,
    );
  }

  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    access.removeListener(_accessChanged);
    scheduler.dispose();
  }
}
