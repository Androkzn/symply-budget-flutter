import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../sync/relay_api.dart';
import 'household_messages.dart';
import 'household_service.dart';
import 'invite_page.dart';
import 'join_page.dart';

/// Households hub: switch budgets (SB-HH-1), share the current budget
/// (SB-HH-1 create), invite (SB-HH-2), join and wait (SB-HH-2/3), and approve
/// or decline devices waiting to join (SB-HH-3).
///
/// Reference: RN e112797 BudgetHouseholdScreen, BudgetHouseholdSwitcherCard,
/// BudgetJoinRequestsPanel, BudgetJoinWaitingPanel.
///
/// [onLedgerChanged] MUST rebuild the in-memory budget from the vault: it runs
/// after every step that changes the active ledger or its household binding
/// (switch, completed join, provision), so a stale controller can never
/// persist one household's ledger over another's.
class HouseholdsPage extends StatefulWidget {
  const HouseholdsPage({
    required this.service,
    required this.onLedgerChanged,
    this.membersBuilder,
    this.onSignOut,
    this.share,
    this.stopSync,
    this.resumeSync,
    super.key,
  });

  final HouseholdService service;
  final Future<void> Function() onLedgerChanged;

  /// Stops sync (awaiting an in-flight round) before leaving erases a
  /// household binding; [resumeSync] restarts it when leaving failed.
  final Future<void> Function()? stopSync;
  final VoidCallback? resumeSync;
  final WidgetBuilder? membersBuilder;
  final VoidCallback? onSignOut;
  final InviteShare? share;

  @override
  State<HouseholdsPage> createState() => _HouseholdsPageState();
}

class _HouseholdsPageState extends State<HouseholdsPage> {
  LocalHouseholdState? _local;
  bool _loading = true;
  String? _loadError;
  bool _busy = false;
  String? _actionError;
  List<RelayJoinRequest>? _requests;
  bool _requestsLoading = false;
  String? _requestsError;
  bool _checkingJoin = false;
  int _generation = 0;

  HouseholdService get _service => widget.service;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _generation++;
    super.dispose();
  }

  bool _current(int generation) => mounted && generation == _generation;

  Future<void> _load({bool checkJoin = true}) async {
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final local = await _service.localState();
      if (!_current(generation)) return;
      setState(() {
        _local = local;
        _loading = false;
      });
      if (local.pendingJoin != null && checkJoin) {
        unawaited(_checkJoin(quiet: true));
      }
      if (_activeRole(local) == HouseholdRole.owner) {
        unawaited(_loadRequests(local.activeHouseholdId!));
      } else {
        setState(() => _requests = null);
      }
    } catch (error) {
      if (!_current(generation)) return;
      setState(() {
        _loading = false;
        _loadError = householdFailureMessage(error);
      });
    }
  }

  HouseholdRole? _activeRole(LocalHouseholdState local) =>
      local.activeHouseholdId == null
      ? null
      : local.households[local.activeHouseholdId];

  Future<void> _loadRequests(String householdId) async {
    final generation = _generation;
    setState(() {
      _requestsLoading = true;
      _requestsError = null;
    });
    try {
      final requests = await _service.listJoinRequests(householdId);
      if (!_current(generation)) return;
      setState(() => _requests = requests);
    } catch (error) {
      if (!_current(generation)) return;
      setState(() => _requestsError = householdFailureMessage(error));
    } finally {
      if (_current(generation)) setState(() => _requestsLoading = false);
    }
  }

  /// Runs one user action; typed failures become friendly text.
  Future<T?> _act<T>(
    Future<T> Function() action, {
    HouseholdAction kind = HouseholdAction.general,
  }) async {
    if (_busy) return null;
    setState(() {
      _busy = true;
      _actionError = null;
    });
    try {
      return await action();
    } catch (error) {
      if (mounted) {
        setState(
          () => _actionError = householdFailureMessage(error, action: kind),
        );
      }
      return null;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _notice(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  /// Rebuild the budget from the vault, then leave for the new budget.
  Future<void> _ledgerChanged(String notice) async {
    await widget.onLedgerChanged();
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    Navigator.of(context).popUntil((route) => route.isFirst);
    messenger.showSnackBar(SnackBar(content: Text(notice)));
  }

  Future<void> _switch(String? householdId) async {
    final done = await _act(() async {
      await _service.switchTo(householdId);
      return true;
    }, kind: HouseholdAction.switching);
    if (done == true) {
      await _ledgerChanged(
        householdId == null
            ? 'Switched to your personal budget'
            : 'Switched to the household budget',
      );
    }
  }

  Future<void> _provision() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Share this budget?'),
        content: const Text(
          'This budget becomes a household budget. You will be its owner and '
          'can invite people to join. Everything already in it stays.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Share budget'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final created = await _act(
      _service.provision,
      kind: HouseholdAction.provision,
    );
    if (created != null) {
      await _ledgerChanged('Your budget is now a household budget');
    } else {
      await _load(checkJoin: false);
    }
  }

  Future<void> _resumeSetup() async {
    final done = await _act(() async {
      final adopted = await _service.resumeSetup();
      return adopted != null;
    }, kind: HouseholdAction.provision);
    if (done == true) {
      await _ledgerChanged('Your budget is now a household budget');
    } else {
      if (done == false) {
        _notice('No household was created. You can share this budget again.');
      }
      await _load(checkJoin: false);
    }
  }

  Future<void> _checkJoin({bool quiet = false}) async {
    if (_checkingJoin) return;
    setState(() {
      _checkingJoin = true;
      if (!quiet) _actionError = null;
    });
    try {
      final status = await _service.joinStatus();
      if (status == JoinStatus.approved && !mounted) {
        // The vault already switched to the household ledger. Rebuild the
        // in-memory budget even though this page is gone, or its stale
        // controller could overwrite the household ledger on the next save.
        await widget.onLedgerChanged();
        return;
      }
      if (!mounted) return;
      switch (status) {
        case JoinStatus.approved:
          await _ledgerChanged('You joined the household');
          return;
        case JoinStatus.pending:
          if (!quiet) _notice('Still waiting for the owner to approve');
        case JoinStatus.none:
          await _load(checkJoin: false);
      }
    } catch (error) {
      if (mounted && !quiet) {
        setState(() => _actionError = householdFailureMessage(error));
      }
    } finally {
      if (mounted) setState(() => _checkingJoin = false);
    }
  }

  Future<void> _cancelJoin() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Stop waiting?'),
        content: const Text(
          'This device stops waiting to join. You can join again with a new '
          'invite. Your budget on this device is not changed.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Keep waiting'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Stop waiting'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _act(_service.cancelJoin);
    await _load(checkJoin: false);
  }

  Future<void> _approve(String householdId, RelayJoinRequest request) async {
    final approved = await _act(
      () => _service.approveJoinRequest(householdId, request.id),
      kind: HouseholdAction.approve,
    );
    if (approved != null) _notice('${request.displayName} can now join');
    await _loadRequests(householdId);
  }

  Future<void> _reject(String householdId, RelayJoinRequest request) async {
    final done = await _act(() async {
      await _service.rejectJoinRequest(householdId, request.id);
      return true;
    }, kind: HouseholdAction.approve);
    if (done == true) _notice('Request declined');
    await _loadRequests(householdId);
  }

  Future<void> _openJoin() async {
    final joined = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => JoinHouseholdPage(service: _service)),
    );
    if (joined == true) await _load();
  }

  /// SB-HH-1 leave. Same words as RN e112797 BudgetHouseholdEditScreen.tsx
  /// :411-412: the membership ends first, then this device's copy is erased.
  Future<void> _leave(String householdId) async {
    final name = 'Household ${shortHouseholdId(householdId)}';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Leave household?'),
        content: Text(
          'You leave "$name" and every device you hold there is removed from '
          'it. All data in it (budget, planning, spending, savings and '
          'history) is permanently deleted from this device and cannot be '
          'recovered. You will need a fresh invite to get back in.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('households-leave-confirm'),
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Leave'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await widget.stopSync?.call();
    final done = await _act(() async {
      await _service.leave(householdId);
      return true;
    }, kind: HouseholdAction.leave);
    if (done == true) {
      await _ledgerChanged('You left the household');
    } else {
      widget.resumeSync?.call();
      await _load(checkJoin: false);
    }
  }

  Future<void> _resumeRotation(String householdId) async {
    final done = await _act(() async {
      await _service.resumeRotation(householdId);
      return true;
    }, kind: HouseholdAction.remove);
    if (done == true) _notice('The household keys have changed');
    await _load(checkJoin: false);
  }

  Future<void> _dismissLoss(String householdId) async {
    await _act(() => _service.dismissLoss(householdId));
    await _load(checkJoin: false);
  }

  void _openInvite(String householdId) {
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => InvitePage(
          service: _service,
          householdId: householdId,
          share: widget.share ?? shareInviteText,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Households'),
        actions: [
          IconButton(
            tooltip: 'Refresh households',
            onPressed: _loading || _busy ? null : () => _load(),
            icon: const Icon(Icons.refresh),
          ),
          if (widget.onSignOut != null)
            IconButton(
              tooltip: 'Sign out',
              onPressed: widget.onSignOut,
              icon: const Icon(Icons.logout),
            ),
        ],
      ),
      body: SafeArea(child: _body(context)),
    );
  }

  Widget _body(BuildContext context) {
    final local = _local;
    if (_loading && local == null) {
      return const Center(
        child: CircularProgressIndicator(semanticsLabel: 'Loading households'),
      );
    }
    if (_loadError != null || local == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _loadError ?? 'Households are unavailable.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: () => _load(),
                child: const Text('Try again'),
              ),
            ],
          ),
        ),
      );
    }
    final activeId = local.activeHouseholdId;
    final role = _activeRole(local);
    final joinWaiting = local.pendingJoin != null;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (_busy || _loading)
          const LinearProgressIndicator(semanticsLabel: 'Working'),
        if (_actionError != null)
          Semantics(
            liveRegion: true,
            child: Card(
              key: const Key('households-error'),
              color: Theme.of(context).colorScheme.errorContainer,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(_actionError!),
              ),
            ),
          ),
        for (final loss in local.losses) _lossPanel(context, loss),
        if (joinWaiting) _waitingPanel(context),
        if (role == HouseholdRole.owner) _requestsPanel(context, activeId!),
        _switcher(context, local),
        const SizedBox(height: 12),
        if (local.setupPending)
          _action(
            key: const Key('households-finish-setup'),
            icon: Icons.sync_problem_outlined,
            title: 'Finish setup',
            subtitle: 'Check whether your household was created',
            onTap: _resumeSetup,
          )
        else if (activeId == null && !joinWaiting)
          _action(
            key: const Key('households-share'),
            icon: Icons.group_add_outlined,
            title: 'Share this budget',
            subtitle:
                'Turn it into a household budget you can invite people to',
            onTap: _provision,
          ),
        if (role == HouseholdRole.owner)
          _action(
            key: const Key('households-invite'),
            icon: Icons.person_add_alt_1_outlined,
            title: 'Invite someone',
            subtitle: 'Create a one-time code that expires',
            onTap: () => _openInvite(activeId!),
          ),
        _action(
          key: const Key('households-join'),
          icon: Icons.login,
          title: 'Join a household',
          subtitle: joinWaiting
              ? 'Finish or stop the current request first'
              : 'Use an invite code you were sent',
          onTap: joinWaiting || local.setupPending ? null : _openJoin,
        ),
        if (role == HouseholdRole.owner &&
            local.rotationsPending.contains(activeId))
          _action(
            key: const Key('households-finish-rotation'),
            icon: Icons.key_outlined,
            title: 'Finish securing',
            subtitle: 'The household keys have not finished changing',
            onTap: () => _resumeRotation(activeId!),
          ),
        if (activeId != null)
          _action(
            key: const Key('households-leave'),
            icon: Icons.exit_to_app,
            title: 'Leave household',
            subtitle: 'Deletes this household from this device',
            onTap: () => _leave(activeId),
          ),
        if (widget.membersBuilder != null && local.households.isNotEmpty)
          _action(
            key: const Key('households-members'),
            icon: Icons.people_outline,
            title: 'Members',
            subtitle: 'See who is in your households',
            onTap: () => Navigator.of(context)
                .push<void>(MaterialPageRoute(builder: widget.membersBuilder!)),
          ),
      ],
    );
  }

  Widget _action({
    required Key key,
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback? onTap,
  }) => Card(
    child: ListTile(
      key: key,
      leading: Icon(icon),
      title: Text(title),
      subtitle: Text(subtitle),
      trailing: const Icon(Icons.chevron_right),
      enabled: onTap != null && !_busy,
      onTap: onTap,
    ),
  );

  /// RN e112797 BudgetMembershipLossPanel.tsx:32-86: the household is gone
  /// from this device and here is why. Persisted, so it outlives the
  /// background sync that detected it.
  Widget _lossPanel(BuildContext context, MembershipLoss loss) {
    final name = 'Household ${shortHouseholdId(loss.householdId)}';
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      container: true,
      liveRegion: true,
      child: Card(
        key: ValueKey('membership-loss-${loss.householdId}'),
        shape: RoundedRectangleBorder(
          side: BorderSide(color: scheme.error),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.error_outline, color: scheme.error),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text(
                        'You are no longer in "$name"',
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              const Text(
                'Your membership ended, so everything that household held on '
                'this device (budget, planning, spending, savings and history) '
                'has been deleted and cannot be recovered. You need a fresh '
                'invite to join it again.',
              ),
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TextButton(
                  onPressed: _busy
                      ? null
                      : () => _dismissLoss(loss.householdId),
                  child: Semantics(
                    label: 'Dismiss notice about $name',
                    excludeSemantics: true,
                    child: const Text('Dismiss'),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// SB-HH-3 invitee side. The contract gives the invitee no read of its own
  /// request, so a declined request is indistinguishable from a pending one:
  /// this panel only ever says "waiting", never "declined".
  Widget _waitingPanel(BuildContext context) => Card(
    key: const Key('households-waiting'),
    shape: RoundedRectangleBorder(
      side: BorderSide(color: Theme.of(context).colorScheme.primary),
      borderRadius: BorderRadius.circular(12),
    ),
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.hourglass_top_outlined),
              const SizedBox(width: 8),
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    'Waiting for approval',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          const Text(
            'The household owner needs to approve this device. Nothing from '
            'the household is on this device until then.',
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.tonal(
                onPressed: _checkingJoin || _busy ? null : () => _checkJoin(),
                child: Text(_checkingJoin ? 'Checking…' : 'Check again'),
              ),
              TextButton(
                onPressed: _checkingJoin || _busy ? null : _cancelJoin,
                child: const Text('Cancel request'),
              ),
            ],
          ),
        ],
      ),
    ),
  );

  Widget _requestsPanel(BuildContext context, String householdId) {
    final requests = _requests;
    final children = <Widget>[
      Semantics(
        header: true,
        child: Text(
          'Waiting to join',
          style: Theme.of(context).textTheme.titleSmall,
        ),
      ),
      const SizedBox(height: 8),
    ];
    if (_requestsLoading && requests == null) {
      children.add(
        const LinearProgressIndicator(semanticsLabel: 'Loading join requests'),
      );
    } else if (_requestsError != null) {
      children.addAll([
        Text(_requestsError!, key: const Key('households-requests-error')),
        TextButton(
          onPressed: () => _loadRequests(householdId),
          child: const Text('Try again'),
        ),
      ]);
    } else if (requests == null || requests.isEmpty) {
      children.add(const Text('No one is waiting to join.'));
    } else {
      if (requests.length > 1) {
        children.add(
          Text(
            '${requests.length} devices are waiting. Approve them one at a '
            'time.',
          ),
        );
      }
      for (final request in requests) {
        children.add(
          Card(
            key: ValueKey('join-request-${request.id}'),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.person_add_alt),
                    title: Text(request.displayName),
                    subtitle: Text(request.device.name),
                  ),
                  const Text(
                    'Approve only if you know this person and device. '
                    'Approving sends the household budget to this device.',
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    children: [
                      FilledButton(
                        onPressed: _busy
                            ? null
                            : () => _approve(householdId, request),
                        child: Semantics(
                          label: 'Approve ${request.displayName}',
                          excludeSemantics: true,
                          child: const Text('Approve'),
                        ),
                      ),
                      TextButton(
                        onPressed: _busy
                            ? null
                            : () => _reject(householdId, request),
                        child: Semantics(
                          label: 'Decline ${request.displayName}',
                          excludeSemantics: true,
                          child: const Text('Decline'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      }
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        key: const Key('households-requests'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }

  Widget _switcher(BuildContext context, LocalHouseholdState local) {
    final rows = <Widget>[];
    if (local.hasPersonalBudget) {
      rows.add(
        _budgetRow(
          key: const Key('switch-personal'),
          title: 'Personal budget',
          subtitle: 'Only on this device',
          icon: Icons.person_outline,
          active: local.activeHouseholdId == null,
          onTap: () => _switch(null),
        ),
      );
    }
    for (final entry in local.households.entries) {
      rows.add(
        _budgetRow(
          key: ValueKey('switch-${entry.key}'),
          title: 'Household ${shortHouseholdId(entry.key)}',
          subtitle: entry.value == HouseholdRole.owner ? 'Owner' : 'Adult',
          icon: Icons.group_outlined,
          active: local.activeHouseholdId == entry.key,
          onTap: () => _switch(entry.key),
        ),
      );
    }
    return Card(
      key: const Key('households-switcher'),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Semantics(
                header: true,
                child: Text(
                  'Switch household',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
            ),
            if (local.households.isEmpty)
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text('No shared households on this device yet.'),
              ),
            ...rows,
          ],
        ),
      ),
    );
  }

  Widget _budgetRow({
    required Key key,
    required String title,
    required String subtitle,
    required IconData icon,
    required bool active,
    required VoidCallback onTap,
  }) => Semantics(
    selected: active,
    child: ListTile(
      key: key,
      leading: Icon(icon),
      title: Text(title),
      subtitle: Text(active ? '$subtitle · Current' : subtitle),
      trailing: active ? const Icon(Icons.check_circle) : null,
      enabled: !_busy,
      onTap: active ? null : onTap,
    ),
  );
}
