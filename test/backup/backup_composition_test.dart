// The composition hooks against the real VaultAccessController: a restore
// locks the live budget first (so it cannot persist a stale ledger), then the
// rebuilt controller shows the restored ledger. Simulates "new phone": back up
// on one vault, set up a fresh budget on another, restore.
import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/backup/backup_composition.dart';
import 'package:symply_budget_flutter/backup/backup_service.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/vault/encrypted_vault.dart';
import 'package:symply_budget_flutter/vault/vault_access.dart';

import '../vault/access_test.dart' show Accounts;
import '../vault/encrypted_vault_test.dart' show Fixture;

final _backend = Uri.parse('https://api.example.test');
const _user = '00000000-0000-4000-8000-0000000000aa';
const _deviceOld = '00000000-0000-4000-8000-0000000000d1';
const _deviceNew = '00000000-0000-4000-8000-0000000000d2';

Future<(VaultAccessController, EncryptedVault)> _device(String deviceId) async {
  final vault = await Fixture().open(userId: _user);
  final access = VaultAccessController(
    accounts: Accounts(),
    open: (_) async => vault,
  );
  await access.prepare(backend: _backend, userId: _user, deviceId: deviceId);
  await access.createDevice('Budget', 'CAD');
  expect(access.phase, VaultAccessPhase.unlocked);
  return (access, vault);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'restore through the app hooks rebuilds the budget from the vault',
    () async {
      final (oldPhone, oldVault) = await _device(_deviceOld);
      addTearDown(oldPhone.dispose);
      await oldPhone.budget!.addAccount('Chequing', const Money(150000));
      await oldPhone.budget!.addAccount('Savings', const Money(2500));
      final archive = await BackupService(
        vault: oldVault,
        worker: inlineBackupWorker,
      ).createBackup();

      final (newPhone, newVault) = await _device(_deviceNew);
      addTearDown(newPhone.dispose);
      final stale = newPhone.budget!;
      final service = BackupService(
        vault: newVault,
        worker: inlineBackupWorker,
      );
      final preview = await service.preview(archive.json, archive.phrase);
      expect(preview.sections.single.action, RestoreAction.adopt);

      await backupBeforeRestore(newPhone, null)();
      expect(stale.locked, isTrue);
      await expectLater(
        stale.addAccount('Lost write', const Money(1)),
        throwsStateError,
      );
      final outcome = await service.apply(preview);
      await backupAfterRestore(newPhone)();

      expect(newPhone.phase, VaultAccessPhase.unlocked);
      final rebuilt = newPhone.budget!;
      expect(identical(rebuilt, stale), isFalse);
      expect(rebuilt.deviceId, _deviceNew);
      expect(rebuilt.view.accounts.map((a) => a.name).toSet(), {
        'Chequing',
        'Savings',
      });
      expect(
        ledgerDigest(BudgetState.fold(rebuilt.operations)),
        archive.ledgerDigests['personal'],
      );
      expect(outcome.ledgerDigests, archive.ledgerDigests);
      // New edits on the new phone persist on top of the restored ledger.
      await rebuilt.addAccount('Cash', const Money(300));
      final root = await newVault.readDevice();
      expect(
        BudgetState.fromJson(Map<String, Object?>.from(root['ledger'] as Map))
            .view
            .accounts
            .length,
        3,
      );
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
