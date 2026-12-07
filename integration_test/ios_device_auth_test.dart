import 'dart:async';

import 'support/email_sign_in.dart';

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:symply_budget_flutter/auth/auth.dart';
import 'package:symply_budget_flutter/auth/native_device_identity.dart';
import 'package:symply_budget_flutter/auth/spring_auth_api.dart';
import 'package:symply_budget_flutter/main.dart';

const _runId = String.fromEnvironment('SYMPLY_IOS_GATE_ID');
const _isRestart = bool.fromEnvironment('SYMPLY_IOS_GATE_RESTART');
final _validRunId = RegExp(r'^[a-z0-9-]{6,24}$').hasMatch(_runId);
String _stage = 'startup';
AuthStatus? _authStatus;
AuthFailureKind? _authFailure;

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // Report the same acceptance result when a signed profile app is launched
  // directly on the device without connecting a Flutter debugger.
  unawaited(
    binding.allTestsPassed.future.then((passed) {
      _reportOutcome(passed ? 'PASS' : 'FAIL');
    }),
  );

  testWidgets(
    'physical iOS keeps device keys and uses Keychain during sign-in',
    (tester) async {
      expect(_validRunId, isTrue);
      // Feed synthetic text through Flutter without opening the device's IME.
      tester.testTextInput.register();
      addTearDown(tester.testTextInput.unregister);
      _reach('key-generation');

      const identity = NativeDeviceIdentity();
      const keychain = FlutterSecureStorage(
        iOptions: IOSOptions(
          accessibility: KeychainAccessibility.unlocked_this_device,
        ),
      );
      expect(
        await identity.isSupported(),
        isTrue,
        reason: 'This gate requires a physical iOS device with Secure Enclave.',
      );

      final email = 'ios-gate-$_runId@example.test';
      final endpoint = Uri.parse('https://$_runId.ios-gate.example.test/v1');
      final first = await identity.forAccount(endpoint, email);
      final canonical = await identity.forAccount(
        endpoint,
        email.toUpperCase(),
      );
      final otherAccount = await identity.forAccount(endpoint, 'other-$email');
      final otherServer = await identity.forAccount(
        endpoint.replace(host: 'other-${endpoint.host}'),
        email,
      );
      _expectCanonical(first.agreementPublicKey);
      _expectCanonical(first.signingPublicKey);
      expect(first.agreementPublicKey != first.signingPublicKey, isTrue);
      expect(_pair(first) == _pair(canonical), isTrue);
      for (final other in [otherAccount, otherServer]) {
        expect(first.agreementPublicKey != other.agreementPublicKey, isTrue);
        expect(first.signingPublicKey != other.signingPublicKey, isTrue);
      }

      // Store public evidence separately from the native provider's sealed keys.
      // The restart run checks the pair recorded by the previous app process.
      final evidenceKey = 'symply.fixture.ios.identity.$_runId';
      final previous = await keychain.read(key: evidenceKey);
      if (_isRestart) {
        expect(previous != null && previous == _pair(first), isTrue);
      } else {
        expect(previous, isNull, reason: 'Use a fresh synthetic gate ID.');
      }

      const password = 'test-only-Password-98!';
      const accessToken = 'ios.fixture.access';
      final loginReceived = Completer<http.Request>();
      final logoutReceived = Completer<http.Request>();
      final client = MockClient((request) async {
        if (request.url.path == '/v1/auth/logout') {
          logoutReceived.complete(request);
          return http.Response('', 204);
        }
        if (request.url.path != '/v1/auth/login') {
          _reach('unexpected-auth-route');
          return http.Response('', 404);
        }
        _reach('login-request');
        loginReceived.complete(request);
        return http.Response(
          jsonEncode({
            'accessToken': accessToken,
            'refreshToken': 'fixture-refresh-token-for-an-ios-device-12345',
            'expiresIn': 600,
            'deviceId': '7c8917b9-2aaa-4883-8a9b-c410758e3d23',
            'user': {
              'id': 'acf9337c-daf4-4ca1-a59d-73d11d91cef3',
              'email': email,
              'displayName': 'iOS gate fixture',
              'createdAt': '2026-01-01T00:00:00Z',
            },
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });
      addTearDown(client.close);
      final api = SpringAuthApi(baseUri: endpoint, client: client);
      final store = SecureSessionStore(
        apiBaseUri: api.baseUri,
        storage: keychain,
      );
      expect(await store.read(), isNull);
      final controller = AuthController(
        sessionStore: store,
        transport: api,
        deviceRegistration: (address) async {
          _reach('sign-in-device-identity');
          final device = await identity.forAccount(api.baseUri, address);
          _reach('sign-in-transport');
          return device;
        },
      );
      addTearDown(controller.dispose);
      controller.addListener(() {
        _authStatus = controller.status;
        _authFailure = controller.failure;
      });

      _reach('login-screen');
      await tester.pumpWidget(SymplyBudgetApp(controller: controller));
      await tester.pumpAndSettle();
      await openEmailSignIn(tester);
      final fields = find.byType(TextField);
      await tester.enterText(fields.first, email);
      await tester.enterText(fields.last, password);
      expect(tester.widget<TextField>(fields.first).controller?.text, email);
      expect(
        tester.widget<TextField>(fields.last).controller?.text == password,
        isTrue,
      );
      _reach('sign-in');
      await _activateButton(tester, 'Sign in');
      await _waitFor(tester, find.text('Welcome to Symply Budget'));
      final login = await loginReceived.future.timeout(
        const Duration(seconds: 10),
      );
      expect(login.method, 'POST');
      final body = jsonDecode(login.body) as Map<String, dynamic>;
      final device = body['device'] as Map<String, dynamic>;
      expect(body['email'], email);
      expect(body['password'] == password, isTrue);
      expect(device['agreementPublicKey'] == first.agreementPublicKey, isTrue);
      expect(device['signingPublicKey'] == first.signingPublicKey, isTrue);
      expect((await store.read())?.session.accessToken == accessToken, isTrue);
      _reach('sign-out');
      await _activateButton(tester, 'Sign out');
      await _waitFor(tester, find.byKey(const Key('auth-sign-in-email')));
      final logout = await logoutReceived.future.timeout(
        const Duration(seconds: 10),
      );
      expect(logout.method, 'POST');
      expect(logout.headers['authorization'], 'Bearer $accessToken');
      expect(await store.read(), isNull);

      if (!_isRestart) {
        await keychain.write(key: evidenceKey, value: _pair(first));
      } else {
        await keychain.delete(key: evidenceKey);
      }
      _reach('assertions-complete');
    },
  );
}

void _reach(String stage) {
  _stage = stage;
  _reportOutcome('RUNNING');
}

void _reportOutcome(String status) {
  debugPrintSynchronously('SYMPLY_IOS_DEVICE_GATE: $status $_stage');
  if (!Platform.isIOS || !_validRunId) return;

  final phase = _isRestart ? 'restart' : 'first';
  final documents = Directory('${Directory.systemTemp.parent.path}/Documents')
    ..createSync(recursive: true);
  final resultPath = '${documents.path}/symply-ios-gate-$_runId-$phase.json';
  File('$resultPath.tmp')
    ..writeAsStringSync(
      jsonEncode({
        'runId': _runId,
        'phase': phase,
        'pid': pid,
        'status': status,
        'stage': _stage,
        'authStatus': _authStatus?.name,
        'authFailure': _authFailure?.name,
      }),
      flush: true,
    )
    ..renameSync(resultPath);
}

Future<void> _activateButton(WidgetTester tester, String label) async {
  final button = find.text(label);
  await tester.ensureVisible(button);
  await tester.pumpAndSettle();
  expect(button.hitTestable(), findsOneWidget);
  await tester.tap(button);
}

String _pair(DeviceRegistration device) =>
    '${device.agreementPublicKey}.${device.signingPublicKey}';

void _expectCanonical(String value) {
  expect(RegExp(r'^[A-Za-z0-9_-]{122}$').hasMatch(value), isTrue);
  final bytes = base64Url.decode(base64Url.normalize(value));
  expect(bytes.length, 91);
  expect(bytes[26], 4, reason: 'The EC point is uncompressed.');
}

Future<void> _waitFor(WidgetTester tester, Finder finder) async {
  for (var attempt = 0; attempt < 60; attempt++) {
    await tester.pump(const Duration(milliseconds: 250));
    if (finder.evaluate().isNotEmpty) return;
  }
  fail('Timed out waiting for $finder.');
}
