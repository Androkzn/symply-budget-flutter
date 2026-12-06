// SB-DATA-1 "explicit, complete, and auditable" local wipe and account
// deletion, composed from AuthController, VaultAccessController and
// LocalDataWiper.
//
// RN e112797 placement: the device wipe is the Budget "Danger Zone" card on
// the sync/settings screen (src/screens/budget/BudgetSyncScreen.tsx:935,
// BudgetDangerZoneCard.tsx); account deletion is the Profile danger zone
// (src/screens/main/ProfileScreen.tsx:158-189, 387-400). Flutter has neither
// screen, so both live on one "Data & privacy" page reached from BudgetHome.
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../auth/auth.dart';
import '../vault/vault_access.dart';
import 'local_wipe.dart';

class DataControls {
  DataControls({
    required this.auth,
    required this.access,
    required this.wiper,
    this.stopSync,
  });

  final AuthController auth;
  final VaultAccessController access;
  final Future<LocalDataWiper> Function() wiper;

  /// Stops household sync so nothing writes the vault while it is erased.
  final Future<void> Function()? stopSync;

  /// Erase this device. The session is revoked first (openapi `logout`,
  /// best effort: an offline device still erases), then everything the budget
  /// owns locally is removed.
  Future<LocalWipeReport> eraseDevice() => access.eraseDevice(() async {
    await stopSync?.call();
    await auth.signOut();
    return (await wiper()).wipe();
  });

  /// Delete the account (openapi `deleteAccount`), then erase this device.
  /// A server failure throws [AuthFailure] before anything local changes.
  Future<LocalWipeReport> deleteAccount() async {
    await auth.deleteAccount();
    return access.eraseDevice(() async {
      await stopSync?.call();
      return (await wiper()).wipe();
    });
  }
}

/// User-facing text for a refused deletion. RN's generic line is the
/// fallback (ProfileScreen.tsx:186).
String accountDeletionError(Object error) => switch (error) {
  AuthFailure(kind: AuthFailureKind.unavailable) =>
    'Could not reach the server. Nothing was deleted. Try again.',
  AuthFailure(kind: AuthFailureKind.throttled) =>
    'Too many attempts. Nothing was deleted. Try again later.',
  AuthFailure(kind: AuthFailureKind.expired) =>
    'Your session expired. Nothing was deleted. Sign in again, then delete '
        'your account.',
  _ => 'Failed to delete account. Please try again.',
};

class DataControlsPage extends StatefulWidget {
  const DataControlsPage({super.key, required this.controls});
  final DataControls controls;

  @override
  State<DataControlsPage> createState() => _DataControlsPageState();
}

enum _Pending { erase, delete }

class _DataControlsPageState extends State<DataControlsPage> {
  _Pending? _confirm;
  bool _busy = false;
  String? _error;
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// The error sits at the top of the page; bring it into view when it
  /// appears (a long page at large font sizes is scrolled past it).
  void _showError(String message) {
    setState(() => _error = message);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scroll.hasClients) _scroll.jumpTo(0);
    });
  }

  Future<void> _run(
    Future<LocalWipeReport> Function() action,
    String Function(Object) failure,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    setState(() {
      _confirm = null;
      _busy = true;
      _error = null;
    });
    try {
      final report = await action();
      messenger.showSnackBar(
        SnackBar(
          key: const ValueKey('data-wipe-summary'),
          content: Text(report.summary),
          duration: const Duration(seconds: 8),
        ),
      );
      if (report.complete) {
        navigator.popUntil((route) => route.isFirst);
        return;
      }
      if (mounted) _showError(report.summary);
    } catch (error) {
      if (mounted) _showError(failure(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _confirmPanel({
    required String warning,
    required String detail,
    required String action,
    required String keyPrefix,
    required VoidCallback onConfirm,
  }) => Card(
    key: ValueKey('$keyPrefix-panel'),
    color: Theme.of(context).colorScheme.errorContainer,
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(warning, style: const TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          Text(detail),
          const SizedBox(height: 8),
          // Stacks the buttons when they do not fit (narrow or large text).
          OverflowBar(
            alignment: MainAxisAlignment.end,
            overflowAlignment: OverflowBarAlignment.end,
            spacing: 8,
            children: [
              TextButton(
                key: ValueKey('$keyPrefix-cancel'),
                onPressed: () => setState(() => _confirm = null),
                child: const Text('Cancel'),
              ),
              FilledButton(
                key: ValueKey('$keyPrefix-confirm'),
                style: FilledButton.styleFrom(
                  backgroundColor: Theme.of(context).colorScheme.error,
                ),
                onPressed: onConfirm,
                child: Text(action),
              ),
            ],
          ),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Data & privacy')),
    body: ListView(
      controller: _scroll,
      padding: const EdgeInsets.all(16),
      children: [
        if (_busy) const LinearProgressIndicator(key: ValueKey('data-busy')),
        if (_error case final error?)
          Semantics(
            liveRegion: true,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                error,
                key: const ValueKey('data-error'),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          ),
        Text(
          'DANGER ZONE',
          style: TextStyle(
            color: Theme.of(context).colorScheme.error,
            fontWeight: FontWeight.w600,
          ),
        ),
        ListTile(
          key: const ValueKey('data-erase'),
          title: const Text('Erase budget data on this device'),
          subtitle: const Text(
            'Removes the budget, its keys, the recovery phrase copy, sync '
            'queues and sign-in from this device.',
          ),
          trailing: const Icon(Icons.phonelink_erase),
          enabled: !_busy,
          onTap: () => setState(() => _confirm = _Pending.erase),
        ),
        if (_confirm == _Pending.erase)
          _confirmPanel(
            // RN BudgetDangerZoneCard.tsx:235-247.
            warning:
                'This budget lives on this phone — erasing it here erases it '
                'everywhere. It cannot be undone.',
            detail:
                'Saved backup files are kept; they open only with the '
                'recovery phrase you wrote down.',
            action: 'Erase',
            keyPrefix: 'data-erase',
            onConfirm: () => unawaited(
              _run(
                widget.controls.eraseDevice,
                (_) =>
                    'Could not erase everything. Some data may still be '
                    'on this device — try again.',
              ),
            ),
          ),
        const Divider(),
        ListTile(
          key: const ValueKey('data-delete-account'),
          title: const Text('Delete account'),
          subtitle: const Text(
            'Deletes your account, devices and sessions on the server, then '
            'erases this device.',
          ),
          trailing: const Icon(Icons.person_remove_outlined),
          enabled: !_busy,
          onTap: () => setState(() => _confirm = _Pending.delete),
        ),
        if (_confirm == _Pending.delete)
          _confirmPanel(
            // RN ProfileScreen.tsx:162-163.
            warning:
                'Are you sure you want to delete your account? This action '
                'cannot be undone. All your data will be permanently deleted.',
            detail: 'Households you share keep their other members.',
            action: 'Delete Account',
            keyPrefix: 'data-delete',
            onConfirm: () => unawaited(
              _run(widget.controls.deleteAccount, accountDeletionError),
            ),
          ),
      ],
    ),
  );
}
