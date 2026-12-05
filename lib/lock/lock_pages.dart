import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../vault/vault_access.dart';
import 'biometric_lock.dart';

/// The signed-out screen when quick sign-in is enabled: one explicit
/// biometric button (never auto-triggered, RN LoginScreen.tsx:84-99, 369-391)
/// and the password route.
class QuickSignInPage extends StatefulWidget {
  const QuickSignInPage({required this.access, required this.lock, super.key});
  final VaultAccessController access;
  final BiometricLockController lock;

  @override
  State<QuickSignInPage> createState() => _QuickSignInPageState();
}

class _QuickSignInPageState extends State<QuickSignInPage> {
  @override
  void initState() {
    super.initState();
    // RN useBiometricLogin.ts:52-96: probe availability on mount.
    unawaited(widget.lock.probe());
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: Listenable.merge([widget.access, widget.lock]),
    builder: (context, _) {
      final access = widget.access;
      final lock = widget.lock;
      final working = access.busy || lock.busy;
      return Scaffold(
        appBar: AppBar(title: const Text('Symply Budget')),
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 440),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Welcome back',
                      style: Theme.of(context).textTheme.headlineMedium,
                    ),
                    const SizedBox(height: 8),
                    const Text('Your budget is kept on this device.'),
                    const SizedBox(height: 24),
                    if (access.error case final message?)
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          message,
                          key: const Key('quick-sign-in-error'),
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      ),
                    const SizedBox(height: 12),
                    // RN canBiometricLogin = available && enrolled
                    // (useBiometricLogin.ts:73).
                    if (lock.available)
                      FilledButton.icon(
                        key: const Key('auth-biometric-login'),
                        onPressed: working
                            ? null
                            : () => unawaited(access.unlockWithBiometrics()),
                        icon: Icon(_icon(lock.typeName)),
                        label: Text(
                          working
                              ? 'Authenticating...'
                              : 'Sign in with ${lock.typeName}',
                        ),
                      ),
                    const SizedBox(height: 12),
                    OutlinedButton(
                      key: const Key('quick-sign-in-password'),
                      onPressed: working ? null : access.usePassword,
                      child: const Text('Sign in with email and password'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

/// RN useBiometricQuickSignIn.ts:80-84.
IconData _icon(String typeName) =>
    typeName == 'Face ID' || typeName == 'Face Recognition'
    ? Icons.face_outlined
    : Icons.fingerprint;

/// One-time "Enable biometrics?" offer after the budget opens (RN
/// BiometricEnrollmentGate.tsx, BiometricSetupModal.tsx).
class BiometricEnrollmentGate extends StatefulWidget {
  const BiometricEnrollmentGate({
    required this.lock,
    required this.scope,
    required this.child,
    this.settle = const Duration(milliseconds: 800),
    super.key,
  });
  final BiometricLockController lock;
  final String scope;
  final Widget child;
  final Duration settle;

  @override
  State<BiometricEnrollmentGate> createState() =>
      _BiometricEnrollmentGateState();
}

class _BiometricEnrollmentGateState extends State<BiometricEnrollmentGate> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    unawaited(_check());
  }

  Future<void> _check() async {
    final offer = await widget.lock.shouldOffer(widget.scope);
    if (!offer || !mounted) return;
    // "Let the home screen settle" (BiometricEnrollmentGate.tsx:61-62).
    _timer = Timer(widget.settle, () {
      if (mounted) unawaited(_show());
    });
  }

  Future<void> _show() async {
    final lock = widget.lock;
    await showModalBottomSheet<void>(
      context: context,
      isDismissible: false,
      enableDrag: false,
      isScrollControlled: true,
      builder: (sheet) => AnimatedBuilder(
        animation: lock,
        builder: (sheet, _) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Icon(_icon(lock.typeName), size: 48),
                const SizedBox(height: 12),
                Text(
                  'Enable ${lock.typeName}?',
                  textAlign: TextAlign.center,
                  style: Theme.of(sheet).textTheme.headlineSmall,
                ),
                const SizedBox(height: 8),
                Text(
                  'Use ${lock.typeName} for quick and secure sign in to the app',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                const Text('Your biometrics never leave this device'),
                const SizedBox(height: 24),
                FilledButton(
                  key: const Key('auth-biometric-enable'),
                  onPressed: lock.busy
                      ? null
                      : () async {
                          // Enable or not, the offer is spent
                          // (BiometricSetupModal.tsx:102-128).
                          await lock.enable(widget.scope);
                          await lock.markPrompted(widget.scope);
                          if (sheet.mounted) Navigator.of(sheet).pop();
                        },
                  child: Text(
                    lock.busy ? 'Enabling...' : 'Enable ${lock.typeName}',
                  ),
                ),
                TextButton(
                  key: const Key('auth-biometric-skip'),
                  onPressed: lock.busy
                      ? null
                      : () async {
                          await lock.markPrompted(widget.scope);
                          if (sheet.mounted) Navigator.of(sheet).pop();
                        },
                  child: const Text('Not Now'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// The quick sign-in toggle (RN SettingsScreen.tsx:351-370,
/// ProfileQuickSignInCard.tsx). The row is absent without enrolled
/// biometrics (ProfileQuickSignInCard.tsx:30).
class BiometricSettingsPage extends StatefulWidget {
  const BiometricSettingsPage({
    required this.lock,
    required this.scope,
    super.key,
  });
  final BiometricLockController lock;
  final String scope;

  @override
  State<BiometricSettingsPage> createState() => _BiometricSettingsPageState();
}

class _BiometricSettingsPageState extends State<BiometricSettingsPage> {
  @override
  void initState() {
    super.initState();
    unawaited(widget.lock.probe());
    unawaited(widget.lock.load(widget.scope));
  }

  Future<void> _toggle(bool next) async {
    final lock = widget.lock;
    if (next) {
      final ok = await lock.enable(widget.scope);
      if (!ok && mounted) {
        await showDialog<void>(
          context: context,
          builder: (dialog) => AlertDialog(
            title: const Text('Failed'),
            content: Text(lock.error ?? biometricFailureMessage),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialog).pop(),
                child: const Text('OK'),
              ),
            ],
          ),
        );
      }
    } else {
      await lock.disable();
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Security')),
    body: AnimatedBuilder(
      animation: widget.lock,
      builder: (context, _) {
        final lock = widget.lock;
        return ListView(
          children: [
            if (lock.available)
              SwitchListTile(
                key: const Key('settings-toggle-biometric'),
                secondary: Icon(_icon(lock.typeName)),
                title: Text(lock.typeName),
                subtitle: Text(
                  lock.enabled
                      ? 'Enabled for quick sign in'
                      : 'Enable for faster login',
                ),
                value: lock.enabled,
                onChanged: lock.busy
                    ? null
                    : (next) => unawaited(_toggle(next)),
              ),
          ],
        );
      },
    ),
  );
}
