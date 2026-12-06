import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/sync/background_entry.dart';
import 'package:symply_budget_flutter/sync/background_sync.dart';
import 'package:symply_budget_flutter/vault/encrypted_vault.dart';
import 'package:symply_budget_flutter/vault/vault_access.dart';

/// AC-BG-01: the foreground engine and WorkManager's background engine are
/// isolates (often in one process) that open the same vault directory.

/// Device-key store shared by isolates through a file (stands in for the OS
/// keystore, which is shared by every engine of the app).
class _FileSecureStore implements VaultSecureStore {
  _FileSecureStore(this.path);
  final String path;

  Map<String, dynamic> _all() {
    final file = File(path);
    return file.existsSync()
        ? jsonDecode(file.readAsStringSync()) as Map<String, dynamic>
        : <String, dynamic>{};
  }

  @override
  Future<String?> read(String key) async => _all()[key] as String?;

  @override
  Future<void> write(String key, String value) async {
    final all = _all()..[key] = value;
    File(path).writeAsStringSync(jsonEncode(all), flush: true);
  }
}

String _uuid(int n) =>
    '00000000-0000-4000-8000-${n.toString().padLeft(12, '0')}';

final _backend = Uri.parse('https://api.example.test');

Future<EncryptedVault> _open(String root, {bool locked = true}) async {
  final dir = Directory('$root/encrypted-vaults');
  final vault = await EncryptedVault.forTesting(
    backend: _backend,
    userId: 'user-1',
    secureStore: _FileSecureStore('$root/keys.json'),
    snapshotStore: FileVaultSnapshotStore(dir),
    exclusion: locked ? VaultLock.forDirectory(dir) : null,
  );
  await vault.openDevice();
  return vault;
}

/// One "sync round": read, yield (network), write the value read plus one,
/// as a round's inbox read and checkpoint write are separate vault calls.
Future<int> _rounds(String root, int count, bool locked) async {
  final vault = await _open(root, locked: locked);
  final lock = vault.exclusion;
  for (var i = 0; i < count; i++) {
    Future<void> round() async {
      final n = (await vault.readDevice())['n'] as int;
      await Future<void>.delayed(const Duration(milliseconds: 2));
      await vault.updateDevice((root) => {...root, 'n': n + 1});
    }

    if (lock == null) {
      await round();
    } else {
      await lock.guard(round);
    }
  }
  return count;
}

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('vault-lock-');
    final vault = await EncryptedVault.forTesting(
      backend: _backend,
      userId: 'user-1',
      secureStore: _FileSecureStore('${root.path}/keys.json'),
      snapshotStore: FileVaultSnapshotStore(
        Directory('${root.path}/encrypted-vaults'),
      ),
    );
    await vault.createDevice({'n': 0});
  });

  tearDown(() => root.delete(recursive: true));

  Future<int> finalCount() async =>
      (await (await _open(root.path)).readDevice())['n'] as int;

  test('two isolates, one vault: locked rounds never lose an update', () async {
    final path = root.path;
    final done = await Future.wait([
      Isolate.run(() => _rounds(path, 25, true)),
      Isolate.run(() => _rounds(path, 25, true)),
    ]);
    expect(done, [25, 25]);
    expect(await finalCount(), 50);
    expect(File('$path/encrypted-vaults/.vault.lock').existsSync(), isFalse);
  });

  test('control: without the lock the same rounds lose updates', () async {
    final path = root.path;
    await Future.wait([
      Isolate.run(() => _rounds(path, 25, false)),
      Isolate.run(() => _rounds(path, 25, false)),
    ]);
    expect(await finalCount(), lessThan(50));
  });

  test('a lock held by another isolate makes the background wake skip '
      'as busy without running, then run once it is free', () async {
    final lockPath = '${root.path}/encrypted-vaults/.vault.lock';
    final holding = ReceivePort();
    final release = ReceivePort();
    final exited = ReceivePort();
    await Isolate.spawn(
      (List<Object> args) async {
        final lock = VaultLock.at(args[0] as String);
        if (!await lock.tryAcquire()) throw StateError('lock not acquired');
        final control = ReceivePort();
        (args[1] as SendPort).send(control.sendPort);
        await control.first;
        await lock.release();
        (args[2] as SendPort).send(true);
      },
      [lockPath, holding.sendPort, release.sendPort],
      onExit: exited.sendPort,
    );
    final control = await holding.first as SendPort;

    var ran = 0;
    Future<BackgroundSyncResult> wake() async {
      ran++;
      return const BackgroundSyncResult.synced();
    }

    final lock = VaultLock.at(lockPath);
    final busy = await runHoldingVault(lock, wake);
    expect(busy.status, BackgroundSyncStatus.skipped);
    expect(busy.skip, BackgroundSkip.busy);
    expect(busy.shouldRetry, isFalse);
    expect(ran, 0);
    expect(lock.held, isFalse);

    // A foreground write waits briefly and then reports busy, keeping its key.
    final vault = await _open(root.path);
    final shortLock = VaultLock.at(lockPath);
    await expectLater(
      shortLock.guard(() async {}, wait: const Duration(milliseconds: 200)),
      throwsA(isA<VaultBusy>()),
    );

    control.send(true);
    await release.first;
    await exited.first;
    final free = await runHoldingVault(lock, wake);
    expect(free.status, BackgroundSyncStatus.synced);
    expect(ran, 1);
    expect(File(lockPath).existsSync(), isFalse);
    expect((await vault.readDevice())['n'], 0);
  });

  test('a foreground write waits for the other engine, then lands', () async {
    final dir = Directory('${root.path}/encrypted-vaults');
    final lockPath = '${dir.path}/.vault.lock';
    // Another isolate's live lease (fresh mtime, unknown token).
    File(lockPath).writeAsStringSync('other:token');
    final vault = await EncryptedVault.forTesting(
      backend: _backend,
      userId: 'user-1',
      secureStore: _FileSecureStore('${root.path}/keys.json'),
      snapshotStore: FileVaultSnapshotStore(dir),
      exclusion: VaultLock.at(lockPath, staleAfter: const Duration(minutes: 5)),
    );
    await vault.openDevice();
    final write = vault.updateDevice((r) => {...r, 'n': 1});
    // "The other engine" ends its round mid-wait; the write must then land.
    await Future<void>.delayed(const Duration(milliseconds: 300));
    File(lockPath).deleteSync();
    await write;
    expect((await vault.readDevice())['n'], 1);
  });

  test(
    'a stale lease (dead holder) is broken; reentrant within an isolate',
    () async {
      final lockPath = '${root.path}/stale.lock';
      File(lockPath)
        ..writeAsStringSync('dead:token')
        ..setLastModifiedSync(
          DateTime.now().subtract(const Duration(hours: 1)),
        );
      final lock = VaultLock.at(lockPath);
      expect(await lock.tryAcquire(), isTrue);
      expect(await lock.tryAcquire(), isTrue, reason: 'reentrant');
      await lock.release();
      expect(File(lockPath).existsSync(), isTrue);
      await lock.release();
      expect(File(lockPath).existsSync(), isFalse);
    },
  );

  group('holder liveness (killed foreground process)', () {
    final original = VaultLock.processAlive;
    tearDown(() => VaultLock.processAlive = original);

    String lease(String name, String content) {
      final path = '${root.path}/$name.lock';
      // Fresh mtime: only the holder's liveness can make it stale.
      File(path).writeAsStringSync(content);
      return path;
    }

    test('a lease whose pid is gone is broken at once', () async {
      final path = lease('dead', '424242:token');
      final asked = <int>[];
      VaultLock.processAlive = (pid) {
        asked.add(pid);
        return false;
      };
      final lock = VaultLock.at(path);
      final watch = Stopwatch()..start();
      await lock.acquire(wait: const Duration(seconds: 5));
      expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
      expect(asked, [424242]);
      expect(lock.held, isTrue);
      expect(File(path).readAsStringSync(), startsWith('$pid:'));
      await lock.release();
      expect(File(path).existsSync(), isFalse);
    });

    test('a live, unknowable or unparsable holder keeps exclusion', () async {
      for (final (name, content, alive) in [
        ('live', '424242:token', true),
        ('unknown', '424242:token', null),
        ('opaque', 'other:token', false),
        ('own', '$pid:token', false),
      ]) {
        VaultLock.processAlive = (_) => alive;
        final lock = VaultLock.at(lease(name, content));
        expect(await lock.tryAcquire(), isFalse, reason: name);
        await expectLater(
          lock.acquire(wait: const Duration(milliseconds: 200)),
          throwsA(isA<VaultBusy>()),
          reason: name,
        );
      }
    });

    test('the staleAfter timeout still breaks a lease whose holder cannot '
        'be judged', () async {
      VaultLock.processAlive = (_) => null;
      final path = lease('old', '424242:token');
      File(
        path,
      ).setLastModifiedSync(DateTime.now().subtract(const Duration(hours: 1)));
      expect(await VaultLock.at(path).tryAcquire(), isTrue);
    });

    test('the real probe sees this process and a missing pid', () {
      final alive = original(pid);
      if (alive == null) return; // no readable /proc on this platform
      expect(alive, isTrue);
      expect(original(0x7ffffff0), isFalse);
    });
  });

  test('a write never rolls back operations another engine committed', () {
    BudgetOp op(String id, int ms) => BudgetOp(
      opId: id,
      hlc: HlcClock(_uuid(9)).send(ms).stamp,
      deviceId: _uuid(9),
      memberId: _uuid(8),
      entity: EntityKind.settings,
      entityId: 'settings',
      action: OpAction.upsert,
      fields: {'name': 'op $ms'},
    );
    final a = op(_uuid(1), 1000);
    final b = op(_uuid(2), 2000);
    final c = op(_uuid(3), 3000);
    // Disk: background merged b. Foreground view still lacks b, adds c.
    final disk = {
      'ledger': BudgetState.fold([a, b]).toJson(),
    };
    final next = {
      'ledger': BudgetState.fold([a, c]).toJson(),
    };
    final merged = mergeDiskLedger(disk, next)['ledger'] as Map;
    final ops = BudgetState.fromJson(Map<String, Object?>.from(merged))
        .operations
        .map((o) => o.opId);
    expect(ops, containsAll([_uuid(1), _uuid(2), _uuid(3)]));
    // Nothing new on disk: the write is unchanged.
    expect(
      mergeDiskLedger({
        'ledger': BudgetState.fold([a]).toJson(),
      }, next),
      isEmpty,
    );
  });
}
