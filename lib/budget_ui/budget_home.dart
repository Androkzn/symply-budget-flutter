import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../auth/auth_transport.dart' show AuthUser;
import '../domain/budget_controller.dart';
import '../domain/money.dart';
import '../domain/operations.dart';
import '../domain/projections.dart';
import '../domain/state.dart';
import '../domain/validation.dart';
import '../savings/savings_actions.dart'
    show SavingsLedger, savingsOverview, savingsProjection, savingsTrend;
import 'home_dashboard.dart';
import 'mortgage_page.dart';
import 'spending_list_page.dart';
import 'spending_tab.dart';
import '../export/export_page.dart';
import '../pension/pension_page.dart';
import '../planning/planning_page.dart';
import '../savings/savings_page.dart';
import '../wishes/wishes_page.dart';
import '../theme/tokens.g.dart';
import '../ui_kit/ui_kit.dart';
import '../lock/biometric_lock.dart';
import 'category_picker_sheet.dart';

part 'budget_forms.dart';
part 'more_pages.dart';

/// Budget surface for an unlocked controller. The owner handles lock/startup and
/// removes the entire route stack on [onLock], including any open editor.
class BudgetHome extends StatefulWidget {
  const BudgetHome({
    super.key,
    required this.controller,
    required this.onLock,
    this.exportScope,
    this.householdsBuilder,
    this.biometricLock,
    this.biometricScope,
    this.onBackup,
    this.dataBuilder,
    this.appearance,
    this.currentUser,
  });

  final BudgetController controller;
  final VoidCallback onLock;
  final String? exportScope;
  final WidgetBuilder? householdsBuilder;

  /// The signed-in account (openapi `User`), for Profile's identity card
  /// (AC-UI-PARITY-PROFILE). Null for a guest/demo build, which has nothing
  /// to show there.
  final AuthUser? currentUser;

  /// Biometric quick sign-in: an inline toggle row on More (RN
  /// SettingsScreen.tsx:351-369, `Toggle` inline, not a drill-in). Absent
  /// when the app has no lock.
  final BiometricLockController? biometricLock;
  final String? biometricScope;

  /// Opens encrypted backup and restore; absent when the app has no vault.
  final Future<void> Function(BuildContext context)? onBackup;

  /// SB-DATA-1 "Data & privacy" (erase this device, delete account).
  final WidgetBuilder? dataBuilder;

  /// More -> Preferences -> Appearance (RN AppearanceScreen.tsx); absent
  /// shows the row as not ported.
  final AppearanceController? appearance;

  @override
  State<BudgetHome> createState() => _BudgetHomeState();
}

class _BudgetHomeState extends State<BudgetHome> {
  late String _month;
  int _tab = 0;
  SpendingSegment _segment = SpendingSegment.spent;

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
    await showSbSheet<void>(
      context: context,
      builder: (_) => _BudgetEditor(
        controller: widget.controller,
        onLock: widget.onLock,
        month: _month,
        kind: kind,
        entity: entity,
      ),
    );
  }

  /// RN brand.cjs `tabs` as pinned on the user's reference phone: Home,
  /// Savings, Spending, Planning and More. Pension, Wishes and Mortgage are
  /// the overflow tabs listed at the top of More.
  static const _tabs = [
    SbTabItem(route: 'index', label: 'Home', icon: 'home'),
    SbTabItem(route: 'savings', label: 'Savings', icon: 'savings'),
    SbTabItem(route: 'spending', label: 'Spending', icon: 'spendings'),
    SbTabItem(route: 'planning', label: 'Planning', icon: 'planned'),
    SbTabItem(route: 'settings', label: 'More', icon: 'more'),
  ];

  void _openSettings() => unawaited(
    _push(context, (_) => _BudgetSettingsPage(home: widget, month: _month)),
  );

  void _openNotifications() =>
      unawaited(_push(context, (_) => const _NotificationsPage()));

  void _openProfile() => unawaited(
    _push(context, (_) => _ProfilePage(home: widget, month: _month)),
  );

  /// RN ScreenHeader for a tab root: the gear on Home, Savings, Spending and
  /// Planning (BudgetScreen.tsx rightElement); the bell and the avatar on Home
  /// and More (showNotificationBell / showAvatar).
  Widget _header(int tab) => SbScreenHeader(
    title: _tabs[tab].label,
    onSettings: tab == 4 ? null : _openSettings,
    onNotifications: tab == 0 || tab == 4 ? _openNotifications : null,
    onProfile: tab == 0 || tab == 4 ? _openProfile : null,
  );

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        if (widget.controller.locked) {
          return const Scaffold(body: Center(child: Text('Budget locked')));
        }
        return Scaffold(
          extendBody: true,
          body: switch (_tab) {
            1 => SavingsPage(controller: widget.controller, header: _header(1)),
            4 => Column(
              children: [
                _header(4),
                Expanded(
                  child: _MoreTab(home: widget, month: _month),
                ),
              ],
            ),
            _ => _budgetTab(),
          },
          floatingActionButton: _tab == 2 ? _addFab() : null,
          bottomNavigationBar: SbTabBar(
            items: _tabs,
            currentIndex: _tab,
            onSelected: (index) => setState(() => _tab = index),
          ),
        );
      },
    );
  }

  Widget _budgetTab() {
    final view = widget.controller.view;
    final summary = widget.controller.summary(_month);
    final busy = widget.controller.saving;
    return Column(
      children: [
        _header(_tab),
        if (busy)
          const LinearProgressIndicator(semanticsLabel: 'Saving budget'),
        SbMonthHeader(
          label: _monthLabel(context, _month),
          labelKey: const Key('selected-month'),
          announce: true,
          onPrev: busy ? null : () => _shift(-1),
          onNext: busy ? null : () => _shift(1),
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              16,
              0,
              16,
              // Spending: room for the + Add FAB so the last row's amount
              // is never under it (host screenshot, U5).
              sbTabBarInset(context) + (_tab == 2 ? 72 : 0),
            ),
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
                    if (_tab == 3) ..._planning(view, summary),
                    if (_tab == 2) ..._spending(view, summary),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// RN screens/budget/budgetFormat.ts formatBudgetCurrency: whole units,
  /// grouped, sign before the symbol ("-\$2,334"), in the household currency.
  String _money(Money m) =>
      formatMoney(m, displayCurrency: widget.controller.view.currency);

  String _minor(int minor) => formatMinor(
    minor,
    widget.controller.view.currency,
    displayCurrency: widget.controller.view.currency,
  );

  /// RN BudgetDashboardView.tsx order: Left card, Savings summary, Cashflow
  /// trend, Spending by category (Insights: NOTES proposal P1). Accounts,
  /// the add buttons and Recent activity are Flutter-only and stay below
  /// (NOTES D3).
  List<Widget> _dashboard(BudgetView view, MonthSummary summary) {
    final year = int.parse(_month.substring(0, 4));
    final month = int.parse(_month.substring(5, 7));
    final now = widget.controller.currentMonth;
    final ledger = SavingsLedger.from(view, currentMonth: now);
    final overview = savingsOverview(ledger, year, month);
    final projection = savingsProjection(
      ledger,
      year,
      nowYear: int.parse(now.substring(0, 4)),
      nowMonth: int.parse(now.substring(5, 7)),
    );
    final today = DateTime.now();
    final currentPeriod =
        '${today.year.toString().padLeft(4, '0')}-'
        '${today.month.toString().padLeft(2, '0')}';
    void toSavings() => setState(() => _tab = 1);
    return [
      const SizedBox(height: SbSpace.base),
      HomeBalanceCard(
        balance: homeBalance(view, summary),
        year: year,
        month: month,
        today: today,
        money: _money,
      ),
      HomeSavingsSummary(
        overview: overview,
        projection: (
          year: projection.year,
          yearEnd: projection.projectedYearEnd,
          cashFlowYearEnd: projection.projectedCashFlowYearEnd,
        ),
        money: _minor,
        onOpenOverview: toSavings,
        onOpenProjection: toSavings,
        onAddIncome: toSavings,
      ),
      HomeCashflowTrend(
        trend: savingsTrend(ledger, year, 12, 12),
        year: year,
        viewedPeriod: _month,
        currentPeriod: currentPeriod,
        money: _minor,
        axisMoney: (minor) => formatMoney(
          Money(minor, currency: view.currency),
          displayCurrency: view.currency,
          abbreviate: true,
        ),
        onMonthTap: widget.controller.saving
            ? null
            : (y, m) => setState(
                () => _month =
                    '${y.toString().padLeft(4, '0')}-${m.toString().padLeft(2, '0')}',
              ),
      ),
      HomeCategorySpending(
        rows: buildCategorySpendingRows(summary),
        totalSpent: summary.totals.spent.minor,
        month: month,
        money: _minor,
        onOpen: (row) => Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (_) => SpendingListPage(
              controller: widget.controller,
              month: _month,
              initialFilter: SpendingFilter(
                categoryIds: row.categoryIds.toSet(),
              ),
              onOpen: (t) => _open(_EditorKind.transaction, entity: t),
            ),
          ),
        ),
      ),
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
              _money(accountBalance(view, account.id)),
              key: ValueKey('balance-${account.id}'),
            ),
          ),
        ),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          _action('Add account', Icons.add, () => _open(_EditorKind.account)),
          _action('Add category', Icons.add, () => _open(_EditorKind.category)),
        ],
      ),
      const _Heading('Recent activity'),
      ..._activity(view, limit: 5),
    ];
  }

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
                    Text(entry.key, style: SbText.label(context)),
                    const SizedBox(height: 8),
                    Text(
                      _money(entry.value),
                      key: ValueKey('total-${entry.key}'),
                      style: SbText.value(
                        context,
                        color: SbText.signed(context, entry.value.minor),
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
            Text(
              'Spent ${_money(line.spent)} · Planned ${_money(line.budgeted)}',
            ),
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
              '${_money(line.overBudget ? line.remaining.absolute : line.remaining)}',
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

  /// RN BudgetSpendingsView.tsx: the Spent | Monthly bar, then the Spent tab
  /// sections (spending_tab.dart). The add flows sit behind the "+ Add"
  /// corner FAB ([_addFab]); Filter / Select / See all open the spending list.
  List<Widget> _spending(BudgetView view, MonthSummary summary) => [
    Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 16),
      child: SbSegmentControl<SpendingSegment>(
        key: const Key('spending-segment'),
        segments: const {
          SpendingSegment.spent: 'Spent',
          SpendingSegment.monthly: 'Monthly',
        },
        selected: _segment,
        onChanged: (s) => setState(() => _segment = s),
      ),
    ),
    if (!view.accounts.any((a) => !a.archived))
      const _Notice('Add an account before recording transactions.'),
    if (!view.categories.any((c) => !c.archived))
      const _Notice(
        'Add a category for expenses and income. Transfers need two accounts.',
      ),
    if (_segment == SpendingSegment.monthly)
      MonthlyPaymentsSection(
        controller: widget.controller,
        year: int.parse(_month.substring(0, 4)),
        month: int.parse(_month.substring(5, 7)),
      )
    else
      SpentView(
        view: view,
        data: spentMonth(view, _month, summary),
        money: _money,
        busy: widget.controller.saving,
        onEdit: (t) => _open(_EditorKind.transaction, entity: t),
        onSeeAll: () => _openList(),
        onFilter: () => _openList(filtersOpen: true),
        onSelect: () => _openList(selecting: true),
        onClaims: () => _openList(
          allMonths: true,
          filter: SpendingFilter(claimTypes: claimTypeLabels.keys.toSet()),
        ),
      ),
  ];

  void _openList({
    bool filtersOpen = false,
    bool selecting = false,
    bool allMonths = false,
    SpendingFilter filter = const SpendingFilter(),
  }) => unawaited(
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => SpendingListPage(
          controller: widget.controller,
          month: _month,
          onOpen: (t) => _open(_EditorKind.transaction, entity: t),
          initialFilter: filter,
          initialFiltersOpen: filtersOpen,
          initialSelecting: selecting,
          initialAllMonths: allMonths,
        ),
      ),
    ),
  );

  /// RN CornerFab "+ Add" (BudgetScreen.tsx useCornerAction, testID
  /// budget-add-menu): opens the add sheet with the existing add flows.
  Widget _addFab() => SpendingAddFab(
    onPressed: widget.controller.saving ? null : _openAddSheet,
  );

  Future<void> _openAddSheet() async {
    // RN BudgetAddActionsSheet.tsx:124-185 (variant "spent"): content sheet
    // titled "Add a spending", ✕ close, AddActionRow list with gap md.
    // Account / category rows are the Flutter add flows the RN sheet has no
    // row for; receipt, return and AI rows are not ported (NOTES D1).
    final kind = await showSbSheet<_EditorKind>(
      context: context,
      builder: (sheet) => SbSheetScaffold(
        title: 'Add a spending',
        closeKey: const ValueKey('budget-add-actions-close'),
        gap: SbSpace.md,
        children: [
          for (final (kind, label, description, icon) in const [
            (
              _EditorKind.transaction,
              'Add Manually',
              'Enter the amount, date and category yourself',
              Icons.payments_outlined,
            ),
            (
              _EditorKind.account,
              'Add account',
              'Track a chequing, savings, credit or cash balance',
              Icons.account_balance_wallet_outlined,
            ),
            (
              _EditorKind.category,
              'Add category',
              'Group spendings under a new budget category',
              Icons.category_outlined,
            ),
          ])
            SbActionRow(
              key: ValueKey('add-sheet-${kind.name}'),
              icon: icon,
              title: label,
              description: description,
              onTap: () => Navigator.of(sheet).pop(kind),
            ),
        ],
      ),
    );
    if (kind != null && mounted) await _open(kind);
  }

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
              '${t.fields['payee'] ?? _titleCase(t.kind)} · ${_money(t.amount)}',
            ),
            subtitle: Text(
              '${formatIsoMonthDay(t.date)} · ${accountName(t.accountId)}\n${t.kind == 'transfer' ? 'To ${accountName(t.toAccountId)} · Excluded from totals' : view.categories.where((c) => c.id == t.categoryId).firstOrNull?.name ?? 'Unavailable category'}',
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
