import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../auth/spring_auth_api.dart';
import '../domain/validation.dart';
import 'crypto.dart';

enum RelayFailureKind {
  invalidInput,
  unauthenticated,
  forbidden,
  notFound,
  conflict,
  gone,
  throttled,
  unavailable,
  invalidResponse,
}

/// Stable diagnostics only. Never retain response details, credentials or ops.
class RelayFailure implements Exception {
  const RelayFailure(this.kind);
  final RelayFailureKind kind;
}

class RelayHousehold {
  const RelayHousehold(this.id, this.role, this.currentKeyEpoch, this.lastSeq);
  final String id, role;
  final int currentKeyEpoch, lastSeq;

  factory RelayHousehold.fromJson(Object? value) {
    final json = _map(value);
    final id = _id(json['id']);
    final role = _string(json['role']);
    _check(role == 'OWNER' || role == 'ADULT');
    _date(json['createdAt']);
    return RelayHousehold(
      id,
      role,
      _integer(json['currentKeyEpoch'], 1),
      _integer(json['lastSeq'], 0),
    );
  }
}

class RelayDevice {
  const RelayDevice(
    this.id,
    this.name,
    this.agreementPublicKey,
    this.signingPublicKey,
  );
  final String id, name, agreementPublicKey, signingPublicKey;
  factory RelayDevice.fromJson(Object? value) {
    final json = _map(value);
    final agreement = _string(json['agreementPublicKey']);
    final signing = _string(json['signingPublicKey']);
    try {
      importP256Spki(agreement);
      importP256Spki(signing);
    } on CryptoError {
      throw const RelayFailure(RelayFailureKind.invalidResponse);
    }
    return RelayDevice(
      _id(json['id']),
      _string(json['name']),
      agreement,
      signing,
    );
  }
}

class RelayMember {
  const RelayMember(this.userId, this.displayName, this.role, this.devices);
  final String userId, displayName, role;
  final List<RelayDevice> devices;
  factory RelayMember.fromJson(Object? value) {
    final json = _map(value);
    final role = _string(json['role']);
    _check(role == 'OWNER' || role == 'ADULT');
    _date(json['joinedAt']);
    final devices = List<RelayDevice>.unmodifiable(
      _list(json['devices'], null).map(RelayDevice.fromJson),
    );
    _check(devices.map((device) => device.id).toSet().length == devices.length);
    return RelayMember(
      _id(json['userId']),
      _string(json['displayName']),
      role,
      devices,
    );
  }
}

class RelayEnvelope {
  const RelayEnvelope(this.upload, this.senderDeviceId);
  final KeyEnvelopeUpload upload;
  final String senderDeviceId;
  factory RelayEnvelope.fromJson(Object? value) {
    final json = _map(value);
    _date(json['createdAt']);
    final epoch = _integer(json['keyEpoch'], 1);
    final payload = _payload(json['payload'], envelopePayloadMaxChars);
    return RelayEnvelope(
      KeyEnvelopeUpload(
        keyEpoch: epoch,
        recipientDeviceId: _id(json['recipientDeviceId']),
        payload: payload,
      ),
      _id(json['senderDeviceId']),
    );
  }
}

class RelayOp {
  const RelayOp(this.sealed, this.seq, this.authorDeviceId);
  final SealedOpUpload sealed;
  final int seq;
  final String authorDeviceId;
  factory RelayOp.fromJson(Object? value) {
    final json = _map(value);
    _date(json['createdAt']);
    return RelayOp(
      SealedOpUpload(
        opId: _id(json['opId']),
        keyEpoch: _integer(json['keyEpoch'], 1),
        payload: _payload(json['payload'], sealedPayloadMaxChars),
      ),
      _integer(json['seq'], 1),
      _id(json['authorDeviceId']),
    );
  }
}

class RelayPage {
  const RelayPage(this.ops, this.hasMore, this.lastSeq);
  final List<RelayOp> ops;
  final bool hasMore;
  final int lastSeq;
}

class RelayInvite {
  const RelayInvite(
    this.id,
    this.status,
    this.expiresAt, {
    this.secret,
    this.code,
  });
  final String id, status;
  final DateTime expiresAt;
  final String? secret, code;
  factory RelayInvite.fromJson(Object? value, {bool created = false}) {
    final json = _map(value);
    final status = _string(json['status']);
    _check(
      const {'PENDING', 'ACCEPTED', 'EXPIRED', 'REVOKED'}.contains(status),
    );
    _date(json['createdAt']);
    _date(json['expiresAt']);
    String? secret, code;
    if (created) {
      secret = _string(json['secret']);
      code = _string(json['code']);
      _check(RegExp(r'^[A-Za-z0-9_-]{22}$').hasMatch(secret));
      _check(RegExp(r'^[0-9A-HJKMNP-TV-Z]{8}$').hasMatch(code));
    }
    return RelayInvite(
      _id(json['id']),
      status,
      DateTime.parse(json['expiresAt'] as String),
      secret: secret,
      code: code,
    );
  }
}

class RelayJoinRequest {
  const RelayJoinRequest(
    this.id,
    this.householdId,
    this.userId,
    this.displayName,
    this.device,
    this.status,
  );
  final String id, householdId, userId, displayName, status;
  final RelayDevice device;
  factory RelayJoinRequest.fromJson(Object? value) {
    final json = _map(value);
    final status = _string(json['status']);
    _check(const {'PENDING', 'APPROVED', 'REJECTED'}.contains(status));
    _date(json['createdAt']);
    return RelayJoinRequest(
      _id(json['id']),
      _id(json['householdId']),
      _id(json['userId']),
      _string(json['displayName']),
      RelayDevice.fromJson(json['device']),
      status,
    );
  }
}

class RelayApi {
  RelayApi({required Uri baseUri, required http.Client client})
    : baseUri = SpringAuthApi(baseUri: baseUri, client: client).baseUri,
      _client = client;
  final Uri baseUri;
  final http.Client _client;

  Future<List<RelayHousehold>> households(String token) async =>
      List.unmodifiable(
        _list(
          await _request('GET', ['households'], token, 200),
          20,
        ).map(RelayHousehold.fromJson),
      );

  /// The server stores no display name/currency. Those belong in encrypted ops.
  Future<RelayHousehold> createHousehold(String token) async =>
      RelayHousehold.fromJson(
        await _request('POST', ['households'], token, 201),
      );

  Future<RelayHousehold> household(String token, String householdId) async {
    _inputId(householdId);
    final result = RelayHousehold.fromJson(
      await _request('GET', ['households', householdId], token, 200),
    );
    _check(result.id == householdId);
    return result;
  }

  Future<List<RelayInvite>> invites(String token, String householdId) async {
    _inputId(householdId);
    return List.unmodifiable(
      _list(
        await _request(
          'GET',
          ['households', householdId, 'invites'],
          token,
          200,
        ),
        100,
      ).map((v) => RelayInvite.fromJson(v)),
    );
  }

  Future<RelayInvite> createInvite(String token, String householdId) async {
    _inputId(householdId);
    final result = RelayInvite.fromJson(
      await _request(
        'POST',
        ['households', householdId, 'invites'],
        token,
        201,
      ),
      created: true,
    );
    _check(result.status == 'PENDING');
    return result;
  }

  Future<void> revokeInvite(
    String token,
    String householdId,
    String inviteId,
  ) async {
    _inputId(householdId);
    _inputId(inviteId);
    await _request(
      'DELETE',
      ['households', householdId, 'invites', inviteId],
      token,
      204,
    );
  }

  Future<RelayJoinRequest> acceptInvite(
    String token, {
    String? secret,
    String? code,
    String? expectedHouseholdId,
  }) async {
    if (expectedHouseholdId != null) _inputId(expectedHouseholdId);
    _input((secret == null) != (code == null));
    if (secret != null) _input(RegExp(r'^[A-Za-z0-9_-]{22}$').hasMatch(secret));
    if (code != null) _input(RegExp(r'^[0-9A-HJKMNP-TV-Z]{8}$').hasMatch(code));
    final result = RelayJoinRequest.fromJson(
      await _request(
        'POST',
        ['invites', 'accept'],
        token,
        201,
        body: {'secret': ?secret, 'code': ?code},
      ),
    );
    _check(
      result.status == 'PENDING' &&
          (expectedHouseholdId == null ||
              result.householdId == expectedHouseholdId),
    );
    return result;
  }

  Future<List<RelayJoinRequest>> joinRequests(
    String token,
    String householdId,
  ) async {
    _inputId(householdId);
    return List.unmodifiable(
      _list(
        await _request(
          'GET',
          ['households', householdId, 'join-requests'],
          token,
          200,
        ),
        50,
      ).map(RelayJoinRequest.fromJson),
    );
  }

  Future<RelayJoinRequest> approve(
    String token,
    String householdId,
    String requestId,
    List<KeyEnvelopeUpload> envelopes,
  ) async {
    _inputId(householdId);
    _inputId(requestId);
    _validateEnvelopes(envelopes);
    final recipient = envelopes.first.recipientDeviceId;
    _input(
      envelopes.every((envelope) => envelope.recipientDeviceId == recipient),
    );
    final result = RelayJoinRequest.fromJson(
      await _request(
        'POST',
        ['households', householdId, 'join-requests', requestId, 'approve'],
        token,
        200,
        body: {'envelopes': envelopes.map((e) => e.toJson()).toList()},
      ),
    );
    _check(
      result.id == requestId &&
          result.householdId == householdId &&
          result.status == 'APPROVED' &&
          result.device.id == recipient,
    );
    return result;
  }

  Future<void> reject(
    String token,
    String householdId,
    String requestId,
  ) async {
    _inputId(householdId);
    _inputId(requestId);
    await _request(
      'POST',
      ['households', householdId, 'join-requests', requestId, 'reject'],
      token,
      204,
    );
  }

  Future<void> removeMember(
    String token,
    String householdId,
    String userId,
  ) async {
    _inputId(householdId);
    _inputId(userId);
    await _request(
      'DELETE',
      ['households', householdId, 'members', userId],
      token,
      204,
    );
  }

  Future<RelayHousehold> advanceEpoch(
    String token,
    String householdId,
    int epoch,
  ) async {
    _inputId(householdId);
    _input(epoch >= 2 && epoch <= maxKeyEpoch);
    final result = RelayHousehold.fromJson(
      await _request(
        'PATCH',
        ['households', householdId],
        token,
        200,
        body: {'currentKeyEpoch': epoch},
      ),
    );
    _check(result.id == householdId && result.currentKeyEpoch == epoch);
    return result;
  }

  Future<List<RelayMember>> members(String token, String householdId) async {
    _inputId(householdId);
    final members = List<RelayMember>.unmodifiable(
      _list(
        await _request(
          'GET',
          ['households', householdId, 'members'],
          token,
          200,
        ),
        12,
      ).map(RelayMember.fromJson),
    );
    final users = <String>{};
    final devices = <String>{};
    for (final member in members) {
      _check(users.add(member.userId));
      for (final device in member.devices) {
        _check(devices.add(device.id));
      }
    }
    return members;
  }

  Future<List<RelayEnvelope>> envelopes(
    String token,
    String householdId, {
    String? expectedRecipientDeviceId,
  }) async {
    _inputId(householdId);
    if (expectedRecipientDeviceId != null) _inputId(expectedRecipientDeviceId);
    final envelopes = List<RelayEnvelope>.unmodifiable(
      _list(
        await _request(
          'GET',
          ['households', householdId, 'key-envelopes'],
          token,
          200,
        ),
        64,
      ).map(RelayEnvelope.fromJson),
    );
    var recipient = expectedRecipientDeviceId;
    final epochs = <int>{};
    for (final envelope in envelopes) {
      recipient ??= envelope.upload.recipientDeviceId;
      _check(envelope.upload.recipientDeviceId == recipient);
      _check(epochs.add(envelope.upload.keyEpoch));
    }
    return envelopes;
  }

  Future<void> uploadEnvelopes(
    String token,
    String householdId,
    List<KeyEnvelopeUpload> envelopes,
  ) async {
    _inputId(householdId);
    _validateEnvelopes(envelopes);
    await _request(
      'POST',
      ['households', householdId, 'key-envelopes'],
      token,
      204,
      body: {'envelopes': envelopes.map((e) => e.toJson()).toList()},
    );
  }

  Future<Map<String, int>> push(
    String token,
    String householdId,
    List<SealedOpUpload> ops,
  ) async {
    _inputId(householdId);
    _input(
      ops.isNotEmpty &&
          ops.length <= 100 &&
          ops.map((o) => o.opId).toSet().length == ops.length,
    );
    for (final op in ops) {
      _inputId(op.opId);
      _input(op.keyEpoch >= 1 && op.keyEpoch <= maxKeyEpoch);
      _inputPayload(op.payload, sealedPayloadMaxChars);
      _input(fromBase64Url(op.payload).length <= sealedPayloadMaxBytes);
    }
    final json = _map(
      await _request(
        'POST',
        ['households', householdId, 'ops'],
        token,
        200,
        body: {'ops': ops.map((o) => o.toJson()).toList()},
      ),
    );
    final accepted = <String, int>{};
    for (final value in _list(json['accepted'], 100)) {
      final row = _map(value);
      final id = _id(row['opId']);
      _check(!accepted.containsKey(id));
      accepted[id] = _integer(row['seq'], 1);
    }
    _check(
      accepted.length == ops.length &&
          ops.every((op) => accepted.containsKey(op.opId)),
    );
    _check(accepted.values.toSet().length == accepted.length);
    return Map.unmodifiable(accepted);
  }

  Future<RelayPage> pull(
    String token,
    String householdId, {
    required int after,
    int limit = 500,
  }) async {
    _inputId(householdId);
    _input(after >= 0 && after <= maxKeyEpoch && limit >= 1 && limit <= 500);
    final json = _map(
      await _request(
        'GET',
        ['households', householdId, 'ops'],
        token,
        200,
        query: {'after': '$after', 'limit': '$limit'},
      ),
    );
    final ops = _list(json['ops'], limit).map(RelayOp.fromJson).toList();
    final lastSeq = _integer(json['lastSeq'], 0);
    _check(json['hasMore'] is bool);
    final hasMore = json['hasMore'] as bool;
    var previous = after;
    final ids = <String>{};
    for (final op in ops) {
      _check(op.seq > previous && ids.add(op.sealed.opId));
      previous = op.seq;
    }
    // MailboxService.pull binds the cursor to returned rows, not the server head.
    _check(lastSeq == previous && (!hasMore || ops.length == limit));
    return RelayPage(List.unmodifiable(ops), hasMore, lastSeq);
  }

  Future<Object?> _request(
    String method,
    List<String> path,
    String token,
    int success, {
    Map<String, Object?>? body,
    Map<String, String>? query,
  }) async {
    _input(
      RegExp(r'^[A-Za-z0-9._~+/-]+=*$').matchAsPrefix(token)?.end ==
              token.length &&
          token.isNotEmpty,
    );
    final abort = Completer<void>();
    final request = http.AbortableRequest(
      method,
      baseUri.replace(
        pathSegments: [
          ...baseUri.pathSegments.where((s) => s.isNotEmpty),
          ...path,
        ],
        queryParameters: query,
      ),
      abortTrigger: abort.future,
    )..followRedirects = false;
    request.headers.addAll({
      'authorization': 'Bearer $token',
      'accept': 'application/json, application/problem+json',
    });
    if (body != null) {
      request.headers['content-type'] = 'application/json';
      request.bodyBytes = utf8.encode(jsonEncode(body));
    }
    final http.Response response;
    try {
      response = await _client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(
            const Duration(seconds: 10),
            onTimeout: () {
              abort.complete();
              throw const RelayFailure(RelayFailureKind.unavailable);
            },
          );
    } catch (_) {
      throw const RelayFailure(RelayFailureKind.unavailable);
    }
    if (response.statusCode != success) {
      throw RelayFailure(switch (response.statusCode) {
        400 || 413 => RelayFailureKind.invalidInput,
        401 => RelayFailureKind.unauthenticated,
        403 => RelayFailureKind.forbidden,
        404 => RelayFailureKind.notFound,
        409 => RelayFailureKind.conflict,
        410 => RelayFailureKind.gone,
        429 => RelayFailureKind.throttled,
        408 || (>= 500 && < 600) => RelayFailureKind.unavailable,
        _ => RelayFailureKind.invalidResponse,
      });
    }
    if (success == 204) return null;
    try {
      return jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      throw const RelayFailure(RelayFailureKind.invalidResponse);
    }
  }
}

void _input(bool valid) {
  if (!valid) throw const RelayFailure(RelayFailureKind.invalidInput);
}

void _inputId(String id) => _input(isUuid(id));
void _inputPayload(String value, int maxLength) {
  try {
    _input(value.isNotEmpty && value.length <= maxLength);
    fromBase64Url(value);
  } on CryptoError {
    throw const RelayFailure(RelayFailureKind.invalidInput);
  }
}

void _check(bool valid) {
  if (!valid) throw const RelayFailure(RelayFailureKind.invalidResponse);
}

Map<String, Object?> _map(Object? value) {
  _check(value is Map<String, dynamic>);
  return Map<String, Object?>.from(value as Map);
}

List<Object?> _list(Object? value, int? maximum) {
  _check(value is List && (maximum == null || value.length <= maximum));
  return List<Object?>.from(value as List);
}

String _string(Object? value) {
  _check(value is String && value.trim().isNotEmpty);
  return value as String;
}

String _id(Object? value) {
  final result = _string(value);
  _check(isUuid(result));
  return result;
}

int _integer(Object? value, int minimum) {
  _check(value is int && value >= minimum && value <= maxKeyEpoch);
  return value as int;
}

void _date(Object? value) {
  _check(value is String && DateTime.tryParse(value) != null);
}

String _payload(Object? value, int maximum) {
  final result = _string(value);
  _check(result.length <= maximum);
  try {
    fromBase64Url(result);
  } on CryptoError {
    throw const RelayFailure(RelayFailureKind.invalidResponse);
  }
  return result;
}

void _validateEnvelopes(List<KeyEnvelopeUpload> envelopes) {
  _input(envelopes.isNotEmpty && envelopes.length <= 64);
  for (final envelope in envelopes) {
    _inputId(envelope.recipientDeviceId);
    _input(envelope.keyEpoch >= 1 && envelope.keyEpoch <= maxKeyEpoch);
    _inputPayload(envelope.payload, envelopePayloadMaxChars);
  }
}
