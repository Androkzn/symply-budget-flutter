import 'package:material_ui/material_ui.dart';

import '../domain/money.dart';
import 'vault_access.dart';

/// Local budget setup/recovery only. No app PIN or mandatory biometric prompt.
class VaultPage extends StatefulWidget {
  const VaultPage({required this.access, super.key});
  final VaultAccessController access;

  @override
  State<VaultPage> createState() => _VaultPageState();
}

class _VaultPageState extends State<VaultPage> {
  final _name = TextEditingController(text: 'My budget');
  String _currency = 'CAD';
  String? _validation;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    if (_name.text.trim().isEmpty || _name.text.trim().length > 60) {
      setState(
        () => _validation = 'Enter a budget name of up to 60 characters.',
      );
      return;
    }
    setState(() => _validation = null);
    await widget.access.createDevice(_name.text, _currency);
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.access,
    builder: (context, _) {
      final access = widget.access;
      final creating = access.phase == VaultAccessPhase.setup;
      final recovery =
          access.phase == VaultAccessPhase.failed ||
          access.phase == VaultAccessPhase.destroyed;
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
                      creating
                          ? 'Create your budget'
                          : recovery
                          ? 'Your local budget needs attention'
                          : 'Open your budget',
                      style: Theme.of(context).textTheme.headlineMedium,
                    ),
                    const SizedBox(height: 16),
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
                          for (final code in Money.exponents.keys)
                            DropdownMenuItem(value: code, child: Text(code)),
                        ],
                        onChanged: access.busy
                            ? null
                            : (value) => setState(() => _currency = value!),
                      ),
                      const SizedBox(height: 16),
                    ],
                    if (_validation ?? access.error case final message?)
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          message,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      ),
                    const SizedBox(height: 20),
                    if (!recovery)
                      FilledButton(
                        onPressed: access.busy
                            ? null
                            : creating
                            ? _create
                            : access.openDevice,
                        child: Text(
                          access.busy
                              ? 'Please wait…'
                              : creating
                              ? 'Create budget'
                              : 'Open budget',
                        ),
                      ),
                    if (recovery)
                      FilledButton(
                        onPressed: access.busy
                            ? null
                            : access.signInForRecovery,
                        child: const Text('Return to sign in'),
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
