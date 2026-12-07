import 'dart:async';
import 'dart:convert';
import 'dart:io' show SocketException;

import 'package:http/http.dart' as http;

import 'auth_transport.dart';
import 'registration.dart';

class SpringAuthApi
    implements
        AuthTransport,
        RegistrationTransport,
        AccountDeletionTransport,
        BackendScopedAuthTransport {
  SpringAuthApi({required Uri baseUri, required this._client})
    : baseUri = _versionedBaseUri(baseUri);

  static const _requestTimeout = Duration(seconds: 10);
  static final _bearerToken = RegExp(r'^[A-Za-z0-9._~+/-]+=*$');

  @override
  final Uri baseUri;
  final http.Client _client;

  @override
  Future<AuthUser> register({
    required String email,
    required String password,
    required String displayName,
  }) async {
    final http.Response response;
    try {
      response = await _post(
        _AuthOperation.register,
        body: {
          'email': email,
          'password': password,
          'displayName': displayName,
        },
      );
    } on AuthFailure catch (failure) {
      throw RegistrationFailure(switch (failure.kind) {
        AuthFailureKind.invalidInput => RegistrationFailureKind.invalidInput,
        AuthFailureKind.throttled => RegistrationFailureKind.throttled,
        _ => RegistrationFailureKind.unknown,
      });
    }
    if (_decodeJson(response)
        case {
          'id': final String id,
          'email': final String address,
          'displayName': final String name,
          'createdAt': final String createdAt,
        }
        when [id, address, name].every((value) => value.trim().isNotEmpty) &&
            DateTime.tryParse(createdAt) != null) {
      return AuthUser(
        id: id,
        email: address,
        displayName: name,
        createdAt: DateTime.parse(createdAt),
      );
    }
    throw const RegistrationFailure(RegistrationFailureKind.unknown);
  }

  @override
  Future<Session> signIn({
    required String email,
    required String password,
    required DeviceRegistration device,
  }) async {
    final response = await _post(
      _AuthOperation.login,
      body: {
        'email': email,
        'password': password,
        'device': {
          'name': device.name,
          'agreementPublicKey': device.agreementPublicKey,
          'signingPublicKey': device.signingPublicKey,
        },
      },
    );
    return _sessionFrom(response);
  }

  @override
  Future<Session> refresh(String refreshToken) async {
    final response = await _post(
      _AuthOperation.refresh,
      body: {'refreshToken': refreshToken},
    );
    return _sessionFrom(response);
  }

  @override
  Future<void> signOut(String accessToken) async {
    if (!_isBearerToken(accessToken)) {
      throw const AuthFailure(AuthFailureKind.invalidInput);
    }
    await _post(_AuthOperation.logout, accessToken: accessToken);
  }

  /// openapi `deleteAccount` (DELETE /me): 204 or a mapped [AuthFailure]
  /// (401 -> expired; 429 -> throttled; 5xx/timeout -> unavailable).
  @override
  Future<void> deleteAccount(String accessToken) async {
    if (!_isBearerToken(accessToken)) {
      throw const AuthFailure(AuthFailureKind.invalidInput);
    }
    await _post(_AuthOperation.deleteAccount, accessToken: accessToken);
  }

  Future<http.Response> _post(
    _AuthOperation operation, {
    Map<String, Object>? body,
    String? accessToken,
  }) async {
    final abort = Completer<void>();
    final request = http.AbortableRequest(
      operation == _AuthOperation.deleteAccount ? 'DELETE' : 'POST',
      baseUri.replace(
        path: operation == _AuthOperation.deleteAccount
            ? '${baseUri.path}/me'
            : '${baseUri.path}/auth/${operation.name}',
      ),
      abortTrigger: abort.future,
    )..followRedirects = false;
    request.headers['accept'] = 'application/json, application/problem+json';
    if (body != null) {
      request.headers['content-type'] = 'application/json';
      request.bodyBytes = utf8.encode(jsonEncode(body));
    }
    if (accessToken != null) {
      request.headers['authorization'] = 'Bearer $accessToken';
    }

    final http.Response response;
    try {
      response = await _client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(
            _requestTimeout,
            onTimeout: () {
              abort.complete();
              throw const AuthFailure(AuthFailureKind.unavailable);
            },
          );
    } on AuthFailure {
      rethrow;
    } catch (error) {
      // Client exceptions can include a URL, headers, or response details.
      if (connectionNotMade(error)) throw const AuthUndelivered();
      throw const AuthFailure(AuthFailureKind.unavailable);
    }

    if (response.statusCode != operation.successStatus) {
      if (operation == _AuthOperation.register && response.statusCode == 409) {
        throw const RegistrationFailure(RegistrationFailureKind.rejected);
      }
      throw _failureFrom(operation, response);
    }
    return response;
  }

  /// Whether [error] proves no connection was made, so nothing was sent:
  /// refused, unreachable network or host (Linux/Android and Darwin errno),
  /// or a failed host lookup. Anything else may have reached the server.
  static bool connectionNotMade(Object error) {
    if (error is! SocketException) return false;
    if (error.message.startsWith('Failed host lookup')) return true;
    const refusedOrUnreachable = {111, 101, 113, 61, 51, 65};
    return refusedOrUnreachable.contains(error.osError?.errorCode);
  }

  static Uri _versionedBaseUri(Uri uri) {
    final isLoopback = const {
      'localhost',
      '127.0.0.1',
      '::1',
    }.contains(uri.host);
    if (!(uri.scheme == 'https' || (uri.scheme == 'http' && isLoopback)) ||
        !uri.hasAuthority ||
        uri.host.isEmpty ||
        uri.port < 1 ||
        uri.port > 65535 ||
        uri.authority.contains('@') ||
        uri.hasQuery ||
        uri.hasFragment) {
      throw const AuthFailure(AuthFailureKind.notConfigured);
    }

    final path = uri.path.replaceFirst(RegExp(r'/+$'), '');
    final versionedPath = path.endsWith('/v1') ? path : '$path/v1';
    return uri.replace(path: versionedPath);
  }

  static Session _sessionFrom(http.Response response) {
    if (_decodeJson(response)
        case {
          'accessToken': final String accessToken,
          'refreshToken': final String refreshToken,
          'expiresIn': final int expiresIn,
          'deviceId': final String deviceId,
          'user': {
            'id': final String id,
            'email': final String email,
            'displayName': final String displayName,
            'createdAt': final String createdAt,
          },
        }
        when _isBearerToken(accessToken) &&
            [
              refreshToken,
              deviceId,
              id,
              email,
              displayName,
            ].every((value) => value.trim().isNotEmpty) &&
            DateTime.tryParse(createdAt) != null) {
      final now = DateTime.now().millisecondsSinceEpoch;
      const maxDateTimeMilliseconds = 8640000000000000;
      final maxExpiresIn =
          (maxDateTimeMilliseconds - now) ~/ Duration.millisecondsPerSecond;
      if (expiresIn > 0 && expiresIn <= maxExpiresIn) {
        return Session(
          user: AuthUser(
            id: id,
            email: email,
            displayName: displayName,
            createdAt: DateTime.parse(createdAt),
          ),
          accessToken: accessToken,
          refreshToken: refreshToken,
          expiresAt: DateTime.fromMillisecondsSinceEpoch(
            now + expiresIn * Duration.millisecondsPerSecond,
            isUtc: true,
          ),
          deviceId: deviceId,
        );
      }
    }
    throw const AuthFailure(AuthFailureKind.invalidResponse);
  }

  static bool _isBearerToken(String token) =>
      _bearerToken.matchAsPrefix(token)?.end == token.length;

  static Object? _decodeJson(http.Response response) {
    try {
      return jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      return null;
    }
  }

  static AuthFailure _failureFrom(
    _AuthOperation operation,
    http.Response response,
  ) {
    final status = response.statusCode;
    final problem = status == 400 || status == 401
        ? _decodeJson(response)
        : null;
    final code = switch (problem) {
      {'code': final String code} => code,
      _ => null,
    };
    return switch ((status, code)) {
      (400, 'device.revoked') => const AuthFailure(
        AuthFailureKind.deviceRevoked,
      ),
      (
        401,
        'auth.invalid_refresh_token' ||
            'auth.token_reused' ||
            'auth.unauthenticated',
      ) =>
        const AuthFailure(AuthFailureKind.expired),
      (400 || 413, _) => const AuthFailure(AuthFailureKind.invalidInput),
      (401, _) when operation == _AuthOperation.login => const AuthFailure(
        AuthFailureKind.invalidCredentials,
      ),
      (401, _) => const AuthFailure(AuthFailureKind.expired),
      (429, _) => const AuthFailure(AuthFailureKind.throttled),
      (408 || (>= 500 && < 600), _) => const AuthFailure(
        AuthFailureKind.unavailable,
      ),
      _ => const AuthFailure(AuthFailureKind.invalidResponse),
    };
  }
}

enum _AuthOperation {
  register(201),
  login(200),
  refresh(200),
  logout(204),
  deleteAccount(204);

  const _AuthOperation(this.successStatus);

  final int successStatus;
}
