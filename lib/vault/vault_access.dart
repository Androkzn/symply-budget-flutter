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
    await _vault!.lock();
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
    await vault.lock();
  });

  Future<void> create(String pin, String name, String currency) => _perform(
    () async {
      _lockOnReady = false;
      if (phase != VaultAccessPhase.setup) {
        throw StateError('Vault is already initialized');
      }
      final deviceId = _newDeviceId!;
      final memberId = account!.userId;
      final op = BudgetOp(
        opId: newEntityId(),
        hlc: HlcClock(deviceId)
            .send(DateTime.now().millisecondsSinceEpoch)
            .stamp,
        deviceId: deviceId,
        memberId: memberId,
        entity: EntityKind.settings,
        entityId: 'settings',
        action: OpAction.upsert,
        fields: {'name': name.trim(), 'currency': currency, 'monthStartDay': 1},
      );
      final snapshot = <String, dynamic>{
        'version': 1,
        'deviceId': deviceId,
        'memberId': memberId,
        'ledger': BudgetState.fold([op]).toJson(),
      };
      await _vault!.create(pin, snapshot);
      // If selecting the active account fails, retain its initialized vault.
      phase = VaultAccessPhase.locked;
      await _accounts.write(account!);
      await _activate(snapshot);
    },
  );

  Future<void> unlock(String pin) => _perform(() async {
    if (phase != VaultAccessPhase.locked) {
      throw StateError('Vault is not waiting for unlock');
    }
    _lockOnReady = false;
    final snapshot = await _vault!.unlock(pin);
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
          await vault.save(Map<String, dynamic>.from(value));
        } catch (_) {
          await lock();
          error = 'Your change could not be saved. Unlock your budget to try again.';
          _notify();
          rethrow;
        }
      },
    );
    phase = VaultAccessPhase.unlocked;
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
    await _vault?.lock();
    budget?.dispose();
    budget = null;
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
    } on VaultWrongPin catch (failure) {
      error = failure.retryAfter == Duration.zero
          ? 'Incorrect PIN. Try again.'
          : 'Incorrect PIN. Try again in ${failure.retryAfter.inSeconds} seconds.';
    } on VaultRetryRequired catch (failure) {
      error = 'Try again in ${failure.retryAfter.inSeconds + 1} seconds.';
    } on VaultInvalidPin {
      error = 'Use 4 to 12 digits for your PIN.';
    } on VaultDestroyed {
      phase = VaultAccessPhase.destroyed;
      error = 'Too many attempts. Sign in and restore your household data.';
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
