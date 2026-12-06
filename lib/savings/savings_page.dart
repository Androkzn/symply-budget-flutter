import 'package:material_ui/material_ui.dart';

import '../domain/budget.dart';
import '../domain/budget_controller.dart';
import '../ui_kit/ui_kit.dart';
import 'savings_actions.dart';

/// Savings section (SB-SAVE-1). Layout follows RN `e112797`
/// `src/screens/budget/savings/SavingsView.tsx`: a period stepper and the
/// Overview / Income / Projection / Goals sub-tabs; Monthly payments, the
/// year history and import open as their own screens. The parent owns
/// navigation and the controller.
class SavingsPage extends StatefulWidget {
  const SavingsPage({required this.controller, this.header, super.key});
  final BudgetController controller;

  /// The RN tab header (ScreenHeader) when Savings is shown as a tab; the
  /// page then has no app bar and pads for the floating tab bar.
  final Widget? header;

  @override
  State<SavingsPage> createState() => _SavingsPageState();
}

enum _Tab { overview, income, projection, goals }

const _tabLabels = {
  _Tab.overview: 'Overview',
  _Tab.income: 'Income',
  _Tab.projection: 'Projection',
  _Tab.goals: 'Goals',
};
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

String _money(BudgetController c, int minor) =>
    Money(minor, currency: c.view.currency).toString();

String _message(Object error) => error is DomainException
    ? error.errors.map((e) => '${e.field}: ${e.code}').join(', ')
    : error is FormatException
    ? error.message
    : error is ArgumentError
    ? '${error.message}'
    : '$error';

void _toast(BuildContext context, String text) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

Future<bool> _run(BuildContext context, Future<void> Function() action) async {
  try {
    await action();
    return true;
  } catch (e) {
    if (context.mounted) _toast(context, _message(e));
    return false;
  }
}

Money? _parse(BudgetController c, String text, {bool optional = false}) {
  final t = text.trim();
  if (t.isEmpty) {
    if (optional) return null;
    throw const FormatException('Enter an amount');
  }
  return Money.parse(t, c.view.currency);
}

Widget _line(String label, String value, {Key? key, bool strong = false}) =>
    Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(child: Text(label)),
          Flexible(
            child: Text(
              value,
              key: key,
              textAlign: TextAlign.end,
              style: strong
                  ? const TextStyle(fontWeight: FontWeight.w600)
                  : null,
            ),
          ),
        ],
      ),
    );

/// RN BudgetMonthHeader.tsx band; keys and tooltips stay as before.
Widget _stepper({
  required String label,
  required VoidCallback onPrev,
  required VoidCallback onNext,
  String prefix = 'savings',
}) => SbMonthHeader(
  label: label,
  onPrev: onPrev,
  onNext: onNext,
  prevTooltip: 'Previous',
  nextTooltip: 'Next',
  prevKey: ValueKey('$prefix-period-prev'),
  nextKey: ValueKey('$prefix-period-next'),
  labelKey: ValueKey('$prefix-period-label'),
);

class _SavingsPageState extends State<SavingsPage> {
  late int _year = int.parse(widget.controller.currentMonth.substring(0, 4));
  late int _month = int.parse(widget.controller.currentMonth.substring(5, 7));
  _Tab _tab = _Tab.overview;
  Scenario _scenario = Scenario.base;

  void _shift(int delta) => setState(() {
    if (_tab == _Tab.projection) {
      _year += delta;
      return;
    }
    final i = _year * 12 + _month - 1 + delta;
    _year = i ~/ 12;
    _month = i % 12 + 1;
  });

  Future<void> _open(Widget page) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final actions = [
          IconButton(
            tooltip: 'Monthly payments',
            icon: const Icon(Icons.event_repeat),
            onPressed: c.locked
                ? null
                : () => _open(
                    RecurringPaymentsPage(
                      controller: c,
                      year: _year,
                      month: _month,
                    ),
                  ),
          ),
          IconButton(
            tooltip: 'History',
            icon: const Icon(Icons.history),
            onPressed: c.locked
                ? null
                : () => _open(SavingsHistoryPage(controller: c, year: _year)),
          ),
          IconButton(
            tooltip: 'Import',
            icon: const Icon(Icons.upload_file),
            onPressed: c.locked
                ? null
                : () => _open(SavingsImportPage(controller: c)),
          ),
        ];
        final header = widget.header;
        return Scaffold(
          appBar: header == null
              ? AppBar(title: const Text('Savings'), actions: actions)
              : null,
          body: c.locked
              ? const Center(child: Text('Budget locked'))
              : Column(
                  children: [
                    ?header,
                    _stepper(
                      label: _tab == _Tab.projection
                          ? '$_year'
                          : '${_monthNames[_month - 1]} $_year',
                      onPrev: () => _shift(-1),
                      onNext: () => _shift(1),
                    ),
                    // Fills the width like RN FilterTabs; at large font
                    // sizes a label scales down instead of being clipped or
                    // breaking mid-word.
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: SegmentedButton<_Tab>(
                        showSelectedIcon: false,
                        expandedInsets: EdgeInsets.zero,
                        segments: [
                          for (final t in _Tab.values)
                            ButtonSegment(
                              value: t,
                              label: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  _tabLabels[t]!,
                                  key: ValueKey('savings-tab-${t.name}'),
                                  maxLines: 1,
                                ),
                              ),
                            ),
                        ],
                        selected: {_tab},
                        onSelectionChanged: (s) =>
                            setState(() => _tab = s.first),
                      ),
                    ),
                    // Tab mode: the former app-bar actions sit under the
                    // segments until the SAVINGS packet ports RN's in-view
                    // entries (SavingsMonthlyView / SavingsIncomeView).
                    if (header != null)
                      Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          child: Wrap(children: actions),
                        ),
                      ),
                    Expanded(
                      child: ListView(
                        key: const ValueKey('savings-list'),
                        padding: EdgeInsets.fromLTRB(
                          16,
                          8,
                          16,
                          header == null ? 96 : sbTabBarInset(context),
                        ),
                        children: switch (_tab) {
                          _Tab.overview => _overview(c),
                          _Tab.income => _income(c),
                          _Tab.projection => _projection(c),
                          _Tab.goals => _goals(c),
                        },
                      ),
                    ),
                  ],
                ),
        );
      },
    );
  }

  // ---------------------------------------------------------------- overview

  List<Widget> _overview(BudgetController c) {
    final o = c.savingsOverviewFor(_year, _month);
    String m(int v) => _money(c, v);
    return [
      Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Total savings this month'),
              Text(
                m(o.netSavings),
                key: const ValueKey('savings-overview-net'),
                style: Theme.of(context).textTheme.headlineMedium,
              ),
              _line(
                'Cash flow this month',
                m(o.cashFlow),
                key: const ValueKey('savings-overview-cash-flow'),
              ),
              _line(
                'Savings YTD',
                m(o.ytdNet),
                key: const ValueKey('savings-overview-ytd'),
              ),
              _line(
                'Cash flow YTD',
                m(o.ytdCashFlow),
                key: const ValueKey('savings-overview-ytd-cash-flow'),
              ),
            ],
          ),
        ),
      ),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            children: [
              _line(
                'Income',
                m(o.income.total),
                key: const ValueKey('savings-overview-income-total'),
                strong: true,
              ),
              if (o.income.bySource.isEmpty)
                const Align(
                  alignment: Alignment.centerLeft,
                  child: Text('No income recorded this month.'),
                ),
              if (o.income.irregular > 0) ...[
                _line('Regular', m(o.income.regular)),
                _line('One-off', m(o.income.irregular)),
              ],
              for (final e in o.income.bySource.entries)
                _line(incomeSourceLabel(e.key), m(e.value)),
              if (o.income.nonCash > 0)
                _line('Excluded from cash flow', m(o.income.nonCash)),
            ],
          ),
        ),
      ),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            children: [
              _line(
                'Spending',
                m(o.spendingTotal),
                key: const ValueKey('savings-overview-spending-total'),
                strong: true,
              ),
              InkWell(
                key: const ValueKey('savings-overview-monthly-payments-open'),
                onTap: () => _open(
                  RecurringPaymentsPage(
                    controller: c,
                    year: _year,
                    month: _month,
                  ),
                ),
                child: _line(
                  'Monthly payments',
                  m(o.monthlyPayments),
                  key: const ValueKey('savings-overview-monthly-payments'),
                ),
              ),
              _line(
                'Spendings',
                m(o.spendings),
                key: const ValueKey('savings-overview-spendings'),
              ),
            ],
          ),
        ),
      ),
      if (o.goals.isNotEmpty)
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Goals',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                for (final g in o.goals)
                  _line(g.name, '${m(g.current)} / ${m(g.target)}'),
              ],
            ),
          ),
        ),
    ];
  }

  // ------------------------------------------------------------------ income

  List<Widget> _income(BudgetController c) {
    final ledger = c.savings;
    final entries = ledger.incomeIn(monthKey(_year, _month));
    return [
      Wrap(
        spacing: 8,
        children: [
          FilledButton.icon(
            key: const ValueKey('savings-add-income'),
            onPressed: c.saving
                ? null
                : () => _open(
                    IncomeForm(
                      controller: c,
                      date: dateForDay(_year, _month, 1),
                    ),
                  ),
            icon: const Icon(Icons.add),
            label: const Text('Add income'),
          ),
          OutlinedButton(
            key: const ValueKey('savings-apply-templates'),
            onPressed: c.saving || ledger.templates.isEmpty
                ? null
                : () => _run(context, () async {
                    final r = await c.applyIncomeTemplates(_year, _month);
                    if (mounted) {
                      _toast(
                        context,
                        'Added ${r.created}, already there ${r.skipped}',
                      );
                    }
                  }),
            child: const Text('Apply recurring income'),
          ),
        ],
      ),
      if (entries.isEmpty)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 24),
          child: Text('No income recorded this month.'),
        ),
      for (final e in entries)
        ListTile(
          key: ValueKey('savings-income-${e.id}'),
          title: Text(e.label),
          subtitle: Text(
            '${incomeSourceLabel(e.sourceType)} · ${e.date}'
            '${e.excludedFromCashflow ? ' · not cash flow' : ''}',
          ),
          trailing: Text(_money(c, e.amount)),
          onTap: () => _open(IncomeForm(controller: c, entry: e)),
        ),
      const Divider(),
      ListTile(
        title: const Text('Recurring income'),
        subtitle: Text(
          'Saved monthly: '
          '${_money(c, recurringPayments(ledger).savedMonthlyIncome)}',
        ),
        trailing: IconButton(
          key: const ValueKey('savings-add-template'),
          tooltip: 'Add recurring income',
          onPressed: c.saving
              ? null
              : () => _open(IncomeForm(controller: c, template: true)),
          icon: const Icon(Icons.add),
        ),
      ),
      for (final t in ledger.templates)
        ListTile(
          key: ValueKey('savings-template-${t.id}'),
          title: Text(t.label),
          subtitle: Text(
            '${incomeSourceLabel(t.sourceType)}'
            '${t.dayOfMonth == null ? '' : ' · day ${t.dayOfMonth}'}'
            '${t.active ? '' : ' · paused'}',
          ),
          trailing: Text(_money(c, t.amount)),
          onTap: () =>
              _open(IncomeForm(controller: c, template: true, existing: t)),
        ),
    ];
  }

  // -------------------------------------------------------------- projection

  List<Widget> _projection(BudgetController c) {
    final p = c.savingsProjectionFor(_year, scenario: _scenario);
    String m(int v) => _money(c, v);
    return [
      SegmentedButton<Scenario>(
        showSelectedIcon: false,
        segments: [
          for (final s in Scenario.values)
            ButtonSegment(
              value: s,
              label: Text(
                s.label,
                key: ValueKey('savings-scenario-select-${s.name}'),
              ),
            ),
        ],
        selected: {_scenario},
        onSelectionChanged: (s) => setState(() => _scenario = s.first),
      ),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            children: [
              _line(
                'Projected year end',
                m(p.projectedYearEnd),
                key: const ValueKey('savings-projection-year-end'),
                strong: true,
              ),
              _line(
                'Saved so far',
                m(p.actualToDate),
                key: const ValueKey('savings-projection-to-date'),
              ),
              _line('Cash flow year end', m(p.projectedCashFlowYearEnd)),
              _line('Recent pace', '${m(p.paceMonthly)} / month'),
              if (p.yearGoal != null) ...[
                _line('Year goal', m(p.yearGoal!)),
                _line('Gap to goal', m(p.goalGap!)),
                if (p.requiredMonthly != null)
                  _line('Needed per month', m(p.requiredMonthly!)),
              ],
              for (final s in p.scenarios)
                _line(
                  s.scenario.label,
                  m(s.projectedYearEnd),
                  key: ValueKey('savings-scenario-${s.scenario.name}'),
                ),
            ],
          ),
        ),
      ),
      for (final w in p.warnings)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Text(w, style: Theme.of(context).textTheme.bodySmall),
        ),
      for (final month in p.months)
        ListTile(
          key: ValueKey('savings-projection-month-${month.month}'),
          dense: true,
          title: Text(_monthNames[month.month - 1]),
          subtitle: Text(
            [
              month.status.name,
              if (month.targetCents != null) 'target ${m(month.targetCents!)}',
              if (month.goalHit != null) month.goalHit! ? 'hit' : 'missed',
            ].join(' · '),
          ),
          trailing: Text(m(month.projectedNet)),
          onTap: () => _target(c, month),
        ),
    ];
  }

  Future<void> _target(BudgetController c, ProjectionMonth month) async {
    final text = TextEditingController(
      text: month.targetCents == null
          ? ''
          : Money(
              month.targetCents!,
              currency: c.view.currency,
            ).toDecimalString(),
    );
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Target for ${_monthNames[month.month - 1]}'),
        content: TextField(
          key: const ValueKey('field-target'),
          controller: text,
          keyboardType: const TextInputType.numberWithOptions(
            decimal: true,
            signed: true,
          ),
          decoration: const InputDecoration(labelText: 'Target'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, 'clear'),
            child: const Text('Clear'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, 'save'),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (result == null || !mounted) return;
    await _run(
      context,
      () => c.setSavingsTargets(_year, [
        month.month,
      ], result == 'clear' ? null : _parse(c, text.text)),
    );
  }

  // ------------------------------------------------------------------- goals

  List<Widget> _goals(BudgetController c) {
    final goals = c.savings.goals;
    return [
      Align(
        alignment: Alignment.centerLeft,
        child: FilledButton.icon(
          key: const ValueKey('savings-add-goal'),
          onPressed: c.saving ? null : () => _open(GoalForm(controller: c)),
          icon: const Icon(Icons.add),
          label: const Text('Add goal'),
        ),
      ),
      if (goals.isEmpty)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 24),
          child: Text('No savings goals yet.'),
        ),
      for (final g in goals)
        Card(
          key: ValueKey('savings-goal-${g.id}'),
          child: ListTile(
            title: Text(g.name),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${_money(c, g.current)} / ${_money(c, g.target)}'
                  ' · ${g.status.name}',
                ),
                LinearProgressIndicator(
                  value: g.target == 0
                      ? 0
                      : (g.current / g.target).clamp(0, 1).toDouble(),
                ),
                if (g.paceCents != null)
                  Text('${_money(c, g.paceCents!)} / month to stay on pace'),
              ],
            ),
            onTap: () => _open(GoalForm(controller: c, goal: g)),
            trailing: PopupMenuButton<String>(
              tooltip: 'Goal actions',
              onSelected: (action) => _run(context, () async {
                switch (action) {
                  case 'achieved':
                    await c.setSavingsGoalStatus(
                      g.id,
                      SavingsGoalStatus.achieved,
                    );
                  case 'archived':
                    await c.setSavingsGoalStatus(
                      g.id,
                      SavingsGoalStatus.archived,
                    );
                  case 'active':
                    await c.setSavingsGoalStatus(
                      g.id,
                      SavingsGoalStatus.active,
                    );
                  case 'delete':
                    await c.deleteSavingsGoal(g.id);
                }
              }),
              itemBuilder: (_) => [
                if (g.status != SavingsGoalStatus.achieved)
                  const PopupMenuItem(
                    value: 'achieved',
                    child: Text('Mark achieved'),
                  ),
                if (g.status != SavingsGoalStatus.archived)
                  const PopupMenuItem(
                    value: 'archived',
                    child: Text('Archive'),
                  ),
                if (g.status != SavingsGoalStatus.active)
                  const PopupMenuItem(value: 'active', child: Text('Reopen')),
                const PopupMenuItem(value: 'delete', child: Text('Delete')),
              ],
            ),
          ),
        ),
    ];
  }
}

// ------------------------------------------------------------------- forms

Widget _field(
  String key,
  String label,
  TextEditingController controller, {
  TextInputType? keyboard,
  int maxLines = 1,
}) => Padding(
  padding: const EdgeInsets.symmetric(vertical: 6),
  child: TextField(
    key: ValueKey('field-$key'),
    controller: controller,
    keyboardType: keyboard,
    maxLines: maxLines,
    decoration: InputDecoration(labelText: label),
  ),
);

const _decimal = TextInputType.numberWithOptions(decimal: true);

String _decimalOf(BudgetController c, int? minor) => minor == null
    ? ''
    : Money(minor, currency: c.view.currency).toDecimalString();

int? _int(String text) => text.trim().isEmpty ? null : int.parse(text.trim());

/// Income entry, or a recurring income source when [template] is set.
class IncomeForm extends StatefulWidget {
  const IncomeForm({
    required this.controller,
    this.entry,
    this.existing,
    this.template = false,
    this.date,
    super.key,
  });
  final BudgetController controller;
  final SavingsIncome? entry;
  final IncomeTemplate? existing;
  final bool template;
  final String? date;

  @override
  State<IncomeForm> createState() => _IncomeFormState();
}

class _IncomeFormState extends State<IncomeForm> {
  late final c = widget.controller;
  late String _source =
      widget.entry?.sourceType ?? widget.existing?.sourceType ?? 'payroll';
  late final _label = TextEditingController(
    text: widget.entry?.label ?? widget.existing?.label ?? '',
  );
  late final _amount = TextEditingController(
    text: _decimalOf(c, widget.entry?.amount ?? widget.existing?.amount),
  );
  late final _date = TextEditingController(
    text: widget.entry?.date ?? widget.date ?? c.today,
  );
  late final _day = TextEditingController(
    text: widget.existing?.dayOfMonth?.toString() ?? '',
  );
  late final _notes = TextEditingController(text: widget.entry?.notes ?? '');
  late final _custom = TextEditingController(
    text: isCustomIncomeSource(_source) ? incomeSourceLabel(_source) : '',
  );
  late bool? _exclude =
      widget.entry?.excludeFromCashflowFlag ??
      widget.existing?.excludeFromCashflowFlag;
  late bool _active = widget.existing?.active ?? true;

  bool get _editing => widget.entry != null || widget.existing != null;

  String get _resolvedSource => _custom.text.trim().isEmpty
      ? _source
      : resolveTypedIncomeSource(_custom.text) ?? _source;

  Future<void> _save() async {
    final ok = await _run(context, () async {
      final amount = _parse(c, _amount.text)!;
      final source = _resolvedSource;
      // Income has no free-text name in RN; default the label to the source.
      final label = _label.text.trim().isEmpty
          ? incomeSourceLabel(source)
          : _label.text;
      if (widget.template) {
        final day = _int(_day.text);
        if (widget.existing case final t?) {
          await c.editIncomeTemplate(
            t.id,
            sourceType: source,
            label: label,
            amount: amount,
            dayOfMonth: day,
            active: _active,
            excludeFromCashflow: _exclude,
            memberId: t.memberId,
          );
        } else {
          await c.addIncomeTemplate(
            sourceType: source,
            label: label,
            amount: amount,
            dayOfMonth: day,
            active: _active,
            excludeFromCashflow: _exclude,
          );
        }
      } else if (widget.entry case final e?) {
        await c.editSavingsIncome(
          e.id,
          sourceType: source,
          label: label,
          amount: amount,
          date: _date.text.trim(),
          memberId: e.memberId,
          notes: _notes.text,
          excludeFromCashflow: _exclude,
        );
      } else {
        await c.addSavingsIncome(
          sourceType: source,
          label: label,
          amount: amount,
          date: _date.text.trim(),
          notes: _notes.text,
          excludeFromCashflow: _exclude,
        );
      }
    });
    if (ok && mounted) Navigator.of(context).pop();
  }

  Future<void> _delete() async {
    final ok = await _run(context, () async {
      if (widget.existing case final t?) {
        await c.deleteIncomeTemplate(t.id);
      } else {
        await c.deleteSavingsIncome(widget.entry!.id);
      }
    });
    if (ok && mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final sources = widget.template
        ? savingsRegularIncomeSources
        : [...savingsRegularIncomeSources, ...savingsIrregularIncomeSources];
    final exclude = _exclude ?? defaultExcludeFromCashflow(_resolvedSource);
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.template
              ? (_editing ? 'Recurring income' : 'New recurring income')
              : (_editing ? 'Edit income' : 'Add income'),
        ),
        actions: [
          if (_editing)
            IconButton(
              tooltip: 'Delete',
              onPressed: _delete,
              icon: const Icon(Icons.delete_outline),
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          DropdownButtonFormField<String>(
            key: const ValueKey('field-source'),
            initialValue: sources.contains(_source) ? _source : null,
            decoration: const InputDecoration(labelText: 'Source'),
            items: [
              for (final s in sources)
                DropdownMenuItem(value: s, child: Text(incomeSourceLabel(s))),
            ],
            onChanged: (v) => setState(() => _source = v ?? _source),
          ),
          _field('custom-source', 'Custom type (optional)', _custom),
          _field('label', 'Label', _label),
          _field('amount', 'Amount', _amount, keyboard: _decimal),
          if (widget.template)
            _field(
              'day',
              'Day of month (optional)',
              _day,
              keyboard: TextInputType.number,
            )
          else ...[
            _field('date', 'Date (YYYY-MM-DD)', _date),
            _field('notes', 'Notes', _notes),
          ],
          SwitchListTile(
            key: const ValueKey('field-exclude'),
            title: const Text('Exclude from cash flow'),
            value: exclude,
            onChanged: (v) => setState(() => _exclude = v),
          ),
          if (widget.template)
            SwitchListTile(
              key: const ValueKey('field-active'),
              title: const Text('Active'),
              value: _active,
              onChanged: (v) => setState(() => _active = v),
            ),
          const SizedBox(height: 12),
          FilledButton(
            key: const ValueKey('savings-save'),
            onPressed: c.saving ? null : _save,
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }
}

class GoalForm extends StatefulWidget {
  const GoalForm({required this.controller, this.goal, super.key});
  final BudgetController controller;
  final SavingsGoal? goal;

  @override
  State<GoalForm> createState() => _GoalFormState();
}

class _GoalFormState extends State<GoalForm> {
  late final c = widget.controller;
  late String _type = widget.goal?.type ?? 'custom';
  late final _name = TextEditingController(text: widget.goal?.name ?? '');
  late final _target = TextEditingController(
    text: _decimalOf(c, widget.goal?.target),
  );
  late final _current = TextEditingController(
    text: _decimalOf(c, widget.goal?.current),
  );
  late final _allocation = TextEditingController(
    text: _decimalOf(c, widget.goal?.monthlyAllocation),
  );
  late final _date = TextEditingController(text: widget.goal?.targetDate ?? '');
  late final _months = TextEditingController(
    text: '${widget.goal?.monthsOfExpenses ?? 6}',
  );

  Future<void> _save() async {
    final ok = await _run(context, () async {
      final target = _parse(c, _target.text)!;
      final current = _parse(c, _current.text, optional: true);
      final allocation = _parse(c, _allocation.text, optional: true);
      final date = _date.text.trim().isEmpty ? null : _date.text.trim();
      final months = _int(_months.text);
      if (widget.goal case final g?) {
        await c.editSavingsGoal(
          g.id,
          name: _name.text,
          target: target,
          current: current,
          targetDate: date,
          monthsOfExpenses: months,
          monthlyAllocation: allocation,
        );
      } else {
        await c.addSavingsGoal(
          type: _type,
          name: _name.text,
          target: target,
          current: current,
          targetDate: date,
          monthsOfExpenses: months,
          monthlyAllocation: allocation,
        );
      }
    });
    if (ok && mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final suggestion = c.emergencyFundSuggestionFor(_int(_months.text) ?? 6);
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.goal == null ? 'New goal' : 'Edit goal'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (widget.goal == null)
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'custom', label: Text('Custom')),
                ButtonSegment(
                  value: 'emergency_fund',
                  label: Text('Emergency fund'),
                ),
              ],
              selected: {_type},
              onSelectionChanged: (s) => setState(() => _type = s.first),
            ),
          _field('name', 'Name', _name),
          _field('target', 'Target', _target, keyboard: _decimal),
          if (_type == 'emergency_fund') ...[
            _field(
              'months',
              'Months of expenses',
              _months,
              keyboard: TextInputType.number,
            ),
            if (suggestion.suggestedTarget > 0)
              Text(
                'Suggested: ${_money(c, suggestion.suggestedTarget)} '
                '(${suggestion.months} × essential monthly payments)',
              ),
          ],
          _field('current', 'Saved so far', _current, keyboard: _decimal),
          _field(
            'allocation',
            'Monthly allocation (optional)',
            _allocation,
            keyboard: _decimal,
          ),
          _field('target-date', 'Target date (YYYY-MM-DD, optional)', _date),
          const SizedBox(height: 12),
          FilledButton(
            key: const ValueKey('savings-save'),
            onPressed: c.saving ? null : _save,
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }
}

// ------------------------------------------------------- monthly payments

/// RN `SavingsRecurringPaymentsScreen.tsx`: the month's payments by group, the
/// total that Savings deducts, and applying them to the month.
class RecurringPaymentsPage extends StatefulWidget {
  const RecurringPaymentsPage({
    required this.controller,
    required this.year,
    required this.month,
    super.key,
  });
  final BudgetController controller;
  final int year, month;

  @override
  State<RecurringPaymentsPage> createState() => _RecurringPaymentsPageState();
}

class _RecurringPaymentsPageState extends State<RecurringPaymentsPage> {
  late int _year = widget.year, _month = widget.month;

  void _shift(int d) => setState(() {
    final i = _year * 12 + _month - 1 + d;
    _year = i ~/ 12;
    _month = i % 12 + 1;
  });

  Future<void> _form([RecurringPayment? p]) => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) =>
          RecurringPaymentForm(controller: widget.controller, payment: p),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        if (c.locked) {
          return const Scaffold(body: Center(child: Text('Budget locked')));
        }
        final view = recurringPayments(c.savings, year: _year, month: _month);
        final status = recurringApplyStatus(
          c.savings,
          _year,
        ).months[_month - 1];
        return Scaffold(
          appBar: AppBar(title: const Text('Monthly payments')),
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              _stepper(
                label: '${_monthNames[_month - 1]} $_year',
                onPrev: () => _shift(-1),
                onNext: () => _shift(1),
                prefix: 'recurring',
              ),
              _line(
                'Total this month',
                _money(c, view.total),
                key: const ValueKey('savings-recurring-total'),
                strong: true,
              ),
              for (final g in view.byGroup)
                _line(g.label ?? 'Other', _money(c, g.subtotal)),
              _line('Saved monthly income', _money(c, view.savedMonthlyIncome)),
              Text(
                status.applied
                    ? 'Applied: ${status.appliedCount} · '
                          '${_money(c, status.appliedCents)}'
                          '${status.matchesCurrent ? '' : ' · changed since'}'
                    : 'Not applied to this month yet',
                key: const ValueKey('savings-recurring-applied'),
              ),
              Wrap(
                spacing: 8,
                children: [
                  FilledButton.icon(
                    key: const ValueKey('savings-add-recurring'),
                    onPressed: c.saving ? null : _form,
                    icon: const Icon(Icons.add),
                    label: const Text('Add payment'),
                  ),
                  OutlinedButton(
                    key: const ValueKey('savings-apply-recurring'),
                    onPressed: c.saving
                        ? null
                        : () => _run(context, () async {
                            final r = await c.applyRecurringPayments([
                              (year: _year, month: _month),
                            ]);
                            if (context.mounted) {
                              _toast(
                                context,
                                'Applied ${r.created}, already there ${r.skipped}',
                              );
                            }
                          }),
                    child: const Text('Apply to this month'),
                  ),
                ],
              ),
              if (view.items.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 24),
                  child: Text('No monthly payments yet.'),
                ),
              for (final p in view.items)
                ListTile(
                  key: ValueKey('savings-recurring-${p.id}'),
                  title: Text(p.label),
                  subtitle: Text(
                    [
                      p.groupLabel ?? 'Other',
                      if (p.isEssential) 'essential',
                      if (p.isAutomated) 'autopay',
                      if (p.dayOfMonth != null) 'day ${p.dayOfMonth}',
                      if (!p.active) 'paused',
                      if (p.active && !view.countsInMonth(p)) 'not this month',
                    ].join(' · '),
                  ),
                  trailing: Text(_money(c, p.amount)),
                  onTap: () => _form(p),
                ),
            ],
          ),
        );
      },
    );
  }
}

class RecurringPaymentForm extends StatefulWidget {
  const RecurringPaymentForm({
    required this.controller,
    this.payment,
    super.key,
  });
  final BudgetController controller;
  final RecurringPayment? payment;

  @override
  State<RecurringPaymentForm> createState() => _RecurringPaymentFormState();
}

class _RecurringPaymentFormState extends State<RecurringPaymentForm> {
  late final c = widget.controller;
  late final p = widget.payment;
  late final _label = TextEditingController(text: p?.label ?? '');
  late final _amount = TextEditingController(text: _decimalOf(c, p?.amount));
  late final _day = TextEditingController(
    text: p?.dayOfMonth?.toString() ?? '',
  );
  late final _group = TextEditingController(text: p?.storedGroupLabel ?? '');
  late final _scopeYear = TextEditingController(
    text: '${p?.scopeYear ?? int.parse(c.currentMonth.substring(0, 4))}',
  );
  late bool _essential = p?.isEssential ?? false;
  late bool _automated = p?.isAutomated ?? false;
  late bool _active = p?.active ?? true;
  late bool _custom = p?.customMonths ?? false;
  late final Set<int> _months = {...?p?.activeMonths};

  Future<void> _save() async {
    final ok = await _run(context, () async {
      final amount = _parse(c, _amount.text)!;
      final day = _automated ? null : _int(_day.text);
      final year = _custom ? _int(_scopeYear.text) : null;
      final months = _custom ? (_months.toList()..sort()) : null;
      if (p case final existing?) {
        await c.editRecurringPayment(
          existing.id,
          label: _label.text,
          amount: amount,
          dayOfMonth: day,
          groupLabel: _group.text,
          categoryId: existing.categoryId,
          isEssential: _essential,
          active: _active,
          isAutomated: _automated,
          customMonths: _custom,
          scopeYear: year,
          activeMonths: months,
          nextYearMonths: existing.nextYearMonths,
        );
      } else {
        await c.addRecurringPayment(
          label: _label.text,
          amount: amount,
          dayOfMonth: day,
          groupLabel: _group.text,
          isEssential: _essential,
          active: _active,
          isAutomated: _automated,
          customMonths: _custom,
          scopeYear: year,
          activeMonths: months,
        );
      }
    });
    if (ok && mounted) Navigator.of(context).pop();
  }

  Future<void> _delete() async {
    final ok = await _run(context, () => c.deleteRecurringPayment(p!.id));
    if (ok && mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(p == null ? 'New monthly payment' : 'Edit monthly payment'),
      actions: [
        if (p != null)
          IconButton(
            tooltip: 'Delete',
            onPressed: _delete,
            icon: const Icon(Icons.delete_outline),
          ),
      ],
    ),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _field('label', 'Label', _label),
        _field('amount', 'Amount', _amount, keyboard: _decimal),
        _field('group', 'Group (optional)', _group),
        SwitchListTile(
          title: const Text('Autopay'),
          value: _automated,
          onChanged: (v) => setState(() => _automated = v),
        ),
        if (!_automated)
          _field(
            'day',
            'Due day (optional)',
            _day,
            keyboard: TextInputType.number,
          ),
        SwitchListTile(
          title: const Text('Essential'),
          value: _essential,
          onChanged: (v) => setState(() => _essential = v),
        ),
        SwitchListTile(
          title: const Text('Active'),
          value: _active,
          onChanged: (v) => setState(() => _active = v),
        ),
        SwitchListTile(
          key: const ValueKey('field-custom-months'),
          title: const Text('Only some months'),
          value: _custom,
          onChanged: (v) => setState(() => _custom = v),
        ),
        if (_custom) ...[
          _field(
            'scope-year',
            'Year',
            _scopeYear,
            keyboard: TextInputType.number,
          ),
          Wrap(
            spacing: 6,
            children: [
              for (var m = 1; m <= 12; m++)
                FilterChip(
                  key: ValueKey('field-month-$m'),
                  label: Text(_monthNames[m - 1].substring(0, 3)),
                  selected: _months.contains(m),
                  onSelected: (on) =>
                      setState(() => on ? _months.add(m) : _months.remove(m)),
                ),
            ],
          ),
        ],
        const SizedBox(height: 12),
        FilledButton(
          key: const ValueKey('savings-save'),
          onPressed: c.saving ? null : _save,
          child: const Text('Save'),
        ),
      ],
    ),
  );
}

// ------------------------------------------------------------------ history

/// RN `SavingsYearHistoryScreen.tsx` + `SavingsCompareYearsScreen.tsx`.
class SavingsHistoryPage extends StatefulWidget {
  const SavingsHistoryPage({
    required this.controller,
    required this.year,
    super.key,
  });
  final BudgetController controller;
  final int year;

  @override
  State<SavingsHistoryPage> createState() => _SavingsHistoryPageState();
}

class _SavingsHistoryPageState extends State<SavingsHistoryPage> {
  late int _year = widget.year;

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        if (c.locked) {
          return const Scaffold(body: Center(child: Text('Budget locked')));
        }
        final ledger = c.savings;
        final h = yearHistory(ledger, _year);
        final compare = compareYears(ledger, [_year - 1, _year]);
        final delta = compare.deltas.single;
        String m(int v) => _money(c, v);
        return Scaffold(
          appBar: AppBar(title: const Text('Savings history')),
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              _stepper(
                label: '$_year',
                onPrev: () => setState(() => _year--),
                onNext: () => setState(() => _year++),
                prefix: 'history',
              ),
              Text('Years with data: ${historyYears(ledger).join(', ')}'),
              for (final r in h.months)
                ListTile(
                  key: ValueKey('savings-history-${r.month}'),
                  dense: true,
                  title: Text(_monthNames[r.month - 1]),
                  subtitle: Text(
                    'Income ${m(r.income)} · Payments ${m(r.monthlyPayments)}'
                    ' · Food ${m(r.food)} · Other ${m(r.other)}',
                  ),
                  trailing: Text(m(r.net)),
                ),
              const Divider(),
              _line(
                'Total net',
                m(h.totals.net),
                key: const ValueKey('savings-history-total-net'),
                strong: true,
              ),
              _line('Total income', m(h.totals.income)),
              _line(
                'Average net (${h.monthsWithData} months)',
                m(h.average.net),
              ),
              if (h.goals.savingsMonthly != null)
                _line('Monthly savings goal', m(h.goals.savingsMonthly!)),
              _line(
                'Net vs ${_year - 1}',
                '${m(delta.net)}${delta.netPct == null ? '' : ' (${delta.netPct}%)'}',
                key: const ValueKey('savings-history-delta'),
              ),
            ],
          ),
        );
      },
    );
  }
}

// ------------------------------------------------------------------- import

/// RN `SavingsImportScreen.tsx` over the deterministic text rung: paste,
/// analyze, review and select, then confirm. Cancelling writes nothing.
class SavingsImportPage extends StatefulWidget {
  const SavingsImportPage({required this.controller, super.key});
  final BudgetController controller;

  @override
  State<SavingsImportPage> createState() => _SavingsImportPageState();
}

class _SavingsImportPageState extends State<SavingsImportPage> {
  final _text = TextEditingController();
  SavingsImportScope _scope = SavingsImportScope.all;
  SavingsImportDraft? _draft;
  String? _job;
  final _off = <String>{};

  void _analyze() {
    final c = widget.controller;
    setState(() {
      _draft = c.analyzeSavingsImport(_text.text, scope: _scope);
      _job = c.newId();
      _off.clear();
    });
  }

  Future<void> _confirm() async {
    final c = widget.controller;
    final d = _draft!;
    List<T> keep<T>(String kind, List<T> rows) => [
      for (final (i, r) in rows.indexed)
        if (!_off.contains('$kind$i')) r,
    ];
    final ok = await _run(context, () async {
      final r = await c.commitSavingsImport(
        _job!,
        SavingsImportDraft(
          income: keep('i', d.income),
          spending: keep('s', d.spending),
          recurring: keep('r', d.recurring),
        ),
      );
      if (mounted) {
        _toast(
          context,
          'Imported ${r.income} income, ${r.spending} spending, '
          '${r.recurring} monthly payments',
        );
      }
    });
    if (ok && mounted) Navigator.of(context).pop();
  }

  Widget _row(String key, String title, String subtitle, int amount) =>
      CheckboxListTile(
        key: ValueKey('savings-import-row-$key'),
        value: !_off.contains(key),
        onChanged: (v) =>
            setState(() => v == true ? _off.remove(key) : _off.add(key)),
        title: Text(title),
        subtitle: Text(subtitle),
        secondary: Text(_money(widget.controller, amount)),
      );

  @override
  Widget build(BuildContext context) {
    final d = _draft;
    return Scaffold(
      appBar: AppBar(title: const Text('Import savings')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          DropdownButtonFormField<SavingsImportScope>(
            initialValue: _scope,
            decoration: const InputDecoration(labelText: 'Import'),
            items: const [
              DropdownMenuItem(
                value: SavingsImportScope.all,
                child: Text('Everything'),
              ),
              DropdownMenuItem(
                value: SavingsImportScope.income,
                child: Text('Income'),
              ),
              DropdownMenuItem(
                value: SavingsImportScope.spending,
                child: Text('Spending'),
              ),
              DropdownMenuItem(
                value: SavingsImportScope.recurring,
                child: Text('Monthly payments'),
              ),
            ],
            onChanged: (v) => setState(() => _scope = v ?? _scope),
          ),
          _field(
            'import-text',
            'Paste CSV or "label amount" lines',
            _text,
            maxLines: 6,
          ),
          OutlinedButton(
            key: const ValueKey('savings-import-analyze'),
            onPressed: _analyze,
            child: const Text('Analyze'),
          ),
          if (d != null && d.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Text('Nothing recognised in that text.'),
            ),
          if (d != null && !d.isEmpty) ...[
            const Padding(
              padding: EdgeInsets.only(top: 16),
              child: Text(
                'Review before importing. Nothing is saved until you confirm.',
              ),
            ),
            for (final (i, r) in d.income.indexed)
              _row('i$i', r.label, 'Income · ${r.date}', r.amount),
            for (final (i, r) in d.spending.indexed)
              _row('s$i', r.label, 'Spending · ${r.date}', r.amount),
            for (final (i, r) in d.recurring.indexed)
              _row('r$i', r.label, 'Monthly payment', r.amount),
            Row(
              children: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Cancel'),
                ),
                const Spacer(),
                FilledButton(
                  key: const ValueKey('savings-import-confirm'),
                  onPressed: widget.controller.saving ? null : _confirm,
                  child: const Text('Confirm import'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
