import 'package:material_ui/material_ui.dart';

import '../domain/budget_controller.dart';
import '../domain/money.dart';
import '../domain/operations.dart';
import '../domain/state.dart';
import '../ui_kit/format.dart';
import '../ui_kit/sheets.dart';
import 'spending_filter_sheet.dart';
import '../theme/sb_theme.dart';

/// Spent list with search, category/tag/claim filters, sort and bulk
/// edit/delete (RN e112797 BudgetSpendingsView Spent tab, spendingFilters.ts,
/// BudgetSpendingFilterSheet.tsx, BudgetBulkEditSheet.tsx).
///
/// Entry point for the budget home: push it from the Spending tab and pass
/// [onOpen] to open the existing transaction editor for a row.
class SpendingListPage extends StatefulWidget {
  const SpendingListPage({
    super.key,
    required this.controller,
    required this.month,
    this.onOpen,
    this.initialFilter = const SpendingFilter(),
    this.initialFiltersOpen = false,
    this.initialSelecting = false,
    this.initialAllMonths = false,
  });

  final BudgetController controller;

  /// `YYYY-MM` shown until "All months" is chosen.
  final String month;
  final void Function(BudgetEntity transaction)? onOpen;

  /// Starting filter, e.g. one category when opened from a Home
  /// "Spending by category" row (RN onCategoryPress drill-down).
  final SpendingFilter initialFilter;

  /// Spending tab entry points (U5): RN "Filter" opens the filter sheet,
  /// "Select" starts multi-select, the claims link spans every month.
  final bool initialFiltersOpen, initialSelecting, initialAllMonths;

  @override
  State<SpendingListPage> createState() => _SpendingListPageState();
}

class _SpendingListPageState extends State<SpendingListPage> {
  late var _filter = widget.initialFilter;
  late bool _allMonths = widget.initialAllMonths;
  late bool _selecting = widget.initialSelecting;
  final _selected = <String>{};
  String? _error;

  @override
  void initState() {
    super.initState();
    // Spending tab "Filter" pill (U5) lands here with the sheet open.
    if (widget.initialFiltersOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _openFilter();
      });
    }
  }

  BudgetController get _budget => widget.controller;

  /// RN budgetFormat.ts formatBudgetCurrency (whole units).
  String _money(Money m) =>
      formatMoney(m, displayCurrency: _budget.view.currency);

  /// RN formatMoney(cents, {decimals: 2}) for extras and claims.
  String _cents(Money m) =>
      formatMoney(m, decimals: 2, displayCurrency: _budget.view.currency);

  List<BudgetEntity> _rows(BudgetView view, [SpendingFilter? filter]) {
    final known = {for (final c in view.categories) c.id};
    return applySpendingFilter(
      _scope(view),
      filter ?? _filter,
      knownCategoryIds: known,
      categoryNames: {for (final c in view.categories) c.id: c.name},
    );
  }

  /// Live expenses of the month (or every month) before filtering — RN
  /// spentExpenses.
  List<BudgetEntity> _scope(BudgetView view) => applySpendingFilter(
    view.transactions.where(
      (t) => _allMonths || t.date.startsWith('${widget.month}-'),
    ),
    const SpendingFilter(),
  );

  /// RN BudgetSpendingsView.tsx:486-522 sheet options: "No category" first
  /// (even at zero), then categories by count then name; claim types and
  /// tags present in scope.
  Future<void> _openFilter() {
    final view = _budget.view;
    final spent = _scope(view);
    final known = {for (final c in view.categories) c.id};
    final counts = <String, int>{};
    for (final t in spent) {
      final id = spendingCategoryKey(t.categoryId, known);
      counts[id] = (counts[id] ?? 0) + 1;
    }
    final names = {for (final c in view.categories) c.id: c.name};
    final named =
        [
          for (final MapEntry(:key, :value) in counts.entries)
            if (key != uncategorizedKey)
              (id: key, name: names[key] ?? key, count: value),
        ]..sort((a, b) {
          final byCount = b.count - a.count;
          return byCount != 0 ? byCount : a.name.compareTo(b.name);
        });
    final tags =
        [
          for (final t in summarizeTags(spent))
            (id: t.key, name: t.name, count: t.count),
        ]..sort((a, b) {
          final byCount = b.count - a.count;
          return byCount != 0 ? byCount : a.name.compareTo(b.name);
        });
    return showSpendingFilterSheet(
      context: context,
      filter: _filter,
      onChange: (next) => setState(() => _filter = next),
      categories: [
        (
          id: uncategorizedKey,
          name: 'No category',
          count: counts[uncategorizedKey] ?? 0,
        ),
        ...named,
      ],
      tags: tags,
      claims: [
        for (final MapEntry(:key, :value) in claimTypeLabels.entries)
          if (spent.where((t) => t.claimType == key).length case final n
              when n > 0)
            (id: key, name: value, count: n),
      ],
      matching: (f) => _rows(view, f).length,
      total: spent.length,
      allMonths: _allMonths,
      onAllMonths: (all) => setState(() => _allMonths = all),
    );
  }

  Future<void> _guard(Future<void> Function() action) async {
    if (_budget.saving || _budget.locked) return;
    setState(() => _error = null);
    try {
      await action();
    } catch (error) {
      if (mounted && !_budget.locked) {
        setState(
          () => _error = error is DomainException
              ? 'Check the entered fields: $error'
              : 'Could not update the selected spendings. '
                    'Your last saved budget is unchanged.',
        );
      }
    }
  }

  void _exitSelection() => setState(() {
    _selecting = false;
    _selected.clear();
  });

  Future<void> _bulkDelete() async {
    final count = _selected.length;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        // RN Alert.alert (BudgetSpendingsView.tsx:755-768): title, count
        // message, Cancel / destructive Delete.
        title: const Text('Delete spendings'),
        content: Text(
          'Delete $count selected spending${count > 1 ? 's' : ''}?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(
              'Delete',
              style: TextStyle(color: SbTheme.of(context).errorText),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _guard(() async {
      await _budget.bulkDeleteSpendings({..._selected});
      if (mounted) _exitSelection();
    });
  }

  Future<void> _bulkEdit(BudgetView view) async {
    final edit = await showSbSheet<BulkEdit>(
      context: context,
      builder: (_) => _BulkEditDialog(
        view: view,
        count: _selected.length,
        firstDate: view.transactions
            .where((t) => _selected.contains(t.id))
            .map((t) => t.date)
            .firstOrNull,
        selectionTags: tagsOnSelection(view.transactions, _selected),
      ),
    );
    if (edit == null || !mounted) return;
    await _guard(() async {
      await _budget.bulkEditSpendings({..._selected}, edit);
      if (mounted) _exitSelection();
    });
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _budget,
    builder: (context, _) {
      if (_budget.locked) {
        return const Scaffold(body: Center(child: Text('Budget locked')));
      }
      final view = _budget.view;
      final rows = _rows(view);
      _selected.retainAll(rows.map((t) => t.id));
      final busy = _budget.saving;
      final active = activeFilterCount(_filter);
      return Scaffold(
        appBar: AppBar(
          title: Text(_selecting ? '${_selected.length} selected' : 'Spent'),
          actions: [
            if (_selecting)
              IconButton(
                tooltip: 'Select all',
                onPressed: busy
                    ? null
                    : () => setState(
                        () => _selected.addAll(rows.map((t) => t.id)),
                      ),
                icon: const Icon(Icons.select_all),
              ),
            TextButton(
              key: const ValueKey('toggle-select'),
              onPressed: busy
                  ? null
                  : () => _selecting
                        ? _exitSelection()
                        : setState(() => _selecting = true),
              child: Text(_selecting ? 'Done' : 'Select'),
            ),
          ],
        ),
        bottomNavigationBar: _selecting
            ? SafeArea(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: busy || _selected.isEmpty
                              ? null
                              : () => _bulkEdit(view),
                          icon: const Icon(Icons.edit_outlined),
                          label: Text('Edit ${_selected.length}'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: busy || _selected.isEmpty
                              ? null
                              : _bulkDelete,
                          icon: const Icon(Icons.delete_outline),
                          label: Text('Delete ${_selected.length}'),
                        ),
                      ),
                    ],
                  ),
                ),
              )
            : null,
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            children: [
              if (busy)
                const LinearProgressIndicator(semanticsLabel: 'Saving budget'),
              _toolbar(rows.length, _scope(view).length, active),
              _summary(view),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    _error!,
                    key: const ValueKey('spending-error'),
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              if (rows.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 24),
                  child: Text('No spendings match.'),
                ),
              for (final t in rows) _row(view, t),
            ],
          ),
        ),
      );
    },
  );

  /// RN SectionToolbar Filter pill (BudgetSpendingsView.tsx:2456-2530):
  /// primary@8 % pill, options glyph, "Filter", solid badge with the active
  /// count; "N of M" at the row's end while filtered (:1650-1652).
  Widget _toolbar(int shown, int total, int active) {
    final primary = Theme.of(context).colorScheme.primary;
    final onPrimary = Theme.of(context).colorScheme.onPrimary;
    final sb = SbTheme.of(context);
    return Row(
      children: [
        Semantics(
          button: true,
          label: active > 0 ? 'Filter, $active active' : 'Filter and sort',
          excludeSemantics: true,
          child: Material(
            color: primary.withAlpha(0x14),
            borderRadius: BorderRadius.circular(14),
            child: InkWell(
              key: const ValueKey('spending-filters'),
              borderRadius: BorderRadius.circular(14),
              onTap: _budget.saving ? null : _openFilter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.tune, size: 14, color: primary),
                      const SizedBox(width: SbSpace.xs),
                      Text(
                        'Filter',
                        style: SbType.footnote.style.copyWith(
                          fontWeight: FontWeight.w600,
                          color: primary,
                        ),
                      ),
                      if (active > 0) ...[
                        const SizedBox(width: SbSpace.xs),
                        Container(
                          key: const ValueKey('spending-filters-badge'),
                          constraints: const BoxConstraints(minWidth: 18),
                          padding: const EdgeInsets.symmetric(horizontal: 5),
                          decoration: BoxDecoration(
                            color: primary,
                            borderRadius: BorderRadius.circular(SbRadius.full),
                          ),
                          child: Text(
                            '$active',
                            textAlign: TextAlign.center,
                            style: SbType.caption2.style.copyWith(
                              fontWeight: FontWeight.w700,
                              color: onPrimary,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        const Spacer(),
        if (active > 0)
          Text(
            '$shown of $total',
            key: const ValueKey('spending-filters-count'),
            style: SbType.footnote.style.copyWith(color: sb.textSecondary),
          ),
      ],
    );
  }

  Widget _summary(BudgetView view) {
    final extras = _allMonths ? null : spendingExtras(view, widget.month);
    final claims = calculateClaimStats(view.transactions, view.currency);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Text(
        [
          // RN BudgetSpendingExtraBanner.tsx / BudgetClaimsScreen.tsx: cents.
          if (extras != null) 'Saved on discounts ${_cents(extras.saved)}',
          if (extras != null) 'Tax ${_cents(extras.tax)}',
          if (claims.count > 0)
            'Claims outstanding ${_cents(claims.outstanding)}',
        ].join(' · '),
        key: const ValueKey('spending-summary'),
      ),
    );
  }

  Widget _row(BudgetView view, BudgetEntity t) {
    final category =
        view.categories.where((c) => c.id == t.categoryId).firstOrNull?.name ??
        'No category';
    final payee = t.fields['payee'] as String? ?? 'Expense';
    final details = [
      // RN BudgetAllSpendingScreen.tsx rows: "Nov 30, 2026".
      formatIsoMonthDay(t.date, withYear: true),
      category,
      if (t.tags.isNotEmpty) t.tags.map((tag) => '#$tag').join(' '),
      if (t.isClaim) claimStatusLabels[claimStatus(t)]!,
      if (t.saved.minor > 0) 'Saved ${_cents(t.saved)}',
    ].join(' · ');
    final selected = _selected.contains(t.id);
    if (_selecting) {
      return CheckboxListTile(
        key: ValueKey('select-${t.id}'),
        value: selected,
        onChanged: _budget.saving
            ? null
            : (value) => setState(
                () => value == true
                    ? _selected.add(t.id)
                    : _selected.remove(t.id),
              ),
        title: Text('$payee · ${_money(t.netAmount)}'),
        subtitle: Text(details),
      );
    }
    return Card(
      child: ListTile(
        key: ValueKey('spending-${t.id}'),
        title: Text('$payee · ${_money(t.netAmount)}'),
        subtitle: Text(details),
        onTap: widget.onOpen == null || _budget.saving
            ? null
            : () => widget.onOpen!(t),
      ),
    );
  }
}

/// One field, one value, every selected spending (BudgetBulkEditSheet.tsx).
/// RN BudgetBulkEditSheet.tsx: one sheet that steps from a menu of fields
/// (:134-160, FIELDS :28-34) into that field's input, titled "Edit N
/// spendings" / "Field for N spendings" (:86-88) under the OverlaySheetHeader
/// (:118), with an "All fields" back row (:120-132). Category rows apply on
/// tap (:228-236); date is an inline calendar (:52-54, :306-322).
class _BulkEditDialog extends StatefulWidget {
  const _BulkEditDialog({
    required this.view,
    required this.count,
    required this.selectionTags,
    this.firstDate,
  });
  final BudgetView view;
  final int count;
  final String? firstDate;
  final List<({String key, String name, int count})> selectionTags;

  @override
  State<_BulkEditDialog> createState() => _BulkEditDialogState();
}

const _bulkFields = [
  ('category', 'Category', Icons.sell_outlined, 'Move them to one category'),
  (
    'date',
    'Date',
    Icons.calendar_today_outlined,
    'Set the same day of purchase',
  ),
  ('name', 'Name', Icons.edit_outlined, 'Give them all the same name'),
  (
    'tags',
    'Tags',
    Icons.local_offer_outlined,
    'Add or remove a tag on all of them',
  ),
];

class _BulkEditDialogState extends State<_BulkEditDialog> {
  String? _step;
  late DateTime _date =
      DateTime.tryParse(widget.firstDate ?? '') ?? DateTime.now();
  final _text = TextEditingController();
  final _remove = <String>{};
  String? _error;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  String get _noun => '${widget.count} spending${widget.count == 1 ? '' : 's'}';

  void _apply() {
    final value = _text.text.trim();
    final BulkEdit? edit = switch (_step) {
      'date' => BulkDate(localDateKey(_date)),
      'name' => value.isEmpty ? null : BulkRename(value),
      _ => BulkTags(add: parseTagInput(value), remove: [..._remove]),
    };
    final error = switch (_step) {
      // A spending must keep a name (bulkEditSpendings.ts:37-39).
      'name' when edit == null => 'Enter a name.',
      'tags' when bulkTagChange(edit!) == null =>
        'Add or remove at least one tag.',
      _ => null,
    };
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    Navigator.pop(context, edit);
  }

  @override
  Widget build(BuildContext context) {
    final sb = SbTheme.of(context);
    final accent = Theme.of(context).colorScheme.primary;
    final step = _step;
    final label = _bulkFields.where((f) => f.$1 == step).firstOrNull?.$2;
    Widget applyButton() => FilledButton(
      key: const ValueKey('budget-bulk-edit-apply'),
      onPressed: _apply,
      style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
      child: Text('Apply to $_noun'),
    );
    return SbSheetScaffold(
      title: step == null ? 'Edit $_noun' : '$label for $_noun',
      closeKey: const ValueKey('budget-bulk-edit-close'),
      gap: step == null ? 0 : SbSpace.base,
      children: [
        if (step == null)
          for (final (field, title, icon, hint) in _bulkFields)
            SbActionRow(
              key: ValueKey('budget-bulk-edit-$field'),
              plain: true,
              icon: icon,
              title: title,
              description: hint,
              onTap: () => setState(() {
                _step = field;
                _text.clear();
                _error = null;
              }),
            )
        else ...[
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const ValueKey('budget-bulk-edit-back'),
              onPressed: () => setState(() {
                _step = null;
                _error = null;
              }),
              style: TextButton.styleFrom(
                foregroundColor: accent,
                padding: EdgeInsets.zero,
                textStyle: SbType.subheadline.style.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              icon: const Icon(Icons.chevron_left, size: SbMetrics.iconSm),
              label: const Text('All fields'),
            ),
          ),
          if (step == 'category')
            Column(
              children: [
                for (final c in widget.view.categories.where(
                  (c) => !c.archived,
                ))
                  Container(
                    decoration: BoxDecoration(
                      border: Border(
                        bottom: BorderSide(
                          color: sb.borderColor,
                          width: sbHairline,
                        ),
                      ),
                    ),
                    child: ListTile(
                      key: ValueKey('budget-bulk-edit-category-${c.id}'),
                      contentPadding: EdgeInsets.zero,
                      leading: CircleAvatar(
                        radius: 16,
                        backgroundColor: accent.withValues(alpha: 0.13),
                        child: Icon(
                          Icons.sell_outlined,
                          size: 16,
                          color: accent,
                        ),
                      ),
                      title: Text(c.name, style: SbType.body.style),
                      onTap: () => Navigator.pop(context, BulkCategory(c.id)),
                    ),
                  ),
              ],
            )
          else if (step == 'date') ...[
            CalendarDatePicker(
              key: const ValueKey('budget-bulk-edit-date'),
              initialDate: _date,
              firstDate: DateTime(2000),
              lastDate: DateTime(2100, 12, 31),
              onDateChanged: (date) => setState(() => _date = date),
            ),
            applyButton(),
          ] else ...[
            TextField(
              key: const ValueKey('field-bulkValue'),
              controller: _text,
              decoration: InputDecoration(
                labelText: step == 'name' ? 'New name' : 'Add tags',
                hintText: step == 'name' ? 'New name' : 'Comma-separated',
              ),
            ),
            if (step == 'tags' && widget.selectionTags.isNotEmpty) ...[
              const SbFieldLabel('Remove tags'),
              Wrap(
                spacing: 8,
                children: [
                  for (final tag in widget.selectionTags)
                    FilterChip(
                      label: Text('#${tag.name} (${tag.count})'),
                      selected: _remove.contains(tag.name),
                      onSelected: (on) => setState(
                        () => on
                            ? _remove.add(tag.name)
                            : _remove.remove(tag.name),
                      ),
                    ),
                ],
              ),
            ],
            if (_error != null)
              Text(
                _error!,
                key: const ValueKey('bulk-error'),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            applyButton(),
          ],
        ],
      ],
    );
  }
}
