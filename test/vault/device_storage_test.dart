import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/vault/encrypted_vault.dart';

import 'encrypted_vault_test.dart' show Fixture, MemorySecure;

class FailSecondWrite extends MemorySecure {
  int writes = 0;
  @override
  Future<void> write(String key, String value) async {
    if (++writes == 2) throw const FileSystemException('fixture write failure');
    await super.write(key, value);
  }
}

void main() {
  const initial = <String, dynamic>{
    'version': 1,
    'private': 'synthetic budget',
    'amount': 1234,
  };

  test(
    'normal creation stores a random OS-protected key, no PIN/counter metadata',
    () async {
      final f = Fixture();
      final vault = await f.open();
      await vault.createDevice(initial);
      expect(f.record['v'], 2);
      expect(
        base64Url.decode(base64Url.normalize(f.record['key'] as String)).length,
        32,
      );
      for (final field in ['wrapped', 'failures', 'blockedUntil']) {
        expect(f.record.containsKey(field), isFalse);
      }
      expect(
        f.snapshots.data.values.single,
        isNot(contains('synthetic budget')),
      );
      expect(f.record['pending'], isFalse);
      expect(await vault.usesDeviceStorage, isTrue);
    },
  );

  test('device storage persists save/restart/reopen without PIN or attempt mutations', () async {
    final f = Fixture();
    final first = await f.open();
    await first.createDevice(initial);
    await first.save({...initial, 'amount': 8766});
    await first.lock();
    final records = Map<String, String>.from(f.secure.data);
    final next = await f.open(restart: true);
    for (var i = 0; i < 4; i++) {
      expect((await next.openDevice())['amount'], 8766);
      await next.lock();
    }
    expect(f.secure.data, records);
  });

  test(
    'failed initial file write preserves key and safe retry reuses it',
    () async {
      final f = Fixture();
      final vault = await f.open();
      f.snapshots.failWrite = true;
      await expectLater(
        vault.createDevice(initial),
        throwsA(isA<FileSystemException>()),
      );
      final key = f.record['key'];
      expect(f.record['pending'], isTrue);
      expect(await vault.status(), VaultStatus.missing);
      f.snapshots.failWrite = false;
      await vault.createDevice(initial);
      expect(f.record['key'], key);
      expect(f.record['pending'], isFalse);
      expect(await vault.openDevice(), initial);
    },
  );

  test('interrupted final metadata commit recovers durable ciphertext with retained key', () async {
    final f = Fixture();
    final secure = FailSecondWrite();
    final vault = await EncryptedVault.forTesting(
      backend: Uri.parse('https://example.test'),
      userId: 'fixture',
      secureStore: secure,
      snapshotStore: f.snapshots,
      iterations: 2,
    );
    await expectLater(
      vault.createDevice(initial),
      throwsA(isA<FileSystemException>()),
    );
    expect(jsonDecode(secure.data.values.single)['pending'], isTrue);
    final saved = f.snapshots.data.values.single;
    expect(await vault.openDevice(), initial);
    expect(jsonDecode(secure.data.values.single)['pending'], isFalse);
    expect(f.snapshots.data.values.single, saved);
  });

  test('replaced device key fails closed before overwriting the encrypted snapshot', () async {
    final f = Fixture();
    final vault = await f.open();
    await vault.createDevice(initial);
    final before = f.snapshots.data.values.single;
    f.editRecord((r) => r['key'] = base64Url.encode(List<int>.filled(32, 0)));
    await expectLater(
      vault.save({'overwrite': true}),
      throwsA(isA<VaultCorrupted>()),
    );
    expect(f.snapshots.data.values.single, before);
  });

  test(
    'normal opener preserves and refuses a legacy experimental PIN record',
    () async {
      final f = Fixture();
      final vault = await f.open();
      await vault.create('1234', initial);
      final record = Map<String, String>.from(f.secure.data),
          files = Map<String, String>.from(f.snapshots.data);
      await expectLater(vault.openDevice(), throwsA(isA<VaultLegacyFormat>()));
      expect(f.secure.data, record);
      expect(f.snapshots.data, files);
    },
  );

  test('explicit fixture migration retains original wrapped key and exact ciphertext', () async {
    final f = Fixture();
    final vault = await f.open();
    await vault.create('1234', initial);
    final originalRecord = f.secure.data.values.single,
        cipher = f.snapshots.data.values.single;
    expect(await vault.migrateLegacyFixture('1234'), initial);
    final originalKey = f.secure.data.keys.firstWhere(
      (key) => !key.endsWith('.legacy-preserved.v1'),
    );
    expect(f.secure.data['$originalKey.legacy-preserved.v1'], originalRecord);
    expect(jsonDecode(f.secure.data[originalKey]!)['v'], 2);
    expect(f.snapshots.data.values.single, cipher);
    await vault.lock();
    expect(await vault.openDevice(), initial);
  });

  test(
    'wrong fixture migration secret preserves all original key and data bytes',
    () async {
      final f = Fixture();
      final vault = await f.open();
      await vault.create('1234', initial);
      final keys = Map<String, String>.from(f.secure.data),
          files = Map<String, String>.from(f.snapshots.data);
      await expectLater(vault.migrateLegacyFixture('9999'), throwsException);
      expect(f.secure.data, keys);
      expect(f.snapshots.data, files);
    },
  );

  test(
    'unknown record version fails closed without cleanup or replacement',
    () async {
      final f = Fixture();
      final vault = await f.open();
      await vault.createDevice(initial);
      f.editRecord((r) => r['v'] = 99);
      final keys = Map<String, String>.from(f.secure.data),
          files = Map<String, String>.from(f.snapshots.data);
      await expectLater(vault.openDevice(), throwsA(isA<VaultCorrupted>()));
      expect(f.secure.data, keys);
      expect(f.snapshots.data, files);
    },
  );

  test(
    'storage scopes do not share device keys or erase unrelated records',
    () async {
      final f = Fixture();
      f.secure.data['unrelated'] = 'retained';
      final a = await f.open(userId: 'account-a'),
          b = await f.open(userId: 'account-b');
      await a.createDevice(initial);
      await b.createDevice({'other': true});
      final keys = f.secure.data.entries
          .where((e) => e.key != 'unrelated')
          .map((e) => jsonDecode(e.value)['key'])
          .toList();
      expect(keys[0] == keys[1], isFalse);
      expect(f.secure.data['unrelated'], 'retained');
    },
  );
}
