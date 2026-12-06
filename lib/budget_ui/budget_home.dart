import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../domain/budget_controller.dart';
import '../domain/money.dart';
import '../domain/operations.dart';
import '../domain/projections.dart';
import '../domain/state.dart';
import '../domain/validation.dart';
import 'mortgage_page.dart';
import 'spending_list_page.dart';
import '../export/export_page.dart';
import '../pension/pension_page.dart';
import '../planning/planning_page.dart';
import '../savings/savings_page.dart';
import '../wishes/wishes_page.dart';

part 'budget_forms.dart';

/// Budget surface for an unlocked controller. The owner handles lock/startup and
/// removes the entire route stack on [onLock], including any open editor.
class BudgetHome extends StatefulWidget {
  const BudgetHome({
    super.key,
    required this.controller,
    required this.onLock,
    this.exportScope,
    this.householdsBuilder,
    this.securityBuilder,
    this.onBackup,
    this.dataBuilder,
  });

  final BudgetController controller;
  final VoidCallback onLock;
  final String? exportScope;
  final WidgetBuilder? householdsBuilder;

  /// Biometric quick sign-in settings; absent when the app has no lock.
  final WidgetBuilder? securityBuilder;

  /// Opens encrypted backup and restore; absent when the app has no vault.
  final Future<void> Function(BuildContext context)? onBackup;

  /// SB-DATA-1 "Data & privacy" (erase this device, delete account).
  final WidgetBuilder? dataBuilder;

  @override
  State<BudgetHome> createState() => _BudgetHomeState();
}

class _BudgetHomeState extends State<BudgetHome> {
  late String _month;
  int _tab = 0;

  @override
  void initState() {
    super.initState();
    _month = widget.controller.currentMonth;
  }

  @override
  void didUpdateWidget(BudgetHome oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _month = widget.controller.currentMonth;
    }
  }

  void _shift(int delta) {
    final date = DateTime.parse('$_month-01');
    final next = DateTime(date.year, date.month + delta);
    if (next.year < 1 || next.year > 9999) return;
    setState(() => _month = next.toIso8601String().substring(0, 7));
  }

  Future<void> _open(_EditorKind kind, {BudgetEntity? entity}) async {
    if (widget.controller.locked || widget.controller.saving) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _BudgetEditor(
        controller: widget.controller,
        onLock: widget.onLock,
        month: _month,
        kind: kind,
        entity: entity,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    return Theme(
      data: ThemeData(
        useMaterial3: true,
        brightness: brightness,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xff14b8a6),
          brightness: brightness,
        ),
        scaffoldBackgroundColor: brightness == Brightness.light
            ? const Color(0xfff8fdfc)
            : const Color(0xff101817),
        cardTheme: const CardThemeData(
          elevation: 0,
          margin: EdgeInsets.symmetric(vertical: 6),
        ),
        inputDecorationTheme: const InputDecorationTheme(
          border: OutlineInputBorder(),
        ),
      ),
      child: AnimatedBuilder(
        animation: widget.controller,
        builder: (context, _) {
          if (widget.controller.locked) {
            return const Scaffold(body: Center(child: Text('Budget locked')));
          }
          final view = widget.controller.view;
          final summary = widget.controller.summary(_month);
          final busy = widget.controller.saving;
          if (_tab == 3) {
            return Scaffold(
              body: WishesPage(controller: widget.controller),
              bottomNavigationBar: _navigation(),
            );
          }
          if (_tab == 4) {
            return Scaffold(
              body: SavingsPage(controller: widget.controller),
              bottomNavigationBar: _navigation(),
            );
          }
          if (_tab == 5) {
            return Scaffold(
              body: PensionPage(controller: widget.controller),
              bottomNavigationBar: _navigation(),
            );
          }
          return Scaffold(
            drawer: widget.householdsBuilder == null
                ? null
                : Drawer(
                    child: SafeArea(
                      child: ListView(
                        children: [
                          ListTile(
                            leading: const Icon(Icons.group_outlined),
                            title: const Text('Households'),
                            onTap: () {
                              Navigator.of(context).pop();
                              Navigator.of(context).push<void>(
                                MaterialPageRoute(
                                  builder: widget.householdsBuilder!,
                                ),
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                  ),
            appBar: AppBar(
              title: Text(['Dashboard', 'Planning', 'Spending'][_tab]),
              actions: [
                IconButton(
                  tooltip: 'Export budget',
                  onPressed: busy
                      ? null
                      : () => Navigator.of(context).push<void>(
                          MaterialPageRoute(
                            builder: (_) => BudgetExportPage(
                              controller: widget.controller,
                              onSignOut: widget.onLock,
                              preferences: widget.exportScope == null
                                  ? null
                                  : ScopedExportPreferences(
                                      widget.exportScope!,
                                    ),
                            ),
                          ),
                        ),
                  icon: const Icon(Icons.ios_share),
                ),
                IconButton(
                  tooltip: 'Mortgage calculator',
                  onPressed: busy
                      ? null
                      : () => Navigator.of(context).push<void>(
                          MaterialPageRoute(
                            builder: (_) => MortgagePage(onLock: widget.onLock),
                          ),
                        ),
                  icon: const Icon(Icons.home_work_outlined),
                ),
                IconButton(
                  tooltip: 'Planning tools',
                  onPressed: busy
                      ? null
                      : () => Navigator.of(context).push<void>(
                          MaterialPageRoute(
                            builder: (_) => PlanningPage(
                              controller: widget.controller,
                              initialMonth: _month,
                            ),
                          ),
                        ),
                  icon: const Icon(Icons.event_note_outlined),
                ),
                if (widget.onBackup case final backup?)
                  IconButton(
                    tooltip: 'Backup & restore',
                    onPressed: busy ? null : () => unawaited(backup(context)),
                    icon: const Icon(Icons.settings_backup_restore),
                  ),
                if (widget.securityBuilder case final security?)
                  IconButton(
                    tooltip: 'Security',
                    onPressed: busy
                        ? null
                        : () => Navigator.of(context)
                              .push<void>(MaterialPageRoute(builder: security)),
                    icon: const Icon(Icons.fingerprint),
                  ),
                if (widget.dataBuilder case final data?)
                  IconButton(
                    tooltip: 'Data & privacy',
                    onPressed: busy
                        ? null
                        : () =>
                              Navigator.of(context)
                                  .push<void>(MaterialPageRoute(builder: data)),
                    icon: const Icon(Icons.privacy_tip_outlined),
                  ),
                IconButton(
                  tooltip: 'Sign out',
                  onPressed: widget.onLock,
                  icon: const Icon(Icons.logout),
                ),
              ],
            ),
            body: SafeArea(
              child: Column(
                children: [
                  if (busy)
                    const LinearProgressIndicator(
                      semanticsLabel: 'Saving budget',
                    ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      IconButton(
                        tooltip: 'Previous month',
                        onPressed: busy ? null : () => _shift(-1),
                        icon: const Icon(Icons.chevron_left),
                      ),
                      Flexible(
                        child: Semantics(
                          liveRegion: true,
                          header: true,
                          child: Text(
                            _monthLabel(context, _month),
                            key: const Key('selected-month'),
                            textAlign: TextAlign.center,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Next month',
                        onPressed: busy ? null : () => _shift(1),
                        icon: const Icon(Icons.chevron_right),
                      ),
                    ],
                  ),
                  Expanded(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                      child: Align(
                        alignment: Alignment.topCenter,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 960),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (view.invalid.isNotEmpty)
                                const _Notice(
                                  'Some stored records are invalid and are excluded. '
                                  'Review or restore your vault before relying on totals.',
                                  error: true,
                                ),
                              if (_tab == 0) ..._dashboard(view, summary),
                              if (_tab == 1) ..._planning(view, summary),
                              if (_tab == 2) ..._spending(view),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            bottomNavigationBar: _navigation(),
          );
        },
      ),
    );
  }

  Widget _navigation() => Builder(builder: _navigationBar);

  Widget _navigationBar(BuildContext context) {
    // Six labels share the width. When the longest no longer fits its slot
    // at the member's font size it would break mid-word ("Dashboa rd"), so
    // the bar shows icons only; each destination keeps its label for screen
    // readers.
    final label = TextPainter(
      text: TextSpan(
        text: 'Dashboard',
        style: Theme.of(context).textTheme.labelMedium,
      ),
      textScaler: MediaQuery.textScalerOf(context),
      textDirection: TextDirection.ltr,
    )..layout();
    final fits = label.width <= MediaQuery.sizeOf(context).width / 6;
    label.dispose();
    return NavigationBar(
      labelBehavior: fits
          ? null
          : NavigationDestinationLabelBehavior.alwaysHide,
      selectedIndex: _tab,
      onDestinationSelected: (index) => setState(() => _tab = index),
      destinations: const [
        NavigationDestination(
          icon: Icon(Icons.dashboard_outlined),
          label: 'Dashboard',
        ),
        NavigationDestination(
          icon: Icon(Icons.calendar_month_outlined),
          label: 'Planning',
        ),
        NavigationDestination(
          icon: Icon(Icons.receipt_long_outlined),
          label: 'Spending',
        ),
        NavigationDestination(
          icon: Icon(Icons.auto_awesome_outlined),
          label: 'Wishes',
        ),
        NavigationDestination(
          icon: Icon(Icons.savings_outlined),
          label: 'Savings',
        ),
        NavigationDestination(
          icon: Icon(Icons.account_balance_outlined),
          label: 'Pension',
        ),
      ],
    );
  }

  List<Widget> _dashboard(BudgetView view, MonthSummary summary) => [
    _totals(summary),
    const _Heading('Accounts'),
    const Text('Current balances · all dates'),
    if (view.accounts.isEmpty)
      const _Notice('Start with an account and its opening balance.'),
    for (final account in view.accounts)
      Card(
        child: ListTile(
          leading: const Icon(Icons.account_balance_wallet_outlined),
          title: Text(account.name),
          subtitle: Text(
            '${account.type}${account.archived ? ' · Archived' : ''}',
          ),
          trailing: Text(
            accountBalance(view, account.id).toString(),
            key: ValueKey('balance-${account.id}'),
          ),
        ),
      ),
    _action('Add account', Icons.add, () => _open(_EditorKind.account)),
    const _Heading('Category progress'),
    if (summary.categories.isEmpty)
      const _Notice('Create a category, then plan your monthly allocation.'),
    for (final line in summary.categories) _categoryCard(line),
    _action('Add category', Icons.add, () => _open(_EditorKind.category)),
    const _Heading('Recent activity'),
    ..._activity(view, limit: 5),
  ];

  Widget _totals(MonthSummary summary) => LayoutBuilder(
    builder: (context, constraints) => Wrap(
      spacing: 12,
      runSpacing: 6,
      children: [
        for (final entry in {
          'Budgeted': summary.totals.budgeted,
          'Spent': summary.totals.spent,
          'Remaining': summary.totals.remaining,
          'Income': summary.totals.income,
        }.entries)
          SizedBox(
            width: constraints.maxWidth > 650
                ? (constraints.maxWidth - 36) / 4
                : constraints.maxWidth > 360
                ? (constraints.maxWidth - 12) / 2
                : constraints.maxWidth,
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(entry.key),
                    const SizedBox(height: 8),
                    Text(
                      entry.value.toString(),
                      key: ValueKey('total-${entry.key}'),
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    ),
  );

  Widget _categoryCard(CategoryLine line, {bool editable = false}) {
    // Only a display ratio is floating point; monetary values stay exact Money.
    final progress = line.budgeted.minor <= 0
        ? (line.spent.minor > 0 ? 1.0 : 0.0)
        : (line.spent.minor / line.budgeted.minor).clamp(0.0, 1.0);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              line.name,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            Text('Spent ${line.spent} · Planned ${line.budgeted}'),
            const SizedBox(height: 8),
            LinearProgressIndicator(
              value: progress,
              semanticsLabel: '${line.name} spending against allocation',
              semanticsValue: '${(progress * 100).round()}',
              color: line.overBudget
                  ? Theme.of(context).colorScheme.error
                  : null,
            ),
            const SizedBox(height: 8),
            Text(
              '${line.overBudget ? 'Over budget' : 'Remaining'}: '
              '${line.overBudget ? line.remaining.absolute : line.remaining}',
            ),
            if (editable)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: widget.controller.saving
                      ? null
                      : () => _open(
                          _EditorKind.allocation,
                          entity: widget.controller.view.categories.firstWhere(
                            (c) => c.id == line.categoryId,
                          ),
                        ),
                  icon: const Icon(Icons.edit_outlined),
                  label: Text('Allocate to ${line.name}'),
                ),
              ),
          ],
        ),
      ),
    );
  }

  List<Widget> _planning(BudgetView view, MonthSummary summary) => [
    _totals(summary),
    const _Heading('Monthly allocations'),
    const Text('Set the amount available for each category this month.'),
    if (summary.categories.isEmpty)
      const _Notice(
        'No categories yet. Add your first category to start planning.',
      ),
    for (final line in summary.categories) _categoryCard(line, editable: true),
    _action('Add category', Icons.add, () => _open(_EditorKind.category)),
  ];

  List<Widget> _spending(BudgetView view) => [
    const _Heading('Transactions'),
    Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        _action(
          'Add transaction',
          Icons.add,
          () => _open(_EditorKind.transaction),
        ),
        _action(
          'Filter & select',
          Icons.filter_list,
          () => Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => SpendingListPage(
                controller: widget.controller,
                month: _month,
                onOpen: (t) => _open(_EditorKind.transaction, entity: t),
              ),
            ),
          ),
        ),
        _action(
          'Add account',
          Icons.account_balance_wallet_outlined,
          () => _open(_EditorKind.account),
        ),
        _action(
          'Add category',
          Icons.category_outlined,
          () => _open(_EditorKind.category),
        ),
      ],
    ),
    if (!view.accounts.any((a) => !a.archived))
      const _Notice('Add an account before recording transactions.'),
    if (!view.categories.any((c) => !c.archived))
      const _Notice(
        'Add a category for expenses and income. Transfers need two accounts.',
      ),
    ..._activity(view),
  ];

  List<Widget> _activity(BudgetView view, {int? limit}) {
    final entries =
        view.transactions.where((t) => t.date.startsWith('$_month-')).toList()
          ..sort((a, b) {
            final date = b.date.compareTo(a.date);
            return date != 0 ? date : b.updatedAt.compareTo(a.updatedAt);
          });
    if (entries.isEmpty) return [const _Notice('No transactions this month.')];
    String accountName(String? id) =>
        view.accounts.where((a) => a.id == id).firstOrNull?.name ??
        'Unavailable account';
    return [
      for (final t in entries.take(limit ?? entries.length))
        Card(
          child: ListTile(
            isThreeLine: true,
            leading: Icon(
              t.kind == 'transfer'
                  ? Icons.swap_horiz
                  : t.kind == 'income'
                  ? Icons.south_west
                  : Icons.north_east,
            ),
            title: Text(
              '${t.fields['payee'] ?? _titleCase(t.kind)} · ${t.amount}',
            ),
            subtitle: Text(
              '${t.date} · ${accountName(t.accountId)}\n${t.kind == 'transfer' ? 'To ${accountName(t.toAccountId)} · Excluded from totals' : view.categories.where((c) => c.id == t.categoryId).firstOrNull?.name ?? 'Unavailable category'}',
            ),
            trailing: IconButton(
              tooltip: 'Edit ${t.fields['payee'] ?? t.kind} on ${t.date}',
              onPressed: widget.controller.saving
                  ? null
                  : () => _open(_EditorKind.transaction, entity: t),
              icon: const Icon(Icons.edit_outlined),
            ),
          ),
        ),
    ];
  }

  Widget _action(String label, IconData icon, VoidCallback onPressed) =>
      OutlinedButton.icon(
        onPressed: widget.controller.saving ? null : onPressed,
        icon: Icon(icon),
        label: Text(label),
      );
}

String _titleCase(String text) =>
    '${text[0].toUpperCase()}${text.substring(1)}';
String _monthLabel(BuildContext context, String month) =>
    MaterialLocalizations.of(context)
        .formatMonthYear(DateTime.parse('$month-01'));

class _Heading extends StatelessWidget {
  const _Heading(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 24, bottom: 8),
    child: Semantics(
      header: true,
      child: Text(text, style: Theme.of(context).textTheme.titleLarge),
    ),
  );
}

class _Notice extends StatelessWidget {
  const _Notice(this.text, {this.error = false});
  final String text;
  final bool error;
  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: error,
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Text(
        text,
        style: TextStyle(
          color: error ? Theme.of(context).colorScheme.error : null,
        ),
      ),
    ),
  );
}
