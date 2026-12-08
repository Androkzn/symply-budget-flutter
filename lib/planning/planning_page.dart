import 'package:material_ui/material_ui.dart';

import '../domain/budget.dart';
import '../budget_ui/category_picker_sheet.dart';
import '../domain/budget_controller.dart';
import '../theme/sb_theme.dart';
import '../ui_kit/sheets.dart';
import '../ui_kit/format.dart';
import 'planning_actions.dart';

/// Planning tools (SB-PLAN-1): month overview, year caps + year setup,
/// sub-budgets, timeline and the all-planned explorer. Every figure is read
/// from [planningMonth] / [yearPlan] / [planningTimeline], which share the
/// dashboard's `monthSummary`. The parent owns navigation and the controller.
class PlanningPage extends StatefulWidget {
  const PlanningPage({
    required this.controller,
    this.initialMonth,
    this.initialTab = 0,
    super.key,
  });
  final BudgetController controller;

  /// Tab opened first: 0 Overview, 1 Year (monthly caps), 2 Sub-budgets,
  /// 3 Timeline, 4 All planned.
  final int initialTab;

  /// `YYYY-MM`; defaults to the controller's current month.
  final String? initialMonth;

  @override
  State<PlanningPage> createState() => _PlanningPageState();
}

const _monthNames = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];

String _message(Object error) => error is DomainException
    ? error.errors.map((e) => '${e.field}: ${e.code}').join(', ')
    : error is FormatException
    ? error.message
    : error is ArgumentError
    ? '${error.message}'
    : '$error';

Future<bool> _run(BuildContext context, Future<void> Function() action) async {
  try {
    await action();
    return true;
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(_message(e))));
    }
    return false;
  }
}

/// RN budgetFormat.ts formatBudgetCurrencyRange (formatMoneyRange): one
/// figure when the ends agree, both in RN money format.
String _range(Money min, Money max) =>
    min == max ? formatMoney(min) : '${formatMoney(min)} – ${formatMoney(max)}';

String _itemRange(PlannedItem i, String currency) => _range(
  i.estimatedMin ?? i.estimatedMax ?? Money(0, currency: currency),
  i.committed(currency),
);

/// `12.5` → 1250 basis points; 0-100 with at most two decimals.
int? parsePercentBps(String text) {
  final m = RegExp(r'^(\d{1,3})(?:\.(\d{1,2}))?$').firstMatch(text.trim());
  if (m == null) return null;
  final bps = int.parse(m[1]!) * 100 + int.parse((m[2] ?? '').padRight(2, '0'));
  return bps <= 10000 ? bps : null;
}

String _percent(int bps) {
  final frac = bps % 100;
  return '${bps ~/ 100}${frac == 0 ? '' : '.${frac.toString().padLeft(2, '0').replaceAll(RegExp(r'0$'), '')}'}%';
}

const _priorityLabels = {
  'critical': 'Critical',
  'high': 'High',
  'medium': 'Medium',
  'low': 'Low',
};
const _statusLabels = {
  'planned': 'Planned',
  'in_progress': 'In progress',
  'completed': 'Completed',
  'deferred': 'Deferred',
  'cancelled': 'Cancelled',
};

class _PlanningPageState extends State<PlanningPage> {
  late String _month = widget.initialMonth ?? widget.controller.currentMonth;
  final _caps = <int, TextEditingController>{};
  int? _capsYear;
  PlanningRange _range0 = PlanningRange.month;
  PlanningSort _sort = PlanningSort.recent;
  String _category = 'all';
  final _query = TextEditingController();

  int get _year => int.parse(_month.substring(0, 4));
  int get _m => int.parse(_month.substring(5));
  BudgetController get _c => widget.controller;

  @override
  void dispose() {
    for (final c in _caps.values) {
      c.dispose();
    }
    _query.dispose();
    super.dispose();
  }

  void _shift(int delta) {
    final next = DateTime.utc(_year, _m + delta);
    if (next.year < 1 || next.year > 9999) return;
    setState(() => _month = next.toIso8601String().substring(0, 7));
  }

  /// Saved cap text per month, `''` when unset (BudgetMonthlyCapsScreen.tsx:49-52).
  String _savedText(YearPlan plan, int m) =>
      plan.months[m - 1].cap?.toDecimalString() ?? '';

  void _syncCaps(YearPlan plan) {
    if (_capsYear == plan.year) return;
    _capsYear = plan.year;
    // Fresh controllers: setting text on live ones would notify mid-build.
    final old = _caps.values.toList();
    _caps
      ..clear()
      ..addAll({
        for (var m = 1; m <= 12; m++)
          m: TextEditingController(text: _savedText(plan, m)),
      });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final c in old) {
        c.dispose();
      }
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _c,
    builder: (context, _) {
      if (_c.locked) {
        return const Scaffold(body: Center(child: Text('Budget locked')));
      }
      final view = _c.view;
      final month = planningMonth(view, _month);
      final plan = yearPlan(view, _year);
      _syncCaps(plan);
      return DefaultTabController(
        length: 5,
        initialIndex: widget.initialTab,
        child: Scaffold(
          appBar: AppBar(
            title: const Text('Planning tools'),
            bottom: const TabBar(
              isScrollable: true,
              tabs: [
                Tab(text: 'Overview'),
                Tab(text: 'Year'),
                Tab(text: 'Sub-budgets'),
                Tab(text: 'Timeline'),
                Tab(text: 'All planned'),
              ],
            ),
          ),
          body: Column(
            children: [
              if (_c.saving)
                const LinearProgressIndicator(semanticsLabel: 'Saving budget'),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton(
                    tooltip: 'Previous month',
                    onPressed: _c.saving ? null : () => _shift(-1),
                    icon: const Icon(Icons.chevron_left),
                  ),
                  Flexible(
                    child: Text(
                      '${_monthNames[_m - 1]} $_year',
                      key: const Key('planning-month'),
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Next month',
                    onPressed: _c.saving ? null : () => _shift(1),
                    icon: const Icon(Icons.chevron_right),
                  ),
                ],
              ),
              Expanded(
                child: TabBarView(
                  children: [
                    _list(_overview(month)),
                    _list(_yearTab(plan)),
                    _list(_subBudgetsTab(month)),
                    _list(_timelineTab(planningTimeline(view))),
                    _list(_allPlannedTab(view)),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    },
  );

  Widget _list(List<Widget> children) => ListView(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
    children: children,
  );

  Widget _tile(String label, String value, String key) => SizedBox(
    width: 200,
    child: Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label),
            const SizedBox(height: 6),
            Text(
              value,
              key: ValueKey(key),
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _heading(String text) => Padding(
    padding: const EdgeInsets.only(top: 16, bottom: 6),
    child: Semantics(
      header: true,
      child: Text(text, style: Theme.of(context).textTheme.titleMedium),
    ),
  );

  // --------------------------------------------------------------- overview

  List<Widget> _overview(PlanningMonth p) {
    final sub = p.subBudgets;
    return [
      Wrap(
        spacing: 8,
        runSpacing: 4,
        children: [
          _tile(
            'Monthly cap',
            p.cap == null ? 'Not set' : formatMoney(p.cap!),
            'plan-Cap',
          ),
          _tile('Spent', formatMoney(p.spent), 'plan-Spent'),
          _tile('Remaining', formatMoney(p.remaining), 'plan-Remaining'),
          _tile('Category budgets', formatMoney(p.budgeted), 'plan-Budgeted'),
          _tile(
            'Planned this month',
            formatMoney(p.committed),
            'plan-Committed',
          ),
          _tile('Income', formatMoney(p.income), 'plan-Income'),
        ],
      ),
      const Text(
        'Spent, category budgets and income are the dashboard totals for '
        'this month; remaining is the monthly cap minus spent.',
      ),
      _heading('Sub-budgets'),
      Text(
        sub.entries.isEmpty
            ? 'No sub-budgets for this month.'
            : '${sub.entries.length} capped · ${formatMoney(sub.totalCap)} of '
                  '${formatMoney(sub.plannedBudget)}',
        key: const ValueKey('plan-SubBudgets'),
      ),
      if (sub.overAllocatedBy.minor > 0)
        Text(
          'Over-allocated by ${formatMoney(sub.overAllocatedBy)}',
          key: const ValueKey('plan-OverAllocated'),
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
      _heading('Planned spending this month'),
      if (p.openItems.isEmpty) const Text('Nothing planned for this month.'),
      for (final i in p.openItems) _itemTile(i, p.currency),
    ];
  }

  // ------------------------------------------------------------------ year

  List<Widget> _yearTab(YearPlan plan) {
    final pending = [
      for (var m = 1; m <= 12; m++)
        if (_caps[m]!.text.trim() != _savedText(plan, m)) m,
    ];
    final selectedCap = plan.months[_m - 1].cap;
    return [
      Text(
        plan.setCount > 0
            ? '${plan.setCount} of 12 months set · ${formatMoney(plan.annualCap)} '
                  'planned for ${plan.year}'
            : '0 of 12 months set',
        key: const ValueKey('year-summary'),
      ),
      Text(
        'Spent in ${plan.year}: ${formatMoney(plan.annualSpent)}',
        key: const ValueKey('year-spent'),
      ),
      const SizedBox(height: 8),
      for (var m = 1; m <= 12; m++)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  key: ValueKey('field-cap-$m'),
                  controller: _caps[m],
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    labelText:
                        '${_monthNames[m - 1]} ${plan.year} (${plan.currency})',
                    helperText: 'Spent ${plan.months[m - 1].spent}',
                  ),
                ),
              ),
            ],
          ),
        ),
      FilledButton(
        onPressed: pending.isEmpty || _c.saving
            ? null
            : () => _saveCaps(plan, pending),
        child: Text(
          pending.isEmpty
              ? 'Save'
              : 'Save ${pending.length} month${pending.length == 1 ? '' : 's'}',
        ),
      ),
      if (selectedCap != null && _m < 12) ...[
        const SizedBox(height: 8),
        OutlinedButton(
          onPressed: _c.saving
              ? null
              : () => _applyRest(plan.year, _m, selectedCap),
          child: Text('Same as ${_monthNames[_m - 1]} for rest of year'),
        ),
        OutlinedButton(
          onPressed: _c.saving
              ? null
              : () => Navigator.of(context).push<void>(
                  MaterialPageRoute(
                    builder: (_) => YearSetupPage(
                      controller: _c,
                      year: plan.year,
                      fromMonth: _m,
                      plannedBudget: selectedCap,
                    ),
                  ),
                ),
          child: Text('Set budgets for ${plan.year}'),
        ),
      ],
    ];
  }

  Future<void> _saveCaps(YearPlan plan, List<int> pending) async {
    final edits = <int, Money>{};
    for (final m in pending) {
      try {
        final cents = Money.parse(_caps[m]!.text, plan.currency);
        if (cents.minor < 0) throw const FormatException();
        edits[m] = cents;
      } catch (_) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Please enter a valid monthly budget for ${_monthNames[m - 1]}.',
            ),
          ),
        );
        return;
      }
    }
    final first = isFirstCapForYear(_c.view, plan.year);
    final ok = await _run(context, () => _c.setYearCaps(plan.year, edits));
    if (!ok || !mounted) return;
    _capsYear = null;
    setState(() {});
    // Offered only for a single first-of-year month (BudgetMonthlyCapsScreen.tsx:228-233).
    final m = edits.keys.first;
    if (first && edits.length == 1 && m < 12) {
      final same = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Apply this budget?'),
          content: Text(
            'Use this amount for the rest of ${plan.year}, or set a different '
            'budget for each month?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Different per month'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Same for rest of year'),
            ),
          ],
        ),
      );
      if (same == true && mounted) await _applyRest(plan.year, m, edits[m]!);
    }
  }

  Future<void> _applyRest(int year, int month, Money cap) async {
    await _run(context, () => _c.applyCapToYear(year, month, cap));
    if (mounted) setState(() => _capsYear = null);
  }

  // ----------------------------------------------------------- sub-budgets

  List<Widget> _subBudgetsTab(PlanningMonth p) {
    final sub = p.subBudgets;
    return [
      Text(
        'Caps ${formatMoney(sub.totalCap)} · Monthly cap '
        '${formatMoney(sub.plannedBudget)}',
        key: const ValueKey('sub-totals'),
      ),
      if (sub.overAllocatedBy.minor > 0)
        Text(
          'Sub-budgets exceed the monthly cap by '
          '${formatMoney(sub.overAllocatedBy)}',
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
      if (sub.entries.isEmpty)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 12),
          child: Text('No sub-budgets yet. Cap a category to track it.'),
        ),
      for (final e in sub.entries)
        Card(
          key: ValueKey('sub-${e.categoryId}'),
          child: ListTile(
            title: Text(e.name),
            subtitle: Text(
              '${e.limitType == 'percent' ? '${_percent(e.percentBps!)} of cap · ' : ''}'
              '${e.scope == 'month' ? 'This month only' : 'Every month of $_year'}\n'
              'Spent ${formatMoney(e.spent)} of ${formatMoney(e.cap)} · '
              '${e.over ? 'Over by ${formatMoney(e.remaining.absolute)}' : 'Left ${formatMoney(e.remaining)}'}',
            ),
            isThreeLine: true,
            trailing: IconButton(
              tooltip: 'Edit sub-budget ${e.name}',
              onPressed: _c.saving ? null : () => _editSub(e.row),
              icon: const Icon(Icons.edit_outlined),
            ),
          ),
        ),
      FilledButton.icon(
        onPressed: _c.saving || _c.view.categories.every((c) => c.deleted)
            ? null
            : () => _editSub(null),
        icon: const Icon(Icons.add),
        label: const Text('Add sub-budget'),
      ),
    ];
  }

  Future<void> _editSub(SubBudgetRow? row) => showSbSheet<void>(
    context: context,
    builder: (_) =>
        _SubBudgetEditor(controller: _c, year: _year, month: _m, row: row),
  );

  // -------------------------------------------------------------- timeline

  Widget _itemTile(PlannedItem i, String currency) {
    final category = i.categoryId == null
        ? null
        : _c.view.categories.where((c) => c.id == i.categoryId).firstOrNull;
    return ListTile(
      key: ValueKey('item-${i.id}'),
      title: Text(i.title),
      subtitle: Text(
        [
          _priorityLabels[i.priority]!,
          _statusLabels[i.status]!,
          i.targetDate ?? 'Anytime',
          ?category?.name,
        ].join(' · '),
      ),
      trailing: Text(_itemRange(i, currency)),
      onTap: _c.saving ? null : () => _itemForm(i),
    );
  }

  Future<void> _itemForm([PlannedItem? item]) => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => PlannedItemForm(controller: _c, item: item),
    ),
  );

  List<Widget> _timelineTab(PlanningTimeline t) {
    final currency = _c.view.currency;
    return [
      Wrap(
        spacing: 8,
        children: [
          _tile(
            'Total planned',
            _range(t.totalMin, t.totalMax),
            'timeline-planned',
          ),
          _tile('Total spent', formatMoney(t.totalSpent), 'timeline-spent'),
        ],
      ),
      FilledButton.icon(
        onPressed: _c.saving ? null : _itemForm,
        icon: const Icon(Icons.add),
        label: const Text('Add planned spending'),
      ),
      for (final s in t.sections)
        ExpansionTile(
          key: ValueKey('timeline-${s.timeframe}'),
          initiallyExpanded: s.itemCount > 0,
          title: Text(s.label),
          subtitle: Text(
            '${s.itemCount} item${s.itemCount == 1 ? '' : 's'} · '
            '${_range(s.totalMin, s.totalMax)}',
          ),
          children: [
            if (s.items.isEmpty)
              const ListTile(
                title: Text('No items planned for this timeframe'),
              ),
            for (final i in s.items) _itemTile(i, currency),
          ],
        ),
      _heading('By category'),
      for (final c in t.categories)
        if (c.itemCount > 0 || c.totalSpent.minor > 0)
          ListTile(
            title: Text(c.name),
            subtitle: Text(
              '${c.itemCount} planned · ${formatMoney(c.totalSpent)} spent',
            ),
            trailing: Text(formatMoney(c.totalEstimated)),
          ),
    ];
  }

  // ----------------------------------------------------------- all planned

  List<Widget> _allPlannedTab(BudgetView view) {
    final all = toPlannedEntries(view);
    final ranged = filterPlannedByRange(all, _year, _m, _range0);
    final shown = sortPlanned(
      filterPlanned(ranged, categoryId: _category, query: _query.text),
      _sort,
    );
    final stats = summarizePlanned(shown, view.currency);
    final buckets = buildPlanBuckets(shown, _range0, _year, _m, view.currency);
    final peak = buckets.fold(
      0,
      (p, b) => b.value.minor > p ? b.value.minor : p,
    );
    final categories = view.categories.where((c) => !c.deleted).toList();
    return [
      Wrap(
        spacing: 6,
        children: [
          for (final r in PlanningRange.values)
            ChoiceChip(
              label: Text(r.label),
              selected: _range0 == r,
              onSelected: (_) => setState(() => _range0 = r),
            ),
        ],
      ),
      DropdownButtonFormField<String>(
        key: ValueKey('Category filter-$_category'),
        initialValue: _category,
        isExpanded: true,
        decoration: const InputDecoration(labelText: 'Category filter'),
        items: [
          const DropdownMenuItem(value: 'all', child: Text('All categories')),
          for (final c in categories)
            DropdownMenuItem(value: c.id, child: Text(c.name)),
          const DropdownMenuItem(
            value: uncategorizedId,
            child: Text('Uncategorized'),
          ),
        ],
        onChanged: (v) => setState(() => _category = v ?? 'all'),
      ),
      TextField(
        key: const ValueKey('field-search'),
        controller: _query,
        decoration: const InputDecoration(labelText: 'Search planned'),
        onChanged: (_) => setState(() {}),
      ),
      SegmentedButton<PlanningSort>(
        segments: const [
          ButtonSegment(value: PlanningSort.recent, label: Text('Recent')),
          ButtonSegment(value: PlanningSort.amount, label: Text('Amount')),
        ],
        selected: {_sort},
        onSelectionChanged: (s) => setState(() => _sort = s.first),
      ),
      Wrap(
        spacing: 8,
        children: [
          _tile('Total', formatMoney(stats.total), 'all-total'),
          _tile('Items', '${stats.count}', 'all-count'),
          _tile('Average', formatMoney(stats.average), 'all-average'),
          _tile('Scheduled', '${stats.scheduled}', 'all-scheduled'),
        ],
      ),
      for (final b in buckets)
        Row(
          children: [
            SizedBox(width: 40, child: Text(b.label)),
            Expanded(
              child: LinearProgressIndicator(
                value: peak == 0 ? 0 : b.value.minor / peak,
                semanticsLabel: '${b.label} planned ${formatMoney(b.value)}',
                semanticsValue:
                    '${peak == 0 ? 0 : (b.value.minor * 100 / peak).round()}',
              ),
            ),
            const SizedBox(width: 8),
            Text(b.value.toDecimalString()),
          ],
        ),
      if (shown.isEmpty)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 12),
          child: Text('No planned spending matches.'),
        ),
      for (final e in shown)
        ListTile(
          title: Text(e.item.title),
          subtitle: Text('${e.date}${e.scheduled ? '' : ' (added)'}'),
          trailing: Text(formatMoney(e.amount)),
          onTap: _c.saving ? null : () => _itemForm(e.item),
        ),
    ];
  }
}

// ------------------------------------------------------- sub-budget editor --

class _SubBudgetEditor extends StatefulWidget {
  const _SubBudgetEditor({
    required this.controller,
    required this.year,
    required this.month,
    this.row,
  });
  final BudgetController controller;
  final int year, month;
  final SubBudgetRow? row;

  @override
  State<_SubBudgetEditor> createState() => _SubBudgetEditorState();
}

class _SubBudgetEditorState extends State<_SubBudgetEditor> {
  late String? _category = widget.row?.categoryId;
  late bool _thisMonth = widget.row?.month != null;
  late String _type = widget.row?.limitType ?? 'amount';
  late final _value = TextEditingController(
    text: widget.row == null
        ? ''
        : widget.row!.limitType == 'amount'
        ? widget.row!.amount!.toDecimalString()
        : _percent(widget.row!.percentBps!).replaceAll('%', ''),
  );
  bool _working = false;

  @override
  void dispose() {
    _value.dispose();
    super.dispose();
  }

  /// RN Alert.alert(title, message, OK) (BudgetSubBudgetsScreen.tsx:184-195).
  Future<void> _alert(String title, String message) => showDialog<void>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialog).pop(),
          child: const Text('OK'),
        ),
      ],
    ),
  );

  Future<void> _save() async {
    final c = widget.controller;
    if (_category == null) {
      await _alert('Pick a category', 'Choose a category for this sub-budget.');
      return;
    }
    Money? amount;
    int? bps;
    try {
      if (_type == 'amount') {
        amount = Money.parse(_value.text, c.view.currency);
        if (amount.minor < 0) throw const FormatException();
      } else {
        bps = parsePercentBps(_value.text) ?? (throw const FormatException());
      }
    } catch (_) {
      await (_type == 'amount'
          ? _alert('Invalid amount', 'Enter a valid, non-negative value.')
          : _alert(
              'Invalid percent',
              'A percent sub-budget must be between 0 and 100%.',
            ));
      return;
    }
    if (!mounted) return;
    setState(() => _working = true);
    final ok = await _run(context, () async {
      final row = widget.row;
      final month = _thisMonth ? widget.month : null;
      // Moving a cap to another category or scope replaces the old record.
      if (row != null && (row.categoryId != _category || row.month != month)) {
        await c.deleteSubBudget(
          categoryId: row.categoryId,
          year: row.year,
          month: row.month,
        );
      }
      await c.upsertSubBudget(
        categoryId: _category!,
        year: widget.year,
        month: month,
        limitType: _type,
        amount: amount,
        percentBps: bps,
      );
    });
    if (!mounted) return;
    if (ok) {
      Navigator.pop(context);
    } else {
      setState(() => _working = false);
    }
  }

  Future<void> _delete() async {
    final row = widget.row!;
    // RN handleRemove confirm (BudgetSubBudgetsScreen.tsx:233-238).
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        key: const ValueKey('sub-budget-remove-confirm'),
        title: const Text('Remove sub-budget'),
        content: const Text('Remove this category cap?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            key: const ValueKey('sub-budget-remove-ok'),
            onPressed: () => Navigator.of(dialog).pop(true),
            child: Text(
              'Remove',
              style: TextStyle(color: SbTheme.of(dialog).errorText),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _working = true);
    final ok = await _run(
      context,
      () => widget.controller.deleteSubBudget(
        categoryId: row.categoryId,
        year: row.year,
        month: row.month,
      ),
    );
    if (!mounted) return;
    if (ok) {
      Navigator.pop(context);
    } else {
      setState(() => _working = false);
    }
  }

  /// RN editor sheet (BudgetSubBudgetsScreen.tsx:403-640): OverlaySheetHeader
  /// "New sub-budget" / "Edit sub-budget", overline CATEGORY picker row
  /// (locked while editing, :521-576), LIMIT tabs + value input (:577-597),
  /// APPLIES TO tabs (:598-610), full-width "Save sub-budget" (:611-618) and
  /// a destructive "Remove sub-budget" text action (:619-631).
  @override
  Widget build(BuildContext context) {
    final sb = SbTheme.of(context);
    final view = widget.controller.view;
    final editing = widget.row != null;
    Widget overline(String text) => Text(
      text,
      style: SbType.overline.style.copyWith(color: sb.textTertiary),
    );
    return SbSheetScaffold(
      title: editing ? 'Edit sub-budget' : 'New sub-budget',
      closeKey: const ValueKey('budget-sub-budget-editor-close'),
      gap: SbSpace.md,
      children: [
        CategoryPickerField(
          key: ValueKey('sub-budget-category-$_category'),
          pickerKey: const ValueKey('budget-sub-budget-category-picker'),
          label: overline('CATEGORY'),
          categories: {
            for (final c in view.categories.where((c) => !c.deleted))
              c.id: c.name,
          },
          value: _category,
          enabled: !editing && !_working,
          validator: (_) => null,
          onChanged: (id) => setState(() => _category = id),
        ),
        overline('LIMIT'),
        SbPillChoice<String>(
          keyPrefix: 'sub-limit',
          value: _type,
          choices: const {'amount': 'Amount', 'percent': 'Percent (%)'},
          onChanged: _working ? null : (t) => setState(() => _type = t),
        ),
        TextField(
          key: const ValueKey('field-sub-value'),
          controller: _value,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(
            labelText: _type == 'amount'
                ? 'Amount (${view.currency})'
                : 'Percent of total budget',
            hintText: _type == 'amount' ? '100' : '10',
          ),
        ),
        overline('APPLIES TO'),
        SbPillChoice<bool>(
          keyPrefix: 'sub-scope',
          value: _thisMonth,
          choices: {
            false: 'All months',
            true: 'Only ${_monthNames[widget.month - 1]}',
          },
          onChanged: _working ? null : (v) => setState(() => _thisMonth = v),
        ),
        FilledButton(
          key: const ValueKey('budget-sub-budget-save'),
          onPressed: _working ? null : _save,
          child: Text(_working ? 'Saving…' : 'Save sub-budget'),
        ),
        if (editing)
          TextButton(
            key: const ValueKey('budget-sub-budget-remove'),
            onPressed: _working ? null : _delete,
            child: Text(
              'Remove sub-budget',
              style: SbType.body.style.copyWith(color: sb.errorText),
            ),
          ),
      ],
    );
  }
}

// --------------------------------------------------------------- year setup --

/// Months after [fromMonth], prefilled with [plannedBudget]; blank months are
/// left unset (BudgetYearSetupScreen.tsx).
class YearSetupPage extends StatefulWidget {
  const YearSetupPage({
    required this.controller,
    required this.year,
    required this.fromMonth,
    required this.plannedBudget,
    super.key,
  });
  final BudgetController controller;
  final int year, fromMonth;
  final Money plannedBudget;

  @override
  State<YearSetupPage> createState() => _YearSetupPageState();
}

class _YearSetupPageState extends State<YearSetupPage> {
  late final _fields = {
    for (var m = widget.fromMonth + 1; m <= 12; m++)
      m: TextEditingController(text: widget.plannedBudget.toDecimalString()),
  };
  bool _working = false;

  @override
  void dispose() {
    for (final c in _fields.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final currency = widget.controller.view.currency;
    final amounts = <int, Money?>{};
    for (final e in _fields.entries) {
      try {
        final v = Money.parse(e.value.text, currency);
        amounts[e.key] = v.minor < 0 ? null : v;
      } catch (_) {
        amounts[e.key] = null; // Blank or unparsable: not set (RN filter).
      }
    }
    setState(() => _working = true);
    final ok = await _run(
      context,
      () => widget.controller.saveYearSetup(
        widget.year,
        widget.fromMonth,
        widget.plannedBudget,
        amounts: amounts,
      ),
    );
    if (!mounted) return;
    if (ok) {
      Navigator.pop(context);
    } else {
      setState(() => _working = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text('Set budgets for ${widget.year}')),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text(
          "Adjust any month below, or leave the prefilled amount. Months left "
          "blank won't be set.",
        ),
        for (final e in _fields.entries)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: TextField(
              key: ValueKey('field-setup-${e.key}'),
              controller: e.value,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(
                labelText:
                    '${_monthNames[e.key - 1]} ${widget.year} (${widget.controller.view.currency})',
              ),
            ),
          ),
        const SizedBox(height: 16),
        FilledButton(
          onPressed: _working ? null : _save,
          child: Text(_working ? 'Saving…' : 'Save all'),
        ),
      ],
    ),
  );
}

// ------------------------------------------------------- planned item form --

class PlannedItemForm extends StatefulWidget {
  const PlannedItemForm({required this.controller, this.item, super.key});
  final BudgetController controller;
  final PlannedItem? item;

  @override
  State<PlannedItemForm> createState() => _PlannedItemFormState();
}

class _PlannedItemFormState extends State<PlannedItemForm> {
  final _key = GlobalKey<FormState>();
  late final _title = TextEditingController(text: widget.item?.title);
  late final _description = TextEditingController(
    text: widget.item?.description,
  );
  late final _min = TextEditingController(
    text: widget.item?.estimatedMin?.toDecimalString(),
  );
  late final _max = TextEditingController(
    text: widget.item?.estimatedMax?.toDecimalString(),
  );
  late final _date = TextEditingController(text: widget.item?.targetDate);
  late String? _category = widget.item?.categoryId;
  late String _priority = widget.item?.priority ?? 'medium';
  late String _status = widget.item?.status ?? 'planned';
  bool _working = false;

  @override
  void dispose() {
    for (final c in [_title, _description, _min, _max, _date]) {
      c.dispose();
    }
    super.dispose();
  }

  String get _currency => widget.controller.view.currency;

  Money? _money(TextEditingController c) =>
      c.text.trim().isEmpty ? null : Money.parse(c.text, _currency);

  String? _moneyError(String? v) {
    if (v == null || v.trim().isEmpty) return null;
    try {
      return Money.parse(v, _currency).minor < 0
          ? 'Enter a valid amount'
          : null;
    } catch (_) {
      return 'Enter a valid amount';
    }
  }

  Future<void> _save() async {
    if (!_key.currentState!.validate()) return;
    setState(() => _working = true);
    final c = widget.controller;
    final date = _date.text.trim().isEmpty ? null : _date.text.trim();
    final item = widget.item;
    final ok = await _run(context, () async {
      if (item == null) {
        await c.addPlannedItem(
          title: _title.text,
          description: _description.text,
          categoryId: _category,
          priority: _priority,
          estimatedMin: _money(_min),
          estimatedMax: _money(_max),
          targetDate: date,
        );
      } else {
        await c.updatePlannedItem(
          item.id,
          title: _title.text,
          description: _description.text,
          categoryId: _category,
          priority: _priority,
          estimatedMin: _money(_min),
          estimatedMax: _money(_max),
          targetDate: date,
        );
        if (_status != item.status) {
          await c.setPlannedItemStatus(item.id, _status);
        }
      }
    });
    if (!mounted) return;
    if (ok) {
      Navigator.pop(context);
    } else {
      setState(() => _working = false);
    }
  }

  Future<void> _delete() async {
    setState(() => _working = true);
    final ok = await _run(
      context,
      () => widget.controller.deletePlannedItem(widget.item!.id),
    );
    if (!mounted) return;
    if (ok) {
      Navigator.pop(context);
    } else {
      setState(() => _working = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final categories = widget.controller.view.categories
        .where((c) => !c.deleted)
        .toList();
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.item == null
              ? 'Add planned spending'
              : 'Edit planned spending',
        ),
      ),
      body: Form(
        key: _key,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            TextFormField(
              key: const ValueKey('field-title'),
              controller: _title,
              decoration: const InputDecoration(labelText: 'Title'),
              validator: (v) => v == null || v.trim().isEmpty
                  ? 'Add a name'
                  : v.length > 200
                  ? 'Use 200 characters or fewer'
                  : null,
            ),
            TextFormField(
              key: const ValueKey('field-description'),
              controller: _description,
              decoration: const InputDecoration(labelText: 'Description'),
              validator: (v) => (v ?? '').length > 1000
                  ? 'Use 1000 characters or fewer'
                  : null,
            ),
            DropdownButtonFormField<String?>(
              key: ValueKey('Category-$_category'),
              initialValue: _category,
              decoration: const InputDecoration(labelText: 'Category'),
              items: [
                const DropdownMenuItem(value: null, child: Text('None')),
                for (final c in categories)
                  DropdownMenuItem(value: c.id, child: Text(c.name)),
              ],
              onChanged: (v) => setState(() => _category = v),
            ),
            const SizedBox(height: 8),
            const Text('Priority'),
            SegmentedButton<String>(
              segments: [
                for (final p in plannedPriorities)
                  ButtonSegment(value: p, label: Text(_priorityLabels[p]!)),
              ],
              selected: {_priority},
              onSelectionChanged: (s) => setState(() => _priority = s.first),
            ),
            TextFormField(
              key: const ValueKey('field-min'),
              controller: _min,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(labelText: 'Cost ($_currency)'),
              validator: _moneyError,
            ),
            TextFormField(
              key: const ValueKey('field-max'),
              controller: _max,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(
                labelText: 'Up to ($_currency, optional range)',
              ),
              validator: _moneyError,
            ),
            TextFormField(
              key: const ValueKey('field-date'),
              controller: _date,
              decoration: const InputDecoration(
                labelText: 'Target date (YYYY-MM-DD, blank = anytime)',
              ),
              validator: (v) =>
                  v == null || v.trim().isEmpty || isIsoDate(v.trim())
                  ? null
                  : 'Use YYYY-MM-DD',
            ),
            if (widget.item != null)
              DropdownButtonFormField<String>(
                key: ValueKey('Status-$_status'),
                initialValue: _status,
                decoration: const InputDecoration(labelText: 'Status'),
                items: [
                  for (final s in plannedStatuses)
                    DropdownMenuItem(value: s, child: Text(_statusLabels[s]!)),
                ],
                onChanged: (v) => setState(() => _status = v ?? _status),
              ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _working ? null : _save,
              child: const Text('Save'),
            ),
            if (widget.item != null)
              TextButton.icon(
                onPressed: _working ? null : _delete,
                icon: const Icon(Icons.delete_outline),
                label: const Text('Delete planned spending'),
              ),
          ],
        ),
      ),
    );
  }
}
