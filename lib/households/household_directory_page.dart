import 'package:material_ui/material_ui.dart';

import '../auth/auth.dart';
import '../domain/budget_controller.dart';
import '../sync/relay_api.dart';

/// Membership directory only. Viewing a remote household never replaces the
/// active local ledger or creates a vault before its keys have been recovered.
class HouseholdDirectoryPage extends StatefulWidget {
  const HouseholdDirectoryPage({
    required this.controller,
    required this.relay,
    required this.onSignOut,
    super.key,
  });
  final BudgetController controller;
  final AuthenticatedRelay relay;
  final VoidCallback onSignOut;

  @override
  State<HouseholdDirectoryPage> createState() => _HouseholdDirectoryPageState();
}

class _HouseholdDirectoryPageState extends State<HouseholdDirectoryPage> {
  List<RelayHousehold> _households = const [];
  List<RelayMember> _members = const [];
  RelayHousehold? _selected;
  String? _error;
  bool _busy = false;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_budgetChanged);
    _load();
  }

  @override
  void didUpdateWidget(HouseholdDirectoryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller ||
        oldWidget.relay != widget.relay) {
      oldWidget.controller.removeListener(_budgetChanged);
      widget.controller.addListener(_budgetChanged);
      _selected = null;
      _load();
    }
  }

  void _budgetChanged() {
    if (!widget.controller.locked) return;
    _request++;
    setState(() {
      _households = const [];
      _members = const [];
      _selected = null;
      _error = null;
      _busy = false;
    });
  }

  Future<void> _load({RelayHousehold? selected}) async {
    if (widget.controller.locked) return;
    final request = ++_request;
    setState(() {
      _busy = true;
      _error = null;
      _selected = selected;
      _households = const [];
      _members = const [];
    });
    try {
      final relay = widget.relay;
      if (selected == null) {
        final result = await relay.households();
        if (!_current(request)) return;
        setState(() => _households = result);
      } else {
        final result = await relay.members(selected.id);
        if (!_current(request)) return;
        setState(() => _members = result);
      }
    } catch (error) {
      if (!_current(request)) return;
      setState(
        () => _error = switch (error) {
          RelayFailure(kind: RelayFailureKind.unauthenticated) => 'Sign in again to view your households. Your local budget is still available.',
          RelayFailure(kind: RelayFailureKind.forbidden) =>
            'This household is no longer available to this account.',
          RelayFailure(kind: RelayFailureKind.throttled) =>
            'Too many requests. Please try again later.',
          _ => 'Could not load your households. Your local budget is still available.',
        },
      );
    } finally {
      if (_current(request)) setState(() => _busy = false);
    }
  }

  bool _current(int request) =>
      mounted && request == _request && !widget.controller.locked;

  @override
  void dispose() {
    _request++;
    widget.controller.removeListener(_budgetChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.controller.locked) {
      return const Scaffold(body: Center(child: Text('Budget closed')));
    }
    final selected = _selected;
    return Scaffold(
      appBar: AppBar(
        title: Text(selected == null ? 'Households' : 'Household members'),
        leading: selected == null
            ? null
            : IconButton(
                tooltip: 'Back to households',
                onPressed: () => _load(),
                icon: const Icon(Icons.arrow_back),
              ),
        actions: [
          IconButton(
            tooltip: 'Refresh households',
            onPressed: _busy ? null : () => _load(selected: _selected),
            icon: const Icon(Icons.refresh),
          ),
          IconButton(
            tooltip: 'Sign out',
            onPressed: widget.onSignOut,
            icon: const Icon(Icons.logout),
          ),
        ],
      ),
      body: SafeArea(
        child: _busy
            ? const Center(child: CircularProgressIndicator())
            : _error != null
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(_error!, textAlign: TextAlign.center),
                      const SizedBox(height: 16),
                      FilledButton(
                        onPressed: () => _load(selected: _selected),
                        child: const Text('Try again'),
                      ),
                    ],
                  ),
                ),
              )
            : selected == null
            ? _households.isEmpty
                  ? const Center(child: Text('No shared households yet'))
                  : ListView(
                      children: [
                        for (final household in _households)
                          ListTile(
                            key: ValueKey(household.id),
                            leading: const Icon(Icons.group_outlined),
                            title: const Text('Household'),
                            subtitle: Text(
                              '${household.role == 'OWNER' ? 'Owner' : 'Adult'} · ${household.id}',
                            ),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: () => _load(selected: household),
                          ),
                      ],
                    )
            : _members.isEmpty
            ? const Center(child: Text('No members available'))
            : ListView(
                children: [
                  for (final member in _members)
                    ListTile(
                      key: ValueKey(member.userId),
                      leading: const Icon(Icons.person_outline),
                      title: Text(member.displayName),
                      subtitle: Text(
                        '${member.role == 'OWNER' ? 'Owner' : 'Adult'} · ${member.devices.length} devices',
                      ),
                    ),
                ],
              ),
      ),
    );
  }
}
