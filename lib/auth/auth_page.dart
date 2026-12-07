import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';

import '../theme/sb_theme.dart';
import '../ui_kit/ui_kit.dart';

import 'auth.dart';
import 'registration_page.dart';

// RN e112797 src/screens/auth/LoginScreen.tsx:332-509 (structure) and
// AuthWave backdrop (:512-516). AC-AUTH-02 (Google/Apple OAuth) is blocked
// on external credentials, so both provider buttons render in RN's place
// but disabled, which is RN's own state for an unconfigured provider
// (`disabled={!googleRequest}`, LoginScreen.tsx:354). See
// evidence ui-parity-u11-signin/NOTES.md.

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
  // RN LoginScreen.tsx:76 `showEmailForm`: the email form sits behind the
  // "Sign in with Email" button (:395-403).
  bool _showEmailForm = false;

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
          // Back from registration the member signs in with the new email.
          _showEmailForm = true;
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
                          // RN LoginScreen.tsx:333-357: Apple (iOS only),
                          // then Google; disabled while AC-AUTH-02 is
                          // blocked (no OAuth client in this build).
                          if (showApple) ...[
                            const SbSocialAuthButton(
                              key: Key('auth-sign-in-apple'),
                              provider: SbSocialAuthProvider.apple,
                              label: 'Sign in with Apple',
                              onPressed: null,
                            ),
                            const SizedBox(height: 12),
                          ],
                          const SbSocialAuthButton(
                            key: Key('auth-sign-in-google'),
                            provider: SbSocialAuthProvider.google,
                            label: 'Sign in with Google',
                            onPressed: null,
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
                                  // RN uses textTertiary (:361): 2.2:1 here,
                                  // and textSecondary is 3.7:1 over the
                                  // wave; textPrimary meets AA.
                                  style: SbType.caption1.style.copyWith(
                                    color: c.textPrimary,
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
                          if (!_showEmailForm)
                            // RN LoginScreen.tsx:395-403.
                            SbGradientButton(
                              key: const Key('auth-sign-in-email'),
                              label: 'Sign in with Email',
                              icon: Icons.mail_outline,
                              fullWidth: true,
                              // RN gradientPrimary (#14B8A6 start) leaves the
                              // white label at 2.6:1; start from the filled
                              // button's primaryDark so it meets AA.
                              gradient: LinearGradient(
                                colors: [
                                  Color.lerp(c.primaryDark, c.black, 0.08)!,
                                  Color.lerp(c.primaryDark, c.black, 0.3)!,
                                ],
                              ),
                              onPressed: () =>
                                  setState(() => _showEmailForm = true),
                            )
                          else ...[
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
                            if (controller.errorMessage
                                case final message?) ...[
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
                            const SizedBox(height: 24),
                            FilledButton(
                              onPressed: enabled ? _submit : null,
                              child: Text(
                                submitting ? 'Signing in…' : 'Sign in',
                              ),
                            ),
                          ],
                          if (!controller.canSignIn) ...[
                            const SizedBox(height: 12),
                            const Text('Sign-in is unavailable in this build.'),
                          ],
                          // RN LoginScreen.tsx:495-508 footer.
                          if (controller.canRegister) ...[
                            const SizedBox(height: 24),
                            Wrap(
                              alignment: WrapAlignment.center,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(
                                  "Don't have an account? ",
                                  style: SbType.body.style.copyWith(
                                    color: c.textSecondary,
                                  ),
                                ),
                                TextButton(
                                  key: const Key('auth-go-register'),
                                  onPressed: enabled
                                      ? () {
                                          _password.clear();
                                          setState(
                                            () => _creatingAccount = true,
                                          );
                                        }
                                      : null,
                                  child: const Text(
                                    'Sign Up',
                                    // The reference shows the link underlined.
                                    style: TextStyle(
                                      decoration: TextDecoration.underline,
                                    ),
                                  ),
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
