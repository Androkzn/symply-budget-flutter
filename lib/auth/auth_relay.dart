part of 'auth.dart';

/// Typed online boundary. Access/refresh tokens stay private to this library;
/// UI and local budgets receive data or stable failures, never credentials.
/// Only an explicit HTTP401 permits one refresh/retry. An unavailable/unknown
/// mutation result is returned without replaying the request.
class AuthenticatedRelay {
  AuthenticatedRelay({
    required this._controller,
    required this._api,
    this._expectedUserId,
    this._expectedDeviceId,
  }) {
    final transport = _controller._transport;
    if (transport is! BackendScopedAuthTransport) {
      throw const RelayFailure(RelayFailureKind.invalidInput);
    }
    if ((transport as BackendScopedAuthTransport).baseUri != _api.baseUri) {
      throw const RelayFailure(RelayFailureKind.invalidInput);
    }
    final store = _controller._sessionStore;
    if (store is BackendScopedSessionStore &&
        (store as BackendScopedSessionStore).apiBaseUri != _api.baseUri) {
      throw const RelayFailure(RelayFailureKind.invalidInput);
    }
  }
  final AuthController _controller;
  final RelayApi _api;
  final String? _expectedUserId, _expectedDeviceId;

  AuthenticatedRelay forIdentity({
    required String userId,
    required String deviceId,
  }) => AuthenticatedRelay(
    controller: _controller,
    api: _api,
    expectedUserId: userId,
    expectedDeviceId: deviceId,
  );

  bool _expected(Session session) =>
      (_expectedUserId == null || _expectedUserId == session.user.id) &&
      (_expectedDeviceId == null || _expectedDeviceId == session.deviceId);

  Future<List<RelayHousehold>> households() => _call(_api.households);
  Future<RelayHousehold> createHousehold() => _call(_api.createHousehold);
  Future<RelayHousehold> household(String id) =>
      _call((token) => _api.household(token, id));
  Future<List<RelayMember>> members(String id) =>
      _call((token) => _api.members(token, id));
  Future<List<RelayInvite>> invites(String id) =>
      _call((token) => _api.invites(token, id));
  Future<RelayInvite> createInvite(String id) =>
      _call((token) => _api.createInvite(token, id));
  Future<void> revokeInvite(String householdId, String inviteId) =>
      _call((token) => _api.revokeInvite(token, householdId, inviteId));
  Future<RelayJoinRequest> acceptInvite({
    String? secret,
    String? code,
    String? expectedHouseholdId,
  }) => _call(
    (token) => _api.acceptInvite(
      token,
      secret: secret,
      code: code,
      expectedHouseholdId: expectedHouseholdId,
    ),
  );
  Future<List<RelayJoinRequest>> joinRequests(String householdId) =>
      _call((token) => _api.joinRequests(token, householdId));
  Future<RelayJoinRequest> approve(
    String householdId,
    String requestId,
    List<KeyEnvelopeUpload> envelopes,
  ) => _call((token) => _api.approve(token, householdId, requestId, envelopes));
  Future<void> reject(String householdId, String requestId) =>
      _call((token) => _api.reject(token, householdId, requestId));
  Future<void> removeMember(String householdId, String userId) =>
      _call((token) => _api.removeMember(token, householdId, userId));
  Future<RelayHousehold> advanceEpoch(String householdId, int epoch) =>
      _call((token) => _api.advanceEpoch(token, householdId, epoch));
  Future<List<RelayEnvelope>> envelopes(String householdId) => _call(
    (token) => _api.envelopes(
      token,
      householdId,
      expectedRecipientDeviceId: _controller.deviceId,
    ),
  );
  Future<void> uploadEnvelopes(
    String householdId,
    List<KeyEnvelopeUpload> envelopes,
  ) => _call((token) => _api.uploadEnvelopes(token, householdId, envelopes));
  Future<Map<String, int>> push(
    String householdId,
    List<SealedOpUpload> operations,
  ) => _call((token) => _api.push(token, householdId, operations));
  Future<RelayPage> pull(
    String householdId, {
    required int after,
    int limit = 500,
  }) => _call(
    (token) => _api.pull(token, householdId, after: after, limit: limit),
  );

  RelayFailure _failure() => RelayFailure(switch (_controller.failure) {
    AuthFailureKind.throttled => RelayFailureKind.throttled,
    AuthFailureKind.storage ||
    AuthFailureKind.unavailable => RelayFailureKind.unavailable,
    _ => RelayFailureKind.unauthenticated,
  });
  bool _same(int intent, Session lease) {
    final current = _controller._session;
    return _expected(lease) &&
        !_controller._disposed &&
        _controller._intent == intent &&
        _controller.status == AuthStatus.signedIn &&
        current != null &&
        current.user.id == lease.user.id &&
        current.deviceId == lease.deviceId;
  }

  Future<T> _call<T>(Future<T> Function(String token) action) async {
    if (!await _controller.ensureOnlineSession()) throw _failure();
    final current = _controller._session;
    if (current == null ||
        !_expected(current) ||
        _controller._disposed ||
        _controller.status != AuthStatus.signedIn) {
      throw const RelayFailure(RelayFailureKind.unauthenticated);
    }
    final intent = _controller._intent;
    var lease = current;
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final value = await action(lease.accessToken);
        if (!_same(intent, lease)) {
          throw const RelayFailure(RelayFailureKind.unauthenticated);
        }
        return value;
      } on RelayFailure catch (error) {
        if (!_same(intent, lease)) {
          throw const RelayFailure(RelayFailureKind.unauthenticated);
        }
        if (error.kind != RelayFailureKind.unauthenticated) rethrow;
        if (attempt == 1) {
          await _controller._clearSession(AuthFailureKind.expired, intent);
          rethrow;
        }
        // Another request may already have rotated this same session.
        if (identical(_controller._session, lease) &&
            !await _controller.ensureOnlineSession(forceRefresh: true)) {
          throw _failure();
        }
        if (!_same(intent, lease)) {
          throw const RelayFailure(RelayFailureKind.unauthenticated);
        }
        lease = _controller._session!;
      }
    }
    throw const RelayFailure(RelayFailureKind.unauthenticated);
  }
}
