import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_auth/local_auth.dart';

/// Biometric quick sign-in, ported from React Native `e112797`.
///
/// Policy sources (RN):
/// * `src/services/biometric/index.ts` — availability = hardware AND enrolled
///   (48-58); type names (87-100); one OS prompt with the device passcode
///   fallback enabled (105-122); enabling requires a successful prompt
///   (142-148); disabling needs none (178-191); enrollment keys are scoped to
///   brand + environment, one per device (9-21).
/// * `src/hooks/useBiometricLogin.ts` — a failed or cancelled prompt shows
///   one message and keeps the enrollment (108-113); only a definitive
///   rejection of the stored credential wipes the enrollment (27-38, 126-147).
/// * `src/stores/authStore.ts` — sign-out keeps the enrollment so the
///   sign-in screen can offer biometrics with passcode fallback (229-261).
/// * `src/components/auth/BiometricEnrollmentGate.tsx` — the one-time
///   enrollment offer (34-42) after an 800 ms settle (59-64).
///
/// The OS owns attempt counting, the lockout delay and the passcode fallback:
/// RN keeps no attempt counter of its own (index.ts:105-122). Spring Boot
/// revokes the session on sign-out (docs/AUTH_CONTRACT.md:18, 29), so the
/// credential behind the biometric gate here is the device-local budget, not
/// a refresh token.
enum BiometricKind { facial, fingerprint, iris, none }

enum BiometricOutcome {
  success,

  /// The OS rejected the attempt without an error (RN `success: false`).
  failed,
  cancelled,

  /// The OS locked biometrics after too many attempts.
  lockedOut,
  unavailable,
  error,
}

/// RN index.ts:87-100.
String biometricTypeName(BiometricKind kind, {required bool ios}) =>
    switch (kind) {
      BiometricKind.facial => ios ? 'Face ID' : 'Face Recognition',
      BiometricKind.fingerprint => ios ? 'Touch ID' : 'Fingerprint',
      BiometricKind.iris => 'Iris Scanner',
      BiometricKind.none => 'Biometrics',
    };

/// RN useBiometricLogin.ts:108-111.
const biometricFailureMessage =
    'Biometric authentication failed or no stored credentials';

abstract interface class BiometricAuthenticator {
  /// Hardware present and at least one biometric enrolled.
  Future<bool> isAvailable();
  Future<BiometricKind> kind();

  /// One OS prompt; the device passcode is allowed as a fallback.
  Future<BiometricOutcome> authenticate(String reason);
  bool get ios;
}

class LocalAuthAuthenticator implements BiometricAuthenticator {
  LocalAuthAuthenticator([LocalAuthentication? auth])
    : _auth = auth ?? LocalAuthentication();
  final LocalAuthentication _auth;

  @override
  bool get ios => !kIsWeb && Platform.isIOS;

  @override
  Future<bool> isAvailable() async {
    try {
      final hardware = await _auth.canCheckBiometrics;
      final enrolled = await _auth.getAvailableBiometrics();
      return hardware && enrolled.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<BiometricKind> kind() async {
    try {
      final types = await _auth.getAvailableBiometrics();
      if (types.contains(BiometricType.face)) return BiometricKind.facial;
      if (types.contains(BiometricType.fingerprint)) {
        return BiometricKind.fingerprint;
      }
      if (types.contains(BiometricType.iris)) return BiometricKind.iris;
      return BiometricKind.none;
    } catch (_) {
      return BiometricKind.none;
    }
  }

  @override
  Future<BiometricOutcome> authenticate(String reason) async {
    try {
      final ok = await _auth.authenticate(
        localizedReason: reason,
        // RN `disableDeviceFallback: false` (index.ts:111).
        biometricOnly: false,
      );
      return ok ? BiometricOutcome.success : BiometricOutcome.failed;
    } on LocalAuthException catch (error) {
      return switch (error.code) {
        LocalAuthExceptionCode.userCanceled ||
        LocalAuthExceptionCode.systemCanceled ||
        LocalAuthExceptionCode.timeout ||
        LocalAuthExceptionCode.userRequestedFallback =>
          BiometricOutcome.cancelled,
        LocalAuthExceptionCode.temporaryLockout ||
        LocalAuthExceptionCode.biometricLockout => BiometricOutcome.lockedOut,
        LocalAuthExceptionCode.noBiometricsEnrolled ||
        LocalAuthExceptionCode.noBiometricHardware ||
        LocalAuthExceptionCode.noCredentialsSet ||
        LocalAuthExceptionCode.biometricHardwareTemporarilyUnavailable =>
          BiometricOutcome.unavailable,
        _ => BiometricOutcome.error,
      };
    } catch (_) {
      return BiometricOutcome.error;
    }
  }
}

abstract interface class BiometricLockStorage {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class SecureBiometricLockStorage implements BiometricLockStorage {
  SecureBiometricLockStorage([FlutterSecureStorage? storage])
    : _storage =
          storage ??
          const FlutterSecureStorage(
            // RN WHEN_UNLOCKED_THIS_DEVICE_ONLY (index.ts:155).
            iOptions: IOSOptions(
              accessibility: KeychainAccessibility.unlocked_this_device,
            ),
          );
  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) => _storage.read(key: key);
  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);
  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

class MemoryBiometricLockStorage implements BiometricLockStorage {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}

/// One enrollment per device (RN index.ts:9-21), bound to the account scope
/// of the local budget it unlocks; the signed-out marker and the per-account
/// "prompt shown" set live beside it.
class BiometricLockStore {
  BiometricLockStore([BiometricLockStorage? storage])
    : _storage = storage ?? SecureBiometricLockStorage();
  final BiometricLockStorage _storage;

  static const enrollmentKey = 'symply.budget.biometric.v1.enrollment';
  static const signedOutKey = 'symply.budget.biometric.v1.signed-out';
  static const promptedKey = 'symply.budget.biometric.v1.prompted';

  Future<String?> _scopeAt(String key) async {
    final raw = await _storage.read(key);
    if (raw == null) return null;
    try {
      if (jsonDecode(raw) case {'version': 1, 'scope': final String scope}) {
        return scope;
      }
    } on FormatException {
      // Unreadable reads as absent: biometrics off, password sign-in.
    }
    return null;
  }

  Future<void> _writeScope(String key, String scope) =>
      _storage.write(key, jsonEncode({'version': 1, 'scope': scope}));

  Future<bool> enrolled(String scope) async =>
      await _scopeAt(enrollmentKey) == scope;
  Future<void> enroll(String scope) => _writeScope(enrollmentKey, scope);
  Future<void> unenroll() async {
    await _storage.delete(enrollmentKey);
    await _storage.delete(signedOutKey);
  }

  Future<bool> signedOut(String scope) async =>
      await _scopeAt(signedOutKey) == scope;
  Future<void> markSignedOut(String scope) => _writeScope(signedOutKey, scope);
  Future<void> clearSignedOut() => _storage.delete(signedOutKey);

  Future<Set<String>> _prompted() async {
    final raw = await _storage.read(promptedKey);
    if (raw == null) return {};
    try {
      if (jsonDecode(raw) case {
        'version': 1,
        'scopes': final List<dynamic> scopes,
      }) {
        return scopes.whereType<String>().toSet();
      }
    } on FormatException {
      // Treated as never shown.
    }
    return {};
  }

  Future<bool> prompted(String scope) async =>
      (await _prompted()).contains(scope);
  Future<void> markPrompted(String scope) async {
    final scopes = await _prompted()
      ..add(scope);
    await _storage.write(
      promptedKey,
      jsonEncode({'version': 1, 'scopes': scopes.toList()..sort()}),
    );
  }
}

/// Biometric quick sign-in state for the UI and for [VaultAccessController].
class BiometricLockController extends ChangeNotifier {
  BiometricLockController({
    required BiometricAuthenticator authenticator,
    BiometricLockStore? store,
  }) : _auth = authenticator,
       _store = store ?? BiometricLockStore();

  final BiometricAuthenticator _auth;
  final BiometricLockStore _store;

  bool available = false;
  String typeName = 'Biometrics';
  bool busy = false;
  String? error;
  BiometricOutcome? lastOutcome;
  String? _scope;
  bool enabled = false;
  bool _disposed = false;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// RN index.ts:48-58 and 87-100; re-run whenever a screen mounts.
  Future<void> probe() async {
    available = await _auth.isAvailable();
    typeName = available
        ? biometricTypeName(await _auth.kind(), ios: _auth.ios)
        : 'Biometrics';
    _notify();
  }

  /// Load the toggle state for the local budget's account scope.
  Future<void> load(String scope) async {
    _scope = scope;
    enabled = await _store.enrolled(scope);
    _notify();
  }

  Future<bool> isEnrolled(String scope) => _store.enrolled(scope);
  Future<bool> isSignedOut(String scope) => _store.signedOut(scope);
  Future<void> markSignedOut(String scope) => _store.markSignedOut(scope);
  Future<void> clearSignedOut() => _store.clearSignedOut();

  /// Definitive failure of what the enrollment unlocks: drop it so the
  /// prompt does not loop (RN useBiometricLogin.ts:127-133).
  Future<void> forget() async {
    await _store.unenroll();
    enabled = false;
    _notify();
  }

  /// Enrollment offer: available, not enabled, never shown for this account
  /// (RN BiometricEnrollmentGate.tsx:37-42).
  Future<bool> shouldOffer(String scope) async {
    await probe();
    return available &&
        !await _store.enrolled(scope) &&
        !await _store.prompted(scope);
  }

  Future<void> markPrompted(String scope) => _store.markPrompted(scope);

  /// RN index.ts:142-173; a failed prompt leaves the toggle off
  /// (useBiometricQuickSignIn.ts:53-64).
  Future<bool> enable(String scope) async {
    if (busy) return false;
    busy = true;
    error = null;
    _notify();
    try {
      final outcome = await _auth.authenticate('Enable biometric login');
      lastOutcome = outcome;
      if (outcome != BiometricOutcome.success) {
        error = 'Could not enable $typeName. Please try again.';
        return false;
      }
      await _store.enroll(scope);
      _scope = scope;
      enabled = true;
      return true;
    } catch (_) {
      error = 'An error occurred. Please try again.';
      return false;
    } finally {
      busy = false;
      _notify();
    }
  }

  /// RN index.ts:178-191: no prompt to turn it off.
  Future<void> disable() async {
    if (busy) return;
    busy = true;
    error = null;
    _notify();
    try {
      await _store.unenroll();
      enabled = false;
    } catch (_) {
      error = 'An error occurred. Please try again.';
    } finally {
      busy = false;
      _notify();
    }
  }

  /// The sign-in prompt (RN index.ts:105-122, 226-246). Only an enrolled,
  /// available device prompts.
  Future<BiometricOutcome> verify(String scope) async {
    if (!await _store.enrolled(scope)) {
      return lastOutcome = BiometricOutcome.unavailable;
    }
    if (!available) await probe();
    if (!available) return lastOutcome = BiometricOutcome.unavailable;
    busy = true;
    _notify();
    try {
      return lastOutcome = await _auth.authenticate('Sign in with $typeName');
    } finally {
      busy = false;
      _notify();
    }
  }

  String? get scope => _scope;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
