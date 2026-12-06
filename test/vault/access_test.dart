import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/vault/encrypted_vault.dart';
import 'package:symply_budget_flutter/vault/local_account.dart';
import 'package:symply_budget_flutter/vault/vault_access.dart';

import 'encrypted_vault_test.dart' show Fixture;

const member = '00000000-0000-4000-8000-000000000001';
const device = '00000000-0000-4000-8000-000000000002';
final backend = Uri.parse('https://api.example.test/v1');

class Accounts extends ActiveVaultAccountStore {
  LocalVaultAccount? selected;
  bool failWrite = false;

  @override
  Future<LocalVaultAccount?> read() async => selected;

  @override
  Future<void> write(LocalVaultAccount account) async {
    if (failWrite) throw StateError('Storage unavailable');
    selected = account;
  }

  @override
  Future<void> clear() async => selected = null;
}

/// Deterministic async boundary; no sleeps and no replacement crypto.
class _WriteGate {
  final _entered = Completer<void>();
  final _released = Completer<void>();

  Future<void> get entered =>
      _entered.future.timeout(const Duration(seconds: 5));

  Future<void> pause() async {
    _entered.complete();
    await _released.future;
  }

  void release() {
    if (!_released.isCompleted) _released.complete();
  }
}

class _GatedSecureStore implements VaultSecureStore {
  _GatedSecureStore(this.delegate);
  final VaultSecureStore delegate;
  _WriteGate? nextWrite;

  @override
  Future<String?> read(String key) => delegate.read(key);

  @override
  Future<void> write(String key, String value) async {
    final gate = nextWrite;
    nextWrite = null;
    if (gate != null) await gate.pause();
    await delegate.write(key, value);
  }
}

class _GatedAccounts extends Accounts {
  _WriteGate? nextWrite;

  @override
  Future<void> write(LocalVaultAccount account) async {
    final gate = nextWrite;
    nextWrite = null;
    if (gate != null) await gate.pause();
    await super.write(account);
  }
}

class _AccessFixture {
  _AccessFixture._(
    this.io,
    this.secure,
    this.accounts,
    this.vault,
    this.access,
  );

  final Fixture io;
  final _GatedSecureStore secure;
  final _GatedAccounts accounts;
  final EncryptedVault vault;
  final VaultAccessController access;
  bool _disposed = false;

  static Future<_AccessFixture> prepare() async {
    final io = Fixture();
    final secure = _GatedSecureStore(io.secure);
    final accounts = _GatedAccounts();
    final vault = await EncryptedVault.forTesting(
      backend: backend,
      userId: member,
      secureStore: secure,
      snapshotStore: io.snapshots,
      iterations: 2,
      now: () => io.now,
    );
    final access = VaultAccessController(
      accounts: accounts,
      open: (_) async => vault,
    );
    final fixture = _AccessFixture._(io, secure, accounts, vault, access);
    addTearDown(() async {
      fixture.dispose();
      await vault.lock();
    });
    await access.prepare(backend: backend, userId: member, deviceId: device);
    return fixture;
  }

  _WriteGate pauseNextWrite({required bool activePointer}) {
    final gate = _WriteGate();
    if (activePointer) {
      accounts.nextWrite = gate;
    } else {
      secure.nextWrite = gate;
    }
    addTearDown(gate.release);
    return gate;
  }

  Future<void> expectLocked() async {
    expect(access.phase, VaultAccessPhase.locked);
    expect(access.budget, isNull);
    expect(access.busy, isFalse);
    expect(await vault.status(), VaultStatus.locked);
    await expectLater(
      vault.save({'forbidden': true}),
      throwsA(isA<VaultLocked>()),
    );
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    access.dispose();
  }
}

void main() {
  test('AC-BG-01: another engine\'s committed ops are never rolled back by a '
      'stale foreground write, and are adopted into the view', () async {
    final f = await _AccessFixture.prepare();
    await f.access.createDevice('Household', 'CAD');
    final budget = f.access.budget!;
    // A background wake (other engine) merged a remote op into the vault.
    final remote = BudgetOp(
      opId: '00000000-0000-4000-8000-000000000077',
      hlc: HlcClock(device, wallMs: 1700000000000).stamp,
      deviceId: device,
      memberId: member,
      entity: EntityKind.settings,
      entityId: 'settings',
      action: OpAction.upsert,
      fields: {'name': 'From background'},
    );
    await f.vault.updateDevice((root) {
      final ledger = BudgetState.fromJson(
        Map<String, Object?>.from(root['ledger'] as Map),
      );
      return {
        ...root,
        'ledger': BudgetState.fold([remote], base: ledger).toJson(),
      };
    });
    expect(budget.operations.map((o) => o.opId), isNot(contains(remote.opId)));

    // The foreground edits from its older view: the write keeps the op.
    await budget.edit(
      entity: EntityKind.settings,
      id: 'settings',
      fields: {'name': 'From foreground'},
    );
    List<String> diskOps(Map<String, dynamic> root) =>
        BudgetState.fromJson(Map<String, Object?>.from(root['ledger'] as Map))
            .operations
            .map((o) => o.opId)
            .toList();
    final disk = diskOps(await f.vault.readDevice());
    expect(disk, contains(remote.opId));
    expect(disk.length, budget.operations.length + 1);

    // Under the round lock the view adopts it; a second call is a no-op.
    await f.access.adoptExternalChanges();
    expect(budget.operations.map((o) => o.opId), contains(remote.opId));
    final count = budget.operations.length;
    await f.access.adoptExternalChanges();
    expect(budget.operations.length, count);
    expect(diskOps(await f.vault.readDevice()).length, count);
  });

  for (final creating in [true, false]) {
    test(
      'active-pointer failure after ${creating ? 'create' : 'unlock'} clears key and retains snapshot',
      () async {
        final f = await _AccessFixture.prepare();
        if (!creating) {
          await f.access.createDevice('Retained budget', 'CAD');
          await f.access.budget!.addAccount(
            'Retained account',
            const Money(10000),
          );
          await f.access.lock();
        }
        final previous = Map<String, String>.from(f.io.snapshots.data);
        f.accounts.failWrite = true;
        if (creating) {
          await f.access.createDevice('Retained budget', 'CAD');
        } else {
          await f.access.openDevice();
        }
        await f.expectLocked();
        expect(f.access.error, isNotNull);
        if (!creating) expect(f.io.snapshots.data, previous);
        final persisted = Map<String, String>.from(f.io.snapshots.data);
        f.accounts.failWrite = false;
        await f.access.openDevice();
        expect(f.access.phase, VaultAccessPhase.unlocked);
        expect(f.access.budget!.view.settings!.name, 'Retained budget');
        if (!creating) {
          expect(
            f.access.budget!.view.accounts.single.name,
            'Retained account',
          );
        }
        expect(f.io.snapshots.data, persisted);
        expect(f.accounts.selected!.userId, member);
      },
    );
  }

  test('save failure removes plaintext budget and unlocked UI state', () async {
    final f = await _AccessFixture.prepare();
    await f.access.createDevice('Private budget', 'CAD');
    await f.access.budget!.addAccount('Already saved', const Money(10000));
    final previous = Map<String, String>.from(f.io.snapshots.data);
    final plaintext = f.access.budget!;
    final phases = <VaultAccessPhase>[];
    f.access.addListener(() => phases.add(f.access.phase));
    f.io.snapshots.failWrite = true;
    await expectLater(
      plaintext.addAccount('Must not survive', const Money(20000)),
      throwsA(isA<FileSystemException>()),
    );
    await f.expectLocked();
    expect(plaintext.locked, isTrue);
    expect(() => plaintext.view, throwsStateError);
    expect(phases, isNotEmpty);
    expect(phases.last, VaultAccessPhase.locked);
    expect(f.io.snapshots.data, previous);
    f.io.snapshots.failWrite = false;
    await f.access.openDevice();
    expect(f.access.budget!.view.accounts.map((a) => a.name), [
      'Already saved',
    ]);
  });

  for (final activePointer in [false, true]) {
    final boundary = activePointer
        ? 'active-pointer write'
        : 'vault secure write';
    test(
      'disposed while unlock awaits $boundary never creates a new budget',
      () async {
        final f = await _AccessFixture.prepare();
        await f.access.createDevice('Private budget', 'CAD');
        await f.access.lock();
        var notificationsAfterDisposal = 0;
        var disposed = false;
        f.access.addListener(() {
          if (disposed) notificationsAfterDisposal++;
        });
        if (!activePointer) {
          // Exercise recovery of an interrupted metadata commit. Normal open
          // needs no secure write and imposes no authentication policy.
          f.io.editRecord((r) => r['pending'] = true);
        }
        final gate = f.pauseNextWrite(activePointer: activePointer);
        final pending = f.access.openDevice();
        await gate.entered;
        expect(f.access.busy, isTrue);
        expect(f.access.budget, isNull);
        f.dispose();
        disposed = true;
        gate.release();
        await pending;
        await f.expectLocked();
        expect(notificationsAfterDisposal, 0);
      },
    );

    for (final creating in [true, false]) {
      test(
        'background lock during ${creating ? 'create' : 'unlock'} awaiting $boundary wins activation',
        () async {
          final f = await _AccessFixture.prepare();
          if (!creating) {
            await f.access.createDevice('Private budget', 'CAD');
            await f.access.budget!.addAccount(
              'Retained account',
              const Money(10000),
            );
            await f.access.lock();
          }
          final phases = <VaultAccessPhase>[];
          f.access.addListener(() => phases.add(f.access.phase));
          if (!creating && !activePointer) {
            f.io.editRecord((r) => r['pending'] = true);
          }
          final gate = f.pauseNextWrite(activePointer: activePointer);
          final pending = creating
              ? f.access.createDevice('Private budget', 'CAD')
              : f.access.openDevice();
          await gate.entered;
          expect(f.access.busy, isTrue);
          await f.access.lock();
          expect(f.access.budget, isNull);
          gate.release();
          await pending;
          await f.expectLocked();
          expect(phases, isNot(contains(VaultAccessPhase.unlocked)));
          await f.access.openDevice();
          expect(f.access.phase, VaultAccessPhase.unlocked);
          expect(f.access.budget!.view.settings!.name, 'Private budget');
          if (!creating) {
            expect(
              f.access.budget!.view.accounts.single.name,
              'Retained account',
            );
          }
        },
      );
    }
  }

  test(
    'offline restart unlocks persisted edits independently of online session',
    () async {
      final fixture = Fixture();
      final accounts = Accounts();
      var onlineCalls = 0;
      VaultAccessController open({bool restart = false}) =>
          VaultAccessController(
            accounts: accounts,
            open: (_) => fixture.open(
              backend: backend.toString(),
              userId: member,
              restart: restart,
            ),
            onReauthenticate: () async {
              onlineCalls++;
            },
          );
      final first = open();
      await first.restore(configuredBackend: backend);
      expect(first.phase, VaultAccessPhase.online);
      await first.prepare(backend: backend, userId: member, deviceId: device);
      expect(first.phase, VaultAccessPhase.setup);
      await first.createDevice('Household', 'CAD');
      expect(first.phase, VaultAccessPhase.unlocked);
      await first.budget!.addAccount('Chequing', const Money(10000));
      await first.lock();
      expect(first.budget, isNull);
      final second = open(restart: true);
      await second.restore(configuredBackend: backend);
      // Local device storage opens without imposing an app root lock.
      expect(second.phase, VaultAccessPhase.unlocked);
      expect(second.phase, VaultAccessPhase.unlocked);
      expect(second.budget!.view.accounts.single.name, 'Chequing');
      expect(second.budget!.view.settings!.name, 'Household');
      expect(onlineCalls, 0);
      await second.lock();
      first.dispose();
      second.dispose();
    },
  );

  test(
    'active-account write failure preserves initialized encrypted data',
    () async {
      final fixture = Fixture();
      final accounts = Accounts()..failWrite = true;
      final access = VaultAccessController(
        accounts: accounts,
        open: (_) => fixture.open(backend: backend.toString(), userId: member),
      );
      await access.prepare(backend: backend, userId: member, deviceId: device);
      await access.createDevice('Retained budget', 'CAD');
      expect(access.phase, VaultAccessPhase.locked);
      expect(access.budget, isNull);
      expect(access.error, isNotNull);
      accounts.failWrite = false;
      await access.openDevice();
      expect(access.phase, VaultAccessPhase.unlocked);
      expect(access.budget!.view.settings!.name, 'Retained budget');
      await access.lock();
      access.dispose();
    },
  );

  test('changing backend leaves the other account vault closed', () async {
    final accounts = Accounts()
      ..selected = LocalVaultAccount(backend: backend, userId: member);
    var opens = 0;
    final access = VaultAccessController(
      accounts: accounts,
      open: (_) async {
        opens++;
        throw StateError('Must remain closed');
      },
    );
    await access.restore(
      configuredBackend: Uri.parse('https://other.example.test/v1'),
    );
    expect(access.phase, VaultAccessPhase.online);
    expect(opens, 0);
    expect(accounts.selected!.backend, backend);
    access.dispose();
  });

  test(
    'active account record rejects malformed identifiers and credential URLs',
    () {
      expect(
        () => LocalVaultAccount(backend: backend, userId: 'invalid'),
        throwsFormatException,
      );
      expect(
        () => LocalVaultAccount(
          backend: Uri.parse('https://user:pass@example.test/v1'),
          userId: member,
        ),
        throwsFormatException,
      );
      expect(
        () => LocalVaultAccount.fromJson({'version': 2}),
        throwsFormatException,
      );
    },
  );
}
