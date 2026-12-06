import 'package:material_ui/material_ui.dart';

import '../domain/budget_controller.dart';
import '../domain/money.dart';
import '../domain/operations.dart';
import '../domain/state.dart';
import '../domain/validation.dart';
import '../ui_kit/format.dart';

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
  final _search = TextEditingController();
  late var _filter = widget.initialFilter;
  late bool _allMonths = widget.initialAllMonths;
  late bool _selecting = widget.initialSelecting;
  final _selected = <String>{};
  String? _error;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  BudgetController get _budget => widget.controller;

  /// RN budgetFormat.ts formatBudgetCurrency (whole units).
  String _money(Money m) =>
      formatMoney(m, displayCurrency: _budget.view.currency);

  /// RN formatMoney(cents, {decimals: 2}) for extras and claims.
  String _cents(Money m) =>
      formatMoney(m, decimals: 2, displayCurrency: _budget.view.currency);

  List<BudgetEntity> _rows(BudgetView view) {
    final known = {for (final c in view.categories) c.id};
    return applySpendingFilter(
      view.transactions.where(
        (t) => _allMonths || t.date.startsWith('${widget.month}-'),
      ),
      _filter,
      knownCategoryIds: known,
      categoryNames: {for (final c in view.categories) c.id: c.name},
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
        // BudgetSpendingsView.tsx:757.
        title: Text('Delete $count selected spending${count > 1 ? 's' : ''}?'),
        content: const Text(
          'This removes them and updates balances and monthly totals.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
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
    final edit = await showDialog<BulkEdit>(
      context: context,
      builder: (_) => _BulkEditDialog(
        view: view,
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
              TextField(
                key: const ValueKey('spending-search'),
                controller: _search,
                decoration: const InputDecoration(
                  labelText: 'Search spendings',
                  prefixIcon: Icon(Icons.search),
                ),
                onChanged: (value) =>
                    setState(() => _filter = _filter.copyWith(query: value)),
              ),
              const SizedBox(height: 8),
              _filters(view, active),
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

  Widget _filters(BudgetView view, int active) {
    final tags = summarizeTags(view.transactions);
    Widget chip(String label, bool selected, VoidCallback onTap) => FilterChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) => setState(onTap),
    );
    Set<String> toggled(Set<String> set, String value) =>
        set.contains(value) ? ({...set}..remove(value)) : {...set, value};
    return ExpansionTile(
      key: const ValueKey('spending-filters'),
      initiallyExpanded: widget.initialFiltersOpen,
      tilePadding: EdgeInsets.zero,
      title: Text(active == 0 ? 'Filters' : 'Filters ($active)'),
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            chip('All months', _allMonths, () => _allMonths = !_allMonths),
            for (final sort in SpendingSort.values)
              ChoiceChip(
                label: Text(spendingSortLabels[sort]!),
                selected: _filter.sort == sort,
                onSelected: (_) =>
                    setState(() => _filter = _filter.copyWith(sort: sort)),
              ),
          ],
        ),
        const Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text('Categories'),
          ),
        ),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final (id, name) in [
              for (final c in view.categories) (c.id, c.name),
              (uncategorizedKey, 'No category'),
            ])
              chip(
                name,
                _filter.categoryIds.contains(id),
                () => _filter = _filter.copyWith(
                  categoryIds: toggled(_filter.categoryIds, id),
                ),
              ),
          ],
        ),
        if (tags.isNotEmpty) ...[
          const Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text('Tags'),
            ),
          ),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final tag in tags)
                chip(
                  '#${tag.name}',
                  _filter.tagKeys.contains(tag.key),
                  () => _filter = _filter.copyWith(
                    tagKeys: toggled(_filter.tagKeys, tag.key),
                  ),
                ),
            ],
          ),
        ],
        const Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text('Claims'),
          ),
        ),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final entry in claimTypeLabels.entries)
              chip(
                '${entry.value} claim',
                _filter.claimTypes.contains(entry.key),
                () => _filter = _filter.copyWith(
                  claimTypes: toggled(_filter.claimTypes, entry.key),
                ),
              ),
          ],
        ),
        if (active > 0)
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: () => setState(() {
                _search.clear();
                _filter = const SpendingFilter();
              }),
              child: const Text('Clear filters'),
            ),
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
class _BulkEditDialog extends StatefulWidget {
  const _BulkEditDialog({required this.view, required this.selectionTags});
  final BudgetView view;
  final List<({String key, String name, int count})> selectionTags;

  @override
  State<_BulkEditDialog> createState() => _BulkEditDialogState();
}

class _BulkEditDialogState extends State<_BulkEditDialog> {
  String _field = 'category';
  String? _categoryId;
  final _text = TextEditingController();
  final _remove = <String>{};
  String? _error;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _apply() {
    final value = _text.text.trim();
    final BulkEdit? edit = switch (_field) {
      'category' => _categoryId == null ? null : BulkCategory(_categoryId!),
      'date' => isIsoDate(value) ? BulkDate(value) : null,
      'name' => value.isEmpty ? null : BulkRename(value),
      _ => BulkTags(add: parseTagInput(value), remove: [..._remove]),
    };
    final error = switch (_field) {
      'category' when edit == null => 'Choose a category.',
      'date' when edit == null => 'Enter a valid date as YYYY-MM-DD.',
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
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Edit selected'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DropdownButtonFormField<String>(
            key: ValueKey('Bulk field-$_field'),
            initialValue: _field,
            decoration: const InputDecoration(labelText: 'Field'),
            items: const [
              DropdownMenuItem(value: 'category', child: Text('Category')),
              DropdownMenuItem(value: 'date', child: Text('Date')),
              DropdownMenuItem(value: 'name', child: Text('Name')),
              DropdownMenuItem(value: 'tags', child: Text('Tags')),
            ],
            onChanged: (value) => setState(() {
              _field = value!;
              _text.clear();
              _error = null;
            }),
          ),
          const SizedBox(height: 12),
          if (_field == 'category')
            DropdownButtonFormField<String>(
              key: ValueKey('Bulk category-$_categoryId'),
              initialValue: _categoryId,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Category'),
              items: [
                for (final c in widget.view.categories.where(
                  (c) => !c.archived,
                ))
                  DropdownMenuItem(value: c.id, child: Text(c.name)),
              ],
              onChanged: (value) => setState(() => _categoryId = value),
            )
          else
            TextField(
              key: const ValueKey('field-bulkValue'),
              controller: _text,
              decoration: InputDecoration(
                labelText: switch (_field) {
                  'date' => 'New date (YYYY-MM-DD)',
                  'name' => 'New name',
                  _ => 'Add tags (comma-separated)',
                },
              ),
            ),
          if (_field == 'tags' && widget.selectionTags.isNotEmpty) ...[
            const Padding(
              padding: EdgeInsets.only(top: 12),
              child: Text('Remove tags'),
            ),
            Wrap(
              spacing: 8,
              children: [
                for (final tag in widget.selectionTags)
                  FilterChip(
                    label: Text('#${tag.name} (${tag.count})'),
                    selected: _remove.contains(tag.name),
                    onSelected: (on) => setState(
                      () =>
                          on ? _remove.add(tag.name) : _remove.remove(tag.name),
                    ),
                  ),
              ],
            ),
          ],
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                _error!,
                key: const ValueKey('bulk-error'),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: _apply, child: const Text('Apply')),
    ],
  );
}
