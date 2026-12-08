import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../theme/sb_theme.dart';
import '../ui_kit/ui_kit.dart';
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

  /// RN BiometricSetupModal.tsx:136-240: a header-less bottom sheet
  /// (backgroundSecondary, grabber 40x5 :278-288) with the brand mark (88,
  /// :160-169), title1 bold "Enable {type}?" (:172-175), the body line in
  /// textSecondary (:178-184), three benefit rows (:187-209: 36 pt success
  /// tinted circle, subheadline), a full-width gradient "Enable {type}"
  /// (:214-222) and a plain "Not Now" in headline textSecondary (:224-234).
  Future<void> _show() async {
    final lock = widget.lock;
    await showSbSheet<void>(
      context: context,
      isDismissible: false,
      enableDrag: false,
      builder: (sheet) => AnimatedBuilder(
        animation: lock,
        builder: (sheet, _) {
          final sb = SbTheme.of(sheet);
          final bottom = MediaQuery.of(sheet).padding.bottom;
          return ColoredBox(
            color: sb.backgroundSecondary,
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(24, 12, 24, 32 + bottom),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 40,
                      height: 5,
                      decoration: BoxDecoration(
                        color: sb.textTertiary,
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8 + 16),
                  const Center(child: SbLogoMark(size: 88)),
                  const SizedBox(height: 24),
                  Text(
                    'Enable ${lock.typeName}?',
                    textAlign: TextAlign.center,
                    style: SbType.title1.style.copyWith(
                      fontWeight: FontWeight.w700,
                      color: sb.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Text(
                      'Use ${lock.typeName} for quick and secure sign in to the app',
                      textAlign: TextAlign.center,
                      style: SbType.body.style.copyWith(
                        color: sb.textSecondary,
                      ),
                    ),
                  ),
                  const SizedBox(height: 28),
                  for (final (icon, text) in const [
                    (Icons.bolt, 'Instant access to your account'),
                    (Icons.verified_user, 'Bank-level security'),
                    (Icons.lock, 'Your biometrics never leave this device'),
                  ]) ...[
                    Row(
                      children: [
                        Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: sb.success.withValues(alpha: 0.08),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(icon, size: 18, color: sb.success),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            text,
                            style: SbType.subheadline.style.copyWith(
                              color: sb.textPrimary,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                  ],
                  const SizedBox(height: 16),
                  FilledButton(
                    key: const Key('auth-biometric-enable'),
                    // GradientButton lg → filled primary (AA, AC-UI-01).
                    style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(56),
                    ),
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
                  const SizedBox(height: 12),
                  TextButton(
                    key: const Key('auth-biometric-skip'),
                    style: TextButton.styleFrom(
                      foregroundColor: sb.textSecondary,
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      textStyle: SbType.headline.style.copyWith(
                        fontWeight: FontWeight.w500,
                      ),
                    ),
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
          );
        },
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

/// The quick sign-in toggle: now an inline row on the More tab
/// ([lib/budget_ui/more_pages.dart] `_BiometricInlineRow`, RN
/// SettingsScreen.tsx:351-370 / ProfileQuickSignInCard.tsx — both draw the
/// `Toggle` inline in the row, not on a drill-in page), so there is no
/// standalone settings page here any more.
