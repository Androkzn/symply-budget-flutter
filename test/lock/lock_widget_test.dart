// AC-LOCK-01 widget checks: the normal app composition (SymplyBudgetApp)
// with a real encrypted vault and a scripted OS prompt.
import '../support/email_sign_in.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:symply_budget_flutter/auth/auth.dart';
import 'package:symply_budget_flutter/budget_ui/budget_home.dart';
import 'package:symply_budget_flutter/lock/biometric_lock.dart';
import 'package:symply_budget_flutter/lock/lock_pages.dart';
import 'package:symply_budget_flutter/main.dart';
import 'package:symply_budget_flutter/vault/vault_access.dart';

import '../vault/access_test.dart' show backend;

import '../support/shell_nav.dart';
import 'biometric_lock_test.dart' show LockFixture;

Future<AuthController> _pump(
  WidgetTester tester,
  LockFixture f,
  VaultAccessController access,
) async {
  final auth = AuthController(sessionStore: MemorySessionStore());
  addTearDown(auth.dispose);
  await tester.pumpWidget(
    SymplyBudgetApp(
      controller: auth,
      localAccess: access,
      backend: backend,
      lock: f.lock,
    ),
  );
  await tester.pumpAndSettle();
  return auth;
}

Future<VaultAccessController> _signedOutWithQuickSignIn(LockFixture f) async {
  final access = await f.budget();
  await f.lock.markPrompted(f.scope);
  await f.lock.enable(f.scope);
  await access.signInForRecovery();
  access.dispose();
  f.auth.reasons.clear();
  return f.coldStart();
}

void main() {
  testWidgets('cold start behind quick sign-in: explicit button, success '
      'opens the budget', (tester) async {
    final f = await LockFixture.create();
    final access = await _signedOutWithQuickSignIn(f);
    addTearDown(access.dispose);
    await _pump(tester, f, access);
    expect(find.byType(QuickSignInPage), findsOneWidget);
    expect(find.byType(BudgetHome), findsNothing);
    expect(f.auth.reasons, isEmpty); // Never auto-triggered.
    expect(find.text('Sign in with Fingerprint'), findsOneWidget);
    await tester.tap(find.byKey(const Key('auth-biometric-login')));
    await tester.pumpAndSettle();
    await tester.pumpAndSettle();
    expect(find.byType(BudgetHome), findsOneWidget);
  });

  testWidgets('failed prompt: RN message, still locked, retry allowed', (
    tester,
  ) async {
    final f = await LockFixture.create();
    final access = await _signedOutWithQuickSignIn(f);
    addTearDown(access.dispose);
    await _pump(tester, f, access);
    f.auth.outcomes.add(BiometricOutcome.failed);
    await tester.tap(find.byKey(const Key('auth-biometric-login')));
    await tester.pumpAndSettle();
    expect(find.text(biometricFailureMessage), findsOneWidget);
    expect(find.byType(QuickSignInPage), findsOneWidget);
    final button = tester.widget<ButtonStyleButton>(
      find.byKey(const Key('auth-biometric-login')),
    );
    expect(button.onPressed, isNotNull);
  });

  testWidgets('no enrolled biometrics: no biometric button; password route '
      'reaches the sign-in form', (tester) async {
    final f = await LockFixture.create();
    final access = await _signedOutWithQuickSignIn(f);
    addTearDown(access.dispose);
    f.auth.available = false;
    await _pump(tester, f, access);
    expect(find.byKey(const Key('auth-biometric-login')), findsNothing);
    await tester.tap(find.byKey(const Key('quick-sign-in-password')));
    await tester.pumpAndSettle();
    expect(access.phase, VaultAccessPhase.online);
    expect(emailSignInButton, findsOneWidget);
    await openEmailSignIn(tester);
    expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);
  });

  testWidgets('enrollment offer after the budget opens: Not Now spends it', (
    tester,
  ) async {
    final f = await LockFixture.create();
    final access = await f.budget();
    addTearDown(access.dispose);
    await _pump(tester, f, access);
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pumpAndSettle();
    expect(find.text('Enable Fingerprint?'), findsOneWidget);
    await tester.tap(find.byKey(const Key('auth-biometric-skip')));
    await tester.pumpAndSettle();
    expect(find.text('Enable Fingerprint?'), findsNothing);
    expect(await f.lock.shouldOffer(f.scope), isFalse);
    expect(f.auth.reasons, isEmpty);
  });

  testWidgets('enrollment offer: Enable prompts and turns quick sign-in on', (
    tester,
  ) async {
    final f = await LockFixture.create();
    final access = await f.budget();
    addTearDown(access.dispose);
    await _pump(tester, f, access);
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('auth-biometric-enable')));
    await tester.pumpAndSettle();
    expect(f.auth.reasons, ['Enable biometric login']);
    expect(find.text('Enable Fingerprint?'), findsNothing);
    expect(await f.lock.isEnrolled(f.scope), isTrue);
  });

  testWidgets('settings toggle: failure alert keeps it off, success turns it '
      'on, then sign-out shows quick sign-in', (tester) async {
    final f = await LockFixture.create();
    final access = await f.budget();
    await f.lock.markPrompted(f.scope);
    addTearDown(access.dispose);
    await _pump(tester, f, access);
    await openMoreRow(tester, 'settings-row-biometric');
    expect(find.text('Enable for faster login'), findsOneWidget);
    f.auth.outcomes.add(BiometricOutcome.cancelled);
    await tester.tap(find.byKey(const Key('settings-toggle-biometric')));
    await tester.pumpAndSettle();
    expect(find.text('Failed'), findsOneWidget);
    expect(
      find.text('Could not enable Fingerprint. Please try again.'),
      findsOneWidget,
    );
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(find.text('Enable for faster login'), findsOneWidget);
    await tester.tap(find.byKey(const Key('settings-toggle-biometric')));
    await tester.pumpAndSettle();
    expect(find.text('Enabled for quick sign in'), findsOneWidget);
    await signOutViaMore(tester);
    expect(find.byType(QuickSignInPage), findsOneWidget);
    expect(f.revocations, 1);
  });

  testWidgets('settings row hidden without enrolled biometrics', (
    tester,
  ) async {
    final f = await LockFixture.create();
    final access = await f.budget();
    addTearDown(access.dispose);
    f.auth.available = false;
    await _pump(tester, f, access);
    await tester.tap(tabFinder('More'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('settings-row-biometric')), findsNothing);
    expect(find.byKey(const Key('settings-toggle-biometric')), findsNothing);
  });
}
