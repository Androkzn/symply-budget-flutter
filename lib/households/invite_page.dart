import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import 'household_messages.dart';
import 'household_service.dart';

typedef InviteShare = Future<void> Function(String text, Rect origin);

Future<void> shareInviteText(String text, Rect origin) async {
  await SharePlus.instance.share(
    ShareParams(text: text, sharePositionOrigin: origin),
  );
}

/// SB-HH-2: an owner creates a single-use invite that expires; the code and
/// invite key are shown once and never stored on this device.
///
/// Reference: RN e112797 BudgetInviteCreateScreen / BudgetInviteScreen. QR
/// display is not built: no QR package is in pubspec (proposal).
class InvitePage extends StatefulWidget {
  const InvitePage({
    required this.service,
    required this.householdId,
    this.share = shareInviteText,
    super.key,
  });

  final HouseholdService service;
  final String householdId;
  final InviteShare share;

  @override
  State<InvitePage> createState() => _InvitePageState();
}

class _InvitePageState extends State<InvitePage> {
  InviteTicket? _ticket;
  bool _busy = false;
  bool _revoked = false;
  String? _error;

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = householdFailureMessage(
            error,
            action: HouseholdAction.invite,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _create() => _run(() async {
    final ticket = await widget.service.createInvite(widget.householdId);
    if (mounted) {
      setState(() {
        _ticket = ticket;
        _revoked = false;
      });
    }
  });

  Future<void> _revoke(InviteTicket ticket) => _run(() async {
    await widget.service.revokeInvite(widget.householdId, ticket.id);
    if (mounted) setState(() => _revoked = true);
  });

  String _expiry(BuildContext context, DateTime at) {
    final local = at.toLocal();
    final localizations = MaterialLocalizations.of(context);
    return '${localizations.formatMediumDate(local)}, '
        '${localizations.formatTimeOfDay(TimeOfDay.fromDateTime(local))}';
  }

  String _shareText(BuildContext context, InviteTicket ticket) =>
      'Join my household budget in Symply Budget.\n'
      'Invite code: ${formatInviteCode(ticket.code)}\n'
      'Invite key: ${ticket.secret}\n'
      'Use either one once, before ${_expiry(context, ticket.expiresAt)}.';

  Future<void> _copy(String label, String value) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text('$label copied')));
  }

  Future<void> _share(BuildContext buttonContext, InviteTicket ticket) =>
      _run(() async {
        final box = buttonContext.findRenderObject() as RenderBox?;
        final origin = box == null
            ? Rect.zero
            : box.localToGlobal(Offset.zero) & box.size;
        await widget.share(_shareText(buttonContext, ticket), origin);
      });

  @override
  Widget build(BuildContext context) {
    final ticket = _ticket;
    return Scaffold(
      appBar: AppBar(title: const Text('Invite')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (_busy) const LinearProgressIndicator(semanticsLabel: 'Working'),
            const Text(
              'Create a one-time invite. The person joining enters the code '
              'on their device, then you approve their device here.',
            ),
            const SizedBox(height: 16),
            if (_error != null)
              Semantics(
                liveRegion: true,
                child: Text(
                  _error!,
                  key: const Key('invite-error'),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            if (ticket != null && !_revoked) ...[
              Card(
                key: const Key('invite-ticket'),
                // Separate nodes: the code is read character by character.
                semanticContainer: false,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Invite code'),
                      Semantics(
                        label: 'Invite code ${ticket.code.split('').join(' ')}',
                        excludeSemantics: true,
                        child: SelectableText(
                          formatInviteCode(ticket.code),
                          key: const Key('invite-code'),
                          style: Theme.of(context).textTheme.headlineMedium,
                        ),
                      ),
                      const SizedBox(height: 12),
                      const Text('Invite key'),
                      // Named like the code above; a bare selectable field is
                      // announced without a name and is a 20 dp target.
                      Semantics(
                        label: 'Invite key ${ticket.secret}',
                        excludeSemantics: true,
                        child: SelectableText(
                          ticket.secret,
                          key: const Key('invite-secret'),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'Expires ${_expiry(context, ticket.expiresAt)}. '
                        'Works once.',
                        key: const Key('invite-expiry'),
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          OutlinedButton.icon(
                            onPressed: () => _copy(
                              'Invite code',
                              formatInviteCode(ticket.code),
                            ),
                            icon: const Icon(Icons.copy),
                            label: const Text('Copy code'),
                          ),
                          Builder(
                            builder: (buttonContext) => FilledButton.icon(
                              onPressed: _busy
                                  ? null
                                  : () => _share(buttonContext, ticket),
                              icon: const Icon(Icons.ios_share),
                              label: const Text('Share invite'),
                            ),
                          ),
                          TextButton(
                            onPressed: _busy ? null : () => _revoke(ticket),
                            child: const Text('Cancel invite'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'This code is shown only now. Nothing is copied or sent '
                'unless you choose to.',
              ),
            ] else ...[
              if (_revoked)
                const Padding(
                  padding: EdgeInsets.only(bottom: 12),
                  child: Text(
                    'Invite cancelled. That code no longer works.',
                    key: Key('invite-revoked'),
                  ),
                ),
              FilledButton(
                key: const Key('invite-create'),
                onPressed: _busy ? null : _create,
                child: Text(_revoked ? 'Create a new invite' : 'Create invite'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
