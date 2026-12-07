import 'package:flutter_test/flutter_test.dart';

import '../support/email_sign_in.dart';

import 'package:material_ui/material_ui.dart';
import 'package:symply_budget_flutter/auth/auth.dart';
import 'package:symply_budget_flutter/budget_ui/budget_home.dart';
import 'package:symply_budget_flutter/budget_ui/mortgage_page.dart';
import 'package:symply_budget_flutter/main.dart';
import 'package:symply_budget_flutter/vault/encrypted_vault.dart';
import 'package:symply_budget_flutter/vault/vault_access.dart';

import '../vault/access_test.dart' show Accounts, backend, member, device;

import '../support/shell_nav.dart';
import '../vault/encrypted_vault_test.dart' show Fixture;

void main() {
  testWidgets(
    'mortgage route opens from budget and lock disposes private form',
    (tester) async {
      final io = Fixture();
      late VaultAccessController access;
      final auth = AuthController(sessionStore: MemorySessionStore());
      final vault = await EncryptedVault.forTesting(
        backend: backend,
        userId: member,
        secureStore: io.secure,
        snapshotStore: io.snapshots,
        iterations: 2,
      );
      access = VaultAccessController(
        accounts: Accounts(),
        open: (_) async => vault,
      );
      await access.prepare(backend: backend, userId: member, deviceId: device);
      await access.createDevice('Synthetic budget', 'CAD');
      addTearDown(auth.dispose);
      addTearDown(access.dispose);
      await tester.pumpWidget(
        SymplyBudgetApp(
          controller: auth,
          localAccess: access,
          backend: backend,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(BudgetHome), findsOneWidget);
      await goTo(tester, 'Mortgage');
      expect(find.byType(MortgagePage), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('mortgage-principal')),
        '500000',
      );
      await tester.tap(find.byTooltip('Sign out'));
      await tester.pumpAndSettle();
      expect(emailSignInButton, findsOneWidget);
      expect(find.byType(MortgagePage), findsNothing);
      expect(find.byKey(const ValueKey('mortgage-principal')), findsNothing);
      await access.prepare(backend: backend, userId: member, deviceId: device);
      await tester.pumpAndSettle();
      expect(find.byType(BudgetHome), findsOneWidget);
      expect(find.byType(MortgagePage), findsNothing);
      await goTo(tester, 'Mortgage');
      expect(
        tester
            .widget<TextFormField>(
              find.byKey(const ValueKey('mortgage-principal')),
            )
            .controller!
            .text,
        isEmpty,
      );
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(BudgetHome), findsOneWidget);
    },
  );
}
