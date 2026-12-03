// SB-AUTH-1 / SB-AUTH-3: physical iOS registration UI -> enrolled setup -> logout.
// Uses normal app.main and real HTTPS calls; no mocked transport or API fixture
// registration. Run against an isolated Spring backend with a fresh gate ID.
//
// flutter build ios --profile --target integration_test/ios_registration_test.dart \
//   --dart-define=SYMPLY_AUTH_API_BASE_URL="$symply_https_endpoint" \
//   --dart-define=SYMPLY_IOS_GATE_ID="$symply_gate"
// After CoreDevice install/launch, copy from the appDataContainer:
// Documents/symply-ios-register-<gate-id>.json
// Accept only PASS + assertions-complete + the launched CoreDevice PID.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:symply_budget_flutter/auth/native_device_identity.dart';
import 'package:symply_budget_flutter/auth/session_store.dart';
import 'package:symply_budget_flutter/auth/spring_auth_api.dart';
import 'package:symply_budget_flutter/main.dart' as app;

const _runId = String.fromEnvironment('SYMPLY_IOS_GATE_ID');
const _configuredEndpoint = String.fromEnvironment('SYMPLY_AUTH_API_BASE_URL');
final _validRunId = RegExp(r'^[a-z0-9-]{6,24}$').hasMatch(_runId);
String _stage = 'configuration';
bool _reportEnabled = false;
final _checks = <String, bool>{
  'physicalSecureEnclave': false,
  'registrationUi': false,
  'secureSession': false,
  'serverDeviceKeys': false,
  'signedOut': false,
  'meUnauthorized': false,
};

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  unawaited(
    binding.allTestsPassed.future.then((passed) {
      _report(passed && _stage == 'assertions-complete' ? 'PASS' : 'FAIL');
    }),
  );

  testWidgets('physical iOS registers through UI against live Spring Boot', (
    tester,
  ) async {
    try {
      _require(Platform.isIOS && _validRunId);
      // Never replace an earlier run's evidence. A reused server account also
      // fails this gate rather than falling back to sign-in or re-registering.
      _require(!_resultFile.existsSync());
      _reportEnabled = true;
      _reach('configuration');
      final endpoint = Uri.parse(_configuredEndpoint);
      _require(endpoint.scheme == 'https' && endpoint.host.isNotEmpty);
      final client = http.Client();
      addTearDown(client.close);
      // Reuse production endpoint validation/normalization, not a second auth
      // runtime. Only app.main creates and owns the authenticating controller.
      final baseUri = SpringAuthApi(baseUri: endpoint, client: client).baseUri;
      final store = SecureSessionStore(apiBaseUri: baseUri);
      const identity = NativeDeviceIdentity();
      final email = 'ios-register-$_runId@example.test';
      final password = 'Gate-Only88!$_runId-7nLpQ';
      const name = 'iOS registration acceptance';

      _reach('physical-secure-enclave');
      _require(await identity.isSupported());
      _checks['physicalSecureEnclave'] = true;
      _reach('empty-secure-session');
      // Do not clear or borrow another account's session to make this pass.
      _require(await store.read() == null);
      tester.testTextInput.register();
      addTearDown(tester.testTextInput.unregister);

      _reach('app-entry');
      await app.main();
      await _waitFor(tester, find.widgetWithText(FilledButton, 'Sign in'));
      _reach('open-registration');
      await _tap(tester, find.widgetWithText(TextButton, 'Create Account'));
      await _waitFor(tester, _field('Full Name'));
      _reach('four-labeled-fields');
      _require(find.byType(TextField).evaluate().length == 4);
      for (final entry in {
        'Full Name': name,
        'Email': email,
        'Password': password,
        'Confirm Password': password,
      }.entries) {
        final field = _field(entry.key);
        _require(field.evaluate().length == 1);
        await tester.ensureVisible(field);
        await tester.enterText(field, entry.value);
      }
      for (final label in ['Password', 'Confirm Password']) {
        _require(tester.widget<TextField>(_field(label)).obscureText);
      }
      _reach('registration-submit');
      // Exactly one submission; no direct /register, retry, or login fallback.
      await _tap(tester, find.widgetWithText(FilledButton, 'Create Account'));
      await _waitFor(tester, find.text('Welcome to Symply Budget'));
      _checks['registrationUi'] = true;

      _reach('secure-session');
      final stored = await store.read();
      _require(stored != null);
      final session = stored!.session;
      // Boolean checks prevent matchers from printing any session/token data.
      _require(session.user.email == email);
      _require(session.user.displayName == name);
      _require(session.user.id.isNotEmpty && session.deviceId.isNotEmpty);
      _require(
        session.accessToken.isNotEmpty && session.refreshToken.isNotEmpty,
      );
      _require(session.expiresAt.isAfter(DateTime.now().toUtc()));
      _checks['secureSession'] = true;

      _reach('server-device-directory');
      final pair = await identity.forAccount(baseUri, email);
      final devicesResponse = await _get(
        client,
        baseUri,
        'devices',
        session.accessToken,
      );
      _require(devicesResponse.statusCode == 200);
      final devices = jsonDecode(utf8.decode(devicesResponse.bodyBytes));
      _require(devices is List && devices.length == 1);
      final device = (devices as List).single;
      _require(device is Map<String, dynamic>);
      final record = device as Map<String, dynamic>;
      _require(record['id'] == session.deviceId);
      _require(record['name'] == pair.name);
      _require(record['agreementPublicKey'] == pair.agreementPublicKey);
      _require(record['signingPublicKey'] == pair.signingPublicKey);
      _require(record['current'] == true && record['revokedAt'] == null);
      _checks['serverDeviceKeys'] = true;

      _reach('authenticated-me');
      final me = await _get(client, baseUri, 'me', session.accessToken);
      _require(me.statusCode == 200);
      final account = jsonDecode(utf8.decode(me.bodyBytes));
      _require(
        account is Map<String, dynamic> &&
            account['id'] == session.user.id &&
            account['email'] == email,
      );

      _reach('sign-out');
      await _tap(tester, find.widgetWithText(OutlinedButton, 'Sign out'));
      await _waitFor(tester, find.widgetWithText(FilledButton, 'Sign in'));
      _require(await store.read() == null);
      _checks['signedOut'] = true;
      _reach('server-session-revocation');
      // Local sign-out becomes visible before best-effort server revocation
      // finishes, so allow that real request to complete before checking 401.
      for (var attempt = 0; attempt < 20; attempt++) {
        final response = await _get(client, baseUri, 'me', session.accessToken);
        if (response.statusCode == 401) {
          _checks['meUnauthorized'] = true;
          break;
        }
        _require(response.statusCode == 200);
        await tester.pump(const Duration(milliseconds: 250));
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
      _require(_checks.values.every((passed) => passed));
      _reach('assertions-complete');
    } catch (_) {
      // Never attach caught exceptions, response bodies, URLs, widget values,
      // or session objects: upstream failures may carry account credentials.
      _report('FAIL');
      fail('Live iOS registration gate failed at $_stage.');
    }
  });
}

Finder _field(String label) => find.byWidgetPredicate(
  (widget) => widget is TextField && widget.decoration?.labelText == label,
  description: 'registration field labeled $label',
);

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  _require(finder.hitTestable().evaluate().length == 1);
  await tester.tap(finder);
}

Future<void> _waitFor(WidgetTester tester, Finder finder) async {
  for (var attempt = 0; attempt < 120; attempt++) {
    await tester.pump(const Duration(milliseconds: 250));
    if (finder.evaluate().length == 1) return;
    // Real HTTPS/native work must progress even without a debugger attached.
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  _require(false);
}

Future<http.Response> _get(
  http.Client client,
  Uri baseUri,
  String path,
  String token,
) => (() async {
  final request = http.Request(
    'GET',
    baseUri.replace(path: '${baseUri.path}/$path'),
  )..followRedirects = false;
  request.headers['accept'] = 'application/json';
  request.headers['authorization'] = 'Bearer $token';
  return http.Response.fromStream(await client.send(request));
})().timeout(const Duration(seconds: 10));

void _require(bool condition) {
  if (!condition) throw StateError('Gate check failed.');
}

File get _resultFile => File(
  '${Directory.systemTemp.parent.path}/Documents/symply-ios-register-$_runId.json',
);

void _reach(String stage) {
  _stage = stage;
  _report('RUNNING');
}

void _report(String verdict) {
  if (!Platform.isIOS || !_validRunId || !_reportEnabled) return;
  final result = _resultFile;
  result.parent.createSync(recursive: true);
  File('${result.path}.tmp')
    ..writeAsStringSync(
      jsonEncode({
        'runId': _runId,
        'pid': pid,
        'status': verdict,
        'verdict': verdict,
        'stage': _stage,
        'api': 'live-spring-boot',
        'checks': _checks,
        'updatedAt': DateTime.now().toUtc().toIso8601String(),
      }),
      flush: true,
    )
    ..renameSync(result.path);
}
