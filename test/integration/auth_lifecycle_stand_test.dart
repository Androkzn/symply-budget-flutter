// AC-AUTH-01 stand layer (SB-AUTH-1): register, sign in with device metadata,
// refresh rotation, replay revokes the family, sign out, no account-existence
// leak. Opt-in against the REAL isolated Spring stand (never the Ionic stand
// on 8090):
//   flutter test --no-pub \
//     --dart-define=SYMPLY_GATE_API_BASE=http://127.0.0.1:18080/v1 \
//     test/integration/auth_lifecycle_stand_test.dart
// Optional: SYMPLY_GATE_RUN_ID, SYMPLY_GATE_EVIDENCE_DIR (summary.json).
//
// Happy paths go through the app's own SpringAuthApi. Negative cells are raw
// probes because SpringAuthApi folds status and problem code into a kind.
// Expected behavior comes from the contract only:
//  - openapi `register` 201 (User), 409 listed for a duplicate;
//  - openapi `login` 200 TokenResponse, `Cache-Control: no-store`;
//  - openapi `refresh`: "Rotates the refresh token. Presenting an already-
//    rotated token revokes the whole session family." 401 Problem;
//  - openapi `logout`: "Revokes the current session (the session family of
//    the presented access token)." 204;
//  - SB-AUTH-1: no leak of account existence or credentials;
//  - docs/AUTH_CONTRACT.md "Retrying a potentially consumed token could
//    revoke its family".
// A deviation from the contract is a FAIL of that assertion, never weakened.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:symply_budget_flutter/auth/auth.dart';
import 'package:symply_budget_flutter/auth/spring_auth_api.dart';

String _setting(String name, String defined) {
  final value = Platform.environment[name];
  return value != null && value.isNotEmpty ? value : defined;
}

final _endpoint = _setting(
  'SYMPLY_GATE_API_BASE',
  const String.fromEnvironment('SYMPLY_GATE_API_BASE'),
);
final _runIdSetting = _setting(
  'SYMPLY_GATE_RUN_ID',
  const String.fromEnvironment('SYMPLY_GATE_RUN_ID'),
);
final _evidenceDir = _setting(
  'SYMPLY_GATE_EVIDENCE_DIR',
  const String.fromEnvironment('SYMPLY_GATE_EVIDENCE_DIR'),
);

class Raw {
  Raw(this.status, this.headers, this.json);
  final int status;
  final Map<String, String> headers;
  final Object? json;
  String? get code => json is Map ? (json as Map)['code'] as String? : null;
}

class Result {
  Result(this.id, this.cite);
  final String id, cite;
  String verdict = 'PASS';
  String? evidence;
}

void main() {
  test(
    'AC-AUTH-01 stand lifecycle: register, login, rotate, replay, logout',
    () async {
      final uri = Uri.parse(_endpoint);
      if (!const {'127.0.0.1', 'localhost', '::1'}.contains(uri.host) ||
          uri.port == 8090) {
        fail('Refusing a non-isolated stand: only loopback, never port 8090.');
      }
      final runId = _runIdSetting.isNotEmpty
          ? _runIdSetting
          : 'au${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}';
      expect(RegExp(r'^[a-z0-9-]{6,32}$').hasMatch(runId), isTrue);
      final client = http.Client();
      addTearDown(client.close);
      final auth = SpringAuthApi(baseUri: uri, client: client);
      final results = <Result>[];
      final throttleWaits = <String>[];
      final started = DateTime.now().toUtc();

      // Register (3/min) and login (5/min) are rate limited per client IP.
      // Setup waits out a 429; assertions on 429 itself are not made.
      Future<T> patiently<T>(String what, Future<T> Function() action) async {
        for (var attempt = 1; ; attempt++) {
          try {
            return await action();
          } catch (error) {
            final throttled = switch (error) {
              RegistrationFailure(:final kind) =>
                kind == RegistrationFailureKind.throttled,
              AuthFailure(:final kind) => kind == AuthFailureKind.throttled,
              _ => false,
            };
            if (!throttled || attempt >= 12) rethrow;
            throttleWaits.add(what);
            await Future<void>.delayed(const Duration(seconds: 21));
          }
        }
      }

      Future<Raw> post(String path, Object? body, {String? token}) async {
        for (var attempt = 1; ; attempt++) {
          final request = http.Request(
            'POST',
            uri.replace(path: '${uri.path}$path'),
          )..followRedirects = false;
          request.headers['accept'] =
              'application/json, application/problem+json';
          if (token != null) request.headers['authorization'] = 'Bearer $token';
          if (body != null) {
            request.headers['content-type'] = 'application/json';
            request.body = jsonEncode(body);
          }
          final response = await http.Response.fromStream(
            await client.send(request),
          ).timeout(const Duration(seconds: 15));
          if (response.statusCode == 429 && attempt < 12) {
            throttleWaits.add(path);
            await Future<void>.delayed(const Duration(seconds: 21));
            continue;
          }
          Object? json;
          try {
            json = jsonDecode(response.body);
          } catch (_) {}
          return Raw(response.statusCode, response.headers, json);
        }
      }

      Future<int> meStatus(String token) async {
        final response = await client
            .get(
              uri.replace(path: '${uri.path}/me'),
              headers: {'authorization': 'Bearer $token'},
            )
            .timeout(const Duration(seconds: 15));
        return response.statusCode;
      }

      Future<void> check(
        String id,
        String cite,
        Future<String?> Function() body,
      ) async {
        final r = Result(id, cite);
        try {
          r.evidence = await body();
        } catch (error) {
          r.verdict = 'FAIL';
          r.evidence = switch (error) {
            AuthFailure(:final kind) => 'AuthFailure.${kind.name}',
            RegistrationFailure(:final kind) =>
              'RegistrationFailure.${kind.name}',
            _ => '$error'.split('\n').first,
          };
        }
        results.add(r);
      }

      void expectThat(bool condition, String message) {
        if (!condition) throw StateError(message);
      }

      // Real P-256 SPKI keys from the Node/OpenSSL reference provider.
      final keys = <String, Map<String, String>>{};
      final provider = await Process.start('node', [
        'test/sync/node_crypto.cjs',
      ]);
      addTearDown(provider.kill);
      provider.stderr.drain<void>();
      final lines = provider.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .asBroadcastStream();
      Future<Map<String, String>> mint(String label) async {
        provider.stdin.writeln(
          jsonEncode({'id': 1, 'method': 'create', 'account': '$runId-$label'}),
        );
        final row = jsonDecode(
          await lines.first.timeout(const Duration(seconds: 10)),
        ) as Map;
        final value = row['value'] as Map;
        return {
          'agreement': value['agreement'] as String,
          'signing': value['signing'] as String,
        };
      }

      keys['a'] = await mint('a');
      String key(String salt) => salt.startsWith('agree')
          ? keys['a']!['agreement']!
          : keys['a']!['signing']!;

      final email = 'authlife-$runId@example.test';
      final password = 'Gate-Only88!$runId-7nLpQ';
      DeviceRegistration device(String label) => DeviceRegistration(
        name: 'Synthetic auth $label',
        agreementPublicKey: key('agree-$label'),
        signingPublicKey: key('sign-$label'),
      );

      AuthUser? user;
      Session? s0;
      Session? s1;

      await check(
        'register',
        'openapi register: 201 User; duplicate 409',
        () async {
          user = await patiently(
            'register',
            () => auth.register(
              email: email,
              password: password,
              displayName: 'Auth lifecycle',
            ),
          );
          expectThat(user!.email.toLowerCase() == email, 'email not echoed');
          final dup = await post('/auth/register', {
            'email': email,
            'password': password,
            'displayName': 'Auth lifecycle',
          });
          expectThat(
            dup.status == 409,
            'duplicate register status ${dup.status}',
          );
          return 'created ${user!.id}; duplicate -> 409 ${dup.code}';
        },
      );

      await check(
        'login_device',
        'openapi login: 200 TokenResponse + device',
        () async {
          s0 = await patiently(
            'login',
            () => auth.signIn(
              email: email,
              password: password,
              device: device('a'),
            ),
          );
          expectThat(s0!.deviceId.isNotEmpty, 'no deviceId');
          expectThat(s0!.user.id == user!.id, 'user mismatch');
          expectThat(
            s0!.accessToken.isNotEmpty && s0!.refreshToken.isNotEmpty,
            'tokens',
          );
          expectThat(
            s0!.expiresAt.isAfter(DateTime.now()),
            'expiry not in future',
          );
          final raw = await post('/auth/login', {
            'email': email,
            'password': password,
            'device': {
              'name': 'Synthetic auth a',
              'agreementPublicKey': key('agree-a'),
              'signingPublicKey': key('sign-a'),
            },
          });
          expectThat(raw.status == 200, 'raw login ${raw.status}');
          expectThat(
            (raw.headers['cache-control'] ?? '').contains('no-store'),
            'Cache-Control ${raw.headers['cache-control']}',
          );
          expectThat(
            (raw.json as Map)['deviceId'] == s0!.deviceId,
            'same device keys must re-identify the same device',
          );
          return 'deviceId ${s0!.deviceId}; no-store; same keys -> same device';
        },
      );

      await check(
        'refresh_rotates',
        'openapi refresh: rotated pair, same device',
        () async {
          s1 = await patiently('refresh', () => auth.refresh(s0!.refreshToken));
          expectThat(
            s1!.refreshToken != s0!.refreshToken,
            'refresh not rotated',
          );
          expectThat(s1!.accessToken != s0!.accessToken, 'access not rotated');
          expectThat(s1!.deviceId == s0!.deviceId, 'device changed on refresh');
          expectThat(
            await meStatus(s1!.accessToken) == 200,
            'new access rejected',
          );
          return 'new pair issued, same deviceId, new bearer accepted';
        },
      );

      Raw? replay;
      await check(
        'old_refresh_invalid',
        'openapi refresh: already-rotated token -> 401 Problem',
        () async {
          replay = await post('/auth/refresh', {
            'refreshToken': s0!.refreshToken,
          });
          expectThat(replay!.status == 401, 'replay status ${replay!.status}');
          expectThat(
            replay!.code != null,
            'replay response has no Problem code',
          );
          expectThat(
            replay!.code == 'auth.token_reused' ||
                replay!.code == 'auth.invalid_refresh_token',
            'unexpected code ${replay!.code}',
          );
          return '401 ${replay!.code}';
        },
      );

      await check(
        'replay_revokes_family',
        'openapi refresh: "revokes the whole session family"',
        () async {
          final newest = await post('/auth/refresh', {
            'refreshToken': s1!.refreshToken,
          });
          final bearer = await meStatus(s1!.accessToken);
          expectThat(
            newest.status == 401,
            'newest refresh token of the family still works after replay: '
            'status ${newest.status} (bearer /me -> $bearer)',
          );
          return 'newest refresh -> 401 ${newest.code}; bearer /me -> $bearer';
        },
      );

      await check('logout_ends_session', 'openapi logout: 204, revokes current session family', () async {
        final fresh = await patiently(
          'login',
          () => auth.signIn(
            email: email,
            password: password,
            device: device('a'),
          ),
        );
        expectThat(
          await meStatus(fresh.accessToken) == 200,
          'fresh bearer rejected',
        );
        await auth.signOut(fresh.accessToken);
        final refresh = await post('/auth/refresh', {
          'refreshToken': fresh.refreshToken,
        });
        expectThat(
          refresh.status == 401,
          'refresh after logout ${refresh.status}',
        );
        final bearer = await meStatus(fresh.accessToken);
        expectThat(bearer == 401, 'bearer after logout /me -> $bearer');
        return 'logout 204; refresh -> 401 ${refresh.code}; bearer /me -> 401';
      });

      await check(
        'wrong_password_no_leak',
        'SB-AUTH-1: no account-existence leak; Problem body',
        () async {
          Map<String, Object?> body(String mail, String pw) => {
            'email': mail,
            'password': pw,
            'device': {
              'name': 'Synthetic auth a',
              'agreementPublicKey': key('agree-a'),
              'signingPublicKey': key('sign-a'),
            },
          };
          final wrong = await post(
            '/auth/login',
            body(email, 'Wrong-Pass-$runId!'),
          );
          final unknown = await post(
            '/auth/login',
            body('nobody-$runId@example.test', 'Wrong-Pass-$runId!'),
          );
          expectThat(
            wrong.status == 401,
            'wrong password status ${wrong.status}',
          );
          expectThat(
            unknown.status == wrong.status,
            'status differs: ${wrong.status} vs ${unknown.status}',
          );
          final a = wrong.json as Map, b = unknown.json as Map;
          expectThat(
            a.keys.toSet().difference(b.keys.toSet()).isEmpty &&
                b.keys.toSet().difference(a.keys.toSet()).isEmpty,
            'body shape differs: ${a.keys} vs ${b.keys}',
          );
          for (final field in ['type', 'title', 'status', 'code', 'detail']) {
            expectThat(
              a[field] == b[field],
              'field $field differs: ${a[field]} vs ${b[field]}',
            );
          }
          expectThat(
            a['code'] == 'auth.invalid_credentials',
            'code ${a['code']}',
          );
          return 'both 401 ${a['code']}, identical type/title/detail/shape';
        },
      );

      final failed = results.where((r) => r.verdict != 'PASS').toList();
      final git = await _git(['rev-parse', 'HEAD']);
      final dirty = (await _git(['status', '--porcelain'])).isNotEmpty;
      final summary = {
        'runId': runId,
        'suite': 'AC-AUTH-01 stand lifecycle',
        'endpoint': _endpoint,
        'git': git,
        'gitDirty': dirty,
        'startedAt': started.toIso8601String(),
        'finishedAt': DateTime.now().toUtc().toIso8601String(),
        'verdict': failed.isEmpty ? 'PASS' : 'FAIL',
        'throttleWaits': throttleWaits.length,
        'assertions': [
          for (final r in results)
            {
              'id': r.id,
              'contract': r.cite,
              'verdict': r.verdict,
              'evidence': r.evidence,
            },
        ],
      };
      final text = const JsonEncoder.withIndent('  ').convert(summary);
      // ignore: avoid_print
      print(text);
      if (_evidenceDir.isNotEmpty) {
        final dir = Directory(_evidenceDir)..createSync(recursive: true);
        File('${dir.path}/summary.json').writeAsStringSync(text);
      }
      expect(failed.map((r) => '${r.id}: ${r.evidence}'), isEmpty);
    },
    skip: _endpoint.isEmpty
        ? 'set SYMPLY_GATE_API_BASE to run on the stand'
        : false,
    timeout: const Timeout(Duration(minutes: 8)),
  );
}

Future<String> _git(List<String> args) async {
  final result = await Process.run('git', args);
  return (result.stdout as String).trim();
}
