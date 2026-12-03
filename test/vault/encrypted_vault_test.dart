import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/vault/encrypted_vault.dart';

class MemorySecure implements VaultSecureStore {
  MemorySecure([Map<String, String>? data]) : data = data ?? {};
  final Map<String, String> data;
  bool failWrite = false;
  void Function()? afterWrite;

  @override
  Future<String?> read(String key) async => data[key];

  @override
  Future<void> write(String key, String value) async {
    if (failWrite) {
      throw const FileSystemException('secure storage unavailable');
    }
    data[key] = value;
    afterWrite?.call();
  }
}

class MemorySnapshots implements VaultSnapshotStore {
  final data = <String, String>{};
  bool failWrite = false;

  @override
  Future<String?> read(String name) async => data[name];

  @override
  Future<void> writeAtomically(String name, String ciphertext) async {
    if (failWrite) {
      throw const FileSystemException('snapshot storage unavailable');
    }
    data[name] = ciphertext;
  }
}

class Fixture {
  final secure = MemorySecure();
  final snapshots = MemorySnapshots();
  DateTime now = DateTime.utc(2026, 12, 3);

  Future<EncryptedVault> open({
    String backend = 'https://api.example.test',
    String userId = 'user-a',
    bool restart = false,
    int iterations = 2,
  }) => EncryptedVault.forTesting(
    backend: Uri.parse(backend),
    userId: userId,
    secureStore: restart ? MemorySecure(secure.data) : secure,
    snapshotStore: snapshots,
    iterations: iterations,
    now: () => now,
  );

  Map<String, dynamic> get record =>
      jsonDecode(secure.data.values.single) as Map<String, dynamic>;
  Map<String, dynamic> get envelope =>
      jsonDecode(snapshots.data.values.single) as Map<String, dynamic>;

  void editRecord(void Function(Map<String, dynamic>) edit) {
    final value = record;
    edit(value);
    secure.data[secure.data.keys.single] = jsonEncode(value);
  }

  void editEnvelope(void Function(Map<String, dynamic>) edit) {
    final value = envelope;
    edit(value);
    snapshots.data[snapshots.data.keys.single] = jsonEncode(value);
  }
}

String flip(String encoded, [int offset = 0]) {
  final bytes = base64Url.decode(base64Url.normalize(encoded));
  bytes[offset] ^= 1;
  return base64Url.encode(bytes).replaceAll('=', '');
}

void main() {
  const initial = <String, dynamic>{
    'secret': 'financial plaintext must never be on disk',
    'accounts': [
      {'minor': 12345, 'currency': 'CAD'},
    ],
    'pending': true,
  };

  test('TR-VAULT-1/2 real crypto roundtrip, save, lock and restart', () async {
    final f = Fixture();
    final vault = await f.open();
    expect(await vault.exists(), isFalse);
    expect(await vault.status(), VaultStatus.missing);
    await expectLater(vault.unlock('1234'), throwsA(isA<VaultNotFound>()));
    await vault.create('1234', initial);
    expect(await vault.status(), VaultStatus.unlocked);
    expect(f.secure.data.values.single, isNot(contains('financial plaintext')));
    expect(
      f.snapshots.data.values.single,
      isNot(contains('financial plaintext')),
    );
    expect(
      f.record.keys,
      unorderedEquals(['v', 'failures', 'blockedUntil', 'wrapped']),
    );
    final wrapped = f.record['wrapped'] as Map;
    expect(
      base64Url.decode(base64Url.normalize(wrapped['salt'] as String)),
      hasLength(16),
    );
    expect(
      base64Url.decode(base64Url.normalize(wrapped['ciphertext'] as String)),
      hasLength(32),
    );
    expect(f.snapshots.data.keys.single, matches(r'^[a-f0-9]{64}$'));
    final oldNonce = f.envelope['nonce'];
    await vault.save({'value': 2});
    expect(f.envelope['nonce'], isNot(oldNonce));
    expect(f.envelope['count'], 2);
    await vault.lock();
    expect(await vault.status(), VaultStatus.locked);
    await expectLater(vault.save(initial), throwsA(isA<VaultLocked>()));
    final restarted = await f.open(restart: true);
    expect(await restarted.status(), VaultStatus.locked);
    expect(await restarted.unlock('1234'), {'value': 2});
    await restarted.lock();
    expect(await restarted.unlock('1234'), {'value': 2});
    await expectLater(
      restarted.create('1234', initial),
      throwsA(isA<VaultAlreadyExists>()),
    );
  });

  test('TR-CRYPTO production KDF default is 600000 and roundtrips', () async {
    final f = Fixture();
    final vault = await EncryptedVault.forTesting(
      backend: Uri.parse('https://api.example.test'),
      userId: 'user-a',
      secureStore: f.secure,
      snapshotStore: f.snapshots,
    );
    await vault.create('123456789012', initial);
    expect((f.record['wrapped'] as Map)['iterations'], 600000);
    await vault.lock();
    expect(await vault.unlock('123456789012'), initial);
  }, timeout: const Timeout(Duration(minutes: 2)));

  for (final pin in [
    '123',
    '1234567890123',
    '１２３４',
    '١٢٣٤',
    '12 4',
    '1234\n',
    'abcd',
    '',
  ]) {
    test('PIN format rejected: ${jsonEncode(pin)}', () async {
      final f = Fixture();
      final vault = await f.open();
      await expectLater(
        vault.create(pin, initial),
        throwsA(isA<VaultInvalidPin>()),
      );
      expect(f.secure.data, isEmpty);
      expect(f.snapshots.data, isEmpty);
      await vault.create('1234', initial);
      await expectLater(vault.unlock(pin), throwsA(isA<VaultInvalidPin>()));
      expect(f.record['failures'], 0);
    });
  }

  test(
    'TR-VAULT-3 delays persist over restart, wipe only scoped DEK on tenth',
    () async {
      final f = Fixture();
      var vault = await f.open();
      await vault.create('1234', initial);
      final vaultKey = f.secure.data.keys.single;
      f.secure.data['unrelated-session'] = 'preserve this';
      final ciphertext = Map<String, String>.from(f.snapshots.data);
      const delays = [0, 0, 0, 1, 2, 5, 15, 30, 60];
      for (var i = 0; i < delays.length; i++) {
        final delay = Duration(seconds: delays[i]);
        await expectLater(
          vault.unlock('9999'),
          throwsA(
            isA<VaultWrongPin>()
                .having((e) => e.failures, 'failures', i + 1)
                .having((e) => e.retryAfter, 'retryAfter', delay),
          ),
        );
        vault = await f.open(restart: true);
        if (delay > Duration.zero) {
          final before = f.secure.data[vaultKey];
          await expectLater(
            vault.unlock('1234'),
            throwsA(
              isA<VaultRetryRequired>().having(
                (e) => e.retryAfter,
                'retryAfter',
                delay,
              ),
            ),
          );
          expect(f.secure.data[vaultKey], before);
          f.now = f.now.add(delay);
        }
      }
      await expectLater(vault.unlock('9999'), throwsA(isA<VaultDestroyed>()));
      expect(jsonDecode(f.secure.data[vaultKey]!)['wrapped'], isNull);
      expect(f.secure.data['unrelated-session'], 'preserve this');
      expect(f.snapshots.data, ciphertext);
      vault = await f.open(restart: true);
      expect(await vault.status(), VaultStatus.destroyed);
      expect(await vault.exists(), isTrue);
      await expectLater(vault.unlock('1234'), throwsA(isA<VaultDestroyed>()));
      await expectLater(vault.save(initial), throwsA(isA<VaultDestroyed>()));
      await expectLater(
        vault.create('1234', initial),
        throwsA(isA<VaultAlreadyExists>()),
      );
      await vault.recreateAfterSignIn('4321', {'fresh': true});
      expect(await vault.unlock('4321'), {'fresh': true});
      expect(f.secure.data['unrelated-session'], 'preserve this');
    },
  );

  test(
    'correct tenth attempt succeeds; success resets persisted failures',
    () async {
      final f = Fixture();
      final vault = await f.open();
      await vault.create('1234', initial);
      f.editRecord((r) {
        r['failures'] = 9;
        r['blockedUntil'] = 0;
      });
      expect(await vault.unlock('1234'), initial);
      expect(f.record['failures'], 0);
      await expectLater(
        vault.unlock('9999'),
        throwsA(isA<VaultWrongPin>().having((e) => e.failures, 'failures', 1)),
      );
    },
  );

  test(
    'interrupted tenth attempt completes key destruction at restart',
    () async {
      final f = Fixture();
      final vault = await f.open();
      await vault.create('1234', initial);
      f.editRecord((r) => r['failures'] = 10);
      final restarted = await f.open(restart: true);
      expect(await restarted.status(), VaultStatus.destroyed);
      expect(f.record.containsKey('wrapped'), isFalse);
    },
  );

  test('concurrent saves serialize; queued lock prevents following save on all handles', () async {
    final f = Fixture();
    final vault = await f.open();
    final second = await f.open();
    await vault.create('1234', initial);
    await Future.wait(
      List.generate(20, (i) => (i.isEven ? vault : second).save({'value': i})),
    );
    expect(f.envelope['count'], 21);
    expect(await vault.unlock('1234'), {'value': 19});
    final save = vault.save({'value': 20});
    final lock = second.lock();
    final rejected = expectLater(
      vault.save({'value': 21}),
      throwsA(isA<VaultLocked>()),
    );
    await Future.wait([save, lock, rejected]);
    expect(await vault.status(), VaultStatus.locked);
    expect(await second.unlock('1234'), {'value': 20});
    await vault.lock();
    expect(await second.status(), VaultStatus.locked);
  });

  test(
    'concurrent wrong PINs cannot lose attempt increments or bypass delay',
    () async {
      final f = Fixture();
      final vault = await f.open();
      final second = await f.open();
      await vault.create('1234', initial);
      final errors = await Future.wait(
        List.generate(20, (i) async {
          try {
            await (i.isEven ? vault : second).unlock('9999');
            return null;
          } catch (error) {
            return error;
          }
        }),
      );
      expect(errors.whereType<VaultWrongPin>().map((e) => e.failures), [
        1,
        2,
        3,
        4,
      ]);
      expect(errors.whereType<VaultRetryRequired>(), hasLength(16));
      expect(f.record['failures'], 4);
    },
  );

  for (final field in ['nonce', 'ciphertext', 'tag']) {
    test(
      'TR-CRYPTO-4 snapshot $field tamper fails closed on unlock/save',
      () async {
        final f = Fixture();
        final vault = await f.open();
        await vault.create('1234', initial);
        f.editEnvelope((r) => r[field] = flip(r[field] as String));
        final damaged = f.snapshots.data.values.single;
        await expectLater(
          vault.save({'overwrite': true}),
          throwsA(isA<VaultCorrupted>()),
        );
        expect(await vault.status(), VaultStatus.locked);
        await expectLater(vault.unlock('1234'), throwsA(isA<VaultCorrupted>()));
        expect(f.snapshots.data.values.single, damaged);
        await expectLater(
          vault.create('1234', initial),
          throwsA(isA<VaultAlreadyExists>()),
        );
      },
    );
    test('TR-CRYPTO-4 wrapped key $field tamper is never accepted', () async {
      final f = Fixture();
      final vault = await f.open();
      await vault.create('1234', initial);
      f.editRecord((r) {
        final wrap = r['wrapped'] as Map;
        wrap[field] = flip(wrap[field] as String);
      });
      await expectLater(vault.unlock('1234'), throwsA(isA<VaultWrongPin>()));
      expect(await vault.status(), VaultStatus.locked);
    });
  }

  test('failure delay begins after verification, not before KDF', () async {
    final f = Fixture();
    final vault = await f.open();
    await vault.create('1234', initial);
    f.editRecord((r) => r['failures'] = 3);
    // Simulate five seconds elapsing after the attempt reservation, while the
    // KDF executes. The final delay must still be a full second.
    f.secure.afterWrite = () {
      f.now = f.now.add(const Duration(seconds: 5));
      f.secure.afterWrite = null;
    };
    await expectLater(vault.unlock('9999'), throwsA(isA<VaultWrongPin>()));
    await expectLater(
      vault.unlock('1234'),
      throwsA(
        isA<VaultRetryRequired>().having(
          (e) => e.retryAfter,
          'full delay',
          const Duration(seconds: 1),
        ),
      ),
    );
    f.now = f.now.add(const Duration(seconds: 1));
    expect(await vault.unlock('1234'), initial);
  });

  test('TR-CRYPTO-4 every byte of snapshot nonce, ciphertext and tag authenticates', () async {
    final baseline = Fixture();
    final originalVault = await baseline.open();
    await originalVault.create('1234', initial);
    await originalVault.lock();
    final original = baseline.envelope;
    for (final field in ['nonce', 'ciphertext', 'tag']) {
      final encoded = original[field] as String;
      final size = base64Url.decode(base64Url.normalize(encoded)).length;
      for (var offset = 0; offset < size; offset++) {
        final f = Fixture();
        f.secure.data.addAll(baseline.secure.data);
        f.snapshots.data.addAll(baseline.snapshots.data);
        f.editEnvelope((r) => r[field] = flip(encoded, offset));
        final vault = await f.open();
        await expectLater(
          vault.unlock('1234'),
          throwsA(isA<VaultCorrupted>()),
          reason: '$field byte $offset',
        );
      }
    }
  });

  test('TR-CRYPTO-4 every byte of wrapped salt, nonce, ciphertext and tag authenticates', () async {
    final baseline = Fixture();
    final originalVault = await baseline.open();
    await originalVault.create('1234', initial);
    await originalVault.lock();
    final original = baseline.record['wrapped'] as Map;
    for (final field in ['salt', 'nonce', 'ciphertext', 'tag']) {
      final encoded = original[field] as String;
      final size = base64Url.decode(base64Url.normalize(encoded)).length;
      for (var offset = 0; offset < size; offset++) {
        final f = Fixture();
        f.secure.data.addAll(baseline.secure.data);
        f.snapshots.data.addAll(baseline.snapshots.data);
        f.editRecord(
          (r) => (r['wrapped'] as Map)[field] = flip(encoded, offset),
        );
        final vault = await f.open();
        await expectLater(
          vault.unlock('1234'),
          throwsA(isA<VaultWrongPin>()),
          reason: '$field byte $offset',
        );
      }
    }
  });

  test('snapshot counter is authenticated AAD', () async {
    final f = Fixture();
    final vault = await f.open();
    await vault.create('1234', initial);
    f.editEnvelope((r) => r['count'] = 2);
    await expectLater(vault.unlock('1234'), throwsA(isA<VaultCorrupted>()));
  });

  test('wrapped key substitution while unlocked prevents saving', () async {
    final f = Fixture();
    final vault = await f.open();
    await vault.create('1234', initial);
    final snapshot = f.snapshots.data.values.single;
    f.editRecord((r) {
      final wrapped = r['wrapped'] as Map;
      wrapped['tag'] = flip(wrapped['tag'] as String);
    });
    await expectLater(
      vault.save({'overwrite': true}),
      throwsA(isA<VaultCorrupted>()),
    );
    expect(f.snapshots.data.values.single, snapshot);
    expect(await vault.status(), VaultStatus.locked);
  });

  for (final changeBackend in [false, true]) {
    test(
      'AAD rejects copied key/snapshot under another ${changeBackend ? 'backend' : 'account'}',
      () async {
        final f = Fixture();
        final a = await f.open();
        await a.create('1234', initial);
        final originalRecord = f.secure.data.values.single;
        final originalSnapshot = f.snapshots.data.values.single;
        final b = await f.open(
          userId: changeBackend ? 'user-a' : 'user-b',
          backend: changeBackend
              ? 'https://other.example.test'
              : 'https://api.example.test',
        );
        await b.create('1234', {'other': true});
        f.secure.data[f.secure.data.keys.last] = originalRecord;
        f.snapshots.data[f.snapshots.data.keys.last] = originalSnapshot;
        await expectLater(b.unlock('1234'), throwsA(isA<VaultWrongPin>()));
        expect(await a.unlock('1234'), initial);
      },
    );
  }

  test(
    'AAD rejects transplanted snapshot even when own wrapped key is valid',
    () async {
      final f = Fixture();
      final a = await f.open();
      await a.create('1234', initial);
      final original = f.snapshots.data.values.single;
      final b = await f.open(userId: 'user-b');
      await b.create('1234', initial);
      f.snapshots.data[f.snapshots.data.keys.last] = original;
      await expectLater(b.unlock('1234'), throwsA(isA<VaultCorrupted>()));
    },
  );

  test(
    'malformed envelopes/records and mismatched KDF never recreate',
    () async {
      final mutations = <void Function(Fixture)>[
        (f) => f.secure.data[f.secure.data.keys.single] = '{',
        (f) => f.editRecord((r) => r['failures'] = -1),
        (f) => f.editRecord((r) => r['blockedUntil'] = 'bad'),
        (f) =>
            f.editRecord((r) => (r['wrapped'] as Map)['iterations'] = 10000000),
        (f) => f.editRecord((r) => (r['wrapped'] as Map)['iterations'] = 2.0),
        (f) => f.editRecord((r) => (r['wrapped'] as Map)['salt'] = 'AA=='),
        (f) => f.editRecord((r) => (r['wrapped'] as Map)['salt'] = 'AB'),
        (f) => f.editRecord((r) => (r['wrapped'] as Map)['nonce'] = 'AA'),
        (f) => f.editEnvelope((r) => r['count'] = 0),
        (f) => f.snapshots.data[f.snapshots.data.keys.single] = '[]',
        (f) => f.snapshots.data.clear(),
        (f) => f.secure.data.clear(),
      ];
      for (final mutate in mutations) {
        final f = Fixture();
        final vault = await f.open();
        await vault.create('1234', initial);
        mutate(f);
        await expectLater(vault.status(), throwsA(isA<VaultCorrupted>()));
        await expectLater(vault.unlock('1234'), throwsA(isA<VaultCorrupted>()));
        await expectLater(
          vault.create('1234', initial),
          throwsA(anyOf(isA<VaultCorrupted>(), isA<VaultAlreadyExists>())),
        );
      }
    },
  );

  test('snapshot message budget prevents further encryption', () async {
    final f = Fixture();
    final vault = await f.open();
    await vault.create('1234', initial);
    // Even changing an unauthenticated counter to bypass the budget fails.
    f.editEnvelope((r) => r['count'] = 0x100000000);
    await expectLater(vault.save(initial), throwsA(isA<VaultCorrupted>()));
    expect(await vault.status(), VaultStatus.locked);
  });

  test(
    'failed writes lock key; failed creation leaves orphan fail-closed',
    () async {
      final f = Fixture();
      final vault = await f.open();
      await vault.create('1234', initial);
      final previous = f.snapshots.data.values.single;
      f.snapshots.failWrite = true;
      await expectLater(
        vault.save({'value': 2}),
        throwsA(isA<FileSystemException>()),
      );
      expect(await vault.status(), VaultStatus.locked);
      expect(f.snapshots.data.values.single, previous);
      f.snapshots.failWrite = false;
      expect(await vault.unlock('1234'), initial);
      f.secure.failWrite = true;
      await expectLater(
        vault.unlock('9999'),
        throwsA(isA<FileSystemException>()),
      );
      expect(await vault.status(), VaultStatus.locked);
      final orphan = Fixture();
      orphan.secure.failWrite = true;
      final incomplete = await orphan.open();
      await expectLater(
        incomplete.create('1234', initial),
        throwsA(isA<FileSystemException>()),
      );
      orphan.secure.failWrite = false;
      await expectLater(incomplete.status(), throwsA(isA<VaultCorrupted>()));
      await expectLater(
        incomplete.create('1234', initial),
        throwsA(isA<VaultCorrupted>()),
      );
    },
  );

  test('native file store persists ciphertext only and atomically replaces on restart', () async {
    final directory = await Directory.systemTemp.createTemp('vault-test-');
    addTearDown(() => directory.delete(recursive: true));
    final secure = MemorySecure();
    Future<EncryptedVault> open() => EncryptedVault.forTesting(
      backend: Uri.parse('https://api.example.test'),
      userId: 'user-a',
      secureStore: MemorySecure(secure.data),
      snapshotStore: FileVaultSnapshotStore(directory),
      iterations: 2,
    );
    var vault = await open();
    await vault.create('1234', initial);
    await Future.wait(List.generate(10, (i) => vault.save({'saved': i})));
    await vault.lock();
    final files = await directory.list().toList();
    expect(files, hasLength(1));
    expect(
      files.single.path.split('/').last,
      matches(r'^[a-f0-9]{64}\.vault$'),
    );
    expect(
      await File(files.single.path).readAsString(),
      isNot(contains('saved')),
    );
    vault = await open();
    expect(await vault.status(), VaultStatus.locked);
    expect(await vault.unlock('1234'), {'saved': 9});
    await vault.save(initial);
    expect(
      await File(files.single.path).readAsString(),
      isNot(contains('financial plaintext')),
    );
    await expectLater(
      FileVaultSnapshotStore(directory).read('../escape'),
      throwsArgumentError,
    );
    await File(files.single.path).writeAsBytes([0xff], flush: true);
    await expectLater(vault.status(), throwsA(isA<VaultCorrupted>()));
    await expectLater(vault.unlock('1234'), throwsA(isA<VaultCorrupted>()));
  });
}
