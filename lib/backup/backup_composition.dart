/// One-call wiring of [BackupPage] into the running app.
///
/// The integrator adds a menu entry (e.g. next to Export in `BudgetHome`) that
/// calls `openBackupPage(context, access: localAccess, households: households)`. This
/// file only reads the public APIs of [VaultAccessController] and
/// [HouseholdRuntime]; it changes neither.
///
/// Restore ordering (same contract as a household switch,
/// `HouseholdRuntime.ledgerChanged`): stop sync and lock the in-memory budget
/// BEFORE the vault is replaced, then rebuild the budget from the vault
/// afterwards (which re-attaches sync). Without the lock a stale controller
/// could persist the pre-restore ledger over the restored one.
library;

import 'package:material_ui/material_ui.dart';

import '../households/household_runtime.dart';
import '../vault/vault_access.dart';
import 'backup_destinations.dart';
import 'backup_page.dart';
import 'backup_service.dart';

/// Restore quiesce hook: stop sync (waits for an in-flight round), then lock
/// the active budget so it can no longer persist.
Future<void> Function() backupBeforeRestore(
  VaultAccessController access,
  HouseholdRuntime? households,
) => () async {
  await households?.stopSync();
  access.budget?.lock();
};

/// Restore rebuild hook: reload the budget from the vault (re-attaches sync
/// through the runtime's access listener).
Future<void> Function() backupAfterRestore(VaultAccessController access) =>
    access.reloadBudget;

/// The Backup & Restore page for the unlocked vault, or null while locked.
Future<Widget?> buildBackupPage({
  required VaultAccessController access,
  HouseholdRuntime? households,
  Future<PickedBackupFile?> Function()? pickFile,
  BackupDestination? share,
}) async {
  final vault = access.vault;
  if (vault == null) return null;
  final folder = await DeviceBackupFolder.open();
  return BackupPage(
    service: BackupService(vault: vault),
    saveTo: folder,
    library: folder,
    share: share ?? ShareBackupDestination(),
    beforeRestore: backupBeforeRestore(access, households),
    afterRestore: backupAfterRestore(access),
    pickFile: pickFile,
  );
}

/// Push the page; does nothing while the vault is locked.
Future<void> openBackupPage(
  BuildContext context, {
  required VaultAccessController access,
  HouseholdRuntime? households,
}) async {
  final navigator = Navigator.of(context);
  final page = await buildBackupPage(access: access, households: households);
  if (page == null) return;
  await navigator.push(MaterialPageRoute<void>(builder: (_) => page));
}
