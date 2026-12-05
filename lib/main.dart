import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'auth/auth.dart';
import 'auth/auth_bootstrap.dart';
import 'auth/auth_page.dart';
import 'auth/onboarding_page.dart';
import 'budget_ui/budget_home.dart';
import 'households/household_directory_page.dart';
import 'households/household_runtime.dart';
import 'households/households_page.dart';
import 'vault/vault_access.dart';
import 'vault/vault_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  const endpoint = String.fromEnvironment('SYMPLY_AUTH_API_BASE_URL');
  final runtime = await openAuthRuntime(endpoint);
  final localAccess = VaultAccessController(
    onReauthenticate: runtime.controller.signOut,
  );
  await localAccess.restore(configuredBackend: runtime.backend);
  runApp(_RunApp(runtime: runtime, localAccess: localAccess));
}

class _RunApp extends StatefulWidget {
  const _RunApp({required this.runtime, required this.localAccess});
  final AuthRuntime runtime;
  final VaultAccessController localAccess;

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
  );

  @override
  void dispose() {
    _households?.dispose();
    widget.localAccess.dispose();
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
    super.key,
  });

  final AuthController controller;
  final VaultAccessController? localAccess;
  final Uri? backend;
  final AuthenticatedRelay? relay;
  final HouseholdRuntime? households;

  @override
  Widget build(BuildContext context) {
    final local = localAccess;
    if (local == null) return _application();
    return AnimatedBuilder(
      animation: local,
      builder: (context, _) => _application(),
    );
  }

  Widget _application() => MaterialApp(
    // Account changes dispose routes and their plaintext form buffers.
    key: ValueKey(localAccess?.phase),
    title: 'Symply Budget',
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF1F766C)),
      useMaterial3: true,
    ),
    darkTheme: ThemeData(
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xFF1F766C),
        brightness: Brightness.dark,
      ),
      useMaterial3: true,
    ),
    home: switch (localAccess?.phase) {
      VaultAccessPhase.loading => const _SplashPage(),
      VaultAccessPhase.unlocked => BudgetHome(
        controller: localAccess!.budget!,
        exportScope: localAccess!.account!.scope,
        onLock: () => unawaited(localAccess!.signInForRecovery()),
        householdsBuilder: relay == null ? null : _householdsPage,
      ),
      VaultAccessPhase.setup ||
      VaultAccessPhase.locked ||
      VaultAccessPhase.destroyed ||
      VaultAccessPhase.failed => VaultPage(access: localAccess!),
      _ => AuthBoundary(
        controller: controller,
        setupBusy: localAccess?.busy ?? false,
        setupError: localAccess?.error,
        onOpenVault: localAccess == null || backend == null ? null : _openVault,
      ),
    },
  );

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
