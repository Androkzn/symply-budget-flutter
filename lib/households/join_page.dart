import 'package:material_ui/material_ui.dart';

import 'household_messages.dart';
import 'household_service.dart';

/// SB-HH-2/3 invitee: enter a code (or invite key), confirm, and create a
/// pending join request for THIS device. Pops `true` once the request exists;
/// the hub then shows the waiting panel. A failed accept is surfaced and never
/// retried automatically (the invite is single use).
///
/// Reference: RN e112797 BudgetJoinScreen + BudgetJoinConfirmDialog. Camera
/// QR scanning is SB-NATIVE-1, not this slice.
class JoinHouseholdPage extends StatefulWidget {
  const JoinHouseholdPage({required this.service, super.key});
  final HouseholdService service;

  @override
  State<JoinHouseholdPage> createState() => _JoinHouseholdPageState();
}

class _JoinHouseholdPageState extends State<JoinHouseholdPage> {
  final _entry = TextEditingController();
  bool _busy = false;
  String? _inputError;
  String? _error;

  @override
  void dispose() {
    _entry.dispose();
    super.dispose();
  }

  Future<void> _join() async {
    if (_busy) return;
    final parsed = parseInviteEntry(_entry.text);
    if (parsed == null) {
      setState(
        () => _inputError =
            'Enter the 8-character code or the invite key you were sent.',
      );
      return;
    }
    setState(() {
      _inputError = null;
      _error = null;
    });
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        key: const Key('join-confirm'),
        title: const Text('Join this household?'),
        content: const Text(
          'The owner must approve this device first. Their household is then '
          'added to this device. Nothing already here is removed, and you can '
          'switch between budgets from Households.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Join'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await widget.service.acceptInvite(
        code: parsed.code,
        secret: parsed.secret,
      );
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = householdFailureMessage(
            error,
            action: HouseholdAction.join,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Join a household')),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (_busy)
            const LinearProgressIndicator(
              semanticsLabel: 'Sending join request',
            ),
          const Text(
            'Enter the invite code someone sent you. You can also paste the '
            'invite key from their message.',
          ),
          const SizedBox(height: 16),
          TextField(
            key: const Key('join-code'),
            controller: _entry,
            enabled: !_busy,
            autocorrect: false,
            enableSuggestions: false,
            textCapitalization: TextCapitalization.characters,
            decoration: InputDecoration(
              labelText: 'Invite code',
              hintText: 'ABCD-2345',
              errorText: _inputError,
            ),
            onSubmitted: (_) => _join(),
          ),
          const SizedBox(height: 16),
          if (_error != null)
            Semantics(
              liveRegion: true,
              child: Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(
                  _error!,
                  key: const Key('join-error'),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            ),
          FilledButton(
            key: const Key('join-submit'),
            onPressed: _busy ? null : _join,
            child: Text(_busy ? 'Joining…' : 'Join'),
          ),
        ],
      ),
    ),
  );
}
