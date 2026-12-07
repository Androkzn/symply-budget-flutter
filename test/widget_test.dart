import 'dart:async';

import 'support/email_sign_in.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:symply_budget_flutter/auth/auth.dart';
import 'package:symply_budget_flutter/main.dart';

import 'auth_test.dart' show FixtureTransport, controllerFor, session, user;

class DeferredStore extends MemorySessionStore {
  final ready = Completer<StoredSession?>();

  @override
  Future<StoredSession?> read() => ready.future;
}

void main() {
  testWidgets(
    'splash holds the auth boundary until session restoration finishes',
    (tester) async {
      final store = DeferredStore();
      final controller = controllerFor(FixtureTransport(), store);
      addTearDown(controller.dispose);
      await tester.pumpWidget(SymplyBudgetApp(controller: controller));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(emailSignInButton, findsNothing);
      store.ready.complete(StoredSession(session()));
      await tester.pumpAndSettle();
      expect(find.text('Welcome to Symply Budget'), findsOneWidget);
      expect(emailSignInButton, findsNothing);
    },
  );

  testWidgets(
    'configured login waits for transport and sign-out returns to the form',
    (tester) async {
      final api = FixtureTransport();
      final controller = controllerFor(api, MemorySessionStore());
      addTearDown(controller.dispose);
      await tester.pumpWidget(SymplyBudgetApp(controller: controller));
      await tester.pumpAndSettle();
      await openEmailSignIn(tester);
      final fields = find.byType(TextField);
      await tester.enterText(fields.first, user.email);
      await tester.enterText(fields.last, 'fixture-password');
      await tester.tap(find.text('Sign in'));
      await tester.pump();
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Signing in…'),
            )
            .onPressed,
        isNull,
      );
      api.login.complete(session());
      await tester.pumpAndSettle();
      expect(find.text('Welcome to Symply Budget'), findsOneWidget);
      await tester.ensureVisible(find.text('Sign out'));
      await tester.tap(find.text('Sign out'));
      await tester.pumpAndSettle();
      expect(emailSignInButton, findsOneWidget);
    },
  );

  testWidgets('an unconfigured build cannot submit credentials', (
    tester,
  ) async {
    final controller = AuthController(sessionStore: MemorySessionStore());
    addTearDown(controller.dispose);
    await tester.pumpWidget(SymplyBudgetApp(controller: controller));
    await tester.pumpAndSettle();
    expect(find.text('Sign-in is unavailable in this build.'), findsOneWidget);
    await openEmailSignIn(tester);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Sign in'))
          .onPressed,
      isNull,
    );
  });
}
