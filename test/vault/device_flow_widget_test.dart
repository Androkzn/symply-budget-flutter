import 'package:flutter_test/flutter_test.dart';

import '../support/email_sign_in.dart';

import 'package:material_ui/material_ui.dart';
import 'package:symply_budget_flutter/auth/auth.dart';
import 'package:symply_budget_flutter/budget_ui/budget_home.dart';
import 'package:symply_budget_flutter/main.dart';
import 'package:symply_budget_flutter/vault/encrypted_vault.dart';
import 'package:symply_budget_flutter/vault/vault_access.dart';

import '../auth_test.dart' show FixtureTransport, session;
import 'access_test.dart' show Accounts, backend, member, device;

import '../support/shell_nav.dart';
import 'encrypted_vault_test.dart' show Fixture;

Future<(VaultAccessController, EncryptedVault, Accounts)> prepare() async {
  final io = Fixture();
  final accounts = Accounts();
  final vault = await EncryptedVault.forTesting(
    backend: backend,
    userId: member,
    secureStore: io.secure,
    snapshotStore: io.snapshots,
    iterations: 2,
  );
  final access = VaultAccessController(
    accounts: accounts,
    open: (_) async => vault,
  );
  await access.prepare(backend: backend, userId: member, deviceId: device);
  return (access, vault, accounts);
}

void main() {
  testWidgets(
    'normal budget setup and open require neither app PIN nor mandatory OS prompt',
    (tester) async {
      final (access, _, _) = await prepare();
      final auth = AuthController(sessionStore: MemorySessionStore());
      addTearDown(access.dispose);
      addTearDown(auth.dispose);
      await tester.pumpWidget(
        SymplyBudgetApp(
          controller: auth,
          localAccess: access,
          backend: backend,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Create your budget'), findsOneWidget);
      expect(find.byType(TextField), findsOneWidget);
      expect(find.text('PIN'), findsNothing);
      expect(find.text('Confirm PIN'), findsNothing);
      await tester.tap(find.text('Create budget'));
      await tester.pumpAndSettle();
      expect(find.byType(BudgetHome), findsOneWidget);
      expect(find.byTooltip('Lock budget'), findsNothing);
      expect(
        await showMoreRow(tester, 'settings-row-sign-out'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'existing device-stored budget opens offline without restoring online session',
    (tester) async {
      final (first, vault, accounts) = await prepare();
      await first.createDevice('Offline budget', 'CAD');
      await first.lock();
      final access = VaultAccessController(
        accounts: accounts,
        open: (_) async => vault,
      );
      final api = FixtureTransport();
      final auth = AuthController(
        sessionStore: MemorySessionStore(StoredSession(session(expired: true))),
        transport: api,
      );
      addTearDown(first.dispose);
      addTearDown(access.dispose);
      addTearDown(auth.dispose);
      await access.restore(configuredBackend: backend);
      await tester.pumpWidget(
        SymplyBudgetApp(
          controller: auth,
          localAccess: access,
          backend: backend,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(BudgetHome), findsOneWidget);
      expect(api.refreshes, isEmpty);
      expect(api.attempts, 0);
      expect(find.text('PIN'), findsNothing);
      expect(find.text('Unlock your budget'), findsNothing);
    },
  );

  testWidgets(
    'explicit sign out clears cold online session but preserves budget files',
    (tester) async {
      final (first, vault, accounts) = await prepare();
      await first.createDevice('Retained budget', 'CAD');
      await first.lock();
      final store = MemorySessionStore(StoredSession(session()));
      final api = FixtureTransport();
      final auth = AuthController(sessionStore: store, transport: api);
      final access = VaultAccessController(
        accounts: accounts,
        open: (_) async => vault,
        onReauthenticate: auth.signOut,
      );
      addTearDown(first.dispose);
      addTearDown(access.dispose);
      addTearDown(auth.dispose);
      await access.restore(configuredBackend: backend);
      await tester.pumpWidget(
        SymplyBudgetApp(
          controller: auth,
          localAccess: access,
          backend: backend,
        ),
      );
      await tester.pumpAndSettle();
      await signOutViaMore(tester);
      expect(emailSignInButton, findsOneWidget);
      expect(store.session, isNull);
      expect(accounts.selected, isNull);
      expect(await vault.exists(), isTrue);
      expect(api.revoked, ['fixture-access']);
    },
  );

  testWidgets(
    'a message shown as the account phase changes survives the app rebuild '
    '(AC-DATA-01 erase summary)',
    (tester) async {
      final (first, vault, accounts) = await prepare();
      await first.createDevice('Summary budget', 'CAD');
      await first.lock();
      final auth = AuthController(
        sessionStore: MemorySessionStore(StoredSession(session())),
        transport: FixtureTransport(),
      );
      final access = VaultAccessController(
        accounts: accounts,
        open: (_) async => vault,
        onReauthenticate: auth.signOut,
      );
      addTearDown(first.dispose);
      addTearDown(access.dispose);
      addTearDown(auth.dispose);
      await access.restore(configuredBackend: backend);
      await tester.pumpWidget(
        SymplyBudgetApp(
          controller: auth,
          localAccess: access,
          backend: backend,
        ),
      );
      await tester.pumpAndSettle();
      // DataControlsPage captures the messenger before the phase changes and
      // shows the summary once the wipe returns.
      final messenger = ScaffoldMessenger.of(
        tester.element(find.byType(BudgetHome)),
      );
      await tester.tap(await showMoreRow(tester, 'settings-row-sign-out'));
      await tester.pumpAndSettle();
      await confirmSignOut(tester);
      messenger.showSnackBar(const SnackBar(content: Text('Erased 3 items')));
      await tester.pumpAndSettle();
      expect(emailSignInButton, findsOneWidget);
      expect(find.byType(BudgetHome), findsNothing);
      expect(find.text('Erased 3 items'), findsOneWidget);
    },
  );
}
