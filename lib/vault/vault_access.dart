import 'package:flutter/foundation.dart';

import '../domain/budget.dart';
import '../domain/budget_controller.dart';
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
}

class VaultAccessController extends ChangeNotifier {
  VaultAccessController({
    ActiveVaultAccountStore? accounts,
    Future<EncryptedVault> Function(LocalVaultAccount)? open,
    this.onReauthenticate,
  }) : _accounts = accounts ?? ActiveVaultAccountStore(),
       _open =
           open ??
           ((account) => EncryptedVault.open(
             backend: account.backend,
             userId: account.userId,
           ));

  final ActiveVaultAccountStore _accounts;
  final Future<void> Function()? onReauthenticate;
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
          await vault.updateDevice((current) => {...current, ...value});
        } catch (_) {
          await lock();
          error = 'Your change could not be saved. Reopen your budget to try again.';
          _notify();
          rethrow;
        }
      },
    );
    phase = VaultAccessPhase.unlocked;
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

  Future<void> signInForRecovery() => _perform(() async {
    budget?.lock();
    budget?.dispose();
    budget = null;
    phase = VaultAccessPhase.loading;
    _notify();
    await _vault?.lock();
    await onReauthenticate?.call();
    await _accounts.clear();
    phase = VaultAccessPhase.online;
  });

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
