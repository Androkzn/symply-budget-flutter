import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// The sign-in screen's "Sign in with Email" button (RN e112797
/// LoginScreen.tsx:395-403, testID `auth-sign-in-email`).
final emailSignInButton = find.byKey(const Key('auth-sign-in-email'));

/// Opens the email form behind "Sign in with Email" if it is still closed.
Future<void> openEmailSignIn(WidgetTester tester) async {
  if (emailSignInButton.evaluate().isEmpty) return;
  await tester.ensureVisible(emailSignInButton);
  await tester.tap(emailSignInButton);
  await tester.pumpAndSettle();
}
