import 'dart:async';
import 'dart:io' show OSError, SocketException;
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:symply_budget_flutter/auth/auth_transport.dart';
import 'package:symply_budget_flutter/auth/spring_auth_api.dart';

const _email = 'alex@example.test';
const _password = ' fixture-pässword ';
const _accessToken = 'fixture.access.token';
const _refreshToken = '0123456789abcdefghijklmnopqrstuvwxyzABCDEFG';
const _rotatedToken = '0123456789abcdefghijklmnopqrstuvwxyzHIJKLMN';
const _device = DeviceRegistration(
  name: 'Alex’s phone',
  agreementPublicKey: 'fixture_agreement-key',
  signingPublicKey: 'fixture_signing-key',
);
const _deviceId = '87ece4a1-b8c5-4e57-8970-a7a850a30f05';
const _user = {
  'id': '675aa4df-e88a-4b00-82d4-e62ed13d09a9',
  'email': _email,
  'displayName': 'Alex García',
  'createdAt': '2026-11-01T12:00:00Z',
};
const _tokenResponse = {
  'accessToken': _accessToken,
  'refreshToken': _rotatedToken,
  'expiresIn': 300,
  'deviceId': _deviceId,
  'user': _user,
};
const _privateDetail = 'private upstream payload';

void main() {
  test(
    'login posts the exact camelCase device contract and decodes a session',
    () async {
      final api = _api((request) async {
        _expectPost(request, '/gateway/team%20one/v1/auth/login');
        expect(request.headers['content-type'], 'application/json');
        expect(request.headers['authorization'], isNull);
        expect(jsonDecode(utf8.decode(request.bodyBytes)), {
          'email': _email,
          'password': _password,
          'device': {
            'name': _device.name,
            'agreementPublicKey': _device.agreementPublicKey,
            'signingPublicKey': _device.signingPublicKey,
          },
        });
        return _jsonResponse(_tokenResponse);
      }, baseUri: 'https://api.example.test/gateway/team%20one/');

      const ttl = Duration(seconds: 300);
      final earliest = DateTime.now().add(ttl).millisecondsSinceEpoch;
      final session = await _signIn(api);
      final latest = DateTime.now().add(ttl).millisecondsSinceEpoch;
      expect(session.user.id, _user['id']);
      expect(session.user.email, _user['email']);
      expect(session.user.displayName, _user['displayName']);
      expect(session.accessToken, _accessToken);
      expect(session.refreshToken, _rotatedToken);
      expect(session.deviceId, _deviceId);
      expect(session.expiresAt.isUtc, isTrue);
      expect(
        session.expiresAt.millisecondsSinceEpoch,
        inInclusiveRange(earliest, latest),
      );
    },
  );

  test(
    'refresh posts only refreshToken and returns the rotated pair',
    () async {
      const newAccess = 'rotated.access.token';
      final api = _api((request) async {
        _expectPost(request, '/gateway/v1/auth/refresh');
        expect(request.headers['content-type'], 'application/json');
        expect(request.headers['authorization'], isNull);
        expect(jsonDecode(request.body), {'refreshToken': _refreshToken});
        return _jsonResponse({..._tokenResponse, 'accessToken': newAccess});
      }, baseUri: 'https://api.example.test/gateway/v1/');

      final session = await api.refresh(_refreshToken);
      expect(session.accessToken, newAccess);
      expect(session.refreshToken, _rotatedToken);
    },
  );

  test('logout sends an empty bearer POST and accepts 204', () async {
    final api = _api((request) async {
      _expectPost(request, '/v1/auth/logout');
      expect(request.headers['authorization'], 'Bearer $_accessToken');
      expect(request.headers['content-type'], isNull);
      expect(request.bodyBytes, isEmpty);
      return http.Response('', 204);
    });

    await expectLater(api.signOut(_accessToken), completes);
  });

  test(
    'logout rejects a token with header delimiters before sending',
    () async {
      final api = _api((_) async => fail('Invalid token reached the client'));
      await expectLater(
        api.signOut('$_accessToken\r\nX-Injected: $_privateDetail'),
        throwsA(_failure(AuthFailureKind.invalidInput)),
      );
    },
  );

  group('base URI', () {
    for (final host in ['localhost', '127.0.0.1', '[::1]']) {
      test('permits explicit loopback $host for HTTP', () async {
        final baseUri = 'http://$host:8080';
        final api = _api((request) async {
          expect(request.url, Uri.parse('$baseUri/v1/auth/login'));
          return _jsonResponse(_tokenResponse);
        }, baseUri: baseUri);
        await _signIn(api);
      });
    }

    for (final baseUri in [
      'http://api.example.test',
      'http://localhost.example.test:8080',
      'http://192.168.1.10:8080',
      'http://0.0.0.0:8080',
      'ftp://localhost',
      '/gateway',
      'https:/gateway',
      'https://member:password@api.example.test',
      'https://api.example.test:65536',
      'https://api.example.test?',
      'https://api.example.test#',
    ]) {
      test('rejects $baseUri', () {
        final client = MockClient((_) async => fail('Unexpected HTTP request'));
        addTearDown(client.close);
        expect(
          () => SpringAuthApi(baseUri: Uri.parse(baseUri), client: client),
          throwsA(_failure(AuthFailureKind.notConfigured)),
        );
      });
    }
  });

  test('credential-bearing requests refuse a cross-origin redirect', () async {
    final requests = <http.Request>[];
    final api = _api((request) async {
      requests.add(request);
      return http.Response(
        _privateDetail,
        307,
        headers: {'location': 'https://other.example.test/collect'},
      );
    });

    final rejected = throwsA(_failure(AuthFailureKind.invalidResponse));
    await expectLater(_signIn(api), rejected);
    await expectLater(api.refresh(_refreshToken), rejected);
    await expectLater(api.signOut(_accessToken), rejected);
    expect(requests.map((request) => request.url.path), [
      '/v1/auth/login',
      '/v1/auth/refresh',
      '/v1/auth/logout',
    ]);
    for (final request in requests) {
      expect(request.url.origin, 'https://api.example.test');
      expect(request.followRedirects, isFalse);
    }
  });

  group('Problem responses', () {
    for (final (status, code, kind) in [
      (401, 'auth.invalid_credentials', AuthFailureKind.invalidCredentials),
      (400, 'validation.failed', AuthFailureKind.invalidInput),
      (400, 'request.malformed', AuthFailureKind.invalidInput),
      (400, 'device.invalid_public_key', AuthFailureKind.invalidInput),
      (400, 'device.limit_reached', AuthFailureKind.invalidInput),
      (400, 'device.revoked', AuthFailureKind.deviceRevoked),
      (429, 'rate_limit.exceeded', AuthFailureKind.throttled),
    ]) {
      test('login maps $code safely', () async {
        final api = _api((_) async => _problem(status, code));
        await expectLater(_signIn(api), throwsA(_failure(kind)));
      });
    }

    for (final code in ['auth.invalid_refresh_token', 'auth.token_reused']) {
      test('refresh maps $code to expired', () async {
        final api = _api((_) async => _problem(401, code));
        await expectLater(
          api.refresh(_refreshToken),
          throwsA(_failure(AuthFailureKind.expired)),
        );
      });
    }

    test('logout maps auth.unauthenticated to expired', () async {
      final api = _api((_) async => _problem(401, 'auth.unauthenticated'));
      await expectLater(
        api.signOut(_accessToken),
        throwsA(_failure(AuthFailureKind.expired)),
      );
    });

    for (final body in ['', '<html>$_privateDetail', '{"code":"unknown"}']) {
      test(
        '401 falls back by operation for body ${jsonEncode(body)}',
        () async {
          final api = _api((_) async => http.Response(body, 401));

          await expectLater(
            _signIn(api),
            throwsA(_failure(AuthFailureKind.invalidCredentials)),
          );
          await expectLater(
            api.refresh(_refreshToken),
            throwsA(_failure(AuthFailureKind.expired)),
          );
          await expectLater(
            api.signOut(_accessToken),
            throwsA(_failure(AuthFailureKind.expired)),
          );
        },
      );
    }

    for (final (status, kind) in [
      (400, AuthFailureKind.invalidInput),
      (404, AuthFailureKind.invalidResponse),
      (429, AuthFailureKind.throttled),
      (503, AuthFailureKind.unavailable),
    ]) {
      test('uses HTTP $status when the Problem code does not match', () async {
        final api = _api(
          (_) async => _problem(status, 'auth.invalid_credentials'),
        );
        await expectLater(_signIn(api), throwsA(_failure(kind)));
      });
    }
  });

  group('malformed success responses', () {
    final malformed = {
      'invalid JSON': http.Response('{$_privateDetail', 200),
      'invalid UTF-8': http.Response.bytes([0xff], 200),
      'wrong JSON root': _jsonResponse([_tokenResponse]),
      'snake_case token': _jsonResponse(
        {..._tokenResponse, 'access_token': _accessToken}
          ..remove('accessToken'),
      ),
      'missing device ID': _jsonResponse(
        {..._tokenResponse}..remove('deviceId'),
      ),
      'invalid user': _jsonResponse({
        ..._tokenResponse,
        'user': {..._user, 'displayName': 42},
      }),
      'empty refresh token': _jsonResponse({
        ..._tokenResponse,
        'refreshToken': '',
      }),
      'fractional expiry': _jsonResponse({..._tokenResponse, 'expiresIn': 1.5}),
      'zero expiry': _jsonResponse({..._tokenResponse, 'expiresIn': 0}),
      'unrepresentable expiry': _jsonResponse({
        ..._tokenResponse,
        'expiresIn': 9000000000000,
      }),
      'wrong success status': http.Response('', 204),
    };
    for (final entry in malformed.entries) {
      test('refresh rejects ${entry.key}', () async {
        final api = _api((_) async => entry.value);
        await expectLater(
          api.refresh(_refreshToken),
          throwsA(_failure(AuthFailureKind.invalidResponse)),
        );
      });
    }

    test('logout rejects a status other than 204', () async {
      final api = _api((_) async => _jsonResponse(_tokenResponse));
      await expectLater(
        api.signOut(_accessToken),
        throwsA(_failure(AuthFailureKind.invalidResponse)),
      );
    });
  });

  test('a connection that was never made is undelivered, not uncertain', () {
    expect(
      SpringAuthApi.connectionNotMade(
        const SocketException('x', osError: OSError('refused', 111)),
      ),
      isTrue,
    );
    expect(
      SpringAuthApi.connectionNotMade(
        const SocketException('Failed host lookup: x'),
      ),
      isTrue,
    );
    expect(
      SpringAuthApi.connectionNotMade(
        const SocketException('x', osError: OSError('reset', 104)),
      ),
      isFalse,
    );
    expect(SpringAuthApi.connectionNotMade(http.ClientException('x')), isFalse);
  });

  test('a refused connection maps to AuthUndelivered', () async {
    final api = _api(
      (_) async =>
          throw const SocketException('x', osError: OSError('refused', 111)),
    );
    await expectLater(
      api.refresh(_refreshToken),
      throwsA(isA<AuthUndelivered>()),
    );
  });

  test('maps client exceptions without exposing the cause', () async {
    final api = _api((_) async => throw http.ClientException(_privateDetail));
    await expectLater(
      _signIn(api),
      throwsA(_failure(AuthFailureKind.unavailable)),
    );
  });

  testWidgets('times out a stalled response body and signals request abort', (
    tester,
  ) async {
    final body = StreamController<List<int>>();
    addTearDown(body.close);
    var aborted = false;
    var requests = 0;
    final client = MockClient.streaming((request, _) async {
      requests++;
      final abortTrigger = (request as http.AbortableRequest).abortTrigger!;
      unawaited(abortTrigger.then((_) => aborted = true));
      return http.StreamedResponse(body.stream, 200);
    });
    addTearDown(client.close);
    final api = SpringAuthApi(
      baseUri: Uri.parse('https://api.example.test'),
      client: client,
    );

    final result = expectLater(
      api.refresh(_refreshToken),
      throwsA(_failure(AuthFailureKind.unavailable)),
    );
    await tester.pump();
    expect(body.hasListener, isTrue);
    await tester.pump(const Duration(seconds: 10));
    await result;
    expect(aborted, isTrue);
    expect(requests, 1);
  });
}

SpringAuthApi _api(
  MockClientHandler handler, {
  String baseUri = 'https://api.example.test',
}) {
  final client = MockClient(handler);
  addTearDown(client.close);
  return SpringAuthApi(baseUri: Uri.parse(baseUri), client: client);
}

Future<Session> _signIn(AuthTransport api) =>
    api.signIn(email: _email, password: _password, device: _device);

void _expectPost(http.Request request, String path) {
  expect(request.method, 'POST');
  expect(request.url, Uri.parse('https://api.example.test$path'));
  expect(request.followRedirects, isFalse);
  expect(
    request.headers['accept'],
    'application/json, application/problem+json',
  );
}

http.Response _jsonResponse(Object payload) => http.Response.bytes(
  utf8.encode(jsonEncode(payload)),
  200,
  headers: {'content-type': 'application/json'},
);

http.Response _problem(int status, String code) => http.Response.bytes(
  utf8.encode(
    jsonEncode({
      'type': 'https://api.example.test/problems/$code',
      'title': _privateDetail,
      'status': status,
      'code': code,
      'detail': '$_privateDetail $_password $_refreshToken $_accessToken',
    }),
  ),
  status,
  headers: {'content-type': 'application/problem+json'},
);

Matcher _failure(AuthFailureKind kind) => isA<AuthFailure>()
    .having((failure) => failure.kind, 'kind', kind)
    .having(
      (failure) => failure.toString(),
      'safe exception text',
      allOf([
        for (final secret in [
          _privateDetail,
          _password,
          _refreshToken,
          _accessToken,
        ])
          isNot(contains(secret)),
      ]),
    );
