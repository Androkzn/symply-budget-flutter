import 'package:material_ui/material_ui.dart';

import 'auth.dart';

class RegistrationPage extends StatefulWidget {
  const RegistrationPage({
    required this.controller,
    required this.onSignIn,
    super.key,
  });

  final AuthController controller;
  final VoidCallback onSignIn;

  @override
  State<RegistrationPage> createState() => _RegistrationPageState();
}

class _RegistrationPageState extends State<RegistrationPage> {
  final _name = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _confirmation = TextEditingController();
  bool _showPassword = false;
  bool _showConfirmation = false;

  @override
  void dispose() {
    for (final field in [_name, _email, _password, _confirmation]) {
      field.dispose();
    }
    super.dispose();
  }

  Future<void> _submit() async {
    await widget.controller.register(
      displayName: _name.text,
      email: _email.text,
      password: _password.text,
      confirmation: _confirmation.text,
    );
    if (mounted && widget.controller.registrationNotice != null) {
      _password.clear();
      _confirmation.clear();
    }
  }

  Widget _secret({
    required TextEditingController field,
    required String label,
    required bool visible,
    required VoidCallback toggle,
    required bool enabled,
    String? helper,
    bool last = false,
  }) => TextField(
    controller: field,
    enabled: enabled,
    obscureText: !visible,
    autocorrect: false,
    enableSuggestions: false,
    autofillHints: const [AutofillHints.newPassword],
    textInputAction: last ? TextInputAction.done : TextInputAction.next,
    onSubmitted: last && enabled ? (_) => _submit() : null,
    decoration: InputDecoration(
      labelText: label,
      helperText: helper,
      helperMaxLines: 2,
      border: const OutlineInputBorder(),
      suffixIcon: IconButton(
        tooltip: '${visible ? 'Hide' : 'Show'} ${label.toLowerCase()}',
        onPressed: enabled ? toggle : null,
        icon: Icon(visible ? Icons.visibility_off : Icons.visibility),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final submitting = controller.status == AuthStatus.submitting;
        final enabled = controller.canRegister && !submitting;
        return PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && !submitting) widget.onSignIn();
          },
          child: Scaffold(
            body: SafeArea(
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(24, 40, 24, 34),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 420),
                    child: AutofillGroup(
                      onDisposeAction: AutofillContextAction.cancel,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Align(
                            alignment: Alignment.centerLeft,
                            child: TextButton(
                              onPressed: submitting ? null : widget.onSignIn,
                              child: const Text('Back to Sign In'),
                            ),
                          ),
                          const SizedBox(height: 20),
                          Text(
                            'Create Account',
                            style: Theme.of(context).textTheme.headlineLarge,
                          ),
                          const SizedBox(height: 8),
                          const Text('Join Symply Budget today'),
                          const SizedBox(height: 40),
                          TextField(
                            controller: _name,
                            enabled: enabled,
                            textCapitalization: TextCapitalization.words,
                            textInputAction: TextInputAction.next,
                            autofillHints: const [AutofillHints.name],
                            decoration: const InputDecoration(
                              labelText: 'Full Name',
                              hintText: 'Enter your full name',
                              border: OutlineInputBorder(),
                            ),
                          ),
                          const SizedBox(height: 16),
                          TextField(
                            controller: _email,
                            enabled: enabled,
                            keyboardType: TextInputType.emailAddress,
                            textInputAction: TextInputAction.next,
                            autocorrect: false,
                            autofillHints: const [AutofillHints.email],
                            decoration: const InputDecoration(
                              labelText: 'Email',
                              hintText: 'Enter your email',
                              border: OutlineInputBorder(),
                            ),
                          ),
                          const SizedBox(height: 16),
                          _secret(
                            field: _password,
                            label: 'Password',
                            visible: _showPassword,
                            enabled: enabled,
                            toggle: () =>
                                setState(() => _showPassword = !_showPassword),
                            helper: 'At least 12 characters. A passphrase works well.',
                          ),
                          const SizedBox(height: 16),
                          _secret(
                            field: _confirmation,
                            label: 'Confirm Password',
                            visible: _showConfirmation,
                            enabled: enabled,
                            last: true,
                            toggle: () => setState(
                              () => _showConfirmation = !_showConfirmation,
                            ),
                          ),
                          if (controller.registrationError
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
                              submitting
                                  ? 'Creating account…'
                                  : 'Create Account',
                            ),
                          ),
                          const SizedBox(height: 24),
                          const Center(child: Text('Already have an account?')),
                          TextButton(
                            onPressed: submitting ? null : widget.onSignIn,
                            child: const Text('Sign In'),
                          ),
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
