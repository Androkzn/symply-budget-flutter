import 'package:flutter/foundation.dart';

import 'auth_transport.dart';
import 'session_store.dart';
import 'registration.dart';

export 'auth_transport.dart';
export 'session_store.dart';
export 'registration.dart';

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
  bool _restoring = false;
  String? _registrationError;
  String? _registrationNotice;
  String? _registrationEmail;
  String? get registrationError => _registrationError;
  String? get registrationNotice => _registrationNotice;
  String? get registrationEmail => _registrationEmail;
  bool _registrationNeedsSignIn = false;

  bool get canRegister =>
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

  Future<void> restore() async {
    if (_restoring ||
        (_status != AuthStatus.booting &&
            _status != AuthStatus.recoveryRequired)) {
      return;
    }
    _restoring = true;
    _set(AuthStatus.booting);
    try {
      if (_clearBeforeRestore) {
        await _clearSession();
        return;
      }
      final transport = _transport;
      if (transport == null) {
        _set(AuthStatus.signedOut);
        return;
      }
      StoredSession? stored;
      try {
        stored = await _sessionStore.read();
      } on FormatException {
        await _clearSession();
        return;
      } on Exception {
        _set(AuthStatus.recoveryRequired, AuthFailureKind.storage);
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
      try {
        final refreshed = await transport.refresh(session.refreshToken);
        if (refreshed.user.id != session.user.id ||
            refreshed.deviceId != session.deviceId ||
            refreshed.refreshToken == session.refreshToken ||
            !refreshed.expiresAt.isAfter(_now())) {
          throw const AuthFailure(AuthFailureKind.invalidResponse);
        }
        await _save(refreshed);
        _activate(refreshed);
      } on AuthFailure catch (failure) {
        if (failure.kind == AuthFailureKind.throttled) {
          _set(AuthStatus.recoveryRequired, failure.kind);
        } else {
          // After dispatch, a missing or unusable reply can hide a rotation.
          // Replaying the old token could revoke the entire session family.
          await _clearSession(failure.kind);
        }
      } on Exception {
        await _clearSession(AuthFailureKind.unavailable);
      }
    } finally {
      _restoring = false;
    }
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
      notifyListeners();
      return;
    }
    final transport = _transport;
    if (!canRegister || transport is! RegistrationTransport) {
      _registrationError = 'Registration is unavailable in this build.';
      notifyListeners();
      return;
    }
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
      _registrationNeedsSignIn = true;
      _registrationNotice = 'Registration could not be confirmed. Try signing in with your email and password.';
      _set(AuthStatus.signedOut);
      return;
    }
    // Account creation is complete. Never send register again during recovery.
    _registrationNeedsSignIn = true;
    _registrationNotice =
        'Account created. Sign in to finish setting up your device.';
    await _performSignIn(email.trim(), password);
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

  Future<void> _performSignIn(String address, String password) async {
    final transport = _transport!;
    final deviceRegistration = _deviceRegistration!;
    _set(AuthStatus.submitting);
    try {
      final session = await transport.signIn(
        email: address,
        password: password,
        device: await deviceRegistration(address),
      );
      if (!session.expiresAt.isAfter(_now())) {
        throw const AuthFailure(AuthFailureKind.invalidResponse);
      }
      try {
        await _save(session);
      } on AuthFailure {
        await _revoke(session);
        rethrow;
      }
      _activate(session);
    } on AuthFailure catch (failure) {
      _set(AuthStatus.signedOut, failure.kind);
    } on Exception {
      _set(AuthStatus.signedOut, AuthFailureKind.unavailable);
    }
  }

  Future<void> signOut() async {
    if (_status == AuthStatus.signingOut) return;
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
    await _clearSession();
    if (session != null) await _revoke(session);
  }

  Future<void> _save(Session session) async {
    try {
      await _sessionStore.write(StoredSession(session));
    } on Exception {
      throw const AuthFailure(AuthFailureKind.storage);
    }
  }

  Future<void> _clearSession([AuthFailureKind? notice]) async {
    try {
      await _sessionStore.clear();
      _clearBeforeRestore = false;
      _set(AuthStatus.signedOut, notice);
    } on Exception {
      _clearBeforeRestore = true;
      _set(AuthStatus.recoveryRequired, AuthFailureKind.storage);
    }
  }

  Future<void> _revoke(Session session) async {
    try {
      await _transport?.signOut(session.accessToken);
    } on Exception {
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
    notifyListeners();
  }
}
