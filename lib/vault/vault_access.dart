import 'package:flutter/foundation.dart';

import '../domain/budget.dart';
import '../domain/budget_controller.dart';
import '../lock/biometric_lock.dart';
import 'encrypted_vault.dart';
import 'local_account.dart';

enum VaultAccessPhase {
  loading,
  online,
  setup,
  locked,
  unlocked,
  destroyed,
  failed,

  /// Signed out with biometric quick sign-in enabled: the local budget stays
  /// on this device behind the OS biometric/passcode prompt (RN
  /// authStore.ts:229-261, LoginScreen.tsx:80-99).
  quickSignIn,
}

class VaultAccessController extends ChangeNotifier {
  VaultAccessController({
    ActiveVaultAccountStore? accounts,
    Future<EncryptedVault> Function(LocalVaultAccount)? open,
    this.onReauthenticate,
    this.biometric,
  }) : _accounts = accounts ?? ActiveVaultAccountStore(),
       _open =
           open ??
           ((account) => EncryptedVault.open(
             backend: account.backend,
             userId: account.userId,
           ));

  final ActiveVaultAccountStore _accounts;
  final Future<void> Function()? onReauthenticate;

  /// Biometric quick sign-in; null keeps sign-out fully online.
  final BiometricLockController? biometric;
  final Future<EncryptedVault> Function(LocalVaultAccount) _open;
  VaultAccessPhase phase = VaultAccessPhase.loading;
  LocalVaultAccount? account;
  EncryptedVault? _vault;
  BudgetController? budget;
  String? _newDeviceId;
  bool busy = false;
  String? error;
  bool _disposed = false;
  bool _lockOnReady = false;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> restore({Uri? configuredBackend}) => _perform(() async {
    await lock();
    _lockOnReady = false;
    final saved = await _accounts.read();
    if (saved == null ||
        (configuredBackend != null && saved.backend != configuredBackend)) {
      phase = VaultAccessPhase.online;
      return;
    }
    account = saved;
    _vault = await _open(saved);
    phase = switch (await _vault!.status()) {
      VaultStatus.destroyed => VaultAccessPhase.destroyed,
      VaultStatus.missing => VaultAccessPhase.failed,
      _ => VaultAccessPhase.locked,
    };
    final quick = biometric;
    if (phase == VaultAccessPhase.locked &&
        quick != null &&
        await quick.isSignedOut(saved.scope)) {
      if (await quick.isEnrolled(saved.scope)) {
        // Signed out with quick sign-in on: the sign-in screen, never an
        // automatic open (RN app/_layout.tsx:462-471, LoginScreen.tsx:84-89).
        phase = VaultAccessPhase.quickSignIn;
        return;
      }
      await quick.clearSignedOut();
      await _accounts.clear();
      account = null;
      _vault = null;
      phase = VaultAccessPhase.online;
      return;
    }
    if (phase == VaultAccessPhase.locked) {
      if (!await _vault!.usesDeviceStorage) throw const VaultLegacyFormat();
      await _activate(await _vault!.openDevice());
    }
    if (phase == VaultAccessPhase.failed) {
      error = 'The local vault is unavailable. Sign in to recover your data.';
    }
  });

  Future<void> prepare({
    required Uri backend,
    required String userId,
    required String deviceId,
  }) => _perform(() async {
    await lock();
    _lockOnReady = false;
    final selected = LocalVaultAccount(backend: backend, userId: userId);
    final vault = await _open(selected);
    final status = await vault.status();
    account = selected;
    _vault = vault;
    _newDeviceId = deviceId;
    phase = switch (status) {
      VaultStatus.missing => VaultAccessPhase.setup,
      VaultStatus.destroyed => VaultAccessPhase.destroyed,
      _ => VaultAccessPhase.locked,
    };
    if (phase == VaultAccessPhase.locked) {
      if (!await vault.usesDeviceStorage) {
        throw const VaultLegacyFormat();
      }
      final snapshot = await vault.openDevice();
      await _accounts.write(selected);
      await _activate(snapshot);
    }
  });

  Future<void> createDevice(String name, String currency) => _perform(() async {
    if (phase != VaultAccessPhase.setup) {
      throw StateError('Budget already exists');
    }
    _lockOnReady = false;
    final deviceId = _newDeviceId!;
    final op = BudgetOp(
      opId: newEntityId(),
      hlc: HlcClock(deviceId).send(DateTime.now().millisecondsSinceEpoch).stamp,
      deviceId: deviceId,
      memberId: account!.userId,
      entity: EntityKind.settings,
      entityId: 'settings',
      action: OpAction.upsert,
      fields: {'name': name.trim(), 'currency': currency, 'monthStartDay': 1},
    );
    final snapshot = <String, dynamic>{
      'version': 1,
      'deviceId': deviceId,
      'memberId': account!.userId,
      'ledger': BudgetState.fold([op]).toJson(),
    };
    await _vault!.createDevice(snapshot);
    phase = VaultAccessPhase.locked;
    await _accounts.write(account!);
    await _activate(snapshot);
  });

  Future<void> openDevice() => _perform(() async {
    _lockOnReady = false;
    final snapshot = await _vault!.openDevice();
    await _accounts.write(account!);
    await _activate(snapshot);
  });

  Future<void> _activate(Map<String, dynamic> snapshot) async {
    if (_disposed) {
      await _vault?.lock();
      return;
    }
    if (snapshot['version'] != 1 ||
        snapshot['deviceId'] is! String ||
        snapshot['memberId'] != account!.userId ||
        snapshot['ledger'] is! Map ||
        !isUuid(snapshot['deviceId'])) {
      throw const VaultCorrupted();
    }
    final state = BudgetState.fromJson(
      Map<String, Object?>.from(snapshot['ledger'] as Map),
    );
    if (state.view.invalid.isNotEmpty) throw const VaultCorrupted();
    budget?.dispose();
    final vault = _vault!;
    budget = BudgetController(
      state: state,
      deviceId: snapshot['deviceId'] as String,
      memberId: account!.userId,
      persist: (value) async {
        try {
          await vault.updateDevice(
            (current) => {
              ...current,
              ...value,
              ...mergeDiskLedger(current, value),
            },
          );
        } catch (_) {
          await lock();
          error = 'Your change could not be saved. Reopen your budget to try again.';
          _notify();
          rethrow;
        }
      },
    );
    phase = VaultAccessPhase.unlocked;
    try {
      await biometric?.clearSignedOut();
    } catch (_) {
      // A stale marker only shows the sign-in screen again next launch.
    }
  }

  /// Merge into the in-memory budget the operations another engine (a
  /// background wake) committed to the vault since it was opened. Call while
  /// holding the vault lock. A no-op when nothing is new.
  Future<void> adoptExternalChanges() async {
    final vault = this.vault;
    final budget = this.budget;
    if (vault == null || budget == null || budget.locked) return;
    final ledger = (await vault.readDevice())['ledger'];
    if (ledger is! Map || budget.locked) return;
    final known = {
      for (final op in budget.operations) canonicalJson(op.toJson()),
    };
    final missing = [
      for (final op in BudgetState.fromJson(
        Map<String, Object?>.from(ledger),
      ).operations)
        if (!known.contains(canonicalJson(op.toJson()))) op,
    ];
    if (missing.isNotEmpty) await budget.mergeRemote(missing);
  }

  /// The open vault while unlocked, for composing household/sync services.
  EncryptedVault? get vault =>
      phase == VaultAccessPhase.unlocked ? _vault : null;

  /// Rebuild the budget from the durable vault after the active ledger was
  /// replaced (household switch, completed join, provisioning). The previous
  /// controller is locked first so it can never persist its stale ledger
  /// over the new one, then disposed by [_activate].
  Future<void> reloadBudget() async {
    if (phase != VaultAccessPhase.unlocked) return;
    budget?.lock();
    await _perform(() async {
      if (phase != VaultAccessPhase.unlocked) return;
      await _activate(await _vault!.readDevice());
    });
  }

  Future<void> lock() async {
    _lockOnReady = true;
    if (phase != VaultAccessPhase.unlocked) return;
    budget?.lock();
    budget?.dispose();
    budget = null;
    phase = VaultAccessPhase.locked;
    error = null;
    _notify();
    await _vault!.lock();
  }

  /// Sign out. The online session is always revoked (AUTH_CONTRACT.md:18,
  /// 29). With quick sign-in enabled for this account and a healthy budget,
  /// the budget stays on the device behind the biometric prompt (RN
  /// authStore.ts:229-261); a budget that needs recovery drops the
  /// enrollment (RN useBiometricLogin.ts:127-133).
  Future<void> signInForRecovery() => _perform(() async {
    final healthy =
        phase == VaultAccessPhase.unlocked ||
        phase == VaultAccessPhase.locked ||
        phase == VaultAccessPhase.quickSignIn;
    final current = account;
    final lock = biometric;
    budget?.lock();
    budget?.dispose();
    budget = null;
    phase = VaultAccessPhase.loading;
    _notify();
    await _vault?.lock();
    await onReauthenticate?.call();
    if (lock != null && current != null) {
      if (healthy && await lock.isEnrolled(current.scope)) {
        await lock.markSignedOut(current.scope);
        phase = VaultAccessPhase.quickSignIn;
        return;
      }
      if (!healthy && await lock.isEnrolled(current.scope)) {
        await lock.forget();
      }
    }
    await _accounts.clear();
    phase = VaultAccessPhase.online;
  });

  /// Quick sign-in: one OS biometric prompt with passcode fallback, then the
  /// local budget opens with no network (SB-LOCK-1). Failure or cancel keeps
  /// the enrollment and shows RN's message (useBiometricLogin.ts:108-113);
  /// a budget that cannot be authenticated drops the enrollment (127-133).
  Future<void> unlockWithBiometrics() => _perform(() async {
    final lock = biometric;
    final current = account;
    if (phase != VaultAccessPhase.quickSignIn ||
        lock == null ||
        current == null) {
      return;
    }
    final outcome = await lock.verify(current.scope);
    if (outcome != BiometricOutcome.success) {
      error = biometricFailureMessage;
      return;
    }
    _lockOnReady = false;
    try {
      final vault = _vault!;
      switch (await vault.status()) {
        case VaultStatus.destroyed:
          throw const VaultDestroyed();
        case VaultStatus.missing:
          throw const VaultCorrupted();
        case VaultStatus.locked || VaultStatus.unlocked:
          break;
      }
      if (!await vault.usesDeviceStorage) throw const VaultLegacyFormat();
      await _activate(await vault.openDevice());
    } on VaultCorrupted {
      await lock.forget();
      rethrow;
    } on VaultDestroyed {
      await lock.forget();
      rethrow;
    } on VaultLegacyFormat {
      await lock.forget();
      rethrow;
    }
  });

  /// From quick sign-in to the password form; the local budget and the
  /// enrollment stay until a different account signs in.
  void usePassword() {
    if (phase != VaultAccessPhase.quickSignIn || busy) return;
    error = null;
    phase = VaultAccessPhase.online;
    _notify();
  }

  /// SB-DATA-1: close everything that holds the budget open, run [erase]
  /// (lib/data/data_controls.dart), and land signed out with no account,
  /// as RN does after erasing (localDataReset.ts:68-91 closes the engine
  /// before deleting). Whatever [erase] returns or throws is passed on; the
  /// budget is never reopened over a half-erased store.
  Future<T> eraseDevice<T>(Future<T> Function() erase) async {
    if (busy) throw StateError('Another vault operation is running.');
    busy = true;
    error = null;
    budget?.lock();
    budget?.dispose();
    budget = null;
    phase = VaultAccessPhase.loading;
    _notify();
    try {
      await _vault?.lock();
      _vault = null;
      return await erase();
    } finally {
      account = null;
      _newDeviceId = null;
      _lockOnReady = false;
      phase = VaultAccessPhase.online;
      busy = false;
      _notify();
    }
  }

  Future<void> _perform(Future<void> Function() action) async {
    if (busy) return;
    busy = true;
    error = null;
    _notify();
    try {
      await action();
    } on VaultLegacyFormat {
      phase = VaultAccessPhase.failed;
      error = 'This budget uses an older experimental storage format. Its encrypted data has been preserved; recovery is required.';
    } on VaultDestroyed {
      phase = VaultAccessPhase.destroyed;
      error = 'This older experimental budget needs recovery. Its stored data has not been changed.';
    } on VaultCorrupted {
      await _vault?.lock();
      phase = VaultAccessPhase.failed;
      error =
          'Your local data could not be authenticated. Sign in to recover it.';
    } catch (_) {
      await _vault?.lock();
      if (phase == VaultAccessPhase.unlocked) {
        budget?.dispose();
        budget = null;
        phase = VaultAccessPhase.locked;
      }
      if (phase == VaultAccessPhase.loading) phase = VaultAccessPhase.failed;
      error = 'The local vault is unavailable. Please try again.';
    } finally {
      if (_lockOnReady && phase == VaultAccessPhase.unlocked) await lock();
      busy = false;
      _notify();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    budget?.dispose();
    _vault?.lock();
    super.dispose();
  }
}

/// The `ledger` to write when [next] replaces [current] in the vault: [next]'s
/// ledger plus any operation only the durable copy has (written by another
/// engine since this one loaded it). The ledger is an operation set, so the
/// union never rolls back a merge another engine already committed (AC-BG-01).
@visibleForTesting
Map<String, dynamic> mergeDiskLedger(
  Map<String, dynamic> current,
  Map<String, Object?> next,
) {
  final disk = current['ledger'];
  final mine = next['ledger'];
  if (disk is! Map || mine is! Map) return const {};
  final ours = BudgetState.fromJson(Map<String, Object?>.from(mine));
  final known = {for (final op in ours.operations) canonicalJson(op.toJson())};
  final extra = [
    for (final op in BudgetState.fromJson(
      Map<String, Object?>.from(disk),
    ).operations)
      if (!known.contains(canonicalJson(op.toJson()))) op,
  ];
  if (extra.isEmpty) return const {};
  return {'ledger': BudgetState.fold(extra, base: ours).toJson()};
}
