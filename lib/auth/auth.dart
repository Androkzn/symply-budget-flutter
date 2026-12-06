import 'package:flutter/foundation.dart';

import 'auth_transport.dart';
import 'session_store.dart';
import 'registration.dart';
import '../sync/relay_api.dart';
import '../sync/crypto.dart' show KeyEnvelopeUpload, SealedOpUpload;

export 'auth_transport.dart';
export 'session_store.dart';
export 'registration.dart';

part 'auth_relay.dart';

enum AuthStatus {
  booting,
  signedOut,
  submitting,
  signedIn,
  recoveryRequired,
  signingOut,
}

class AuthController extends ChangeNotifier {
  AuthController({
    required this._sessionStore,
    this._transport,
    this._deviceRegistration,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final SessionStore _sessionStore;
  final AuthTransport? _transport;
  final Future<DeviceRegistration> Function(String email)? _deviceRegistration;
  final DateTime Function() _now;

  AuthStatus _status = AuthStatus.booting;
  Session? _session;
  AuthFailureKind? _failure;
  int _intent = 0;
  bool _disposed = false;
  Future<void> _storageTail = Future<void>.value();
  Future<void>? _restoreTask;
  int? _restoreIntent;
  Future<bool>? _renewTask;
  int? _renewIntent;
  String? _registrationError;
  String? _registrationNotice;
  String? _registrationEmail;
  String? get registrationError => _registrationError;
  String? get registrationNotice => _registrationNotice;
  String? get registrationEmail => _registrationEmail;
  bool _registrationNeedsSignIn = false;

  bool get canRegister =>
      !_disposed &&
      canSignIn &&
      _transport is RegistrationTransport &&
      !_registrationNeedsSignIn;

  bool _clearBeforeRestore = false;

  AuthStatus get status => _status;
  AuthUser? get user => _session?.user;
  String? get deviceId => _session?.deviceId;
  AuthFailureKind? get failure => _failure;
  bool get canSignIn => _transport != null && _deviceRegistration != null;

  String? get errorMessage => switch (_failure) {
    null => null,
    AuthFailureKind.invalidCredentials => 'Invalid email or password.',
    AuthFailureKind.invalidInput => 'Enter a valid email address and password.',
    AuthFailureKind.expired => 'Your session expired. Please sign in again.',
    AuthFailureKind.deviceRevoked => 'This device has been revoked.',
    AuthFailureKind.deviceIdentity =>
      'The device sign-in keys are unavailable.',
    AuthFailureKind.throttled => 'Too many attempts. Try again later.',
    AuthFailureKind.unavailable =>
      'The sign-in service is unavailable. Try again.',
    AuthFailureKind.invalidResponse =>
      'The sign-in service returned an unexpected response.',
    AuthFailureKind.notConfigured => 'Sign-in is unavailable in this build.',
    AuthFailureKind.storage =>
      'Secure session storage is unavailable. Try again.',
  };

  Future<void> restore() {
    if (_disposed ||
        (_status != AuthStatus.booting &&
            _status != AuthStatus.recoveryRequired)) {
      return Future<void>.value();
    }
    if (_restoreTask != null && _restoreIntent == _intent) return _restoreTask!;
    final intent = _intent;
    late final Future<void> task;
    task = _restore(intent).whenComplete(() {
      if (identical(_restoreTask, task)) _restoreTask = null;
    });
    _restoreIntent = intent;
    _restoreTask = task;
    return task;
  }

  Future<void> _restore(int intent) async {
    _set(AuthStatus.booting);
    if (_clearBeforeRestore) {
      await _clearSession(null, intent);
      return;
    }
    if (_transport == null) {
      if (_owns(intent)) _set(AuthStatus.signedOut);
      return;
    }
    StoredSession? stored;
    try {
      stored = await _sessionStore.read();
    } on FormatException {
      await _clearSession(null, intent);
      return;
    } catch (_) {
      if (_owns(intent)) {
        _set(AuthStatus.recoveryRequired, AuthFailureKind.storage);
      }
      return;
    }
    if (!_owns(intent)) {
      if (stored != null) await _revoke(stored.session);
      return;
    }
    if (stored == null) {
      _set(AuthStatus.signedOut);
      return;
    }
    final session = stored.session;
    if (session.expiresAt.isAfter(_now().add(const Duration(seconds: 30)))) {
      _activate(session);
      return;
    }
    await _renew(session, intent);
  }

  /// Restores/rotates an online session only when a caller requests online work.
  /// Returning availability exposes neither access nor refresh credentials.
  Future<bool> ensureOnlineSession({bool forceRefresh = false}) async {
    if (_disposed) return false;
    await restore();
    final session = _session;
    if (_disposed || _status != AuthStatus.signedIn || session == null) {
      return false;
    }
    if (!forceRefresh &&
        session.expiresAt.isAfter(_now().add(const Duration(seconds: 30)))) {
      return true;
    }
    final intent = _intent;
    final renewed = await _renew(session, intent);
    return renewed &&
        !_disposed &&
        _owns(intent) &&
        _status == AuthStatus.signedIn &&
        _session != null;
  }

  Future<bool> _renew(Session previous, int intent) {
    if (_renewTask != null && _renewIntent == intent) return _renewTask!;
    late final Future<bool> task;
    task = _rotate(previous, intent).whenComplete(() {
      if (identical(_renewTask, task)) _renewTask = null;
    });
    _renewIntent = intent;
    _renewTask = task;
    return task;
  }

  Future<bool> _rotate(Session previous, int intent) async {
    try {
      final transport = _transport;
      if (transport == null) {
        throw const AuthFailure(AuthFailureKind.notConfigured);
      }
      final next = await transport.refresh(previous.refreshToken);
      if (next.user.id != previous.user.id ||
          next.deviceId != previous.deviceId ||
          next.refreshToken == previous.refreshToken ||
          !next.expiresAt.isAfter(_now())) {
        throw const AuthFailure(AuthFailureKind.invalidResponse);
      }
      if (!_owns(intent)) {
        await _revoke(next);
        return false;
      }
      bool saved;
      try {
        saved = await _save(next, intent);
      } on AuthFailure {
        await _revoke(next);
        rethrow;
      }
      if (!saved) {
        await _revoke(next);
        return false;
      }
      _activate(next);
      return !_disposed;
    } on AuthFailure catch (failure) {
      if (!_owns(intent)) return false;
      if (failure is AuthUndelivered) {
        // Offline: the refresh token was never sent. Keep the session (its
        // access token stays expired) so the next online request retries.
        if (_status != AuthStatus.signedIn) _activate(previous);
      } else if (failure.kind == AuthFailureKind.throttled) {
        _set(AuthStatus.recoveryRequired, failure.kind);
      } else {
        // A failed reply may hide rotation. Never retry the consumed credential.
        await _clearSession(failure.kind, intent);
      }
    } catch (_) {
      await _clearSession(AuthFailureKind.unavailable, intent);
    }
    return false;
  }

  Future<void> register({
    required String displayName,
    required String email,
    required String password,
    required String confirmation,
  }) async {
    if (_status != AuthStatus.signedOut || _registrationNeedsSignIn) return;
    _registrationError = validateRegistration(
      displayName: displayName,
      email: email,
      password: password,
      confirmation: confirmation,
    );
    if (registrationError != null) {
      _notify();
      return;
    }
    final transport = _transport;
    if (!canRegister || transport is! RegistrationTransport) {
      _registrationError = 'Registration is unavailable in this build.';
      _notify();
      return;
    }
    final intent = ++_intent;
    _registrationNotice = null;
    _registrationEmail = email.trim();
    _set(AuthStatus.submitting);
    try {
      await (transport as RegistrationTransport).register(
        displayName: displayName.trim(),
        email: email.trim(),
        password: password,
      );
    } on RegistrationFailure catch (failure) {
      if (!_owns(intent)) return;
      if (failure.kind == RegistrationFailureKind.unknown ||
          failure.kind == RegistrationFailureKind.rejected) {
        _registrationNeedsSignIn = true;
        _registrationNotice = 'Registration could not be confirmed. Try signing in with your email and password.';
      } else {
        _registrationError = failure.kind == RegistrationFailureKind.throttled
            ? 'Too many attempts. Try again later.'
            : 'Check your registration details and try again.';
      }
      _set(AuthStatus.signedOut);
      return;
    } on Exception {
      if (!_owns(intent)) return;
      _registrationNeedsSignIn = true;
      _registrationNotice = 'Registration could not be confirmed. Try signing in with your email and password.';
      _set(AuthStatus.signedOut);
      return;
    }
    if (!_owns(intent)) {
      if (_registrationEmail == email.trim()) {
        _registrationNeedsSignIn = true;
        _registrationNotice =
            'Account created. Sign in to finish setting up your device.';
        _notify();
      }
      return;
    }
    // Account creation is complete. Never send register again during recovery.
    _registrationNeedsSignIn = true;
    _registrationNotice =
        'Account created. Sign in to finish setting up your device.';
    await _performSignIn(email.trim(), password, ownerIntent: intent);
  }

  Future<void> signIn({required String email, required String password}) async {
    if (_status != AuthStatus.signedOut) return;
    final transport = _transport;
    final deviceRegistration = _deviceRegistration;
    if (transport == null || deviceRegistration == null) {
      _set(AuthStatus.signedOut, AuthFailureKind.notConfigured);
      return;
    }
    final address = email.trim();
    if (!RegExp(r'^[^\s@]+@[^\s@]+$').hasMatch(address) ||
        address.length > 254 ||
        password.isEmpty ||
        password.runes.length > 128) {
      _set(AuthStatus.signedOut, AuthFailureKind.invalidInput);
      return;
    }

    await _performSignIn(address, password);
  }

  Future<void> _performSignIn(
    String address,
    String password, {
    int? ownerIntent,
  }) async {
    final intent = ownerIntent ?? ++_intent;
    if (!_owns(intent) || _disposed) return;
    final transport = _transport!;
    final deviceRegistration = _deviceRegistration!;
    _set(AuthStatus.submitting);
    try {
      final device = await deviceRegistration(address);
      if (!_owns(intent)) return;
      final session = await transport.signIn(
        email: address,
        password: password,
        device: device,
      );
      if (!_owns(intent)) {
        await _revoke(session);
        return;
      }
      if (!session.expiresAt.isAfter(_now())) {
        throw const AuthFailure(AuthFailureKind.invalidResponse);
      }
      try {
        if (!await _save(session, intent)) {
          await _revoke(session);
          return;
        }
      } on AuthFailure catch (failure) {
        await _revoke(session);
        // A storage error can follow a committed write. Clear the possible
        // credential before returning to Sign In, preserving recovery failure.
        await _clearSession(failure.kind, intent);
        return;
      }
      _activate(session);
    } on AuthFailure catch (failure) {
      if (_owns(intent)) _set(AuthStatus.signedOut, failure.kind);
    } catch (_) {
      if (_owns(intent)) {
        _set(AuthStatus.signedOut, AuthFailureKind.unavailable);
      }
    }
  }

  Future<void> signOut() async {
    if (_status == AuthStatus.signingOut) return;
    final intent = ++_intent;
    if (_status == AuthStatus.submitting &&
        _registrationEmail != null &&
        !_registrationNeedsSignIn) {
      _registrationNeedsSignIn = true;
      _registrationNotice = 'Registration may have completed. Try signing in with your email and password.';
    }
    var session = _session;
    _session = null;
    _set(AuthStatus.signingOut);
    if (session == null) {
      try {
        session = (await _sessionStore.read())?.session;
      } on Exception {
        /* Clearing the local record remains mandatory. */
      }
    }
    await _clearSession(null, intent);
    if (session != null) await _revoke(session);
  }

  /// SB-DATA-1 account deletion, openapi `deleteAccount` (DELETE /me: 204,
  /// 401). The server goes first; only its 204 clears the local session, and
  /// no logout follows because the account's sessions are already gone. Any
  /// failure throws an [AuthFailure] and leaves this device unchanged. A 401
  /// is retried once after a forced refresh: an access token that expired a
  /// moment ago is not a refusal.
  /// RN e112797 ProfileScreen.tsx:158-189: confirm, `authApi.deleteAccount()`,
  /// then `logout()`; on error "Failed to delete account. Please try again."
  Future<void> deleteAccount() async {
    final transport = _transport;
    if (transport is! AccountDeletionTransport) {
      throw const AuthFailure(AuthFailureKind.notConfigured);
    }
    if (!await ensureOnlineSession()) {
      throw AuthFailure(_failure ?? AuthFailureKind.expired);
    }
    for (var attempt = 0; ; attempt++) {
      final session = _session;
      if (_disposed || session == null || _status != AuthStatus.signedIn) {
        throw const AuthFailure(AuthFailureKind.expired);
      }
      try {
        await (transport as AccountDeletionTransport).deleteAccount(
          session.accessToken,
        );
        break;
      } on AuthFailure catch (failure) {
        if (failure.kind != AuthFailureKind.expired || attempt > 0) rethrow;
        if (!await ensureOnlineSession(forceRefresh: true)) {
          throw AuthFailure(_failure ?? AuthFailureKind.expired);
        }
      }
    }
    final intent = ++_intent;
    _session = null;
    await _clearSession(null, intent);
  }

  bool _owns(int intent) => intent == _intent;

  Future<T> _storage<T>(Future<T> Function() action) {
    final result = _storageTail.then((_) => action());
    _storageTail = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return result;
  }

  Future<bool> _save(Session session, int intent) => _storage(() async {
    if (!_owns(intent)) return false;
    try {
      await _sessionStore.write(StoredSession(session));
      if (_owns(intent)) _clearBeforeRestore = false;
      return _owns(intent);
    } catch (_) {
      if (_owns(intent)) _clearBeforeRestore = true;
      throw const AuthFailure(AuthFailureKind.storage);
    }
  });

  Future<void> _clearSession([AuthFailureKind? notice, int? ownerIntent]) {
    final intent = ownerIntent ?? _intent;
    return _storage(() async {
      if (!_owns(intent)) return;
      try {
        await _sessionStore.clear();
        if (!_owns(intent)) return;
        _session = null;
        _clearBeforeRestore = false;
        _set(AuthStatus.signedOut, notice);
      } catch (_) {
        if (!_owns(intent)) return;
        _clearBeforeRestore = true;
        _set(AuthStatus.recoveryRequired, AuthFailureKind.storage);
      }
    });
  }

  Future<void> _revoke(Session session) async {
    try {
      await _transport?.signOut(session.accessToken);
    } catch (_) {
      // The local sign-out result is already visible. Revocation is best effort.
    }
  }

  void _activate(Session session) {
    _session = session;
    _registrationNotice = null;
    _registrationError = null;
    _registrationNeedsSignIn = false;
    _registrationEmail = null;
    _set(AuthStatus.signedIn);
  }

  void _set(AuthStatus status, [AuthFailureKind? failure]) {
    _status = status;
    _failure = failure;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
