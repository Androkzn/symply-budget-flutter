// AC-DATA-01: account deletion on the REAL isolated Spring stand (SB-DATA-1,
// SPRING_BRD SB-DATA-3 "Account deletion removes server-side identity,
// devices and mailbox data").
//
// Opt-in, never the Ionic stand on 8090:
//   SYMPLY_GATE_API_BASE=http://127.0.0.1:18080/v1 \
//   SYMPLY_GATE_RUN_ID=<fresh-id> SYMPLY_GATE_EVIDENCE_DIR=<dir> \
//   flutter test --no-pub test/integration/account_deletion_stand_test.dart
// (each value may also be passed as --dart-define).
//
// One synthetic account signs in on two devices (P-256 keys from the
// Node/OpenSSL reference provider). Device A deletes the account through the
// app path: AuthController + SpringAuthApi + DataControls + LocalDataWiper.
// Then, per specification/openapi.yaml:
//  - deleteAccount "Deletes the account, its devices, sessions and
//    memberships" -> 204;
//  - every protected operation lists 401: both devices' access tokens are
//    refused by me/listDevices/deleteAccount; refresh lists 401 for both
//    refresh tokens; login lists 401 for the old credentials.
// Re-registering the same email is not stated by the contract: recorded as
// observed; when it succeeds, listDevices of the new account must not hold a
// device of the deleted one.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:symply_budget_flutter/auth/auth.dart';
import 'package:symply_budget_flutter/auth/spring_auth_api.dart';
import 'package:symply_budget_flutter/data/data_controls.dart';
import 'package:symply_budget_flutter/data/local_wipe.dart';
import 'package:symply_budget_flutter/vault/vault_access.dart';

import 'household_authz_matrix_test.dart' show RealCrypto;
import 'household_revocation_test.dart' show Assertion;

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

Future<String> _git(List<String> args) async =>
    ((await Process.run('git', args)).stdout as String).trim();

void main() {
  final enabled = _endpoint.isNotEmpty;
  test(
    'AC-DATA-01 account deletion: server identity, devices and sessions gone; '
    'this device wiped',
    () async {
      final uri = Uri.parse(_endpoint);
      if (!const {'127.0.0.1', 'localhost', '::1'}.contains(uri.host) ||
          uri.port == 8090) {
        fail('Refusing a non-isolated stand: only loopback, never port 8090.');
      }
      final runId = _runIdSetting.isNotEmpty
          ? _runIdSetting
          : 'da${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}';
      expect(RegExp(r'^[a-z0-9-]{6,32}$').hasMatch(runId), isTrue);
      final client = http.Client();
      addTearDown(client.close);
      final api = SpringAuthApi(baseUri: uri, client: client);
      final crypto = await RealCrypto.start();
      addTearDown(crypto.close);
      final results = <Assertion>[];
      final throttleWaits = <String>[];
      final started = DateTime.now().toUtc();
      var stage = 'enroll';

      void record(
        String id,
        String description,
        Object? expected,
        Object? observed,
        String basis, {
        bool? pass,
      }) => results.add(
        Assertion(
          id,
          description,
          expected,
          observed,
          basis,
          pass: pass ?? (expected == null ? null : expected == observed),
        ),
      );

      Future<({int status, Object? json})> probe(
        String method,
        String path, {
        String? token,
        Object? body,
      }) async {
        for (var attempt = 1; ; attempt++) {
          final request = http.Request(
            method,
            uri.replace(path: '${uri.path}$path'),
          )..followRedirects = false;
          request.headers['accept'] =
              'application/json, application/problem+json';
          if (token != null) {
            request.headers['authorization'] = 'Bearer $token';
          }
          if (body != null) {
            request.headers['content-type'] = 'application/json';
            request.body = jsonEncode(body);
          }
          final response = await http.Response.fromStream(
            await client.send(request),
          ).timeout(const Duration(seconds: 15));
          // Login 5/min, registration 3/min per IP: wait out a 429.
          if (response.statusCode == 429 && attempt < 12) {
            throttleWaits.add('$method $path');
            await Future<void>.delayed(const Duration(seconds: 21));
            continue;
          }
          Object? json;
          try {
            json = jsonDecode(response.body);
          } catch (_) {}
          return (status: response.statusCode, json: json);
        }
      }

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

      final email = 'delete-$runId@example.test';
      final password = 'Gate-Only88!$runId-7nLpQ';
      Future<DeviceRegistration> device(String handle) async {
        final k = Map<String, Object?>.from(
          await crypto.request('create', {'account': handle}) as Map,
        );
        return DeviceRegistration(
          name: 'Synthetic delete $handle',
          agreementPublicKey: k['agreement'] as String,
          signingPublicKey: k['signing'] as String,
        );
      }

      Future<void> writeEvidence(String verdict, [Object? error]) async {
        if (_evidenceDir.isEmpty) return;
        final dir = Directory(_evidenceDir)..createSync(recursive: true);
        File('${dir.path}/summary.json').writeAsStringSync(
          const JsonEncoder.withIndent('  ').convert({
            'runId': runId,
            'case': 'AC-DATA-01',
            'requirements': ['SB-DATA-1', 'SB-DATA-3'],
            'git': await _git(['rev-parse', 'HEAD']),
            'gitDirty': (await _git(['status', '--porcelain'])).isNotEmpty,
            'api': _endpoint,
            'contract': 'specification/openapi.yaml',
            'startedAt': started.toIso8601String(),
            'finishedAt': DateTime.now().toUtc().toIso8601String(),
            'stage': stage,
            'verdict': verdict,
            'error': ?error?.toString(),
            'counts': {
              'assertions': results.length,
              'pass': results.where((r) => r.verdict == 'pass').length,
              'fail': results.where((r) => r.verdict == 'fail').length,
              'observed': results.where((r) => r.verdict == 'observed').length,
            },
            'throttleWaits': throttleWaits,
            'results': [for (final r in results) r.toJson()],
          }),
        );
      }

      final scratch = Directory.systemTemp.createTempSync('symply-del-');
      addTearDown(() => scratch.deleteSync(recursive: true));
      try {
        await patiently(
          'register',
          () => api.register(
            email: email,
            password: password,
            displayName: 'Delete $runId',
          ),
        );
        final deviceA = await device('a');
        final deviceB = await device('b');

        // Device A is the app: its session lives in the auth controller.
        FlutterSecureStorage.setMockInitialValues({});
        final store = MemorySessionStore();
        final auth = AuthController(
          sessionStore: store,
          transport: api,
          deviceRegistration: (_) async => deviceA,
        );
        addTearDown(auth.dispose);
        await auth.restore();
        await patiently('login', () async {
          await auth.signIn(email: email, password: password);
          if (auth.failure == AuthFailureKind.throttled) {
            throw const AuthFailure(AuthFailureKind.throttled);
          }
        });
        expect(auth.status, AuthStatus.signedIn);
        final a = (await store.read())!.session;
        final b = await patiently(
          'login',
          () => api.signIn(email: email, password: password, device: deviceB),
        );
        stage = 'before';
        final devices = await probe('GET', '/devices', token: a.accessToken);
        record(
          'listDevices.before',
          'both devices are listed before deletion',
          [a.deviceId, b.deviceId]..sort(),
          devices.status == 200
              ? ([
                  for (final d in devices.json! as List)
                    (d as Map)['id'] as String,
                ]..sort())
              : devices.status,
          'openapi listDevices 200',
          pass: devices.status == 200 && (devices.json! as List).length == 2,
        );

        // Local data this device owns: vault, session, biometric, export.
        const secure = FlutterSecureStorage();
        await secure.write(key: 'symply.vault.v1.$runId', value: 'dek');
        await secure.write(key: 'symply.auth.session.v1.$runId', value: '{}');
        await secure.write(
          key: 'symply.budget.biometric.v1.enrollment',
          value: '{}',
        );
        File('${scratch.path}/vault.vault').writeAsStringSync('ciphertext');

        stage = 'delete';
        final report = await DataControls(
          auth: auth,
          access: VaultAccessController(),
          wiper: () async =>
              LocalDataWiper(secure: const OsSecureStore(), roots: [scratch]),
        ).deleteAccount();
        record(
          'app.deleteAccount',
          'DataControls.deleteAccount completes (deleteAccount 204)',
          true,
          true,
          'openapi deleteAccount 204',
        );
        record(
          'local.wipe',
          'every owned local record and key is gone',
          {'secureKeys': <String>[], 'files': <String>[]},
          report.after.toJson(),
          'SB-DATA-1; lib/data/local_wipe.dart',
          pass: report.complete && report.before.secureKeys.length == 3,
        );
        record(
          'local.session',
          'the auth controller is signed out with no stored session',
          'signedOut/null',
          '${auth.status.name}/${await store.read()}',
          'SB-DATA-1',
        );

        stage = 'after';
        for (final (who, s) in [('a', a), ('b', b)]) {
          for (final (op, method, path) in [
            ('me', 'GET', '/me'),
            ('listDevices', 'GET', '/devices'),
            ('deleteAccount', 'DELETE', '/me'),
          ]) {
            final r = await probe(method, path, token: s.accessToken);
            record(
              '$op.$who.after',
              'device $who access token is refused after deletion',
              401,
              r.status,
              'openapi $op 401 (sessions deleted)',
            );
          }
          final r = await probe(
            'POST',
            '/auth/refresh',
            body: {'refreshToken': s.refreshToken},
          );
          record(
            'refresh.$who.after',
            'device $who refresh token is refused after deletion',
            401,
            r.status,
            'openapi refresh 401',
          );
        }
        final login = await probe(
          'POST',
          '/auth/login',
          body: {
            'email': email,
            'password': password,
            'device': {
              'name': deviceA.name,
              'agreementPublicKey': deviceA.agreementPublicKey,
              'signingPublicKey': deviceA.signingPublicKey,
            },
          },
        );
        record(
          'login.after',
          'the deleted credentials no longer sign in',
          401,
          login.status,
          'openapi login 401',
        );
        try {
          await patiently(
            'login',
            () => api.signIn(email: email, password: password, device: deviceA),
          );
          record(
            'app.login.after',
            'SpringAuthApi.signIn fails',
            'AuthFailure',
            'signed in',
            'openapi login 401',
          );
        } on AuthFailure catch (failure) {
          record(
            'app.login.after',
            'SpringAuthApi.signIn fails as invalid credentials',
            AuthFailureKind.invalidCredentials.name,
            failure.kind.name,
            'openapi login 401',
          );
        }

        stage = 'reregister';
        var reregistered = 'refused';
        try {
          await patiently(
            'register',
            () => api.register(
              email: email,
              password: password,
              displayName: 'Delete $runId again',
            ),
          );
          reregistered = 'created';
        } on RegistrationFailure catch (failure) {
          reregistered = failure.kind.name;
        }
        record(
          'register.same-email',
          'the deleted email can register again',
          null,
          reregistered,
          'not stated by openapi register (observed)',
        );
        if (reregistered == 'created') {
          final deviceC = await device('c');
          final fresh = await patiently(
            'login',
            () => api.signIn(email: email, password: password, device: deviceC),
          );
          final list = await probe('GET', '/devices', token: fresh.accessToken);
          final ids = list.status == 200
              ? [for (final d in list.json! as List) (d as Map)['id']]
              : <Object?>[];
          record(
            'listDevices.fresh',
            'the new account lists only its own device; none of the deleted '
                'account\'s devices survive',
            [fresh.deviceId],
            ids,
            'openapi deleteAccount "its devices"; listDevices 200',
            pass: ids.length == 1 && ids.single == fresh.deviceId,
          );
          record(
            'identity.fresh',
            'the new account is a new identity',
            true,
            fresh.user.id != a.user.id,
            'openapi deleteAccount "Deletes the account"',
          );
          final cleanup = await probe(
            'DELETE',
            '/me',
            token: fresh.accessToken,
          );
          record(
            'cleanup',
            'the re-registered account is deleted again',
            204,
            cleanup.status,
            'openapi deleteAccount 204',
          );
        }
        record(
          'household.mailbox',
          'sole-member household + mailbox deletion is not probed: a '
              'non-member always gets 404, so absence is unobservable',
          null,
          'not probed',
          'openapi deleteAccount description (gap)',
        );
        stage = 'done';
        final failed = results.where((r) => r.verdict == 'fail').toList();
        await writeEvidence(failed.isEmpty ? 'pass' : 'fail');
        expect(
          failed.map((r) => '${r.id}: ${r.expected} != ${r.observed}'),
          isEmpty,
        );
      } catch (error) {
        if (stage != 'done') await writeEvidence('error', error);
        rethrow;
      }
    },
    timeout: const Timeout(Duration(minutes: 12)),
    skip: enabled ? false : 'Set SYMPLY_GATE_API_BASE to the isolated stand.',
  );
}
