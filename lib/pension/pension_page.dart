import 'package:material_ui/material_ui.dart';

import '../domain/budget.dart';
import '../domain/budget_controller.dart';
import '../theme/tokens.g.dart';
import '../ui_kit/sheet_form.dart';
import '../ui_kit/ui_kit.dart';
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

/// RN budgetFormat.ts formatBudgetCurrency (the Pension views' formatter):
/// whole units, sign before the symbol ("$6,236", "-$2,334").
String _money(BudgetController c, int minor) =>
    formatMinor(minor, c.view.currency, displayCurrency: c.view.currency);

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
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: c,
    builder: (context, _) {
      PensionOverview? o;
      String? error;
      if (!c.locked) {
        try {
          o = c.pensionOverviewFor(_year);
        } on LimitsNotConfigured catch (e) {
          error = '$e';
        }
      }
      final options = pensionMemberOptions(c, widget.members, o);
      // PensionMemberSwitcher.tsx:47-50: a scope that left the roster falls
      // back to Everyone.
      final member = options.containsKey(_member) ? _member : null;
      final colors = SbTheme.of(context);
      return Scaffold(
        body: Column(
          children: [
            SbScreenHeader(
              title: 'Pension',
              titleWidget: _switcher(context, options, member),
              onBack: () => Navigator.of(context).maybePop(),
              // SB-PENSION-1 imports: RN reaches PensionImportScreen only from
              // the hidden Accounts tab (PensionAccountsView.tsx:113), so the
              // entry stays a header action.
              trailing: IconButton(
                tooltip: 'Import',
                icon: Icon(
                  Icons.upload_file_outlined,
                  color: colors.primaryDark,
                ),
                onPressed: () => _open(
                  PensionImportPage(controller: c, members: widget.members),
                ),
              ),
            ),
            Expanded(
              child: c.locked
                  ? const Center(child: Text('Budget locked'))
                  : ListView(
                      key: const ValueKey('pension-list'),
                      padding: EdgeInsets.fromLTRB(
                        SbSpace.base,
                        SbSpace.sm,
                        SbSpace.base,
                        SbSpace.xxl + MediaQuery.paddingOf(context).bottom,
                      ),
                      children: [
                        _yearRow(),
                        // PensionView.tsx:66-71: FilterTabs, no active dot.
                        SbSegmentControl<PensionTab>(
                          key: const ValueKey('pension-tabs'),
                          segments: _tabLabels,
                          selected: _tab,
                          scaleDown: true,
                          labelKey: (t) => ValueKey('pension-tab-${t.name}'),
                          onChanged: (t) => setState(() => _tab = t),
                        ),
                        const SizedBox(height: SbSpace.base),
                        if (error != null)
                          Text(error, key: const ValueKey('pension-error'))
                        else
                          ..._gapped(switch (_tab) {
                            PensionTab.room => _room(
                              context,
                              o!,
                              options,
                              member,
                            ),
                            PensionTab.goals => _goals(
                              context,
                              o!,
                              options,
                              member,
                            ),
                            PensionTab.contributions => _contributions(
                              context,
                              o!,
                              options,
                              member,
                            ),
                          }),
                      ],
                    ),
            ),
          ],
        ),
      );
    },
  );

  /// RN sub-view root `gap: Spacing.base` (PensionRoomView.tsx styles.root).
  List<Widget> _gapped(List<Widget> children) => [
    for (var i = 0; i < children.length; i++) ...[
      if (i > 0) const SizedBox(height: SbSpace.base),
      children[i],
    ],
  ];

  /// RN BudgetMonthHeader `unit="year"` `pinned={false}` (Pension shares
  /// its parent's scroll and background).
  Widget _yearRow() {
    final years = pensionYears;
    return SbMonthHeader.year(
      label: '$_year',
      pinned: false,
      prevKey: const ValueKey('pension-year-prev'),
      nextKey: const ValueKey('pension-year-next'),
      labelKey: const ValueKey('pension-year-label'),
      onPrev: _year > years.first ? () => setState(() => _year--) : null,
      onNext: _year < years.last ? () => setState(() => _year++) : null,
    );
  }

  /// PensionMemberSwitcher.tsx:52-100: the header title is the member scope
  /// ("Everyone" or a name) with a chevron; one option shows plain "Pension".
  Widget _switcher(
    BuildContext context,
    Map<String, String> options,
    String? member,
  ) {
    final colors = SbTheme.of(context);
    final style = SbType.headline.style.copyWith(color: colors.textPrimary);
    if (options.length < 2) {
      return Text(
        'Pension',
        key: const ValueKey('pension-member-switcher-title'),
        style: style,
        maxLines: 1,
      );
    }
    final label = member == null ? 'Everyone' : options[member]!;
    return Semantics(
      button: true,
      label: 'Pension: $label. Switch member',
      excludeSemantics: true,
      child: InkWell(
        key: const ValueKey('pension-member-switcher-trigger'),
        borderRadius: BorderRadius.circular(SbRadius.sm),
        onTap: () => _pickMember(context, options, member),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: SbSpace.sm,
            vertical: SbSpace.xs,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: SbSpace.xs,
            children: [
              Flexible(
                child: Text(
                  label,
                  key: const ValueKey('pension-member-switcher-title'),
                  style: style,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Icon(
                Icons.keyboard_arrow_down,
                size: 20,
                color: colors.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// PensionMemberSwitcher.tsx:102-170: "Whose pension" sheet, an Everyone
  /// row then one row per member; the selected row has a primary edge.
  Future<void> _pickMember(
    BuildContext context,
    Map<String, String> options,
    String? member,
  ) async {
    final colors = SbTheme.of(context);
    final accent = Theme.of(context).colorScheme.primary;
    Widget row(
      String key,
      bool selected,
      Widget leading,
      String title,
      String? subtitle,
      String? value,
    ) => Padding(
      padding: const EdgeInsets.only(bottom: SbSpace.sm),
      child: Material(
        color: colors.backgroundSecondary,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(SbRadius.lg),
          side: BorderSide(
            color: selected ? colors.primary : Colors.transparent,
            width: 1.5,
          ),
        ),
        child: InkWell(
          key: ValueKey(key),
          borderRadius: BorderRadius.circular(SbRadius.lg),
          onTap: () => Navigator.of(context).pop((value: value)),
          child: Padding(
            padding: const EdgeInsets.all(SbSpace.base),
            child: Row(
              spacing: SbSpace.md,
              children: [
                leading,
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: SbType.body.style.copyWith(
                          fontWeight: FontWeight.w600,
                          color: colors.textPrimary,
                        ),
                      ),
                      if (subtitle != null)
                        Text(
                          subtitle,
                          style: SbType.caption1.style.copyWith(
                            color: colors.textSecondary,
                          ),
                        ),
                    ],
                  ),
                ),
                // The Everyone row's leading icon already shows selection.
                if (selected && value != null)
                  Icon(Icons.check_circle, color: accent, size: 24),
              ],
            ),
          ),
        ),
      ),
    );
    final picked = await showModalBottomSheet<({String? value})>(
      context: context,
      isScrollControlled: true,
      backgroundColor: colors.backgroundMain,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            SbSpace.base,
            SbSpace.sm,
            SbSpace.base,
            SbSpace.base,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  IconButton(
                    tooltip: 'Close',
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  Expanded(
                    child: Text(
                      'Whose pension',
                      textAlign: TextAlign.center,
                      style: SbType.headline.style.copyWith(
                        color: colors.textPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 48),
                ],
              ),
              const SizedBox(height: SbSpace.sm),
              row(
                'pension-member-all',
                member == null,
                Icon(
                  member == null
                      ? Icons.check_circle
                      : Icons.radio_button_unchecked,
                  size: 28,
                  color: member == null ? accent : colors.textTertiary,
                ),
                'Everyone',
                "Every member's room, goals and contributions",
                null,
              ),
              for (final e in options.entries)
                row(
                  'pension-member-${e.key}',
                  member == e.key,
                  _avatar(context, e.value),
                  e.value,
                  null,
                  e.key,
                ),
            ],
          ),
        ),
      ),
    );
    if (picked != null && mounted) setState(() => _member = picked.value);
  }

  /// RN Avatar `size="sm"` initials fallback.
  Widget _avatar(BuildContext context, String name) {
    final colors = SbTheme.of(context);
    final initial = name.trim().isEmpty ? '?' : name.trim()[0].toUpperCase();
    return CircleAvatar(
      radius: 14,
      backgroundColor: colors.surfaceSelected,
      child: Text(
        initial,
        style: SbType.caption1.style.copyWith(
          fontWeight: FontWeight.w600,
          color: colors.primaryDark,
        ),
      ),
    );
  }

  String _who(Map<String, String> options, String? id) =>
      id == null ? 'Household' : options[id] ?? 'Household member';

  /// Row title: type label, plus " · name" when rows can belong to different
  /// people (pensionScope.ts showsMemberOnRows).
  String _title(PensionRoom r, Map<String, String> options, String? member) =>
      member == null
      ? '${r.account.label} · ${_who(options, r.account.memberId)}'
      : r.account.label;

  void _entry(PensionEntryMode mode, {String? memberId, String? accountType}) =>
      showPensionEntrySheet(
        context,
        controller: c,
        mode: mode,
        members: pensionMemberOptions(c, widget.members, null),
        memberId: memberId ?? _member,
        accountType: accountType,
        year: _year,
      );

  bool _editable(PensionRoom r) =>
      r.account.memberId != null &&
      ['tfsa', 'rrsp'].contains(r.account.accountType);

  TextStyle _caption(BuildContext context, {Color? color, bool bold = false}) =>
      SbType.caption1.style.copyWith(
        color: color ?? SbTheme.of(context).textSecondary,
        fontWeight: bold ? FontWeight.w600 : null,
      );

  Widget _titleText(BuildContext context, String text) => Text(
    text,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: SbType.body.style.copyWith(
      fontWeight: FontWeight.w600,
      color: SbTheme.of(context).textPrimary,
    ),
  );

  Widget _trash(
    BuildContext context,
    String key,
    String label,
    VoidCallback onTap,
  ) => IconButton(
    key: ValueKey(key),
    tooltip: label,
    visualDensity: VisualDensity.compact,
    icon: Icon(
      Icons.delete_outline,
      size: 18,
      color: SbTheme.of(context).textTertiary,
    ),
    onPressed: onTap,
  );

  /// PensionRoomView.tsx:153-171 etc.: centred icon + caption copy.
  Widget _empty(BuildContext context, String key, IconData icon, String text) {
    final colors = SbTheme.of(context);
    return Padding(
      key: ValueKey(key),
      padding: const EdgeInsets.symmetric(
        vertical: SbSpace.xxl,
        horizontal: SbSpace.lg,
      ),
      child: Column(
        spacing: SbSpace.sm,
        children: [
          Icon(icon, size: 38, color: colors.textTertiary),
          Text(text, textAlign: TextAlign.center, style: _caption(context)),
        ],
      ),
    );
  }

  /// RN PensionRoomView.tsx:131-150: one filled CTA.
  /// PensionRoomView.tsx:173-246: outlined pressable card per line with
  /// room > 0: avatar + title, trash, chevron; "used of total" with the
  /// percentage; the progress bar; "remaining" / "over your room".
  List<Widget> _room(
    BuildContext context,
    PensionOverview o,
    Map<String, String> options,
    String? member,
  ) {
    final colors = SbTheme.of(context);
    final accent = Theme.of(context).colorScheme.primary;
    final rooms = [
      for (final r in o.lines(memberId: member, all: member == null))
        if ((r.account.startingRoom ?? 0) > 0) r,
    ];
    return [
      Row(
        children: [
          _cta(
            context,
            key: const ValueKey('pension-room-add'),
            icon: Icons.add,
            label: 'Add contribution room',
            filled: true,
            onPressed: () => _entry(PensionEntryMode.room),
          ),
        ],
      ),
      if (rooms.isEmpty)
        _empty(
          context,
          'pension-room-empty',
          Icons.verified_user_outlined,
          member == null
              ? "Add each person's RRSP and TFSA contribution room — no "
                    "account needed. You'll find these numbers on your CRA My "
                    'Account.'
              : "Add ${options[member]}'s RRSP and TFSA contribution room — "
                    "no account needed. You'll find these numbers on their CRA "
                    'My Account.',
        ),
      for (final r in rooms)
        () {
          final total = r.account.startingRoom!;
          final remaining = r.result.roomRemaining;
          final used = (total - remaining) < 0 ? 0 : total - remaining;
          final fraction = total > 0 ? used / total : 0.0;
          final pct = (fraction * 100).round().clamp(0, 100);
          final over = remaining < 0;
          return SbCard(
            key: ValueKey('pension-row-${r.account.id}'),
            variant: SbCardVariant.outlined,
            onTap: _editable(r)
                ? () => _entry(
                    PensionEntryMode.room,
                    memberId: r.account.memberId,
                    accountType: r.account.accountType,
                  )
                : null,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: SbSpace.sm,
              children: [
                Row(
                  spacing: SbSpace.sm,
                  children: [
                    if (member == null)
                      _avatar(context, _who(options, r.account.memberId)),
                    Expanded(
                      child: _titleText(context, _title(r, options, member)),
                    ),
                    if (_editable(r))
                      _trash(
                        context,
                        'pension-room-delete-${r.account.id}',
                        'Delete ${r.account.label} room',
                        () => _confirm(
                          'Delete ${r.account.label} room?',
                          'This clears this account’s contribution room. '
                              'Goals and contributions stay.',
                          () async => c.setMemberLine(
                            memberId: r.account.memberId!,
                            accountType: r.account.accountType,
                            room: null,
                          ),
                        ),
                      ),
                    Icon(
                      Icons.chevron_right,
                      size: 18,
                      color: colors.textTertiary,
                    ),
                  ],
                ),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${_money(c, used)} of ${_money(c, total)} used',
                        key: ValueKey('pension-room-used-${r.account.id}'),
                        style: _caption(context),
                      ),
                    ),
                    Text(
                      '$pct%',
                      style: _caption(
                        context,
                        bold: true,
                        color: over ? colors.errorText : accent,
                      ),
                    ),
                  ],
                ),
                PensionProgressBar(fraction: fraction, over: over),
                Text(
                  over
                      ? '${_money(c, -remaining)} over your room'
                      : '${_money(c, remaining)} room remaining',
                  key: ValueKey('pension-room-${r.account.id}'),
                  style: SbType.caption2.style.copyWith(
                    fontWeight: FontWeight.w600,
                    color: over ? colors.errorText : colors.textSecondary,
                  ),
                ),
              ],
            ),
          );
        }(),
    ];
  }

  /// PensionGoalsView.tsx:131-224: filled "Add goal" CTA; outlined card per
  /// line with a goal: title, "N% of room" for a percent goal, trash;
  /// "contributed / goal" with the goal percentage; a success-tinted bar.
  List<Widget> _goals(
    BuildContext context,
    PensionOverview o,
    Map<String, String> options,
    String? member,
  ) {
    final colors = SbTheme.of(context);
    final accent = Theme.of(context).colorScheme.primary;
    final goals = [
      for (final r in o.lines(memberId: member, all: member == null))
        if ((r.result.goal ?? 0) > 0) r,
    ];
    return [
      Row(
        children: [
          _cta(
            context,
            key: const ValueKey('pension-goal-add'),
            icon: Icons.add,
            label: 'Add goal',
            filled: true,
            onPressed: () => _entry(PensionEntryMode.goal),
          ),
        ],
      ),
      if (goals.isEmpty)
        _empty(
          context,
          'pension-goal-empty',
          Icons.flag_outlined,
          'Set an annual contribution goal — a dollar amount or a % of your '
              'room — and track progress as you contribute.',
        ),
      for (final r in goals)
        SbCard(
          key: ValueKey('pension-row-${r.account.id}'),
          variant: SbCardVariant.outlined,
          onTap: _editable(r)
              ? () => _entry(
                  PensionEntryMode.goal,
                  memberId: r.account.memberId,
                  accountType: r.account.accountType,
                )
              : null,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: SbSpace.sm,
            children: [
              Row(
                spacing: SbSpace.sm,
                children: [
                  Expanded(
                    child: _titleText(context, _title(r, options, member)),
                  ),
                  if (r.account.annualGoalPct != null)
                    Text(
                      '${r.account.annualGoalPct}% of room',
                      style: SbType.caption2.style.copyWith(color: accent),
                    ),
                  if (r.account.memberId != null)
                    _trash(
                      context,
                      'pension-goal-delete-${r.account.id}',
                      'Delete ${r.account.label} goal',
                      () => _confirm(
                        'Delete ${r.account.label} goal?',
                        'This clears the annual goal for this account. Room '
                            'and contributions stay.',
                        () async => c.setMemberLine(
                          memberId: r.account.memberId!,
                          accountType: r.account.accountType,
                          goal: null,
                          goalPct: null,
                        ),
                      ),
                    ),
                ],
              ),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '${_money(c, r.result.goalContributed)} / '
                      '${_money(c, r.result.goal!)}',
                      key: ValueKey('pension-goal-${r.account.id}'),
                      style: _caption(context),
                    ),
                  ),
                  Text(
                    '${r.result.goalPct}%',
                    key: ValueKey('pension-goal-pct-${r.account.id}'),
                    style: _caption(context, bold: true, color: accent),
                  ),
                ],
              ),
              PensionProgressBar(
                fraction: r.result.goalContributed / r.result.goal!,
                color: colors.success,
              ),
            ],
          ),
        ),
    ];
  }

  /// PensionContributionsView.tsx:139-305: filled "Add contribution" and
  /// outlined "Set up recurring" CTAs; an outlined card per line with the
  /// title and an "Auto" badge, "Contributed in YEAR" with the total as the
  /// hero, the you/employer split, the recurring row and the action chips.
  List<Widget> _contributions(
    BuildContext context,
    PensionOverview o,
    Map<String, String> options,
    String? member,
  ) {
    final colors = SbTheme.of(context);
    final accent = Theme.of(context).colorScheme.primary;
    final lines = contributionLines(o, memberId: member, all: member == null);
    Widget chip(
      String key,
      IconData icon,
      String label,
      Color color,
      Color border,
      VoidCallback onTap,
    ) => Material(
      type: MaterialType.transparency,
      child: InkWell(
        key: ValueKey(key),
        customBorder: const StadiumBorder(),
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 32),
          padding: const EdgeInsets.symmetric(
            horizontal: SbSpace.md,
            vertical: SbSpace.xs,
          ),
          decoration: ShapeDecoration(
            shape: StadiumBorder(side: BorderSide(color: border)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: SbSpace.xs,
            children: [
              Icon(icon, size: 13, color: color),
              Text(
                label,
                style: SbType.caption2.style.copyWith(
                  fontWeight: FontWeight.w600,
                  color: color,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return [
      Row(
        spacing: SbSpace.md,
        children: [
          _cta(
            context,
            key: const ValueKey('pension-contribution-add'),
            icon: Icons.add,
            label: 'Add contribution',
            filled: true,
            onPressed: () => _entry(PensionEntryMode.contribution),
          ),
          _cta(
            context,
            key: const ValueKey('pension-recurring-add'),
            icon: Icons.repeat,
            label: 'Set up recurring',
            onPressed: () => _entry(PensionEntryMode.recurring),
          ),
        ],
      ),
      if (lines.isEmpty)
        _empty(
          context,
          'pension-contribution-empty',
          Icons.payments_outlined,
          'Add a one-off contribution, or set up an automated monthly amount '
              "(with employer match) — we'll record it every month for you.",
        ),
      for (final r in lines)
        () {
          final self = r.account.regularContribution ?? 0;
          final employer = r.account.employerMatch ?? 0;
          final recurring = self > 0 || employer > 0;
          final usedSelf = r.result.usedSelf;
          final usedEmployer = r.result.usedEmployer;
          return SbCard(
            key: ValueKey('pension-row-${r.account.id}'),
            variant: SbCardVariant.outlined,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: SbSpace.xs,
              children: [
                Padding(
                  padding: const EdgeInsets.only(bottom: SbSpace.xs),
                  child: Row(
                    children: [
                      Expanded(
                        child: _titleText(context, _title(r, options, member)),
                      ),
                      if (recurring)
                        Row(
                          key: ValueKey('pension-auto-${r.account.id}'),
                          spacing: SbSpace.xs,
                          children: [
                            Icon(Icons.repeat, size: 12, color: accent),
                            Text(
                              'Auto',
                              style: SbType.caption2.style.copyWith(
                                color: accent,
                              ),
                            ),
                          ],
                        ),
                    ],
                  ),
                ),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Expanded(
                      child: Text(
                        'Contributed in $_year',
                        style: _caption(context),
                      ),
                    ),
                    Text(
                      _money(c, usedSelf + usedEmployer),
                      key: ValueKey('pension-contributed-${r.account.id}'),
                      style: SbType.title3.style.copyWith(
                        fontWeight: FontWeight.w700,
                        color: colors.textPrimary,
                      ),
                    ),
                  ],
                ),
                Padding(
                  padding: const EdgeInsets.only(bottom: SbSpace.xs),
                  child: Text(
                    usedEmployer > 0
                        ? 'You ${_money(c, usedSelf)} · Employer '
                              '${_money(c, usedEmployer)}'
                        : 'You ${_money(c, usedSelf)}',
                    key: ValueKey('pension-split-${r.account.id}'),
                    // RN caption2 textTertiary; AC-UI-01 needs AA.
                    style: SbType.caption2.style.copyWith(
                      color: colors.textSecondary,
                    ),
                  ),
                ),
                if (recurring)
                  Row(
                    children: [
                      Expanded(
                        child: Text('Recurring / mo', style: _caption(context)),
                      ),
                      Text(
                        employer > 0
                            ? '${_money(c, self)} you · '
                                  '${_money(c, employer)} employer'
                            : '${_money(c, self)} you',
                        key: ValueKey('pension-recurring-${r.account.id}'),
                        style: _caption(
                          context,
                          bold: true,
                          color: colors.textPrimary,
                        ),
                      ),
                    ],
                  ),
                if (_editable(r))
                  Padding(
                    padding: const EdgeInsets.only(top: SbSpace.sm),
                    child: Row(
                      children: [
                        Expanded(
                          child: Wrap(
                            spacing: SbSpace.sm,
                            runSpacing: SbSpace.sm,
                            children: [
                              chip(
                                'pension-contribution-edit-recurring-${r.account.id}',
                                Icons.repeat,
                                recurring ? 'Edit recurring' : 'Set recurring',
                                colors.textSecondary,
                                colors.borderColor,
                                () => _entry(
                                  PensionEntryMode.recurring,
                                  memberId: r.account.memberId,
                                  accountType: r.account.accountType,
                                ),
                              ),
                              chip(
                                'pension-contribution-edit-months-${r.account.id}',
                                Icons.calendar_today_outlined,
                                'Enter by month',
                                accent,
                                colors.primary,
                                () => showPensionBackfillSheet(
                                  context,
                                  controller: c,
                                  members: pensionMemberOptions(
                                    c,
                                    widget.members,
                                    null,
                                  ),
                                  memberId: r.account.memberId!,
                                  accountType: r.account.accountType,
                                  year: _year,
                                ),
                              ),
                            ],
                          ),
                        ),
                        _trash(
                          context,
                          'pension-contribution-delete-${r.account.id}',
                          'Delete ${r.account.label} contributions',
                          () => _confirm(
                            'Delete ${r.account.label} contributions for '
                            '$_year?',
                            null,
                            () async => c.deleteMemberContributions(
                              memberId: r.account.memberId!,
                              accountType: r.account.accountType,
                              year: _year,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          );
        }(),
    ];
  }

  /// RN Alert.alert destructive confirm (PensionRoomView.tsx:97-121,
  /// PensionGoalsView.tsx:100-127, PensionContributionsView.tsx).
  Future<void> _confirm(
    String title,
    String? body,
    Future<void> Function() action,
  ) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: body == null ? null : Text(body),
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
    await _act(action);
  }
}

/// RN PensionProgressBar.tsx: an 8 px surfaceSelected track (radius 4) with
/// a clamped fill; over-contribution paints the fill in error.
class PensionProgressBar extends StatelessWidget {
  const PensionProgressBar({
    required this.fraction,
    this.color,
    this.over = false,
    super.key,
  });
  final double fraction;
  final Color? color;
  final bool over;

  @override
  Widget build(BuildContext context) {
    final colors = SbTheme.of(context);
    final f = fraction.isNaN ? 0.0 : fraction.clamp(0.0, 1.0);
    return ClipRRect(
      borderRadius: BorderRadius.circular(4),
      child: Container(
        height: 8,
        color: colors.surfaceSelected,
        alignment: AlignmentDirectional.centerStart,
        child: FractionallySizedBox(
          widthFactor: f,
          heightFactor: 1,
          child: ColoredBox(
            color: over ? colors.error : (color ?? colors.primary),
          ),
        ),
      ),
    );
  }
}

/// A label inside a Material button takes the button's text style, whose
/// family is not the app's; pin the theme font (savings_page.dart _appFont).
String? _appFont(BuildContext context) =>
    Theme.of(context).textTheme.bodyMedium?.fontFamily;

/// RN budgetCtaLayout.ts addCta (as savings_page.dart _cta): an equal-width
/// CTA (radius lg, padding md, min tap target), filled primary or a 1.5 px
/// primary outline.
Widget _cta(
  BuildContext context, {
  required Key key,
  required IconData icon,
  required String label,
  required VoidCallback? onPressed,
  bool filled = false,
}) {
  final scheme = Theme.of(context).colorScheme;
  final fg = filled ? scheme.onPrimary : scheme.primary;
  final shape = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(SbRadius.lg),
  );
  const padding = EdgeInsets.symmetric(
    horizontal: SbSpace.sm,
    vertical: SbSpace.md,
  );
  final child = FittedBox(
    fit: BoxFit.scaleDown,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      spacing: SbSpace.sm,
      children: [
        Icon(icon, size: 16, color: fg),
        Text(
          label,
          style: SbType.caption1.style.copyWith(
            fontFamily: _appFont(context),
            fontWeight: FontWeight.w600,
            color: fg,
          ),
        ),
      ],
    ),
  );
  return Expanded(
    child: filled
        ? FilledButton(
            key: key,
            onPressed: onPressed,
            style: FilledButton.styleFrom(
              backgroundColor: scheme.primary,
              foregroundColor: scheme.onPrimary,
              shape: shape,
              padding: padding,
              minimumSize: const Size(0, 48),
            ),
            child: child,
          )
        : OutlinedButton(
            key: key,
            onPressed: onPressed,
            style: OutlinedButton.styleFrom(
              foregroundColor: scheme.primary,
              side: BorderSide(color: scheme.primary, width: 1.5),
              shape: shape,
              padding: padding,
              minimumSize: const Size(0, 48),
            ),
            child: child,
          ),
  );
}

// ------------------------------------------------------------------ entry

enum PensionEntryMode { room, goal, recurring, contribution }

/// PensionEntrySheet.tsx:47-52 titles.
const _entryTitles = {
  PensionEntryMode.room: 'Contribution room',
  PensionEntryMode.goal: 'Annual goal',
  PensionEntryMode.recurring: 'Recurring contribution',
  PensionEntryMode.contribution: 'Add contribution',
};

/// PensionEntrySheet.tsx:54-57: RRSP first.
const _lineTypes = {'rrsp': 'RRSP', 'tfsa': 'TFSA'};

/// Opens [PensionEntrySheet] as the RN BottomSheet (PensionEntrySheet.tsx:253).
Future<void> showPensionEntrySheet(
  BuildContext context, {
  required BudgetController controller,
  required PensionEntryMode mode,
  required Map<String, String> members,
  required int year,
  String? memberId,
  String? accountType,
}) => showSbSheet<void>(
  context: context,
  builder: (_) => PensionEntrySheet(
    controller: controller,
    mode: mode,
    members: members,
    year: year,
    memberId: memberId,
    accountType: accountType,
  ),
);

/// PensionEntrySheet.tsx: Member pills, Type pills, (goal) Amount/Percent
/// pills, one amount, employer toggles and a full-width Save.
class PensionEntrySheet extends StatefulWidget {
  const PensionEntrySheet({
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
  State<PensionEntrySheet> createState() => _PensionEntrySheetState();
}

class _PensionEntrySheetState extends State<PensionEntrySheet> {
  BudgetController get c => widget.controller;
  late String? _member =
      widget.memberId ??
      (widget.members.length == 1 ? widget.members.keys.single : null);
  // PensionEntrySheet.tsx:118: initial type, else RRSP.
  late String _type = widget.accountType ?? 'rrsp';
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
    _primary.addListener(_changed);
  }

  void _changed() => setState(() {});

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

  int _cents(String text) {
    try {
      return _parse(c, text, optional: true)?.minor ?? 0;
    } catch (_) {
      return 0;
    }
  }

  /// PensionEntrySheet.tsx:186-193: the member's room base for a % goal
  /// (localRegisteredProjector.ts effectiveGoal), or null when unknown.
  int? get _goalPreview {
    final m = _member;
    final line = m == null ? null : c.pension.memberLine(m, _type);
    if (line == null) return null;
    final base = pensionGoalBase(line, widget.year);
    if (base <= 0) return null;
    final pct = int.tryParse(_primary.text.trim()) ?? 0;
    return roundDiv(base * (pct > 100 ? 100 : pct), 100);
  }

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

  /// PensionEntrySheet.tsx:168-179.
  String get _primaryLabel => switch (widget.mode) {
    PensionEntryMode.room => 'Contribution room (\$)',
    PensionEntryMode.goal =>
      _percent ? 'Goal (% of room)' : 'Goal amount (\$)',
    PensionEntryMode.recurring => 'Monthly amount — you (\$)',
    PensionEntryMode.contribution => 'Your contribution (\$)',
  };

  @override
  Widget build(BuildContext context) {
    final recurring = widget.mode == PensionEntryMode.recurring;
    final employerCents = !_showEmployer
        ? 0
        : _cents(_matchSelf ? _primary.text : _employer.text);
    final goalPreview = _goalPreview;
    return SbSheetScaffold(
      title: _entryTitles[widget.mode]!,
      gap: SbSpace.sm,
      children: [
        const SbSectionLabel('Member'),
        SbOutlinePillChoice<String>(
          keyPrefix: 'pension-entry-member',
          value: _member,
          choices: widget.members,
          onChanged: (m) => setState(() {
            _member = m;
            _prefill();
          }),
        ),
        const SbSectionLabel('Type'),
        SbOutlinePillChoice<String>(
          keyPrefix: 'pension-entry-type',
          value: _type,
          choices: _lineTypes,
          onChanged: (t) => setState(() {
            _type = t;
            _prefill();
          }),
        ),
        if (widget.mode == PensionEntryMode.goal)
          SbOutlinePillChoice<String>(
            keyPrefix: 'pension-entry-goalmode',
            value: _percent ? 'percent' : 'amount',
            choices: const {'amount': 'Amount (\$)', 'percent': 'Percent (%)'},
            onChanged: (g) => setState(() => _percent = g == 'percent'),
          ),
        TextField(
          key: const ValueKey('field-primary'),
          controller: _primary,
          decoration: InputDecoration(
            labelText: _primaryLabel,
            hintText: widget.mode == PensionEntryMode.goal && _percent
                ? 'e.g. 80'
                : '0.00',
          ),
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
        ),
        if (widget.mode == PensionEntryMode.goal && _percent)
          SbPreviewRow(
            label: 'Goal this year',
            value: goalPreview == null ? '—' : _money(c, goalPreview),
            valueKey: const ValueKey('pension-entry-goal-preview'),
          ),
        if (widget.mode == PensionEntryMode.contribution)
          SbToggleRow(
            switchKey: const ValueKey('pension-entry-employer-toggle'),
            title: 'Employer contributed too',
            subtitle: "Log your employer's matching share alongside yours.",
            value: _employerOn,
            onChanged: (v) => setState(() => _employerOn = v),
          ),
        if (_showEmployer) ...[
          SbToggleRow(
            switchKey: const ValueKey('pension-entry-employer-match-toggle'),
            title: 'Match my contribution',
            subtitle: _matchSelf
                ? 'Employer adds the same amount you contribute.'
                : 'Enter the employer amount manually.',
            value: _matchSelf,
            onChanged: (v) => setState(() => _matchSelf = v),
          ),
          if (_matchSelf)
            SbPreviewRow(
              label: recurring ? 'Employer match / mo' : 'Employer contribution',
              value: employerCents > 0 ? _money(c, employerCents) : '—',
              valueKey: const ValueKey('pension-entry-employer-preview'),
            )
          else
            TextField(
              key: const ValueKey('field-employer'),
              controller: _employer,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: recurring
                    ? 'Employer match — monthly (\$)'
                    : 'Employer contribution (\$)',
                hintText: '0.00',
              ),
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
            ),
        ],
        if (_error != null)
          Text(
            _error!,
            key: const ValueKey('pension-entry-error'),
            style: SbType.caption1.style.copyWith(
              color: Theme.of(context).colorScheme.error,
            ),
          ),
        Padding(
          padding: const EdgeInsets.only(top: SbSpace.sm),
          child: SbSheetButton(
            key: const ValueKey('pension-save'),
            label: 'Save',
            busy: _saving,
            // PensionEntrySheet.tsx:195 canSave.
            onPressed: _member == null || _primary.text.trim().isEmpty
                ? null
                : _save,
          ),
        ),
      ],
    );
  }
}

// --------------------------------------------------------------- backfill

const _monthNames = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

/// Opens [PensionBackfillSheet] as the RN tall BottomSheet
/// (PensionBackfillSheet.tsx:236-242).
Future<void> showPensionBackfillSheet(
  BuildContext context, {
  required BudgetController controller,
  required Map<String, String> members,
  required String memberId,
  required String accountType,
  required int year,
}) => showSbSheet<void>(
  context: context,
  builder: (_) => PensionBackfillSheet(
    controller: controller,
    members: members,
    memberId: memberId,
    accountType: accountType,
    year: year,
  ),
);

/// PensionBackfillSheet.tsx: Member / Type pills, a "Same amount every
/// month?" quick fill, a Month · You · Employer grid with a Total row, saved
/// as a replacement of that year's regular legs.
class PensionBackfillSheet extends StatefulWidget {
  const PensionBackfillSheet({
    required this.controller,
    required this.members,
    required this.memberId,
    required this.accountType,
    required this.year,
    super.key,
  });
  final BudgetController controller;
  final Map<String, String> members;
  final String memberId;
  final String accountType;
  final int year;

  @override
  State<PensionBackfillSheet> createState() => _PensionBackfillSheetState();
}

class _PensionBackfillSheetState extends State<PensionBackfillSheet> {
  BudgetController get c => widget.controller;
  late String _member = widget.memberId;
  late String _type = widget.accountType;
  final _self = [for (var i = 0; i < 12; i++) TextEditingController()];
  final _employer = [for (var i = 0; i < 12; i++) TextEditingController()];
  final _fillSelf = TextEditingController();
  final _fillEmployer = TextEditingController();
  String? _error;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _load();
    for (final t in [..._self, ..._employer]) {
      t.addListener(_changed);
    }
  }

  void _changed() => setState(() {});

  /// PensionBackfillSheet.tsx:120-160: reload the saved months for the
  /// selected member line.
  void _load() {
    final months = c.pensionMemberMonthly(_member, _type, widget.year);
    String dec(int v) =>
        v == 0 ? '' : Money(v, currency: c.view.currency).toDecimalString();
    for (var i = 0; i < 12; i++) {
      _self[i].text = dec(months[i].self);
      _employer[i].text = dec(months[i].employer);
    }
  }

  @override
  void dispose() {
    for (final t in [..._self, ..._employer, _fillSelf, _fillEmployer]) {
      t.dispose();
    }
    super.dispose();
  }

  int _cents(TextEditingController t) {
    try {
      return _parse(c, t.text, optional: true)?.minor ?? 0;
    } catch (_) {
      return 0;
    }
  }

  /// PensionBackfillSheet.tsx:165-177: fill through the current month for
  /// the current year, all twelve otherwise.
  void _applyToAll() {
    final now = DateTime.now();
    final through = widget.year == now.year ? now.month - 1 : 11;
    for (var i = 0; i <= through; i++) {
      _self[i].text = _fillSelf.text.trim();
      _employer[i].text = _fillEmployer.text.trim();
    }
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      int v(TextEditingController t) =>
          _parse(c, t.text, optional: true)?.minor ?? 0;
      await c.backfillMemberContributions(
        memberId: _member,
        accountType: _type,
        year: widget.year,
        entries: [
          for (var i = 0; i < 12; i++)
            (month: i + 1, self: v(_self[i]), employer: v(_employer[i])),
        ],
      );
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) setState(() => _error = _message(e));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _cell(String key, String hint, TextEditingController ctl) => TextField(
    key: ValueKey('field-$key'),
    controller: ctl,
    textAlign: TextAlign.right,
    decoration: InputDecoration(hintText: hint, isDense: true),
    keyboardType: const TextInputType.numberWithOptions(decimal: true),
  );

  @override
  Widget build(BuildContext context) {
    final sb = SbTheme.of(context);
    final head = SbType.caption2.style.copyWith(color: sb.textTertiary);
    final bold = SbType.caption1.style.copyWith(
      fontWeight: FontWeight.w600,
      color: sb.textPrimary,
    );
    final totalSelf = _self.fold(0, (s, t) => s + _cents(t));
    final totalEmployer = _employer.fold(0, (s, t) => s + _cents(t));
    return SbSheetScaffold(
      key: const ValueKey('pension-backfill-list'),
      title: 'Monthly contributions · ${widget.year}',
      gap: SbSpace.sm,
      children: [
        const SbSectionLabel('Member'),
        SbOutlinePillChoice<String>(
          keyPrefix: 'pension-backfill-member',
          value: _member,
          choices: {
            ...widget.members,
            if (!widget.members.containsKey(_member))
              _member: 'Household member',
          },
          onChanged: (m) => setState(() {
            _member = m;
            _load();
          }),
        ),
        const SbSectionLabel('Type'),
        SbOutlinePillChoice<String>(
          keyPrefix: 'pension-backfill-type',
          value: _type,
          choices: _lineTypes,
          onChanged: (t) => setState(() {
            _type = t;
            _load();
          }),
        ),
        // PensionBackfillSheet.tsx:300-338 fillCard.
        Container(
          margin: const EdgeInsets.only(top: SbSpace.xs),
          padding: const EdgeInsets.all(SbSpace.sm),
          decoration: BoxDecoration(
            border: Border.all(color: sb.borderColor),
            borderRadius: BorderRadius.circular(SbRadius.md),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SbSectionLabel('Same amount every month?'),
              const SizedBox(height: SbSpace.xs),
              Row(
                children: [
                  Expanded(child: _cell('fill-self', 'You', _fillSelf)),
                  const SizedBox(width: SbSpace.sm),
                  Expanded(
                    child: _cell('fill-employer', 'Employer', _fillEmployer),
                  ),
                  const SizedBox(width: SbSpace.sm),
                  FilledButton.icon(
                    key: const ValueKey('pension-backfill-apply-all'),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(48, 48),
                      padding: const EdgeInsets.symmetric(
                        horizontal: SbSpace.md,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                      textStyle: SbType.caption2.style.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    onPressed: _applyToAll,
                    icon: const Icon(Icons.arrow_downward, size: 14),
                    label: const Text('Apply'),
                  ),
                ],
              ),
              const SizedBox(height: SbSpace.xs),
              Text(
                "Different every month? Just type each month's amounts below.",
                style: head,
              ),
            ],
          ),
        ),
        // :340-351 column headers.
        Padding(
          padding: const EdgeInsets.fromLTRB(
            SbSpace.xs,
            SbSpace.sm,
            SbSpace.xs,
            0,
          ),
          child: Row(
            children: [
              SizedBox(width: 48, child: Text('Month', style: head)),
              const SizedBox(width: SbSpace.sm),
              Expanded(
                child: Text('You', style: head, textAlign: TextAlign.right),
              ),
              const SizedBox(width: SbSpace.sm),
              Expanded(
                child: Text(
                  'Employer',
                  style: head,
                  textAlign: TextAlign.right,
                ),
              ),
            ],
          ),
        ),
        for (var i = 0; i < 12; i++)
          Row(
            children: [
              SizedBox(
                width: 48,
                child: Text(
                  _monthNames[i],
                  style: SbType.caption1.style.copyWith(
                    color: sb.textSecondary,
                  ),
                ),
              ),
              const SizedBox(width: SbSpace.sm),
              Expanded(child: _cell('self-${i + 1}', '0', _self[i])),
              const SizedBox(width: SbSpace.sm),
              Expanded(child: _cell('employer-${i + 1}', '0', _employer[i])),
            ],
          ),
        // :382-393 totals.
        Container(
          padding: const EdgeInsets.fromLTRB(
            SbSpace.xs,
            SbSpace.sm,
            SbSpace.xs,
            0,
          ),
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: sb.borderColor)),
          ),
          child: Row(
            children: [
              SizedBox(width: 48, child: Text('Total', style: bold)),
              const SizedBox(width: SbSpace.sm),
              Expanded(
                child: Text(
                  _money(c, totalSelf),
                  key: const ValueKey('pension-backfill-total-self'),
                  style: bold,
                  textAlign: TextAlign.right,
                ),
              ),
              const SizedBox(width: SbSpace.sm),
              Expanded(
                child: Text(
                  _money(c, totalEmployer),
                  key: const ValueKey('pension-backfill-total-employer'),
                  style: bold,
                  textAlign: TextAlign.right,
                ),
              ),
            ],
          ),
        ),
        if (_error != null)
          Text(
            _error!,
            key: const ValueKey('pension-backfill-error'),
            style: SbType.caption1.style.copyWith(
              color: Theme.of(context).colorScheme.error,
            ),
          ),
        Padding(
          padding: const EdgeInsets.only(top: SbSpace.md),
          child: SbSheetButton(
            key: const ValueKey('pension-backfill-save'),
            label: 'Save',
            busy: _saving,
            onPressed: _save,
          ),
        ),
      ],
    );
  }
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
