import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';

import '../theme/sb_theme.dart';
import '../ui_kit/ui_kit.dart';

import 'auth.dart';
import 'registration_page.dart';

/// AC-AUTH-02 (Google/Apple OAuth) is blocked on credentials: no OAuth
/// client, consent screen or Apple Developer entitlement exists yet, so
/// tapping either button must not pretend to sign in. RN e112797
/// LoginScreen.tsx renders both buttons and wires them to
/// `expo-apple-authentication` / `expo-auth-session`'s Google flow; this
/// port renders them in the same place (Apple gated to iOS, matching RN's
/// own `Platform.OS === 'ios' && appleAuthAvailable` check) but shows a
/// plain, honest "not available yet" message on tap instead of invoking
/// OAuth. Deviation recorded in NOTES.md and ACCEPTANCE_MATRIX.md row 38.
String _socialAuthUnavailableMessage(String provider) =>
    "Sign in with $provider isn't available in this build yet.";

class AuthPage extends StatefulWidget {
  const AuthPage({required this.controller, super.key});

  final AuthController controller;

  @override
  State<AuthPage> createState() => _AuthPageState();
}

class _AuthPageState extends State<AuthPage> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _showPassword = false;
  bool _creatingAccount = false;

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    await widget.controller.signIn(
      email: _email.text,
      password: _password.text,
    );
    if (mounted) _password.clear();
  }

  void _socialAuthUnavailable(String provider) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(_socialAuthUnavailableMessage(provider))),
    );
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        if (_creatingAccount && controller.registrationNotice == null) {
          return RegistrationPage(
            controller: controller,
            onSignIn: () => setState(() => _creatingAccount = false),
          );
        }
        if (_creatingAccount && controller.registrationNotice != null) {
          _creatingAccount = false;
          _email.text = controller.registrationEmail ?? '';
        }
        final submitting = controller.status == AuthStatus.submitting;
        final enabled = controller.canSignIn && !submitting;
        final c = SbTheme.of(context);
        // RN LoginScreen.tsx: Apple only on iOS (`Platform.OS === 'ios' &&
        // appleAuthAvailable`); Google renders on every platform.
        final showApple = defaultTargetPlatform == TargetPlatform.iOS;
        return Scaffold(
          body: AuthWave(
            child: SafeArea(
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(24),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 420),
                    child: AutofillGroup(
                      onDisposeAction: AutofillContextAction.cancel,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // RN LoginScreen.tsx: HeaderLogo vertical (116) and
                          // the loginTheme tagline in its slogan gradient.
                          const Center(
                            child: SbHeaderLogo(height: 116, vertical: true),
                          ),
                          const SizedBox(height: 8),
                          const Center(
                            child: SbGradientText('Plan. Spend. Save.'),
                          ),
                          const SizedBox(height: 32),
                          // RN LoginScreen.tsx: Apple Sign In button, then
                          // Google Sign In button, then the "or" divider
                          // above the email form. AC-AUTH-02 is blocked on
                          // credentials (see file header): both buttons are
                          // wired to a plain "not available yet" notice
                          // instead of OAuth.
                          if (showApple) ...[
                            SbSocialAuthButton(
                              provider: SbSocialAuthProvider.apple,
                              label: 'Sign in with Apple',
                              onPressed: () => _socialAuthUnavailable('Apple'),
                            ),
                            const SizedBox(height: 12),
                          ],
                          SbSocialAuthButton(
                            provider: SbSocialAuthProvider.google,
                            label: 'Sign in with Google',
                            onPressed: () => _socialAuthUnavailable('Google'),
                          ),
                          const SizedBox(height: 16),
                          Row(
                            children: [
                              Expanded(
                                child: Container(
                                  height: 1,
                                  color: c.borderColor,
                                ),
                              ),
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                ),
                                child: Text(
                                  'or',
                                  style: SbType.caption1.style.copyWith(
                                    color: c.textTertiary,
                                  ),
                                ),
                              ),
                              Expanded(
                                child: Container(
                                  height: 1,
                                  color: c.borderColor,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: _email,
                            enabled: enabled,
                            keyboardType: TextInputType.emailAddress,
                            autofillHints: const [AutofillHints.username],
                            decoration: const InputDecoration(
                              labelText: 'Email',
                              border: OutlineInputBorder(),
                            ),
                          ),
                          const SizedBox(height: 16),
                          TextField(
                            controller: _password,
                            enabled: enabled,
                            obscureText: !_showPassword,
                            autocorrect: false,
                            enableSuggestions: false,
                            autofillHints: const [AutofillHints.password],
                            decoration: InputDecoration(
                              labelText: 'Password',
                              border: const OutlineInputBorder(),
                              suffixIcon: IconButton(
                                tooltip: _showPassword
                                    ? 'Hide password'
                                    : 'Show password',
                                icon: Icon(
                                  _showPassword
                                      ? Icons.visibility_off
                                      : Icons.visibility,
                                ),
                                onPressed: enabled
                                    ? () => setState(
                                        () => _showPassword = !_showPassword,
                                      )
                                    : null,
                              ),
                            ),
                            onSubmitted: enabled ? (_) => _submit() : null,
                          ),
                          if (controller.registrationNotice
                              case final notice?) ...[
                            const SizedBox(height: 12),
                            Semantics(liveRegion: true, child: Text(notice)),
                          ],
                          if (controller.errorMessage case final message?) ...[
                            const SizedBox(height: 12),
                            Semantics(
                              liveRegion: true,
                              child: Text(
                                message,
                                style: TextStyle(
                                  color: Theme.of(context).colorScheme.error,
                                ),
                              ),
                            ),
                          ],
                          if (!controller.canSignIn) ...[
                            const SizedBox(height: 12),
                            const Text(
                              'Sign-in is unavailable in this build.',
                            ),
                          ],
                          const SizedBox(height: 24),
                          FilledButton(
                            onPressed: enabled ? _submit : null,
                            child: Text(submitting ? 'Signing in…' : 'Sign in'),
                          ),
                          // RN LoginScreen.tsx footer: "Don't have an
                          // account? [Sign Up]". The tappable button keeps
                          // its existing label and widget type
                          // ("Create Account", TextButton) rather than
                          // RN's "Sign Up" — ios_registration_test.dart
                          // (a pinned physical-device journey this worker
                          // cannot run) taps that exact target. See NOTES.md.
                          if (controller.canRegister) ...[
                            const SizedBox(height: 8),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Text(
                                  "Don't have an account? ",
                                  style: SbType.body.style.copyWith(
                                    color: c.textSecondary,
                                  ),
                                ),
                                TextButton(
                                  onPressed: enabled
                                      ? () {
                                          _password.clear();
                                          setState(
                                            () => _creatingAccount = true,
                                          );
                                        }
                                      : null,
                                  child: const Text('Create Account'),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
