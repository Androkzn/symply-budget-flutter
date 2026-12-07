// SB-QUALITY-1 / AC-UI-01 component subset; SB-AUTH-1 / AC-AUTH-01 journey subset.
// RN code e112797; local audit2026-12-02 (not committed at that revision).
// Product baseline SHA256: 3eb6f46b5a51f82ac786f5613c98f24b9496b9d24b36f078a0aaccca369c154c.
// Wire/password policy: Ionic a6a83fb contract, not RN's older Worker contract.
import 'support/email_sign_in.dart';

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:symply_budget_flutter/auth/auth.dart';
import 'package:symply_budget_flutter/auth/auth_page.dart';
import 'package:symply_budget_flutter/main.dart';
import 'package:symply_budget_flutter/auth/spring_auth_api.dart';

import 'auth_test.dart' show device, session, user;
import 'registration_wire_test.dart' show account;
import 'registration_test.dart' show RegistrationApi, makeController, password;

Future<void> openRegistration(
  WidgetTester tester,
  AuthController controller,
) async {
  await tester.pumpWidget(SymplyBudgetApp(controller: controller));
  await tester.pumpAndSettle();
  await tester.ensureVisible(find.byKey(const Key('auth-go-register')));
  await tester.tap(find.byKey(const Key('auth-go-register')));
  await tester.pumpAndSettle();
}

Future<void> fill(WidgetTester tester) async {
  final fields = find.byType(TextField);
  await tester.enterText(fields.at(0), 'Fixture');
  await tester.enterText(fields.at(1), user.email);
  await tester.enterText(fields.at(2), password);
  await tester.enterText(fields.at(3), password);
}

Future<void> submit(WidgetTester tester) async {
  final button = find.widgetWithText(FilledButton, 'Create Account');
  await tester.ensureVisible(button);
  await tester.tap(button);
  await tester.pump();
}

void main() {
  for (final unknown in [false, true]) {
    testWidgets(
      'HTTP-to-setup recovery after ${unknown ? 'unknown registration' : 'created then failed login'} never re-registers',
      (tester) async {
        final paths = <String>[];
        var loginCalls = 0;
        final client = MockClient((request) async {
          paths.add(request.url.path);
          expect(request.headers['authorization'], isNull);
          if (request.url.path.endsWith('/register')) {
            expect(jsonDecode(request.body), {
              'displayName': 'Fixture',
              'email': user.email,
              'password': password,
            });
            return http.Response.bytes(
              utf8.encode(
                jsonEncode(unknown ? {} : {...account, 'email': user.email}),
              ),
              201,
            );
          }
          loginCalls++;
          expect(request.url.path, '/v1/auth/login');
          expect(jsonDecode(request.body), {
            'email': user.email,
            'password': password,
            'device': {
              'name': device.name,
              'agreementPublicKey': device.agreementPublicKey,
              'signingPublicKey': device.signingPublicKey,
            },
          });
          if (!unknown && loginCalls == 1) return http.Response('{}', 503);
          // JSON wire fixtures must use UTF-8; Response(String) defaults to Latin-1.
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'accessToken': 'fixture.access',
                'refreshToken': 'fixture-refresh',
                'expiresIn': 300,
                'deviceId': 'enrolled-device',
                'user': {...account, 'email': user.email},
              }),
            ),
            200,
          );
        });
        addTearDown(client.close);
        final store = MemorySessionStore();
        final c = AuthController(
          sessionStore: store,
          transport: SpringAuthApi(
            baseUri: Uri.parse('https://example.test'),
            client: client,
          ),
          deviceRegistration: (_) async => device,
        );
        addTearDown(c.dispose);
        await openRegistration(tester, c);
        await fill(tester);
        await submit(tester);
        await tester.pumpAndSettle();
        expect(find.byType(TextField), findsNWidgets(2));
        expect(find.text('Create Account'), findsNothing);
        await tester.enterText(find.byType(TextField).last, password);
        await tester.ensureVisible(find.text('Sign in'));
        await tester.tap(find.text('Sign in'));
        await tester.pumpAndSettle();
        expect(find.text('Welcome to Symply Budget'), findsOneWidget);
        expect(c.deviceId, 'enrolled-device');
        expect(store.session?.session.deviceId, 'enrolled-device');
        expect(paths, [
          '/v1/auth/register',
          if (!unknown) '/v1/auth/login',
          '/v1/auth/login',
        ]);
      },
    );
  }

  testWidgets(
    'four fields, validation, secure visibility toggles and back to login',
    (tester) async {
      final api = RegistrationApi();
      final c = makeController(api);
      addTearDown(c.dispose);
      await openRegistration(tester, c);
      expect(find.byType(TextField), findsNWidgets(4));
      expect(find.text('Join Symply Budget today'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField).at(2)).obscureText,
        isTrue,
      );
      await tester.ensureVisible(find.byTooltip('Show password'));
      await tester.tap(find.byTooltip('Show password'));
      await tester.pump();
      expect(
        tester.widget<TextField>(find.byType(TextField).at(2)).obscureText,
        isFalse,
      );
      expect(
        tester.widget<TextField>(find.byType(TextField).at(3)).obscureText,
        isTrue,
      );
      await submit(tester);
      expect(find.text('Please fill in all fields'), findsOneWidget);
      expect(api.registrations, 0);
      await tester.ensureVisible(find.text('Back to Sign In'));
      await tester.tap(find.text('Back to Sign In'));
      await tester.pumpAndSettle();
      expect(find.byType(AuthPage), findsOneWidget);
      expect(emailSignInButton, findsOneWidget);
      await openEmailSignIn(tester);
      expect(find.byType(TextField), findsNWidgets(2));
    },
  );

  testWidgets(
    'busy form blocks repeat and back, success reaches existing setup',
    (tester) async {
      final api = RegistrationApi();
      final c = makeController(api);
      addTearDown(c.dispose);
      await openRegistration(tester, c);
      await fill(tester);
      await submit(tester);
      expect(api.registrations, 1);
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Creating account…'),
            )
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<TextButton>(
              find.widgetWithText(TextButton, 'Back to Sign In'),
            )
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, 'Sign In'))
            .onPressed,
        isNull,
      );
      for (final field in tester.widgetList<TextField>(
        find.byType(TextField),
      )) {
        expect(field.enabled, isFalse);
      }
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(find.text('Creating account…'), findsOneWidget);
      api.created.complete(user);
      await tester.pump();
      expect(find.byType(TextField), findsNWidgets(2));
      expect(find.text('Signing in…'), findsOneWidget);
      api.login.complete(session());
      await tester.pumpAndSettle();
      expect(find.text('Welcome to Symply Budget'), findsOneWidget);
      expect(api.registrations, 1);
      expect(api.attempts, 1);
    },
  );

  for (final unknown in [false, true]) {
    testWidgets(
      '${unknown ? 'unknown registration' : 'created account login failure'} recovers via Sign In only',
      (tester) async {
        final api = RegistrationApi();
        final c = makeController(api);
        addTearDown(c.dispose);
        await openRegistration(tester, c);
        await fill(tester);
        await submit(tester);
        if (unknown) {
          api.created.completeError(
            const RegistrationFailure(RegistrationFailureKind.unknown),
          );
        } else {
          api.created.complete(user);
          await tester.pump();
          api.login.completeError(
            const AuthFailure(AuthFailureKind.unavailable),
          );
        }
        await tester.pumpAndSettle();
        expect(find.byType(TextField), findsNWidgets(2));
        expect(find.text('Create Account'), findsNothing);
        expect(find.text('Sign in'), findsOneWidget);
        expect(
          tester
              .widget<TextField>(find.byType(TextField).first)
              .controller!
              .text,
          user.email,
        );
        expect(
          tester
              .widget<TextField>(find.byType(TextField).last)
              .controller!
              .text,
          isEmpty,
        );
        expect(find.text(c.registrationNotice!), findsOneWidget);
        expect(api.registrations, 1);
        expect(c.canSignIn, isTrue);
      },
    );
  }

  for (final size in [const Size(320, 568), const Size(1024, 768)]) {
    testWidgets(
      'registration scrolls without overflow at $size in dark theme and large text',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final c = makeController(RegistrationApi());
        addTearDown(c.dispose);
        await c.restore();
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(),
            home: MediaQuery(
              data: MediaQueryData(
                size: size,
                textScaler: const TextScaler.linear(1.5),
                viewInsets: const EdgeInsets.only(bottom: 160),
              ),
              child: AuthPage(controller: c),
            ),
          ),
        );
        await tester.ensureVisible(find.byKey(const Key('auth-go-register')));
        await tester.tap(find.byKey(const Key('auth-go-register')));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('Sign In'));
        expect(tester.takeException(), isNull);
        expect(find.byType(TextField), findsNWidgets(4));
        final semantics = tester.ensureSemantics();
        expect(find.bySemanticsLabel(RegExp('Full Name')), findsWidgets);
        expect(find.bySemanticsLabel(RegExp('Confirm Password')), findsWidgets);
        semantics.dispose();
      },
    );
  }
}
