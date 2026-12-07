import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// Waits for the sign-in screen and opens its email form. RN e112797
/// LoginScreen.tsx:395-403 keeps the email form behind "Sign in with Email"
/// (`auth-sign-in-email`); journeys sign in by email, so they open it first.
/// Returns once the form's "Sign in" submit button is on screen.
Future<void> openEmailSignIn(
  WidgetTester tester, {
  Duration timeout = const Duration(seconds: 60),
}) async {
  final toggle = find.byKey(const Key('auth-sign-in-email'));
  final submit = find.widgetWithText(FilledButton, 'Sign in');
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (submit.evaluate().isNotEmpty) return;
    if (toggle.evaluate().isNotEmpty) {
      await tester.ensureVisible(toggle.first);
      await tester.tap(toggle.first);
    }
    await tester.pump(const Duration(milliseconds: 100));
  }
  throw StateError('email sign-in form did not appear within $timeout');
}
