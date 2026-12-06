// SB-DATA-1 local wipe ("Erase this device").
//
// RN e112797 reference:
//  - src/features/budget/local/localDataReset.ts:47-91 `eraseLocalBudgetData`:
//    closes the engine, deletes the database, its DEK and every retired
//    ledger, and reports what was removed (`removed`, `bytesFreed`).
//  - src/features/budget/local/persistence.ts:283-294
//    `clearLocalBudgetPersistence`: the DEK goes first, then the file, so a
//    half-finished wipe leaves only ciphertext nobody can open.
//  - src/screens/budget/BudgetDangerZoneCard.tsx:133-139, 235-262: explicit,
//    inline-confirmed action; failure says "Some data may still be on this
//    device — try again."
//
// Flutter keeps everything the budget owns in two places, and this erases both:
//  - OS secure storage (Keychain / Keystore-backed): the vault DEKs
//    `symply.vault.v1.*`, the active vault record, the auth session, the
//    biometric enrollment/sign-out/prompted flags and the export selection;
//  - the vault files `<app support>/encrypted-vaults/*.vault`, which hold the
//    ledgers, the backup phrase (`backupPhrase` namespace), the relay
//    inbox/outbox and the relay signer caches; plus the temporary directory,
//    where shared export files are staged in plaintext.
// The native device signing/agreement keys go too (DeviceIdentity deleteAll).
//
// Deliberately KEPT, as RN keeps them (localDataReset.ts:53-60): backup
// archives the member saved under Documents/budget-backups. They are sealed
// with the recovery phrase the member wrote down; the phrase copy on this
// device is erased with the vault. The report counts them so the UI can say so.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

import '../backup/backup_destinations.dart' show DeviceBackupFolder;
import '../vault/encrypted_vault.dart';

/// The slice of OS secure storage a wipe needs. Production is
/// [FlutterSecureStorage]; tests enumerate an in-memory map.
abstract interface class WipeableSecureStore {
  Future<Map<String, String>> readAll();
  Future<void> delete(String key);
  Future<void> deleteAll();
}

/// Native per-account device keys (Android Keystore aliases plus commit
/// markers, iOS Keychain items). Returns how many entries were removed.
abstract interface class DeviceKeyEraser {
  Future<int> eraseAll();
}

/// What the budget owns on this device: secure-storage key names (never
/// values) and file paths relative to their root. Sorted, so two inventories
/// compare by value.
class LocalDataInventory {
  LocalDataInventory(Iterable<String> secureKeys, Iterable<String> files)
    : secureKeys = List.unmodifiable([...secureKeys]..sort()),
      files = List.unmodifiable([...files]..sort());
  final List<String> secureKeys;
  final List<String> files;
  bool get isEmpty => secureKeys.isEmpty && files.isEmpty;

  /// Secure entries by what they are, for the report.
  Map<String, int> get secureByKind {
    final out = <String, int>{};
    for (final key in secureKeys) {
      final kind = switch (key) {
        _ when key.startsWith('symply.vault.v1.') => 'vault key',
        _ when key.startsWith('symply.vault.active.') => 'active budget',
        _ when key.startsWith('symply.auth.session.') => 'session',
        _ when key.startsWith('symply.budget.biometric.') => 'biometric',
        _ when key.startsWith('symply.export.selection.') => 'export choice',
        _ => 'other',
      };
      out[kind] = (out[kind] ?? 0) + 1;
    }
    return out;
  }

  Map<String, Object> toJson() => {'secureKeys': secureKeys, 'files': files};
}

/// The audit of one wipe: what was there, what is left, what was kept.
/// RN surfaces the same facts to the member (localDataReset.ts:24,
/// BudgetDangerZoneCard.tsx:118-139); nothing is stored.
class LocalWipeReport {
  const LocalWipeReport({
    required this.before,
    required this.after,
    required this.bytesFreed,
    required this.deviceKeysRemoved,
    required this.keptBackups,
  });
  final LocalDataInventory before, after;
  final int bytesFreed;
  final int deviceKeysRemoved;
  final int keptBackups;
  bool get complete => after.isEmpty;

  String get summary {
    if (!complete) {
      return 'Could not erase everything. Some data may still be on this '
          'device — try again.';
    }
    final kept = keptBackups == 0
        ? ''
        : ' $keptBackups saved backup${keptBackups == 1 ? ' was' : 's were'} '
              'kept; they open only with your recovery phrase.';
    return 'Erased ${before.files.length} file${before.files.length == 1 ? '' : 's'} '
        'and ${before.secureKeys.length} secure entr${before.secureKeys.length == 1 ? 'y' : 'ies'} '
        'from this device.$kept';
  }
}

class LocalDataWiper {
  LocalDataWiper({
    required this.secure,
    required this.roots,
    this.kept = const [],
    this.deviceKeys,
    this.forgetMemory,
  });

  final WipeableSecureStore secure;

  /// Directories whose whole contents belong to the budget.
  final List<Directory> roots;

  /// Directories counted, never touched (saved backups).
  final List<Directory> kept;
  final DeviceKeyEraser? deviceKeys;

  /// Drops keys cached in memory (the vault's shared DEK cache).
  final void Function()? forgetMemory;

  static Future<LocalDataWiper> production() async {
    final support = await getApplicationSupportDirectory();
    final temporary = await getTemporaryDirectory();
    Directory? backups;
    try {
      backups = (await DeviceBackupFolder.open()).directory;
    } catch (_) {
      /* No documents directory: nothing to count. */
    }
    return LocalDataWiper(
      secure: const OsSecureStore(),
      roots: [Directory('${support.path}/encrypted-vaults'), temporary],
      kept: [?backups],
      deviceKeys: const NativeDeviceKeyEraser(),
      forgetMemory: EncryptedVault.forgetNativeKeys,
    );
  }

  Future<LocalDataInventory> inventory() async {
    final files = <String>[];
    for (var i = 0; i < roots.length; i++) {
      for (final file in await _files(roots[i])) {
        files.add('$i:${file.path.substring(roots[i].path.length)}');
      }
    }
    return LocalDataInventory((await secure.readAll()).keys, files);
  }

  Future<LocalWipeReport> wipe() async {
    final before = await inventory();
    var bytes = 0;
    for (final root in roots) {
      for (final file in await _files(root)) {
        try {
          bytes += await file.length();
        } on FileSystemException {
          /* Counted as zero; still deleted below. */
        }
      }
    }
    forgetMemory?.call();
    // Keys before files (RN persistence.ts:283-294): an interrupted wipe
    // leaves ciphertext without the key that opens it.
    for (final key in [...(await secure.readAll()).keys]) {
      await secure.delete(key);
    }
    await secure.deleteAll();
    for (final root in roots) {
      if (!await root.exists()) continue;
      await for (final entry in root.list(followLinks: false)) {
        try {
          await entry.delete(recursive: true);
        } on FileSystemException {
          /* Shows up in `after`; the report says the wipe is incomplete. */
        }
      }
    }
    final keys = await deviceKeys?.eraseAll() ?? 0;
    var keptBackups = 0;
    for (final dir in kept) {
      keptBackups += (await _files(dir)).length;
    }
    return LocalWipeReport(
      before: before,
      after: await inventory(),
      bytesFreed: bytes,
      deviceKeysRemoved: keys,
      keptBackups: keptBackups,
    );
  }

  static Future<List<File>> _files(Directory root) async {
    if (!await root.exists()) return const [];
    return [
      await for (final entry in root.list(recursive: true, followLinks: false))
        if (entry is File) entry,
    ];
  }
}

/// The OS secure store as every writer in lib/ configures it.
class OsSecureStore implements WipeableSecureStore {
  const OsSecureStore();
  // The options every writer in lib/ uses, so reads and deletes address the
  // same Keychain items / Keystore-encrypted preferences.
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(resetOnError: false),
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.unlocked_this_device,
    ),
    mOptions: MacOsOptions(
      accessibility: KeychainAccessibility.unlocked_this_device,
    ),
  );

  @override
  Future<Map<String, String>> readAll() => _storage.readAll();

  @override
  Future<void> delete(String key) => _storage.delete(key: key);

  @override
  Future<void> deleteAll() => _storage.deleteAll();
}

class NativeDeviceKeyEraser implements DeviceKeyEraser {
  const NativeDeviceKeyEraser([
    this._channel = const MethodChannel('symply_budget/device_identity'),
  ]);
  final MethodChannel _channel;

  @override
  Future<int> eraseAll() async =>
      await _channel.invokeMethod<int>('deleteAll') ?? 0;
}
