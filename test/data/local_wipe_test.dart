// AC-DATA-01 / SB-DATA-1 local wipe: storage is enumerated before and after.
// Every writer is the production class over the (mocked) OS secure store and
// a real directory, so a store added later that the wipe misses shows up in
// the `after` inventory.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/auth/auth.dart';
import 'package:symply_budget_flutter/backup/backup_service.dart'
    show backupPhraseNamespace;
import 'package:symply_budget_flutter/data/local_wipe.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/export/budget_export.dart';
import 'package:symply_budget_flutter/export/export_page.dart';
import 'package:symply_budget_flutter/lock/biometric_lock.dart';
import 'package:symply_budget_flutter/vault/encrypted_vault.dart';
import 'package:symply_budget_flutter/vault/local_account.dart';

/// The vault's secure-store port over the same OS store the wipe sees.
class OsVaultSecure implements VaultSecureStore {
  static const _storage = FlutterSecureStorage();
  @override
  Future<String?> read(String key) => _storage.read(key: key);
  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);
}

class CountingKeys implements DeviceKeyEraser {
  int keys = 2;
  @override
  Future<int> eraseAll() async {
    final n = keys;
    keys = 0;
    return n;
  }
}

/// Drops one key on the floor: the wipe must notice and say so.
class StickyStore implements WipeableSecureStore {
  StickyStore(this.inner, this.sticky);
  final WipeableSecureStore inner;
  final String sticky;
  String? kept;
  @override
  Future<Map<String, String>> readAll() async => {
    ...await inner.readAll(),
    ...?kept == null ? null : {sticky: kept!},
  };
  @override
  Future<void> delete(String key) async {
    if (key == sticky) kept = (await inner.readAll())[key];
    await inner.delete(key);
  }

  @override
  Future<void> deleteAll() => inner.deleteAll();
}

final backend = Uri.parse('https://api.example.test/v1');
const userId = '0b5e1d2c-7a3f-4c1e-9d2a-5f6b7c8d9e0f';

class Device {
  Device(this.root);
  final Directory root;
  Directory get vaults => Directory('${root.path}/support/encrypted-vaults');
  Directory get temp => Directory('${root.path}/tmp');
  Directory get backups => Directory('${root.path}/documents/budget-backups');
  final keys = CountingKeys();
  var forgot = 0;

  Future<EncryptedVault> vault() => EncryptedVault.forTesting(
    backend: backend,
    userId: userId,
    secureStore: OsVaultSecure(),
    snapshotStore: FileVaultSnapshotStore(vaults),
    iterations: 2,
  );

  LocalDataWiper wiper([WipeableSecureStore? secure]) => LocalDataWiper(
    secure: secure ?? const OsSecureStore(),
    roots: [vaults, temp],
    kept: [backups],
    deviceKeys: keys,
    forgetMemory: () => forgot++,
  );

  /// Everything a signed-in, enrolled, synced, exported budget leaves behind.
  Future<void> populate() async {
    final account = LocalVaultAccount(backend: backend, userId: userId);
    final opened = await vault();
    await opened.createDevice({
      'version': 1,
      'deviceId': 'device-1',
      'memberId': userId,
      'ledger': BudgetState.fold([]).toJson(),
      backupPhraseNamespace: {'phrase': 'alpha bravo charlie'},
      'relayOutbox': {'h1': <Object>[]},
      'relayInbox': {'h1': <Object>[]},
      'relaySignerCache': {'h1': <String, Object>{}},
    });
    await ActiveVaultAccountStore().write(account);
    await SecureSessionStore(apiBaseUri: backend).write(
      StoredSession(
        Session(
          user: const AuthUser(
            id: userId,
            email: 'wipe@example.test',
            displayName: 'Wipe',
          ),
          accessToken: 'access',
          refreshToken: 'refresh',
          expiresAt: DateTime.utc(2030),
          deviceId: 'device-1',
        ),
      ),
    );
    final lock = BiometricLockStore();
    await lock.enroll(account.scope);
    await lock.markSignedOut(account.scope);
    await lock.markPrompted(account.scope);
    await ScopedExportPreferences(account.scope)
        .write({ExportSection.spending});
    await temp.create(recursive: true);
    await File('${temp.path}/share_plus/budget.csv.txt')
        .create(recursive: true);
    await File('${temp.path}/share_plus/budget.csv.txt')
        .writeAsString('plaintext spending');
    await backups.create(recursive: true);
    await File('${backups.path}/symply-budget-backup.json')
        .writeAsString('{"sealed":true}');
  }
}

void main() {
  late Directory root;
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    root = Directory.systemTemp.createTempSync('symply-wipe-');
  });
  tearDown(() => root.deleteSync(recursive: true));

  test('before: every owned store is enumerated; after: nothing is left but '
      'the saved backup, and the vault cannot be reopened', () async {
    final device = Device(root);
    await device.populate();
    final wiper = device.wiper();

    final before = await wiper.inventory();
    expect(before.secureByKind, {
      'vault key': 1,
      'active budget': 1,
      'session': 1,
      'biometric': 3,
      'export choice': 1,
    });
    expect(before.files, hasLength(2));
    expect(before.files.where((f) => f.endsWith('.vault')), hasLength(1));
    expect(before.files, contains('1:/share_plus/budget.csv.txt'));
    // The phrase, queues and signer cache are inside the vault file.
    final open = await (await device.vault()).openDevice();
    expect(
      open.keys,
      containsAll([
        backupPhraseNamespace,
        'relayOutbox',
        'relayInbox',
        'relaySignerCache',
      ]),
    );

    final report = await wiper.wipe();

    expect(report.complete, isTrue);
    expect(report.after.isEmpty, isTrue);
    expect(await wiper.inventory(), isA<LocalDataInventory>());
    expect((await wiper.inventory()).isEmpty, isTrue);
    expect(await const FlutterSecureStorage().readAll(), isEmpty);
    expect(report.before.secureKeys, before.secureKeys);
    expect(report.before.files, before.files);
    expect(report.bytesFreed, greaterThan(0));
    expect(report.deviceKeysRemoved, 2);
    expect(device.forgot, 1);
    expect(report.keptBackups, 1);
    expect(
      File('${device.backups.path}/symply-budget-backup.json').existsSync(),
      isTrue,
    );
    expect(report.summary, startsWith('Erased 2 files and 7 secure entries'));
    expect(report.summary, contains('1 saved backup was kept'));

    expect(await (await device.vault()).status(), VaultStatus.missing);
    expect(await ActiveVaultAccountStore().read(), isNull);
    expect(await SecureSessionStore(apiBaseUri: backend).read(), isNull);
    expect(
      await BiometricLockStore().enrolled(
        LocalVaultAccount(backend: backend, userId: userId).scope,
      ),
      isFalse,
    );
  });

  test('a key that survives makes the report incomplete, with RN\'s retry '
      'message', () async {
    final device = Device(root);
    await device.populate();
    final sticky = (await const FlutterSecureStorage().readAll()).keys
        .firstWhere((k) => k.startsWith('symply.vault.v1.'));
    final report = await device
        .wiper(StickyStore(const OsSecureStore(), sticky))
        .wipe();
    expect(report.complete, isFalse);
    expect(report.after.secureKeys, [sticky]);
    expect(report.summary, contains('Some data may still be on this device'));
  });

  test(
    'wiping an empty device is complete and reports nothing removed',
    () async {
      final report = await Device(root).wiper().wipe();
      expect(report.complete, isTrue);
      expect(report.before.isEmpty, isTrue);
      expect(jsonEncode(report.after.toJson()), '{"secureKeys":[],"files":[]}');
    },
  );
}
