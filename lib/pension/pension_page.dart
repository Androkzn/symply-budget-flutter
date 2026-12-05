import 'package:material_ui/material_ui.dart';

import '../domain/budget.dart';
import '../domain/budget_controller.dart';
import 'pension_actions.dart';

/// Pension section (SB-PENSION-1). Layout follows RN `e112797`
/// `src/screens/budget/pension/PensionView.tsx`: a year stepper, the member
/// switcher (PensionMemberSwitcher.tsx, "Everyone" or one member) and the
/// Room / Goals / Contributions sub-tabs (PensionView.tsx:17-21). Entries are
/// made through member lines (PensionEntrySheet.tsx), months through the
/// backfill sheet (PensionBackfillSheet.tsx) and statements through the import
/// screen (PensionImportScreen.tsx). The parent owns navigation.
class PensionPage extends StatefulWidget {
  const PensionPage({required this.controller, this.members, super.key});
  final BudgetController controller;

  /// Household roster, member id → display name (pensionScope.ts:44-67).
  /// Defaults to the signed-in member as "You".
  final Map<String, String>? members;

  @override
  State<PensionPage> createState() => _PensionPageState();
}

enum PensionTab { room, goals, contributions }

const _tabLabels = {
  PensionTab.room: 'Room',
  PensionTab.goals: 'Goals',
  PensionTab.contributions: 'Contributions',
};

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

Money? _parse(BudgetController c, String text, {bool optional = false}) {
  final t = text.trim();
  if (t.isEmpty) {
    if (optional) return null;
    throw const FormatException('Enter an amount');
  }
  return Money.parse(t, c.view.currency);
}

Widget _field(String key, String label, TextEditingController ctl) => Padding(
  padding: const EdgeInsets.symmetric(vertical: 4),
  child: TextField(
    key: ValueKey('field-$key'),
    controller: ctl,
    decoration: InputDecoration(labelText: label),
    keyboardType: const TextInputType.numberWithOptions(decimal: true),
  ),
);

Widget _line(String label, String value, {Key? key}) => Padding(
  padding: const EdgeInsets.symmetric(vertical: 2),
  child: Row(
    children: [
      Expanded(child: Text(label)),
      Text(value, key: key),
    ],
  ),
);

/// pensionScope.ts:44-67: roster first, then owners only seen on accounts.
Map<String, String> pensionMemberOptions(
  BudgetController c,
  Map<String, String>? roster,
  PensionOverview? o,
) {
  final out = <String, String>{...?roster};
  if (roster == null) out[c.memberId] = 'You';
  for (final g in o?.groups ?? const <PensionGroup>[]) {
    final id = g.memberId;
    if (id == null || out.containsKey(id)) continue;
    out[id] = id == c.memberId ? 'You' : 'Household member';
  }
  return out;
}

int _defaultYear(BudgetController c) {
  final now = int.parse(c.currentMonth.substring(0, 4));
  final years = pensionYears;
  return years.contains(now)
      ? now
      : years.lastWhere((y) => y <= now, orElse: () => years.first);
}

class _PensionPageState extends State<PensionPage> {
  BudgetController get c => widget.controller;
  late int _year = _defaultYear(c);
  String? _member; // null: Everyone
  PensionTab _tab = PensionTab.room;

  @override
  void initState() {
    super.initState();
    // getRegisteredOverview writes due recurring legs (localRegisteredApi.ts:263).
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || c.locked) return;
      try {
        await c.materializePensionRecurring();
      } catch (_) {
        // A failed write leaves the legs virtual; views still count them.
      }
    });
  }

  Future<void> _open(Widget page) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

  Future<void> _act(Future<void> Function() action) async {
    try {
      await action();
    } catch (e) {
      if (mounted) _toast(context, _message(e));
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Pension'),
      actions: [
        IconButton(
          tooltip: 'Import',
          icon: const Icon(Icons.upload_file_outlined),
          onPressed: () =>
              _open(PensionImportPage(controller: c, members: widget.members)),
        ),
      ],
    ),
    body: AnimatedBuilder(
      animation: c,
      builder: (context, _) {
        if (c.locked) return const Center(child: Text('Budget locked'));
        PensionOverview? o;
        String? error;
        try {
          o = c.pensionOverviewFor(_year);
        } on LimitsNotConfigured catch (e) {
          error = '$e';
        }
        final options = pensionMemberOptions(c, widget.members, o);
        return ListView(
          key: const ValueKey('pension-list'),
          padding: const EdgeInsets.all(16),
          children: [
            _yearRow(),
            _memberChips(options),
            _tabs(),
            if (error != null)
              Text(error, key: const ValueKey('pension-error'))
            else ...[
              _totals(o!),
              ...switch (_tab) {
                PensionTab.room => _room(o, options),
                PensionTab.goals => _goals(o, options),
                PensionTab.contributions => _contributions(o, options),
              },
              if (_member == null) ..._memberTotals(o, options),
            ],
          ],
        );
      },
    ),
  );

  Widget _yearRow() {
    final years = pensionYears;
    return Row(
      children: [
        IconButton(
          key: const ValueKey('pension-year-prev'),
          tooltip: 'Previous year',
          icon: const Icon(Icons.chevron_left),
          onPressed: _year > years.first ? () => setState(() => _year--) : null,
        ),
        Expanded(
          child: Center(
            child: Text(
              '$_year',
              key: const ValueKey('pension-year-label'),
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
        ),
        IconButton(
          key: const ValueKey('pension-year-next'),
          tooltip: 'Next year',
          icon: const Icon(Icons.chevron_right),
          onPressed: _year < years.last ? () => setState(() => _year++) : null,
        ),
      ],
    );
  }

  Widget _memberChips(Map<String, String> options) => Wrap(
    spacing: 8,
    children: [
      ChoiceChip(
        key: const ValueKey('pension-member-all'),
        label: const Text('Everyone'),
        selected: _member == null,
        onSelected: (_) => setState(() => _member = null),
      ),
      for (final e in options.entries)
        ChoiceChip(
          key: ValueKey('pension-member-${e.key}'),
          label: Text(e.value),
          selected: _member == e.key,
          onSelected: (_) => setState(() => _member = e.key),
        ),
    ],
  );

  Widget _tabs() => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Wrap(
      spacing: 8,
      children: [
        for (final t in PensionTab.values)
          ChoiceChip(
            key: ValueKey('pension-tab-${t.name}'),
            label: Text(_tabLabels[t]!),
            selected: _tab == t,
            onSelected: (_) => setState(() => _tab = t),
          ),
      ],
    ),
  );

  PensionTotals _scopeTotals(PensionOverview o) => _member == null
      ? o.totals
      : (o.group(_member)?.totals ?? PensionTotals());

  List<PensionRoom> _lines(PensionOverview o) =>
      o.lines(memberId: _member, all: _member == null);

  Widget _totals(PensionOverview o) {
    final t = _scopeTotals(o);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          children: [
            _line(
              'Balance',
              _money(c, t.balance),
              key: const ValueKey('pension-total-balance'),
            ),
            _line(
              'Room remaining',
              _money(c, t.roomRemaining),
              key: const ValueKey('pension-total-room'),
            ),
            _line(
              'You contributed',
              _money(c, t.contributedSelf),
              key: const ValueKey('pension-total-self'),
            ),
            _line(
              'Employer contributed',
              _money(c, t.contributedEmployer),
              key: const ValueKey('pension-total-employer'),
            ),
            _line(
              'Goal',
              _money(c, t.goal),
              key: const ValueKey('pension-total-goal'),
            ),
            _line(
              'Goal progress',
              '${t.goalPct}%',
              key: const ValueKey('pension-total-goal-pct'),
            ),
            if (o.warnings.contains(roomOverContribution))
              const Text(
                'Over-contribution: room is below zero.',
                key: ValueKey('pension-warning'),
              ),
          ],
        ),
      ),
    );
  }

  String _who(Map<String, String> options, String? id) =>
      id == null ? 'Household' : options[id] ?? 'Household member';

  Widget _row(
    PensionRoom r,
    Map<String, String> options,
    List<Widget> lines, {
    List<Widget> actions = const [],
  }) => Card(
    key: ValueKey('pension-row-${r.account.id}'),
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            [
              r.account.label,
              if (_member == null) _who(options, r.account.memberId),
              ?r.account.institution,
            ].join(' · '),
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          ...lines,
          if (actions.isNotEmpty) Wrap(spacing: 4, children: actions),
        ],
      ),
    ),
  );

  Widget _add(String key, String label, VoidCallback onPressed) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: OutlinedButton.icon(
      key: ValueKey(key),
      icon: const Icon(Icons.add),
      label: Text(label),
      onPressed: onPressed,
    ),
  );

  void _entry(PensionEntryMode mode, {String? accountType}) => _open(
    PensionEntryPage(
      controller: c,
      mode: mode,
      members: pensionMemberOptions(c, widget.members, null),
      memberId: _member,
      accountType: accountType,
      year: _year,
    ),
  );

  /// PensionRoomView.tsx: room per line; delete clears only the room.
  List<Widget> _room(PensionOverview o, Map<String, String> options) => [
    _add('pension-room-add', 'Add room', () => _entry(PensionEntryMode.room)),
    for (final r in _lines(o))
      _row(
        r,
        options,
        [
          _line(
            'Room remaining',
            _money(c, r.result.roomRemaining),
            key: ValueKey('pension-room-${r.account.id}'),
          ),
          _line('Used this year', _money(c, r.result.used)),
        ],
        actions: [
          if (r.account.startingRoom != null && r.account.memberId != null)
            TextButton(
              key: ValueKey('pension-room-delete-${r.account.id}'),
              onPressed: () => _act(
                () async => c.setMemberLine(
                  memberId: r.account.memberId!,
                  accountType: r.account.accountType,
                  room: null,
                ),
              ),
              child: const Text('Delete room'),
            ),
        ],
      ),
  ];

  /// PensionGoalsView.tsx: lines with a goal; delete clears only the goal.
  List<Widget> _goals(PensionOverview o, Map<String, String> options) => [
    _add('pension-goal-add', 'Add goal', () => _entry(PensionEntryMode.goal)),
    for (final r in _lines(o))
      if (r.result.goal != null)
        _row(
          r,
          options,
          [
            _line(
              'Goal',
              '${_money(c, r.result.goalContributed)} of '
                  '${_money(c, r.result.goal!)} (${r.result.goalPct}%)',
              key: ValueKey('pension-goal-${r.account.id}'),
            ),
          ],
          actions: [
            if (r.account.memberId != null)
              TextButton(
                key: ValueKey('pension-goal-delete-${r.account.id}'),
                onPressed: () => _act(
                  () async => c.setMemberLine(
                    memberId: r.account.memberId!,
                    accountType: r.account.accountType,
                    goal: null,
                    goalPct: null,
                  ),
                ),
                child: const Text('Delete goal'),
              ),
          ],
        ),
  ];

  /// PensionContributionsView.tsx: rows with contributions or a recurring
  /// amount; edit months opens the backfill sheet; delete clears the year.
  List<Widget> _contributions(
    PensionOverview o,
    Map<String, String> options,
  ) => [
    _add(
      'pension-contribution-add',
      'Add contribution',
      () => _entry(PensionEntryMode.contribution),
    ),
    _add(
      'pension-recurring-add',
      'Set monthly amount',
      () => _entry(PensionEntryMode.recurring),
    ),
    for (final r in contributionLines(
      o,
      memberId: _member,
      all: _member == null,
    ))
      _row(
        r,
        options,
        [
          _line(
            'You',
            _money(c, r.result.usedSelf),
            key: ValueKey('pension-self-${r.account.id}'),
          ),
          _line(
            'Employer',
            _money(c, r.result.usedEmployer),
            key: ValueKey('pension-employer-${r.account.id}'),
          ),
          _line(
            'Balance',
            _money(c, r.balance),
            key: ValueKey('pension-balance-${r.account.id}'),
          ),
          if (r.account.regularContribution != null ||
              r.account.employerMatch != null)
            Text(
              'Monthly: ${_money(c, r.account.regularContribution ?? 0)}'
              ' + employer ${_money(c, r.account.employerMatch ?? 0)}',
            ),
        ],
        actions: [
          if (r.account.memberId != null &&
              ['tfsa', 'rrsp'].contains(r.account.accountType)) ...[
            TextButton(
              key: ValueKey('pension-contribution-edit-months-${r.account.id}'),
              onPressed: () => _open(
                PensionBackfillPage(
                  controller: c,
                  memberId: r.account.memberId!,
                  accountType: r.account.accountType,
                  year: _year,
                ),
              ),
              child: const Text('Edit months'),
            ),
            TextButton(
              key: ValueKey('pension-contribution-delete-${r.account.id}'),
              onPressed: () => _confirmDelete(r),
              child: const Text('Delete'),
            ),
          ],
        ],
      ),
  ];

  Future<void> _confirmDelete(PensionRoom r) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Delete ${r.account.label} contributions for $_year?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('pension-confirm-delete'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _act(
      () async => c.deleteMemberContributions(
        memberId: r.account.memberId!,
        accountType: r.account.accountType,
        year: _year,
      ),
    );
  }

  /// Per-owner totals (localRegisteredProjector.ts:321-334 groups).
  List<Widget> _memberTotals(
    PensionOverview o,
    Map<String, String> options,
  ) => [
    if (o.groups.isNotEmpty)
      const Padding(
        padding: EdgeInsets.only(top: 16, bottom: 4),
        child: Text('By member', style: TextStyle(fontWeight: FontWeight.w600)),
      ),
    for (final g in o.groups) ...[
      _line(
        '${_who(options, g.memberId)} balance',
        _money(c, g.totals.balance),
        key: ValueKey('pension-member-total-${g.memberId ?? 'household'}'),
      ),
      _line(
        '${_who(options, g.memberId)} contributed',
        _money(c, g.totals.contributed),
        key: ValueKey('pension-member-contrib-${g.memberId ?? 'household'}'),
      ),
    ],
  ];
}

// ------------------------------------------------------------------ entry

enum PensionEntryMode { room, goal, recurring, contribution }

const _entryTitles = {
  PensionEntryMode.room: 'Contribution room',
  PensionEntryMode.goal: 'Annual goal',
  PensionEntryMode.recurring: 'Monthly contribution',
  PensionEntryMode.contribution: 'Add contribution',
};

/// PensionEntrySheet.tsx: pick a member and TFSA/RRSP, then one amount.
class PensionEntryPage extends StatefulWidget {
  const PensionEntryPage({
    required this.controller,
    required this.mode,
    required this.members,
    required this.year,
    this.memberId,
    this.accountType,
    super.key,
  });
  final BudgetController controller;
  final PensionEntryMode mode;
  final Map<String, String> members;
  final int year;
  final String? memberId;
  final String? accountType;

  @override
  State<PensionEntryPage> createState() => _PensionEntryPageState();
}

class _PensionEntryPageState extends State<PensionEntryPage> {
  BudgetController get c => widget.controller;
  late String? _member =
      widget.memberId ??
      (widget.members.length == 1 ? widget.members.keys.single : null);
  late String _type = widget.accountType ?? 'tfsa';
  bool _percent = false;
  bool _employerOn = false;
  bool _matchSelf = true;
  final _primary = TextEditingController();
  final _employer = TextEditingController();
  String? _error;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _employerOn = widget.mode == PensionEntryMode.recurring;
    _prefill();
  }

  /// PensionEntrySheet.tsx:140-163: editing shows the current value.
  void _prefill() {
    final m = _member;
    if (m == null) return;
    final line = c.pension.memberLine(m, _type);
    String dec(int? v) =>
        v == null ? '' : Money(v, currency: c.view.currency).toDecimalString();
    switch (widget.mode) {
      case PensionEntryMode.room:
        _primary.text = dec(line?.startingRoom);
      case PensionEntryMode.goal:
        _percent = line?.annualGoalPct != null;
        _primary.text = _percent
            ? '${line!.annualGoalPct}'
            : dec(line?.annualGoal);
      case PensionEntryMode.recurring:
        _primary.text = dec(line?.regularContribution);
        final emp = line?.employerMatch ?? 0;
        _matchSelf = emp > 0 && emp == (line?.regularContribution ?? 0);
        _employer.text = emp > 0 && !_matchSelf ? dec(emp) : '';
      case PensionEntryMode.contribution:
        _primary.text = '';
    }
  }

  @override
  void dispose() {
    _primary.dispose();
    _employer.dispose();
    super.dispose();
  }

  bool get _showEmployer =>
      widget.mode == PensionEntryMode.recurring ||
      (widget.mode == PensionEntryMode.contribution && _employerOn);

  Future<void> _save() async {
    final member = _member;
    if (member == null) {
      setState(() => _error = 'Choose a member');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final primary = _primary.text;
      Money? employer() => !_showEmployer
          ? null
          : _matchSelf
          ? _parse(c, primary)
          : _parse(c, _employer.text, optional: true);
      switch (widget.mode) {
        case PensionEntryMode.contribution:
          await c.addMemberContribution(
            memberId: member,
            accountType: _type,
            amount: _parse(c, primary)!,
            employerAmount: employer(),
          );
        case PensionEntryMode.goal:
          if (_percent) {
            final pct = int.tryParse(primary.trim());
            if (pct == null) throw const FormatException('Enter a percent');
            await c.setMemberLine(
              memberId: member,
              accountType: _type,
              goalPct: pct,
              goal: null,
            );
          } else {
            await c.setMemberLine(
              memberId: member,
              accountType: _type,
              goal: _parse(c, primary),
              goalPct: null,
            );
          }
        case PensionEntryMode.recurring:
          await c.setMemberLine(
            memberId: member,
            accountType: _type,
            regularContribution: _parse(c, primary),
            employerMatch: employer(),
          );
        case PensionEntryMode.room:
          await c.setMemberLine(
            memberId: member,
            accountType: _type,
            room: _parse(c, primary),
          );
      }
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) setState(() => _error = _message(e));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String get _primaryLabel => switch (widget.mode) {
    PensionEntryMode.room => 'Contribution room',
    PensionEntryMode.goal => _percent ? 'Goal (% of room)' : 'Goal amount',
    PensionEntryMode.recurring => 'Monthly amount — you',
    PensionEntryMode.contribution => 'Your contribution',
  };

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(_entryTitles[widget.mode]!)),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Wrap(
          spacing: 8,
          children: [
            for (final e in widget.members.entries)
              ChoiceChip(
                key: ValueKey('pension-entry-member-${e.key}'),
                label: Text(e.value),
                selected: _member == e.key,
                onSelected: (_) => setState(() {
                  _member = e.key;
                  _prefill();
                }),
              ),
          ],
        ),
        Wrap(
          spacing: 8,
          children: [
            for (final t in const ['tfsa', 'rrsp'])
              ChoiceChip(
                key: ValueKey('pension-entry-type-$t'),
                label: Text(registeredTypeLabels[t]!),
                selected: _type == t,
                onSelected: (_) => setState(() {
                  _type = t;
                  _prefill();
                }),
              ),
          ],
        ),
        if (widget.mode == PensionEntryMode.goal)
          Wrap(
            spacing: 8,
            children: [
              for (final p in const [false, true])
                ChoiceChip(
                  key: ValueKey(
                    'pension-entry-goalmode-${p ? 'percent' : 'amount'}',
                  ),
                  label: Text(p ? 'Percent' : 'Amount'),
                  selected: _percent == p,
                  onSelected: (_) => setState(() => _percent = p),
                ),
            ],
          ),
        _field('primary', _primaryLabel, _primary),
        if (widget.mode == PensionEntryMode.contribution)
          SwitchListTile(
            key: const ValueKey('pension-entry-employer-toggle'),
            title: const Text('Employer contributed too'),
            value: _employerOn,
            onChanged: (v) => setState(() => _employerOn = v),
          ),
        if (_showEmployer) ...[
          SwitchListTile(
            key: const ValueKey('pension-entry-employer-match-toggle'),
            title: const Text('Employer matches my amount'),
            value: _matchSelf,
            onChanged: (v) => setState(() => _matchSelf = v),
          ),
          if (!_matchSelf) _field('employer', 'Employer amount', _employer),
        ],
        if (_error != null)
          Text(
            _error!,
            key: const ValueKey('pension-entry-error'),
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        const SizedBox(height: 12),
        FilledButton(
          key: const ValueKey('pension-save'),
          onPressed: _saving ? null : _save,
          child: const Text('Save'),
        ),
      ],
    ),
  );
}

// --------------------------------------------------------------- backfill

/// PensionBackfillSheet.tsx: twelve months of you / employer amounts for one
/// member line and year, saved as a replacement of that year's regular legs.
class PensionBackfillPage extends StatefulWidget {
  const PensionBackfillPage({
    required this.controller,
    required this.memberId,
    required this.accountType,
    required this.year,
    super.key,
  });
  final BudgetController controller;
  final String memberId;
  final String accountType;
  final int year;

  @override
  State<PensionBackfillPage> createState() => _PensionBackfillPageState();
}

class _PensionBackfillPageState extends State<PensionBackfillPage> {
  BudgetController get c => widget.controller;
  late final List<TextEditingController> _self, _employer;
  String? _error;

  @override
  void initState() {
    super.initState();
    final months = c.pensionMemberMonthly(
      widget.memberId,
      widget.accountType,
      widget.year,
    );
    String dec(int v) =>
        v == 0 ? '' : Money(v, currency: c.view.currency).toDecimalString();
    _self = [for (final m in months) TextEditingController(text: dec(m.self))];
    _employer = [
      for (final m in months) TextEditingController(text: dec(m.employer)),
    ];
  }

  @override
  void dispose() {
    for (final t in [..._self, ..._employer]) {
      t.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    try {
      int v(TextEditingController t) =>
          _parse(c, t.text, optional: true)?.minor ?? 0;
      await c.backfillMemberContributions(
        memberId: widget.memberId,
        accountType: widget.accountType,
        year: widget.year,
        entries: [
          for (var i = 0; i < 12; i++)
            (month: i + 1, self: v(_self[i]), employer: v(_employer[i])),
        ],
      );
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      setState(() => _error = _message(e));
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(
        '${registeredTypeLabels[widget.accountType]} months ${widget.year}',
      ),
    ),
    body: ListView(
      key: const ValueKey('pension-backfill-list'),
      padding: const EdgeInsets.all(16),
      children: [
        for (var i = 0; i < 12; i++)
          Row(
            children: [
              SizedBox(width: 36, child: Text('${i + 1}')),
              Expanded(child: _field('self-${i + 1}', 'You', _self[i])),
              const SizedBox(width: 8),
              Expanded(
                child: _field('employer-${i + 1}', 'Employer', _employer[i]),
              ),
            ],
          ),
        if (_error != null)
          Text(_error!, key: const ValueKey('pension-backfill-error')),
        FilledButton(
          key: const ValueKey('pension-backfill-save'),
          onPressed: _save,
          child: const Text('Save'),
        ),
      ],
    ),
  );
}

// ----------------------------------------------------------------- import

/// PensionImportScreen.tsx: paste → analyze (draft, nothing written) →
/// assign owners → confirm. Only accounts with contributions are committed
/// (:177-182); the offline text rung finds balances only.
class PensionImportPage extends StatefulWidget {
  const PensionImportPage({required this.controller, this.members, super.key});
  final BudgetController controller;
  final Map<String, String>? members;

  @override
  State<PensionImportPage> createState() => _PensionImportPageState();
}

class _Draft {
  _Draft(this.source);
  final DraftRegisteredAccount source;
  String? memberId;
  bool include = true;
}

class _PensionImportPageState extends State<PensionImportPage> {
  BudgetController get c => widget.controller;
  final _text = TextEditingController();
  List<_Draft>? _drafts;
  String? _notice;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _analyze() {
    if (_text.text.trim().isEmpty) {
      setState(() => _notice = 'Paste your statement text first.');
      return;
    }
    final drafts = [
      for (final d in c.analyzeRegisteredImport(_text.text)) _Draft(d),
    ];
    setState(() {
      _drafts = drafts;
      _notice = drafts.isEmpty ? 'No accounts found' : null;
    });
  }

  Future<void> _confirm() async {
    final included = [
      for (final d in _drafts ?? const <_Draft>[])
        if (d.include && d.source.contributions.isNotEmpty) d,
    ];
    if (included.isEmpty) {
      setState(
        () => _notice =
            'Nothing to add: select at least one account with contributions.',
      );
      return;
    }
    try {
      await c.commitRegisteredImport(c.newId(), [
        for (final d in included)
          RegisteredImportAccount(
            accountType: d.source.accountType ?? 'rrsp',
            memberId: d.memberId,
            institution: d.source.institution,
            isEmployerPlan: d.source.isEmployerPlan,
            employerName: d.source.employerName,
            balance: d.source.balance,
            contributions: d.source.contributions,
          ),
      ]);
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      setState(() => _notice = _message(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final members = pensionMemberOptions(c, widget.members, null);
    return Scaffold(
      appBar: AppBar(title: const Text('Import statement')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            key: const ValueKey('field-import-text'),
            controller: _text,
            minLines: 4,
            maxLines: 10,
            decoration: const InputDecoration(labelText: 'Statement text'),
          ),
          FilledButton(
            key: const ValueKey('pension-import-analyze'),
            onPressed: _analyze,
            child: const Text('Analyze'),
          ),
          if (_notice != null)
            Text(_notice!, key: const ValueKey('pension-import-message')),
          for (final (i, d) in (_drafts ?? const <_Draft>[]).indexed)
            Card(
              key: ValueKey('pension-import-draft-$i'),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    CheckboxListTile(
                      key: ValueKey('pension-import-include-$i'),
                      value: d.include,
                      onChanged: (v) => setState(() => d.include = v ?? false),
                      title: Text(
                        registeredTypeLabels[d.source.accountType ?? 'rrsp']!,
                      ),
                      subtitle: Text(
                        '${d.source.balance == null ? 'No balance' : _money(c, d.source.balance!)}'
                        ' · ${d.source.contributions.length} contributions',
                      ),
                    ),
                    Wrap(
                      spacing: 8,
                      children: [
                        for (final e in members.entries)
                          ChoiceChip(
                            key: ValueKey('pension-import-member-$i-${e.key}'),
                            label: Text(e.value),
                            selected: d.memberId == e.key,
                            onSelected: (on) =>
                                setState(() => d.memberId = on ? e.key : null),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          if (_drafts?.isNotEmpty ?? false)
            FilledButton(
              key: const ValueKey('pension-import-confirm'),
              onPressed: _confirm,
              child: const Text('Add to pension'),
            ),
        ],
      ),
    );
  }
}
