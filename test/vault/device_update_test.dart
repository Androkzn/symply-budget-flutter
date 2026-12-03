import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/domain/money.dart';
import 'package:symply_budget_flutter/vault/encrypted_vault.dart';
import 'package:symply_budget_flutter/vault/vault_access.dart';

import 'access_test.dart' show Accounts, backend, member, device;
import 'encrypted_vault_test.dart' show Fixture, flip;

void main() {
  test('atomic update preserves unrelated encrypted metadata', () async {
    final f = Fixture();
    final vault = await f.open();
    await vault.createDevice({
      'counter': 0,
      'sync': {
        'pending': ['opaque-fixture'],
      },
      'private': 'synthetic',
    });
    await vault.updateDevice((current) => {...current, 'counter': 1});
    expect(await vault.openDevice(), {
      'counter': 1,
      'sync': {
        'pending': ['opaque-fixture'],
      },
      'private': 'synthetic',
    });
    expect(f.envelope['count'], 2);
    expect(f.snapshots.data.values.single, isNot(contains('synthetic')));
  });
  test(
    'concurrent updates on shared handles serialize without lost changes',
    () async {
      final f = Fixture();
      final first = await f.open();
      await first.createDevice({'counter': 0});
      final handles = await Future.wait(List.generate(20, (_) => f.open()));
      await Future.wait(
        handles.map(
          (v) => v.updateDevice((s) => {'counter': (s['counter'] as int) + 1}),
        ),
      );
      expect(await first.openDevice(), {'counter': 20});
      expect(f.envelope['count'], 21);
    },
  );
  test(
    'failed replacement preserves previous ciphertext and drops unlocked key',
    () async {
      final f = Fixture();
      final vault = await f.open();
      await vault.createDevice({'counter': 0});
      final before = Map<String, String>.from(f.snapshots.data);
      f.snapshots.failWrite = true;
      await expectLater(
        vault.updateDevice((s) => {'counter': 1}),
        throwsA(isA<FileSystemException>()),
      );
      expect(f.snapshots.data, before);
      expect(await vault.status(), VaultStatus.locked);
      f.snapshots.failWrite = false;
      expect(await vault.openDevice(), {'counter': 0});
    },
  );
  test(
    'locked and experimental legacy records cannot run a device transform',
    () async {
      final f = Fixture();
      final vault = await f.open();
      await vault.createDevice({'counter': 0});
      await vault.lock();
      var calls = 0;
      await expectLater(
        vault.updateDevice((s) {
          calls++;
          return s;
        }),
        throwsA(isA<VaultLocked>()),
      );
      final legacy = Fixture();
      final old = await legacy.open();
      await old.create('1234', {'counter': 0});
      final original = Map<String, String>.from(legacy.secure.data);
      await expectLater(
        old.updateDevice((s) {
          calls++;
          return s;
        }),
        throwsA(isA<VaultLegacyFormat>()),
      );
      expect(legacy.secure.data, original);
      expect(calls, 0);
    },
  );
  test(
    'tampered ciphertext is never passed to transform or overwritten',
    () async {
      final f = Fixture();
      final vault = await f.open();
      await vault.createDevice({'counter': 0});
      f.editEnvelope((e) => e['tag'] = flip(e['tag'] as String));
      final before = Map<String, String>.from(f.snapshots.data);
      var calls = 0;
      await expectLater(
        vault.updateDevice((s) {
          calls++;
          return {'counter': 1};
        }),
        throwsA(isA<VaultCorrupted>()),
      );
      expect(calls, 0);
      expect(f.snapshots.data, before);
      expect(await vault.status(), VaultStatus.locked);
    },
  );
  test('transform exception preserves ciphertext and locks key', () async {
    final f = Fixture();
    final vault = await f.open();
    await vault.createDevice({'counter': 0});
    final before = Map<String, String>.from(f.snapshots.data);
    await expectLater(
      vault.updateDevice((_) => throw StateError('synthetic callback failure')),
      throwsStateError,
    );
    expect(f.snapshots.data, before);
    expect(await vault.status(), VaultStatus.locked);
    expect(await vault.openDevice(), {'counter': 0});
  });
  test(
    'queued lock completes first update but forbids following update',
    () async {
      final f = Fixture();
      final vault = await f.open();
      await vault.createDevice({'counter': 0});
      final first = vault.updateDevice((s) => {'counter': 1});
      final locking = vault.lock();
      final after = expectLater(
        vault.updateDevice((s) => {'counter': 2}),
        throwsA(isA<VaultLocked>()),
      );
      await Future.wait([first, locking, after]);
      expect(await vault.openDevice(), {'counter': 1});
    },
  );
  test(
    'normal budget edit retains other durable sync metadata after restart',
    () async {
      final f = Fixture();
      final vault = await f.open();
      final accounts = Accounts();
      final access = VaultAccessController(
        accounts: accounts,
        open: (_) async => vault,
      );
      addTearDown(access.dispose);
      await access.prepare(backend: backend, userId: member, deviceId: device);
      await access.createDevice('Retained', 'CAD');
      await vault.updateDevice(
        (s) => {
          ...s,
          'sync': {
            'epoch': 3,
            'pending': ['opaque-fixture'],
          },
        },
      );
      await access.budget!.addAccount('Cash', const Money(10000));
      await access.lock();
      final restored = await vault.openDevice();
      expect(restored['sync'], {
        'epoch': 3,
        'pending': ['opaque-fixture'],
      });
      await access.restore(configuredBackend: backend);
      expect(access.budget!.view.accounts.single.name, 'Cash');
    },
  );
}
