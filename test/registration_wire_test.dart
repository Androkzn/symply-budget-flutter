// SB-AUTH-1 / AC-AUTH-01 registration subset; Ionic contract a6a83fb.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:symply_budget_flutter/auth/auth.dart';
import 'package:symply_budget_flutter/auth/spring_auth_api.dart';

const account = {
  'id': '675aa4df-e88a-4b00-82d4-e62ed13d09a9',
  'email': 'alex@example.test',
  'displayName': 'Alex García',
  'createdAt': '2026-12-01T12:00:00Z',
};
const secret = ' secret passphrase ';
Future<AuthUser> register(SpringAuthApi api) => api.register(
  email: account['email']!,
  password: secret,
  displayName: account['displayName']!,
);
Matcher failure(RegistrationFailureKind kind) => isA<RegistrationFailure>()
    .having((e) => e.kind, 'kind', kind)
    .having((e) => e.toString(), 'safe text', isNot(contains(secret)));

void main() {
  SpringAuthApi apiWith(MockClientHandler handler) {
    final client = MockClient(handler);
    addTearDown(client.close);
    return SpringAuthApi(
      baseUri: Uri.parse('https://example.test/gateway/v1/'),
      client: client,
    );
  }

  test(
    'anonymous exact three-field POST expects 201 User, not tokens',
    () async {
      final api = apiWith((request) async {
        expect(request.method, 'POST');
        expect(
          request.url.toString(),
          'https://example.test/gateway/v1/auth/register',
        );
        expect(request.followRedirects, isFalse);
        expect(request.headers['authorization'], isNull);
        expect(request.headers['content-type'], 'application/json');
        expect(jsonDecode(utf8.decode(request.bodyBytes)), {
          'email': account['email'],
          'password': secret,
          'displayName': account['displayName'],
        });
        return http.Response.bytes(utf8.encode(jsonEncode(account)), 201);
      });
      final user = await register(api);
      expect(user.id, account['id']);
      expect(user.displayName, account['displayName']);
    },
  );

  for (final (status, kind) in [
    (400, RegistrationFailureKind.invalidInput),
    (409, RegistrationFailureKind.rejected),
    (429, RegistrationFailureKind.throttled),
    (500, RegistrationFailureKind.unknown),
    (200, RegistrationFailureKind.unknown),
    (204, RegistrationFailureKind.unknown),
    (307, RegistrationFailureKind.unknown),
    (401, RegistrationFailureKind.unknown),
  ]) {
    test('HTTP $status yields safe $kind without following/retrying', () async {
      var calls = 0;
      final api = apiWith((_) async {
        calls++;
        return http.Response(
          '{"detail":"$secret"}',
          status,
          headers: {'location': 'https://other.test/collect'},
        );
      });
      await expectLater(register(api), throwsA(failure(kind)));
      expect(calls, 1);
    });
  }

  for (final body in [
    '{',
    '[]',
    '{}',
    jsonEncode({...account}..remove('createdAt')),
    jsonEncode({...account, 'createdAt': 'not a date'}),
    jsonEncode({...account, 'id': ''}),
    jsonEncode({...account, 'displayName': 12}),
    jsonEncode({'user': account, 'accessToken': 'token'}),
  ]) {
    test(
      'unusable 201 User is uncertain and must not be registered again: $body',
      () async {
        await expectLater(
          register(apiWith((_) async => http.Response(body, 201))),
          throwsA(failure(RegistrationFailureKind.unknown)),
        );
      },
    );
  }

  test(
    'connection failure is uncertain, without leaking upstream text',
    () async {
      await expectLater(
        register(apiWith((_) async => throw http.ClientException(secret))),
        throwsA(failure(RegistrationFailureKind.unknown)),
      );
    },
  );

  testWidgets('registration timeout aborts once and reports unknown outcome', (
    tester,
  ) async {
    final body = StreamController<List<int>>();
    addTearDown(body.close);
    var calls = 0;
    var aborted = false;
    final client = MockClient.streaming((request, _) async {
      calls++;
      unawaited(
        (request as http.AbortableRequest).abortTrigger!.then(
          (_) => aborted = true,
        ),
      );
      return http.StreamedResponse(body.stream, 201);
    });
    addTearDown(client.close);
    final api = SpringAuthApi(
      baseUri: Uri.parse('https://example.test'),
      client: client,
    );
    final result = expectLater(
      register(api),
      throwsA(failure(RegistrationFailureKind.unknown)),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 10));
    await result;
    expect(aborted, isTrue);
    expect(calls, 1);
  });
}
