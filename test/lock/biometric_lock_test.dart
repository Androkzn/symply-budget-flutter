// AC-LOCK-01 (SB-LOCK-1/2): biometric quick sign-in policy, ported from RN
// e112797 (src/services/biometric/index.ts, src/hooks/useBiometricLogin.ts,
// useBiometricQuickSignIn.ts, src/components/auth/BiometricEnrollmentGate.tsx,
// src/stores/authStore.ts). Real encrypted vault; the OS prompt is the only
// seam (a scripted authenticator, plus a fake LocalAuthPlatform for the
// plugin mapping).
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_auth_platform_interface/local_auth_platform_interface.dart';
import 'package:symply_budget_flutter/auth/auth.dart';
import 'package:symply_budget_flutter/domain/money.dart';
import 'package:symply_budget_flutter/households/household_runtime.dart';
import 'package:symply_budget_flutter/lock/biometric_lock.dart';
import 'package:symply_budget_flutter/vault/encrypted_vault.dart';
import 'package:symply_budget_flutter/vault/vault_access.dart';

import '../households/household_service_test.dart' show FakeRelay, Server;
import '../vault/access_test.dart' show Accounts, backend, member, device;
import '../vault/encrypted_vault_test.dart' show Fixture;

class ScriptedAuthenticator implements BiometricAuthenticator {
  bool available = true;
  BiometricKind biometric = BiometricKind.fingerprint;
  @override
  bool ios = false;
  final outcomes = <BiometricOutcome>[];
  final reasons = <String>[];

  @override
  Future<bool> isAvailable() async => available;

  @override
  Future<BiometricKind> kind() async => biometric;

  @override
  Future<BiometricOutcome> authenticate(String reason) async {
    reasons.add(reason);
    return outcomes.isEmpty ? BiometricOutcome.success : outcomes.removeAt(0);
  }
}

/// A budget on a real encrypted vault, with an enrollment-capable lock.
class LockFixture {
  LockFixture._(this.io, this.vault, this.accounts);

  final Fixture io;
  final EncryptedVault vault;
  final Accounts accounts;
  final auth = ScriptedAuthenticator();
  final storage = MemoryBiometricLockStorage();
  int revocations = 0;
  late BiometricLockController lock = newLock();

  static Future<LockFixture> create() async {
    final io = Fixture();
    final vault = await io.open(userId: member, backend: backend.toString());
    return LockFixture._(io, vault, Accounts());
  }

  BiometricLockController newLock() => BiometricLockController(
    authenticator: auth,
    store: BiometricLockStore(storage),
  );

  VaultAccessController access({Future<EncryptedVault> Function()? open}) =>
      VaultAccessController(
        accounts: accounts,
        open: (_) => open?.call() ?? Future.value(vault),
        onReauthenticate: () async => revocations++,
        biometric: lock,
      );

  /// Sign in, create a budget with one account; returns the open controller.
  Future<VaultAccessController> budget() async {
    final access = this.access();
    await access.prepare(backend: backend, userId: member, deviceId: device);
    await access.createDevice('Lock budget', 'CAD');
    await access.budget!.addAccount('Cash', const Money(50000));
    return access;
  }

  String get scope => '$backend\u0000$member';

  /// A new process: fresh controllers over the same device storage.
  Future<VaultAccessController> coldStart() async {
    lock = newLock();
    final access = this.access();
    await access.restore(configuredBackend: backend);
    return access;
  }
}

class _FakeLocalAuth extends LocalAuthPlatform {
  bool hardware = true;
  List<BiometricType> enrolled = [BiometricType.strong];
  Object? result = true;
  AuthenticationOptions? options;
  String? reason;

  @override
  Future<bool> authenticate({
    required String localizedReason,
    required Iterable<AuthMessages> authMessages,
    AuthenticationOptions options = const AuthenticationOptions(),
  }) async {
    reason = localizedReason;
    this.options = options;
    final value = result;
    if (value is LocalAuthException) throw value;
    return value! as bool;
  }

  @override
  Future<bool> deviceSupportsBiometrics() async => hardware;

  @override
  Future<List<BiometricType>> getEnrolledBiometrics() async => enrolled;

  @override
  Future<bool> isDeviceSupported() async => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('RN biometric service (index.ts)', () {
    test('type names follow the platform (87-100)', () {
      expect(biometricTypeName(BiometricKind.facial, ios: true), 'Face ID');
      expect(
        biometricTypeName(BiometricKind.facial, ios: false),
        'Face Recognition',
      );
      expect(
        biometricTypeName(BiometricKind.fingerprint, ios: true),
        'Touch ID',
      );
      expect(
        biometricTypeName(BiometricKind.fingerprint, ios: false),
        'Fingerprint',
      );
      expect(biometricTypeName(BiometricKind.iris, ios: true), 'Iris Scanner');
      expect(biometricTypeName(BiometricKind.none, ios: false), 'Biometrics');
    });

    test(
      'plugin: passcode fallback allowed; outcomes mapped (105-122)',
      () async {
        final platform = _FakeLocalAuth();
        LocalAuthPlatform.instance = platform;
        final auth = LocalAuthAuthenticator();
        expect(await auth.isAvailable(), isTrue);
        expect(
          await auth.authenticate('Sign in with Biometrics'),
          BiometricOutcome.success,
        );
        // RN disableDeviceFallback: false -> OS passcode/PIN fallback.
        expect(platform.options!.biometricOnly, isFalse);
        expect(platform.reason, 'Sign in with Biometrics');
        platform.result = false;
        expect(await auth.authenticate('x'), BiometricOutcome.failed);
        for (final (code, outcome) in [
          (LocalAuthExceptionCode.userCanceled, BiometricOutcome.cancelled),
          (LocalAuthExceptionCode.systemCanceled, BiometricOutcome.cancelled),
          (LocalAuthExceptionCode.temporaryLockout, BiometricOutcome.lockedOut),
          (LocalAuthExceptionCode.biometricLockout, BiometricOutcome.lockedOut),
          (
            LocalAuthExceptionCode.noBiometricsEnrolled,
            BiometricOutcome.unavailable,
          ),
          (LocalAuthExceptionCode.deviceError, BiometricOutcome.error),
        ]) {
          platform.result = LocalAuthException(code: code);
          expect(await auth.authenticate('x'), outcome, reason: '$code');
        }
        // Available = hardware AND enrolled (48-58).
        platform.enrolled = [];
        expect(await auth.isAvailable(), isFalse);
        platform
          ..enrolled = [BiometricType.fingerprint]
          ..hardware = false;
        expect(await auth.isAvailable(), isFalse);
        platform.hardware = true;
        expect(await auth.kind(), BiometricKind.fingerprint);
        platform.enrolled = [BiometricType.face, BiometricType.fingerprint];
        expect(await auth.kind(), BiometricKind.facial);
      },
    );

    test('enable needs a successful prompt; failure/cancel leave it off '
        '(142-148; useBiometricQuickSignIn.ts:53-64)', () async {
      final f = await LockFixture.create();
      await f.lock.probe();
      expect(f.lock.typeName, 'Fingerprint');
      for (final outcome in [
        BiometricOutcome.failed,
        BiometricOutcome.cancelled,
        BiometricOutcome.lockedOut,
      ]) {
        f.auth.outcomes.add(outcome);
        expect(await f.lock.enable(f.scope), isFalse);
        expect(f.lock.enabled, isFalse);
        expect(f.lock.error, 'Could not enable Fingerprint. Please try again.');
        expect(await f.lock.isEnrolled(f.scope), isFalse);
      }
      expect(await f.lock.enable(f.scope), isTrue);
      expect(f.auth.reasons.last, 'Enable biometric login');
      expect(f.lock.enabled, isTrue);
      expect(await f.lock.isEnrolled(f.scope), isTrue);
      // Disabling needs no prompt (178-191).
      final prompts = f.auth.reasons.length;
      await f.lock.disable();
      expect(f.auth.reasons.length, prompts);
      expect(await f.lock.isEnrolled(f.scope), isFalse);
    });

    test(
      'one enrollment per device, bound to the account scope (9-21)',
      () async {
        final f = await LockFixture.create();
        await f.lock.enable(f.scope);
        expect(await f.lock.isEnrolled('other\u0000account'), isFalse);
        await f.lock.enable('other\u0000account');
        expect(await f.lock.isEnrolled(f.scope), isFalse);
      },
    );
  });

  group('enrollment offer (BiometricEnrollmentGate.tsx:37-42)', () {
    test('offered once per account, only with enrolled biometrics', () async {
      final f = await LockFixture.create();
      f.auth.available = false;
      expect(await f.lock.shouldOffer(f.scope), isFalse);
      f.auth.available = true;
      expect(await f.lock.shouldOffer(f.scope), isTrue);
      await f.lock.markPrompted(f.scope);
      expect(await f.lock.shouldOffer(f.scope), isFalse);
      expect(await f.lock.shouldOffer('other\u0000account'), isTrue);
      await f.lock.enable('other\u0000account');
      expect(await f.lock.shouldOffer('other\u0000account'), isFalse);
    });
  });

  group('lock policy on the local budget', () {
    test(
      'setting off: sign-out revokes and clears local access (no lock)',
      () async {
        final f = await LockFixture.create();
        final access = await f.budget();
        await access.signInForRecovery();
        expect(f.revocations, 1);
        expect(access.phase, VaultAccessPhase.online);
        expect(f.accounts.selected, isNull);
        expect(f.auth.reasons, isEmpty);
        access.dispose();
      },
    );

    test('setting on: sign-out revokes the session and keeps the budget '
        'behind quick sign-in; cold start never auto-prompts', () async {
      final f = await LockFixture.create();
      final access = await f.budget();
      await f.lock.enable(f.scope);
      f.auth.reasons.clear();
      await access.signInForRecovery();
      // Spring: the session is revoked (AUTH_CONTRACT.md:18, 29).
      expect(f.revocations, 1);
      expect(access.phase, VaultAccessPhase.quickSignIn);
      expect(access.budget, isNull);
      expect(access.vault, isNull);
      expect(f.accounts.selected, isNotNull);
      access.dispose();

      final restarted = await f.coldStart();
      expect(restarted.phase, VaultAccessPhase.quickSignIn);
      expect(restarted.budget, isNull);
      // LoginScreen.tsx:84-89: no unprompted biometric.
      expect(f.auth.reasons, isEmpty);
      restarted.dispose();
    });

    test('biometric success opens the local budget offline; the next cold '
        'start stays open (signed in)', () async {
      final f = await LockFixture.create();
      final access = await f.budget();
      await f.lock.enable(f.scope);
      await access.signInForRecovery();
      access.dispose();
      final locked = await f.coldStart();
      await locked.unlockWithBiometrics();
      expect(f.auth.reasons.last, 'Sign in with Fingerprint');
      expect(locked.phase, VaultAccessPhase.unlocked);
      expect(locked.budget!.view.accounts.single.name, 'Cash');
      expect(f.revocations, 1); // No network or session involved.
      locked.dispose();
      final reopened = await f.coldStart();
      expect(reopened.phase, VaultAccessPhase.unlocked);
      reopened.dispose();
    });

    test('failure, cancel and OS lockout keep the lock and the enrollment; '
        'the app adds no attempt counter or wipe (index.ts:105-122)', () async {
      final f = await LockFixture.create();
      final access = await f.budget();
      await f.lock.enable(f.scope);
      await access.signInForRecovery();
      f.auth.outcomes.addAll([
        for (var i = 0; i < 6; i++) BiometricOutcome.failed,
        BiometricOutcome.cancelled,
        BiometricOutcome.lockedOut,
        BiometricOutcome.error,
      ]);
      for (var attempt = 0; attempt < 9; attempt++) {
        await access.unlockWithBiometrics();
        expect(access.phase, VaultAccessPhase.quickSignIn);
        expect(access.error, biometricFailureMessage);
        expect(await f.lock.isEnrolled(f.scope), isTrue);
        expect(await f.vault.exists(), isTrue);
      }
      // OS passcode fallback (or a later biometric) succeeds: no delay or
      // penalty imposed by the app.
      await access.unlockWithBiometrics();
      expect(access.phase, VaultAccessPhase.unlocked);
      expect(access.error, isNull);
      expect(access.budget!.view.accounts.single.name, 'Cash');
      access.dispose();
    });

    test('biometrics no longer enrolled on the device: no prompt, password '
        'route only (useBiometricLogin.ts:73)', () async {
      final f = await LockFixture.create();
      final access = await f.budget();
      await f.lock.enable(f.scope);
      await access.signInForRecovery();
      f.auth
        ..available = false
        ..reasons.clear();
      await f.lock.probe();
      await access.unlockWithBiometrics();
      expect(f.auth.reasons, isEmpty);
      expect(access.phase, VaultAccessPhase.quickSignIn);
      access.usePassword();
      expect(access.phase, VaultAccessPhase.online);
      expect(f.accounts.selected, isNotNull);
      // Password sign-in of the same account reopens the same budget.
      await access.prepare(backend: backend, userId: member, deviceId: device);
      expect(access.phase, VaultAccessPhase.unlocked);
      expect(access.budget!.view.accounts.single.name, 'Cash');
      expect(await f.lock.isSignedOut(f.scope), isFalse);
      access.dispose();
    });

    test(
      'definitive failure after a successful prompt drops the enrollment; '
      'a transient one keeps it (useBiometricLogin.ts:27-38, 127-147)',
      () async {
        final f = await LockFixture.create();
        final access = await f.budget();
        await f.lock.enable(f.scope);
        await access.signInForRecovery();
        access.dispose();

        // Transient: the vault cannot be read right now.
        f.lock = f.newLock();
        var failing = true;
        final flaky = f.access(
          open: () async => failing ? _BrokenVault(f.vault) : f.vault,
        );
        await flaky.restore(configuredBackend: backend);
        expect(flaky.phase, VaultAccessPhase.quickSignIn);
        await flaky.unlockWithBiometrics();
        expect(flaky.phase, VaultAccessPhase.quickSignIn);
        expect(
          flaky.error,
          'The local vault is unavailable. Please try again.',
        );
        expect(await f.lock.isEnrolled(f.scope), isTrue);
        flaky.dispose();
        failing = false;

        // Definitive: the stored budget is gone.
        f.io.snapshots.data.clear();
        f.io.secure.data.clear();
        final gone = await f.coldStart();
        expect(gone.phase, VaultAccessPhase.failed);
        await gone.signInForRecovery();
        expect(await f.lock.isEnrolled(f.scope), isFalse);
        expect(gone.phase, VaultAccessPhase.online);
        gone.dispose();
      },
    );

    test('budget destroyed between the lock screen and a successful prompt: '
        'enrollment dropped, recovery shown', () async {
      final f = await LockFixture.create();
      final access = await f.budget();
      await f.lock.enable(f.scope);
      await access.signInForRecovery();
      access.dispose();
      f.lock = f.newLock();
      final vault = _StatusVault(f.vault);
      final locked = f.access(open: () async => vault);
      await locked.restore(configuredBackend: backend);
      expect(locked.phase, VaultAccessPhase.quickSignIn);
      vault.forced = VaultStatus.destroyed;
      await locked.unlockWithBiometrics();
      expect(locked.phase, VaultAccessPhase.destroyed);
      expect(await f.lock.isEnrolled(f.scope), isFalse);
      locked.dispose();
    });

    test(
      'app resume never locks: RN has no background/resume timeout',
      () async {
        final f = await LockFixture.create();
        final access = await f.budget();
        await f.lock.enable(f.scope);
        final binding = TestWidgetsFlutterBinding.instance;
        binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        expect(access.phase, VaultAccessPhase.unlocked);
        expect(f.auth.reasons.length, 1); // Only the enabling prompt.
        access.dispose();
      },
    );

    test('locked -> no sync; unlocked -> the scheduler attaches', () async {
      final f = await LockFixture.create();
      final access = await f.budget();
      await f.lock.enable(f.scope);
      await access.signInForRecovery();
      final runtime = HouseholdRuntime(
        auth: AuthController(sessionStore: MemorySessionStore()),
        access: access,
        backend: backend,
        relay: FakeRelay(Server(), member, device),
      );
      expect(runtime.scheduler.budget, isNull);
      expect(runtime.service(), isNull);
      await access.unlockWithBiometrics();
      expect(runtime.scheduler.budget, same(access.budget));
      await access.signInForRecovery();
      expect(runtime.scheduler.budget, isNull);
      runtime.dispose();
      access.dispose();
    });
  });
}

class _BrokenVault implements EncryptedVault {
  _BrokenVault(this._inner);
  final EncryptedVault _inner;

  @override
  Future<VaultStatus> status() => _inner.status();

  @override
  Future<bool> get usesDeviceStorage => _inner.usesDeviceStorage;

  @override
  Future<Map<String, dynamic>> openDevice() async =>
      throw StateError('Keystore busy');

  @override
  Future<void> lock() => _inner.lock();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StatusVault implements EncryptedVault {
  _StatusVault(this._inner);
  final EncryptedVault _inner;
  VaultStatus? forced;

  @override
  Future<VaultStatus> status() async => forced ?? await _inner.status();

  @override
  Future<bool> get usesDeviceStorage => _inner.usesDeviceStorage;

  @override
  Future<Map<String, dynamic>> openDevice() => _inner.openDevice();

  @override
  Future<void> lock() => _inner.lock();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
