// AC-UI-01 critical flow: sign in, the local vault and the lock screen.
import '../support/email_sign_in.dart';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:symply_budget_flutter/auth/auth.dart';
import 'package:symply_budget_flutter/budget_ui/budget_home.dart';
import 'package:symply_budget_flutter/main.dart';
import 'package:symply_budget_flutter/vault/vault_access.dart';

import '../auth_test.dart' show FixtureTransport, controllerFor;
import '../lock/biometric_lock_test.dart' show LockFixture;
import '../vault/access_test.dart' show backend;
import '../vault/device_flow_widget_test.dart' show prepare;
import 'quality_harness.dart';

Future<FixtureTransport> _signIn(
  WidgetTester tester, {
  bool fail = false,
  bool openForm = true,
}) async {
  final api = FixtureTransport();
  final auth = controllerFor(api, MemorySessionStore());
  addTearDown(auth.dispose);
  await tester.pumpWidget(SymplyBudgetApp(controller: auth));
  await tester.pumpAndSettle();
  if (openForm) await openEmailSignIn(tester);
  if (fail) {
    await tester.enterText(find.byType(TextField).first, 'member@example.com');
    await tester.enterText(find.byType(TextField).last, 'fixture-password');
    await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
    await tester.pump();
    api.login.completeError(const AuthFailure(AuthFailureKind.unavailable));
    await tester.pumpAndSettle();
  }
  return api;
}

Future<VaultAccessController> _vault(WidgetTester tester) async {
  final (access, _, _) = await prepare();
  final auth = AuthController(sessionStore: MemorySessionStore());
  addTearDown(access.dispose);
  addTearDown(auth.dispose);
  await tester.pumpWidget(
    SymplyBudgetApp(controller: auth, localAccess: access, backend: backend),
  );
  await tester.pumpAndSettle();
  return access;
}

/// Signed out with biometric quick sign-in enrolled; [gone] also drops the
/// stored budget so the vault reports it needs attention.
Future<void> _lock(WidgetTester tester, {bool gone = false}) async {
  final f = await LockFixture.create();
  final first = await f.budget();
  await f.lock.markPrompted(f.scope);
  await f.lock.enable(f.scope);
  await first.signInForRecovery();
  first.dispose();
  if (gone) {
    f.io.snapshots.data.clear();
    f.io.secure.data.clear();
  }
  final access = await f.coldStart();
  addTearDown(access.dispose);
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
}

void main() {
  testWidgets('sign in: phone/tablet, light/dark', (tester) async {
    await auditScreen(tester, 'sign-in', (t) => _signIn(t, openForm: false));
  });

  testWidgets('sign in email form: phone/tablet, light/dark', (tester) async {
    await auditScreen(tester, 'sign-in-email', (t) => _signIn(t));
  });

  testWidgets('sign in offline: the failure is shown, not a blank form', (
    tester,
  ) async {
    await auditScreen(tester, 'sign-in-offline', (t) async {
      await _signIn(t, fail: true);
      await expectMessage(t, 'service is unavailable');
    });
  });

  testWidgets('sign in: keyboard reaches Sign in and Enter submits', (
    tester,
  ) async {
    applySurface(tester, phoneLight);
    final api = await _signIn(tester);
    await tester.enterText(find.byType(TextField).first, 'member@example.com');
    await tester.enterText(find.byType(TextField).last, 'fixture-password');
    await expectKeyboardActivation(
      tester,
      find.widgetWithText(FilledButton, 'Sign in'),
      key: LogicalKeyboardKey.enter,
      activated: () => api.attempts == 1,
    );
  });

  testWidgets('vault setup: phone/tablet, light/dark', (tester) async {
    await auditScreen(tester, 'vault-setup', (t) => _vault(t));
  });

  testWidgets('vault setup: keyboard reaches Create budget, Space opens it', (
    tester,
  ) async {
    applySurface(tester, tabletDark);
    await _vault(tester);
    await expectKeyboardActivation(
      tester,
      find.widgetWithText(FilledButton, 'Create budget'),
      key: LogicalKeyboardKey.space,
      activated: () async {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        return find.byType(BudgetHome).evaluate().isNotEmpty;
      },
    );
  });

  testWidgets('lock screen: phone/tablet, light/dark', (tester) async {
    await auditScreen(tester, 'quick-sign-in', (t) => _lock(t));
  });

  testWidgets('lock screen: keyboard reaches the biometric button', (
    tester,
  ) async {
    applySurface(tester, phoneDark);
    await _lock(tester);
    await expectKeyboardActivation(
      tester,
      find.byKey(const Key('auth-biometric-login')),
      key: LogicalKeyboardKey.enter,
      activated: () async {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        return find.byType(BudgetHome).evaluate().isNotEmpty;
      },
    );
  });

  testWidgets('vault unavailable: a recovery message, not a blank screen', (
    tester,
  ) async {
    await auditScreen(tester, 'vault-failed', (t) async {
      await _lock(t, gone: true);
      await expectMessage(t, 'needs attention');
    });
  });
}
