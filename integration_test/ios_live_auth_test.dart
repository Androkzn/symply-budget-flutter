import 'dart:async';

import 'support/email_sign_in.dart';

import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:symply_budget_flutter/auth/native_device_identity.dart';
import 'package:symply_budget_flutter/auth/session_store.dart';
import 'package:symply_budget_flutter/auth/spring_auth_api.dart';
import 'package:symply_budget_flutter/main.dart' as app;

const _runId = String.fromEnvironment('SYMPLY_IOS_GATE_ID');
const _restart = bool.fromEnvironment('SYMPLY_IOS_GATE_RESTART');
String _stage = 'startup';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  unawaited(
    binding.allTestsPassed.future.then((passed) {
      _report(passed ? 'PASS' : 'FAIL');
    }),
  );

  testWidgets(
    'physical iOS authenticates and restores against live Spring Boot',
    (tester) async {
      expect(Platform.isIOS, isTrue);
      expect(RegExp(r'^[a-z0-9-]{6,24}$').hasMatch(_runId), isTrue);
      final endpoint = Uri.parse(
        const String.fromEnvironment('SYMPLY_AUTH_API_BASE_URL'),
      );
      expect(endpoint.scheme, 'https');
      expect(endpoint.host, isNotEmpty);
      tester.testTextInput.register();
      addTearDown(tester.testTextInput.unregister);

      final email = 'ios-live-$_runId@example.test';
      final password = 'Gate-Only88!$_runId-7nLpQ';
      final client = http.Client();
      addTearDown(client.close);
      final api = SpringAuthApi(baseUri: endpoint, client: client);
      final store = SecureSessionStore(apiBaseUri: api.baseUri);
      const keychain = FlutterSecureStorage(
        iOptions: IOSOptions(
          accessibility: KeychainAccessibility.unlocked_this_device,
        ),
      );
      const identity = NativeDeviceIdentity();
      Uri route(String path) =>
          api.baseUri.replace(path: '${api.baseUri.path}/$path');
      Future<http.Response> get(String path, String token) => client
          .get(route(path), headers: {'authorization': 'Bearer $token'})
          .timeout(const Duration(seconds: 10));

      _reach('secure-enclave');
      expect(await identity.isSupported(), isTrue);
      final pair = await identity.forAccount(api.baseUri, email);
      final evidenceKey = 'symply.fixture.ios.live.$_runId';
      final pairJson = jsonEncode({
        'agreement': pair.agreementPublicKey,
        'signing': pair.signingPublicKey,
      });

      if (!_restart) {
        expect(await store.read(), isNull);
        expect(await keychain.read(key: evidenceKey), isNull);
        _reach('register');
        final response = await client
            .post(
              route('auth/register'),
              headers: {'content-type': 'application/json'},
              body: jsonEncode({
                'email': email,
                'password': password,
                'displayName': 'iOS live acceptance',
              }),
            )
            .timeout(const Duration(seconds: 10));
        expect(response.statusCode, 201);
      } else {
        _reach('restart-keychain');
        expect(await keychain.read(key: evidenceKey), pairJson);
        expect((await store.read())?.session.user.email, email);
      }

      _reach('app-entry');
      await app.main();
      if (!_restart) await _signIn(tester, email, password);
      await _waitFor(tester, 'Welcome to Symply Budget');
      final session = (await store.read())!.session;
      expect(session.user.email, email);
      _reach('server-device-directory');
      final devices = await get('devices', session.accessToken);
      expect(devices.statusCode, 200);
      final records = jsonDecode(devices.body) as List;
      expect(records.length, 1);
      final device = records.single as Map;
      expect(device['id'], session.deviceId);
      expect(device['agreementPublicKey'], pair.agreementPublicKey);
      expect(device['signingPublicKey'], pair.signingPublicKey);
      expect(device['current'], isTrue);

      if (!_restart) {
        _reach('save-restart-evidence');
        await keychain.write(key: evidenceKey, value: pairJson);
        // Preserve the real session so the next process uses normal startup restore.
      } else {
        Future<void> signOut(String token) async {
          _reach('sign-out');
          await _tap(tester, 'Sign out');
          await _waitFor(tester, 'Sign in with Email');
          expect(await store.read(), isNull);
          for (var attempt = 0; attempt < 12; attempt++) {
            if ((await get('me', token)).statusCode == 401) return;
            await Future<void>.delayed(const Duration(milliseconds: 250));
          }
          fail('Live server did not revoke the signed-out session.');
        }

        await signOut(session.accessToken);
        await _signIn(tester, email.toUpperCase(), password);
        final second = (await store.read())!.session;
        expect(second.deviceId, session.deviceId);
        expect(second.accessToken != session.accessToken, isTrue);
        await signOut(second.accessToken);
        await keychain.delete(key: evidenceKey);
      }
      _reach('assertions-complete');
    },
  );
}

Future<void> _signIn(WidgetTester tester, String email, String password) async {
  _reach('sign-in');
  await openEmailSignIn(tester);
  final fields = find.byType(TextField);
  await tester.enterText(fields.first, email);
  await tester.enterText(fields.last, password);
  await _tap(tester, 'Sign in');
  await _waitFor(tester, 'Welcome to Symply Budget');
}

Future<void> _tap(WidgetTester tester, String text) async {
  final button = find.text(text);
  await tester.ensureVisible(button);
  await tester.pumpAndSettle();
  expect(button.hitTestable(), findsOneWidget);
  await tester.tap(button);
}

Future<void> _waitFor(WidgetTester tester, String text) async {
  for (var attempt = 0; attempt < 80; attempt++) {
    await tester.pump(const Duration(milliseconds: 250));
    if (find.text(text).evaluate().isNotEmpty) return;
  }
  fail('Live iOS gate timed out at $_stage.');
}

void _reach(String stage) {
  _stage = stage;
  _report('RUNNING');
}

void _report(String status) {
  if (!Platform.isIOS || !RegExp(r'^[a-z0-9-]{6,24}$').hasMatch(_runId)) return;
  final phase = _restart ? 'restart' : 'first';
  final documents = Directory('${Directory.systemTemp.parent.path}/Documents')
    ..createSync(recursive: true);
  final path = '${documents.path}/symply-ios-live-$_runId-$phase.json';
  File('$path.tmp')
    ..writeAsStringSync(
      jsonEncode({
        'runId': _runId,
        'phase': phase,
        'pid': pid,
        'status': status,
        'stage': _stage,
        'api': 'live-spring-boot',
      }),
      flush: true,
    )
    ..renameSync(path);
}
