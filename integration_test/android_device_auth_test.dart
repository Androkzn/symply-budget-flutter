import 'dart:convert';

import 'support/email_sign_in.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:symply_budget_flutter/auth/native_device_identity.dart';
import 'package:symply_budget_flutter/auth/session_store.dart';
import 'package:symply_budget_flutter/auth/spring_auth_api.dart';
import 'package:symply_budget_flutter/main.dart' as app;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Android Keystore device identity survives sign-out and re-login',
    (tester) async {
      const endpoint = String.fromEnvironment('SYMPLY_AUTH_API_BASE_URL');
      const runId = String.fromEnvironment('SYMPLY_ANDROID_GATE_ID');
      const expectExisting = bool.fromEnvironment(
        'SYMPLY_ANDROID_GATE_EXISTING',
      );
      final uri = Uri.parse(endpoint);
      expect(uri.scheme, 'http', reason: 'Use an isolated debug backend.');
      expect(
        uri.host,
        '127.0.0.1',
        reason: 'Use emulator loopback via adb reverse.',
      );
      expect(RegExp(r'^[a-z0-9-]{6,24}$').hasMatch(runId), isTrue);

      final email = 'flutter-gate-$runId@example.test';
      final password = 'Gate-Only88!$runId-7nLpQ';
      final client = http.Client();
      addTearDown(client.close);
      final api = SpringAuthApi(baseUri: uri, client: client);
      final store = SecureSessionStore(apiBaseUri: api.baseUri);
      const identity = NativeDeviceIdentity();
      final debugApi = api.baseUri;
      Uri route(String suffix) =>
          debugApi.replace(path: '${debugApi.path}/$suffix');
      Future<http.Response> get(String path, String token) =>
          client.get(route(path), headers: {'authorization': 'Bearer $token'});

      await store.clear();
      final registration = await client.post(
        route('auth/register'),
        headers: {'content-type': 'application/json'},
        body: jsonEncode({
          'email': email,
          'password': password,
          'displayName': 'Flutter gate fixture',
        }),
      );
      expect(registration.statusCode, expectExisting ? 409 : 201);

      expect(await identity.isSupported(), isTrue);
      final firstPair = await identity.forAccount(debugApi, email);
      final samePair = await identity.forAccount(debugApi, email.toUpperCase());
      final otherPair = await identity.forAccount(debugApi, 'other-$email');
      final otherBackend = await identity.forAccount(
        debugApi.replace(path: '/other/v1'),
        email,
      );
      expect(
        firstPair.agreementPublicKey != firstPair.signingPublicKey,
        isTrue,
      );
      expect(
        firstPair.agreementPublicKey == samePair.agreementPublicKey,
        isTrue,
      );
      expect(firstPair.signingPublicKey == samePair.signingPublicKey, isTrue);
      expect(
        firstPair.agreementPublicKey != otherPair.agreementPublicKey,
        isTrue,
      );
      expect(firstPair.signingPublicKey != otherPair.signingPublicKey, isTrue);
      expect(
        firstPair.agreementPublicKey != otherBackend.agreementPublicKey,
        isTrue,
      );
      expect(
        firstPair.signingPublicKey != otherBackend.signingPublicKey,
        isTrue,
      );
      for (final key in [
        firstPair.agreementPublicKey,
        firstPair.signingPublicKey,
      ]) {
        final bytes = base64Url.decode(base64Url.normalize(key));
        expect(bytes.length, 91);
        expect(bytes[26], 4, reason: 'An uncompressed EC point.');
      }

      Future<void> signIn(String address) async {
        await openEmailSignIn(tester);
        final fields = find.byType(TextField);
        await tester.enterText(fields.first, address);
        await tester.enterText(fields.last, password);
        await tester.tap(find.text('Sign in'));
        await _waitFor(tester, find.text('Welcome to Symply Budget'));
      }

      Future<void> signOut(String token) async {
        final button = find.text('Sign out');
        await tester.ensureVisible(button);
        await tester.tap(button);
        await _waitFor(tester, find.byKey(const Key('auth-sign-in-email')));
        expect(await store.read(), isNull);
        // The app clears local credentials before requesting remote revocation.
        for (var attempt = 0; attempt < 12; attempt++) {
          if ((await get('me', token)).statusCode == 401) return;
          await Future<void>.delayed(const Duration(milliseconds: 250));
        }
        fail('The isolated Spring Boot instance did not revoke the session.');
      }

      await app.main();
      await signIn(email);
      final firstSession = (await store.read())!.session;
      final devices = await get('devices', firstSession.accessToken);
      expect(devices.statusCode, 200);
      final records = jsonDecode(devices.body) as List;
      expect(
        records.length,
        1,
        reason: 'This fixture must re-identify its device.',
      );
      final current = records.single as Map;
      expect(current['id'] == firstSession.deviceId, isTrue);
      expect(
        current['agreementPublicKey'] == firstPair.agreementPublicKey,
        isTrue,
      );
      expect(current['signingPublicKey'] == firstPair.signingPublicKey, isTrue);
      expect(current['current'], isTrue);
      await signOut(firstSession.accessToken);

      await signIn(email.toUpperCase());
      final secondSession = (await store.read())!.session;
      expect(secondSession.deviceId == firstSession.deviceId, isTrue);
      expect(secondSession.accessToken != firstSession.accessToken, isTrue);
      await signOut(secondSession.accessToken);
    },
  );
}

Future<void> _waitFor(WidgetTester tester, Finder finder) async {
  for (var attempt = 0; attempt < 60; attempt++) {
    await tester.pump(const Duration(milliseconds: 250));
    if (finder.evaluate().isNotEmpty) return;
  }
  final error = find.byWidgetPredicate(
    (widget) => widget is Semantics && widget.properties.liveRegion == true,
  );
  fail(
    'Timed out waiting for $finder. Visible auth error: ${error.evaluate().isNotEmpty}.',
  );
}
