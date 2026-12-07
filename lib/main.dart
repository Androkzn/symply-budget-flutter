import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'app_theme.dart';
import 'auth/auth.dart';
import 'auth/auth_bootstrap.dart';
import 'auth/auth_page.dart';
import 'auth/onboarding_page.dart';
import 'backup/backup_composition.dart';
import 'budget_ui/budget_home.dart';
import 'data/data_controls.dart';
import 'data/local_wipe.dart';
import 'demo/demo_app.dart';
import 'demo/demo_seed.dart';
import 'households/household_directory_page.dart';
import 'households/household_runtime.dart';
import 'households/households_page.dart';
import 'lock/biometric_lock.dart';
import 'lock/lock_pages.dart';
import 'observability/observability_bootstrap.dart';
import 'sync/background_entry.dart';
import 'ui_kit/appearance.dart';
import 'vault/vault_access.dart';
import 'vault/vault_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Demo build (AC-DEMO-01): a local guest on a seeded in-memory ledger; no
  // sign-in, observability, sync or backup is started.
  if (budgetDemoLedgerEnabled) return runBudgetDemo();
  await startObservability(
    sentryDsn: const String.fromEnvironment('SYMPLY_SENTRY_DSN'),
    posthogKey: const String.fromEnvironment('SYMPLY_POSTHOG_KEY'),
    posthogHost: const String.fromEnvironment('SYMPLY_POSTHOG_HOST'),
    environment: const String.fromEnvironment(
      'SYMPLY_ENVIRONMENT',
      defaultValue: 'development',
    ),
    version: const String.fromEnvironment(
      'SYMPLY_RELEASE',
      defaultValue: '1.0.0',
    ),
    dist: const String.fromEnvironment('SYMPLY_DIST'),
  );
  const endpoint = String.fromEnvironment('SYMPLY_AUTH_API_BASE_URL');
  final runtime = await openAuthRuntime(endpoint);
  final lock = BiometricLockController(authenticator: LocalAuthAuthenticator());
  final localAccess = VaultAccessController(
    onReauthenticate: runtime.controller.signOut,
    biometric: lock,
  );
  await localAccess.restore(configuredBackend: runtime.backend);
  final appearance = AppearanceController();
  await appearance.load();
  unawaited(registerBackgroundSync());
  runApp(
    _RunApp(
      runtime: runtime,
      localAccess: localAccess,
      lock: lock,
      appearance: appearance,
    ),
  );
}

class _RunApp extends StatefulWidget {
  const _RunApp({
    required this.runtime,
    required this.localAccess,
    required this.lock,
    required this.appearance,
  });
  final AuthRuntime runtime;
  final VaultAccessController localAccess;
  final BiometricLockController lock;
  final AppearanceController appearance;

  @override
  State<_RunApp> createState() => _RunAppState();
}

class _RunAppState extends State<_RunApp> {
  /// Household services and relay sync scheduling; absent without a backend.
  late final HouseholdRuntime? _households =
      widget.runtime.backend == null || widget.runtime.relay == null
      ? null
      : HouseholdRuntime(
          auth: widget.runtime.controller,
          access: widget.localAccess,
          backend: widget.runtime.backend!,
          relay: widget.runtime.relay!,
        );

  @override
  Widget build(BuildContext context) => SymplyBudgetApp(
    controller: widget.runtime.controller,
    localAccess: widget.localAccess,
    backend: widget.runtime.backend,
    relay: widget.runtime.relay,
    households: _households,
    lock: widget.lock,
    appearance: widget.appearance,
  );

  @override
  void dispose() {
    _households?.dispose();
    widget.localAccess.dispose();
    widget.lock.dispose();
    widget.appearance.dispose();
    widget.runtime.dispose();
    super.dispose();
  }
}

class SymplyBudgetApp extends StatelessWidget {
  const SymplyBudgetApp({
    required this.controller,
    this.localAccess,
    this.backend,
    this.relay,
    this.households,
    this.lock,
    this.appearance,
    super.key,
  });

  final AuthController controller;
  final VaultAccessController? localAccess;
  final Uri? backend;
  final AuthenticatedRelay? relay;
  final HouseholdRuntime? households;

  /// Biometric quick sign-in (SB-LOCK-1/2); null disables it.
  final BiometricLockController? lock;

  /// The RN appStore themeMode (light / dark / system); null follows the
  /// system.
  final AppearanceController? appearance;

  @override
  Widget build(BuildContext context) {
    final local = localAccess;
    final listenables = [?local, ?appearance];
    // One messenger for the app's lifetime: a message shown as the account
    // changes (the erase/delete summary) outlives the MaterialApp rebuild.
    return _AppMessenger(
      builder: (messenger) => listenables.isEmpty
          ? _application(messenger)
          : AnimatedBuilder(
              animation: Listenable.merge(listenables),
              builder: (context, _) => _application(messenger),
            ),
    );
  }

  Widget _application(GlobalKey<ScaffoldMessengerState> messenger) =>
      MaterialApp(
        // Account changes dispose routes and their plaintext form buffers.
        key: ValueKey(localAccess?.phase),
        scaffoldMessengerKey: messenger,
        title: 'Symply Budget',
        theme: symplyTheme(Brightness.light),
        darkTheme: symplyTheme(Brightness.dark),
        themeMode: appearance?.themeMode ?? ThemeMode.system,
        home: switch (localAccess?.phase) {
          VaultAccessPhase.loading => const _SplashPage(),
          VaultAccessPhase.unlocked => _home(),
          VaultAccessPhase.quickSignIn when lock != null => QuickSignInPage(
            access: localAccess!,
            lock: lock!,
          ),
          VaultAccessPhase.setup ||
          VaultAccessPhase.locked ||
          VaultAccessPhase.destroyed ||
          VaultAccessPhase.failed ||
          VaultAccessPhase.quickSignIn => VaultPage(access: localAccess!),
          _ => AuthBoundary(
            controller: controller,
            setupBusy: localAccess?.busy ?? false,
            setupError: localAccess?.error,
            onOpenVault: localAccess == null || backend == null
                ? null
                : _openVault,
          ),
        },
      );

  Widget _home() {
    final scope = localAccess!.account!.scope;
    final home = BudgetHome(
      controller: localAccess!.budget!,
      exportScope: scope,
      onLock: () => unawaited(localAccess!.signInForRecovery()),
      householdsBuilder: relay == null ? null : _householdsPage,
      biometricLock: lock,
      biometricScope: scope,
      onBackup: (context) =>
          openBackupPage(context, access: localAccess!, households: households),
      appearance: appearance,
      currentUser: controller.user,
      dataBuilder: (_) => DataControlsPage(
        controls: DataControls(
          auth: controller,
          access: localAccess!,
          wiper: LocalDataWiper.production,
          stopSync: households?.stopSync,
        ),
      ),
    );
    final quick = lock;
    if (quick == null) return home;
    return BiometricEnrollmentGate(lock: quick, scope: scope, child: home);
  }

  Widget _householdsPage(BuildContext context) {
    final service = households?.service();
    Widget directory(BuildContext _) => HouseholdDirectoryPage(
      controller: localAccess!.budget!,
      relay: relay!.forIdentity(
        userId: localAccess!.account!.userId,
        deviceId: localAccess!.budget!.deviceId,
      ),
      onSignOut: () => unawaited(localAccess!.signInForRecovery()),
      service: service,
      onMembersChanged: households?.scheduler.resumed,
    );
    if (service == null) return directory(context);
    return HouseholdsPage(
      service: service,
      onLedgerChanged: households!.ledgerChanged,
      stopSync: households!.stopSync,
      resumeSync: households!.resumeSync,
      membersBuilder: directory,
      onSignOut: () => unawaited(localAccess!.signInForRecovery()),
    );
  }

  void _openVault() {
    final userId = controller.user?.id;
    final deviceId = controller.deviceId;
    if (userId == null || deviceId == null) return;
    unawaited(
      localAccess!.prepare(
        backend: backend!,
        userId: userId,
        deviceId: deviceId,
      ),
    );
  }
}

class AuthBoundary extends StatefulWidget {
  const AuthBoundary({
    required this.controller,
    this.onOpenVault,
    this.setupBusy = false,
    this.setupError,
    super.key,
  });
  final AuthController controller;
  final VoidCallback? onOpenVault;
  final bool setupBusy;
  final String? setupError;

  @override
  State<AuthBoundary> createState() => _AuthBoundaryState();
}

class _AuthBoundaryState extends State<AuthBoundary> {
  @override
  void initState() {
    super.initState();
    widget.controller.restore();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.controller,
    builder: (context, _) => switch (widget.controller.status) {
      AuthStatus.booting || AuthStatus.signingOut => const _SplashPage(),
      AuthStatus.signedIn => OnboardingWelcomePage(
        controller: widget.controller,
        onContinue: widget.onOpenVault,
        busy: widget.setupBusy,
        error: widget.setupError,
      ),
      AuthStatus.recoveryRequired => _SessionRecoveryPage(
        controller: widget.controller,
      ),
      _ => AuthPage(controller: widget.controller),
    },
  );
}

class _SplashPage extends StatelessWidget {
  const _SplashPage();

  @override
  Widget build(BuildContext context) =>
      const Scaffold(body: Center(child: CircularProgressIndicator()));
}

class _SessionRecoveryPage extends StatelessWidget {
  const _SessionRecoveryPage({required this.controller});

  final AuthController controller;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Symply Budget')),
    body: ListView(
      padding: const EdgeInsets.all(24),
      children: [
        const Text('Session needs attention'),
        if (controller.errorMessage case final message?) Text(message),
        FilledButton(
          onPressed: controller.restore,
          child: const Text('Try again'),
        ),
      ],
    ),
  );
}

/// Owns the [ScaffoldMessengerState] key so its state is reparented, not
/// recreated, when the keyed [MaterialApp] is rebuilt for a new phase.
class _AppMessenger extends StatefulWidget {
  const _AppMessenger({required this.builder});
  final Widget Function(GlobalKey<ScaffoldMessengerState> key) builder;

  @override
  State<_AppMessenger> createState() => _AppMessengerState();
}

class _AppMessengerState extends State<_AppMessenger> {
  final _key = GlobalKey<ScaffoldMessengerState>();

  @override
  Widget build(BuildContext context) => widget.builder(_key);
}
