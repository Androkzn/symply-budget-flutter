import 'package:material_ui/material_ui.dart';

import '../ui_kit/ui_kit.dart';

import 'auth.dart';
import 'registration_page.dart';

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
        return Scaffold(
          body: SafeArea(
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
                          const Text('Sign-in is unavailable in this build.'),
                        ],
                        const SizedBox(height: 24),
                        FilledButton(
                          onPressed: enabled ? _submit : null,
                          child: Text(submitting ? 'Signing in…' : 'Sign in'),
                        ),
                        if (controller.canRegister)
                          TextButton(
                            onPressed: enabled
                                ? () {
                                    _password.clear();
                                    setState(() => _creatingAccount = true);
                                  }
                                : null,
                            child: const Text('Create Account'),
                          ),
                      ],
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
