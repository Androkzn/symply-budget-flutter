class AuthUser {
  const AuthUser({
    required this.id,
    required this.email,
    required this.displayName,
    this.createdAt,
  });

  final String id;
  final String email;
  final String displayName;

  /// openapi `User.createdAt`; the server has always sent it (login,
  /// register and /me all return the full `User` object), but no client
  /// field read it until Profile needed "Member since" (AC-UI-PARITY-PROFILE).
  /// Nullable so a session persisted before this field existed still
  /// restores: [SessionStore] tolerates its absence.
  final DateTime? createdAt;
}

class Session {
  const Session({
    required this.user,
    required this.accessToken,
    required this.refreshToken,
    required this.expiresAt,
    required this.deviceId,
  });

  final AuthUser user;
  final String accessToken;
  final String refreshToken;
  final DateTime expiresAt;
  final String deviceId;
}

class DeviceRegistration {
  const DeviceRegistration({
    required this.name,
    required this.agreementPublicKey,
    required this.signingPublicKey,
  });

  final String name;
  final String agreementPublicKey;
  final String signingPublicKey;
}

enum AuthFailureKind {
  invalidCredentials,
  expired,
  deviceRevoked,
  deviceIdentity,
  throttled,
  unavailable,
  invalidResponse,
  notConfigured,
  storage,
  invalidInput,
}

class AuthFailure implements Exception {
  const AuthFailure(this.kind);

  final AuthFailureKind kind;
}

/// The request never reached the server: no connection could be made
/// (offline, connection refused, unreachable network, failed host lookup).
/// A refresh token it carried was not judged, so the session is kept and the
/// next online request retries the refresh (RN e112797 src/api/client.ts
/// refresh: "no response ... the session stays"). An uncertain result (a
/// timeout, a reset after sending) stays a plain [AuthFailureKind.unavailable]
/// and ends the session (AUTH_CONTRACT: reauthenticate before resuming sync).
class AuthUndelivered extends AuthFailure {
  const AuthUndelivered() : super(AuthFailureKind.unavailable);
}

abstract interface class AuthTransport {
  Future<Session> signIn({
    required String email,
    required String password,
    required DeviceRegistration device,
  });

  Future<Session> refresh(String refreshToken);

  Future<void> signOut(String accessToken);
}

/// openapi `deleteAccount`: `DELETE /me` -> 204 "Deletes the account, its
/// devices, sessions and memberships"; 401 Problem. Optional capability.
abstract interface class AccountDeletionTransport {
  Future<void> deleteAccount(String accessToken);
}

abstract interface class RegistrationTransport {
  Future<AuthUser> register({
    required String email,
    required String password,
    required String displayName,
  });
}

/// Optional capability: legacy AuthTransport implementations remain valid.
/// Credential-bearing adapters can opt in to strict online backend binding.
abstract interface class BackendScopedAuthTransport {
  Uri get baseUri;
}
