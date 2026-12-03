import 'package:material_ui/material_ui.dart';

import '../domain/money.dart';
import 'vault_access.dart';

class VaultPage extends StatefulWidget {
  const VaultPage({required this.access, super.key});
  final VaultAccessController access;

  @override
  State<VaultPage> createState() => _VaultPageState();
}

class _VaultPageState extends State<VaultPage> {
  final _pin = TextEditingController();
  final _confirmation = TextEditingController();
  final _name = TextEditingController(text: 'My budget');
  String _currency = 'CAD';
  String? _validation;

  @override
  void dispose() {
    _pin.dispose();
    _confirmation.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final access = widget.access;
    final creating = access.phase == VaultAccessPhase.setup;
    if (creating && _pin.text != _confirmation.text) {
      setState(() => _validation = 'PINs do not match.');
      return;
    }
    if (creating &&
        (_name.text.trim().isEmpty || _name.text.trim().length > 60)) {
      setState(
        () => _validation = 'Enter a budget name of up to 60 characters.',
      );
      return;
    }
    setState(() => _validation = null);
    final pin = _pin.text;
    _pin.clear();
    _confirmation.clear();
    if (creating) {
      await access.create(pin, _name.text, _currency);
    } else {
      await access.unlock(pin);
    }
  }

  Widget _pinField(TextEditingController controller, String label) => TextField(
    controller: controller,
    enabled: !widget.access.busy,
    obscureText: true,
    keyboardType: TextInputType.number,
    autocorrect: false,
    enableSuggestions: false,
    maxLength: 12,
    decoration: InputDecoration(
      labelText: label,
      border: const OutlineInputBorder(),
    ),
    onSubmitted: (_) => _submit(),
  );

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.access,
    builder: (context, _) {
      final access = widget.access;
      final creating = access.phase == VaultAccessPhase.setup;
      final recover =
          access.phase == VaultAccessPhase.destroyed ||
          access.phase == VaultAccessPhase.failed;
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
                    const Icon(Icons.lock_outline, size: 48),
                    const SizedBox(height: 20),
                    Text(
                      recover
                          ? 'Restore access'
                          : creating
                          ? 'Protect your budget'
                          : 'Unlock your budget',
                      style: Theme.of(context).textTheme.headlineMedium,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      recover
                          ? 'Sign in to recover your household data.'
                          : creating
                          ? 'Choose a PIN to protect your data on this device. You can unlock your budget without an internet connection.'
                          : 'Enter your PIN to open your budget.',
                    ),
                    const SizedBox(height: 24),
                    if (creating) ...[
                      TextField(
                        controller: _name,
                        enabled: !access.busy,
                        maxLength: 60,
                        decoration: const InputDecoration(
                          labelText: 'Budget name',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<String>(
                        initialValue: _currency,
                        decoration: const InputDecoration(
                          labelText: 'Currency',
                          border: OutlineInputBorder(),
                        ),
                        items: [
                          for (final currency in Money.exponents.keys)
                            DropdownMenuItem(
                              value: currency,
                              child: Text(currency),
                            ),
                        ],
                        onChanged: access.busy
                            ? null
                            : (value) => setState(() => _currency = value!),
                      ),
                      const SizedBox(height: 20),
                    ],
                    if (!recover) ...[
                      _pinField(_pin, 'PIN'),
                      if (creating) ...[
                        const SizedBox(height: 12),
                        _pinField(_confirmation, 'Confirm PIN'),
                      ],
                    ],
                    if (_validation ?? access.error case final message?) ...[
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
                    const SizedBox(height: 20),
                    FilledButton(
                      onPressed: access.busy
                          ? null
                          : recover
                          ? access.signInForRecovery
                          : _submit,
                      child: Text(
                        access.busy
                            ? 'Please wait…'
                            : recover
                            ? 'Sign in to recover'
                            : creating
                            ? 'Create local vault'
                            : 'Unlock',
                      ),
                    ),
                    if (!recover && !creating)
                      TextButton(
                        onPressed: access.busy
                            ? null
                            : access.signInForRecovery,
                        child: const Text('Use another account'),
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
