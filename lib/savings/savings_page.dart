import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../budget_ui/home_dashboard.dart' show HomeCashflowTrend;
import '../domain/budget.dart';
import '../domain/budget_controller.dart';
import '../theme/tokens.g.dart';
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

/// RN budgetFormat.ts formatBudgetCurrency (SavingsOverviewView etc.): whole
/// units, sign before the symbol ("$6,236", "-$2,334").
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

/// RN budgetFormat.ts formatBudgetCurrency: whole units, sign before the
/// symbol ("$6,236", "-$2,334").
String savingsMoney(BudgetController c, int minor) =>
    formatMinor(minor, c.view.currency, displayCurrency: c.view.currency);

const _shortMonths = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

/// RN Card `variant="filled|outlined|elevated"` on the Savings sub-views:
/// the U3 surface card (radius 16, padding 20) with the 16 pt gap below.
Widget _card({required List<Widget> children, Key? key, double gap = 0}) =>
    Padding(
      key: key,
      padding: const EdgeInsets.only(bottom: SbSpace.base),
      child: SbCard(
        variant: SbCardVariant.surface,
        padding: const EdgeInsets.all(SbSpace.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: gap,
          children: children,
        ),
      ),
    );

/// RN SavingsOverviewView sectionHeader: subheadline semibold title, the
/// total right in the accent (U3 rule: colorScheme.primary, not pastel teal).
Widget _sectionHeader(
  BuildContext context,
  String title,
  String value, {
  Key? valueKey,
}) => Padding(
  padding: const EdgeInsets.only(bottom: SbSpace.sm),
  child: Row(
    children: [
      Expanded(
        child: Semantics(
          header: true,
          child: Text(
            title,
            style: SbType.headline.style.copyWith(
              color: SbTheme.of(context).textPrimary,
            ),
          ),
        ),
      ),
      Text(
        value,
        key: valueKey,
        style: SbType.headline.style.copyWith(
          color: Theme.of(context).colorScheme.primary,
        ),
      ),
    ],
  ),
);

/// RN SavingsOverviewView lineRow: grey label left, value right.
Widget _row(
  BuildContext context,
  String label,
  String value, {
  Key? key,
  String? caption,
  bool small = false,
  Widget? trailing,
}) {
  final c = SbTheme.of(context);
  final labelStyle = (small ? SbType.caption1 : SbType.body).style.copyWith(
    color: c.textSecondary,
  );
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: SbSpace.xs),
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: labelStyle),
              if (caption != null)
                Text(
                  caption,
                  style: SbType.caption2.style.copyWith(color: c.textSecondary),
                ),
            ],
          ),
        ),
        Text(
          value,
          key: key,
          textAlign: TextAlign.end,
          style: small
              ? labelStyle
              : SbType.body.style.copyWith(
                  fontWeight: FontWeight.w500,
                  color: c.textPrimary,
                ),
        ),
        ?trailing,
      ],
    ),
  );
}

/// A label inside a Material button takes the button's text style, whose
/// family is not the app's; pin the theme font so it never falls back (U5).
String? _appFont(BuildContext context) =>
    Theme.of(context).textTheme.bodyMedium?.fontFamily;

/// RN budgetCtaLayout.ts addCta: an equal-width CTA (radius lg, padding
/// md/base, min tap target), outline 1.5 px or filled primary.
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
        Icon(icon, size: 16, color: onPressed == null ? null : fg),
        Text(
          label,
          style: SbType.caption1.style.copyWith(
            fontFamily: _appFont(context),
            fontWeight: FontWeight.w600,
            color: onPressed == null ? null : fg,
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
              // AC-UI-01: RN pastel fill + white is < 4.5:1 (U5 D1).
              backgroundColor: Theme.of(context).colorScheme.primary,
              foregroundColor: Theme.of(context).colorScheme.onPrimary,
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
              shape: shape,
              padding: padding,
              minimumSize: const Size(0, 48),
              side: BorderSide(color: scheme.primary, width: 1.5),
            ),
            child: child,
          ),
  );
}

/// RN SavingsIncomeView SOURCE_ICONS / sourceAccent, with Material glyphs.
({IconData icon, Color accent}) _sourceStyle(BuildContext context, String s) {
  final c = SbTheme.of(context);
  if (isCustomIncomeSource(s)) {
    return (icon: Icons.attach_money, accent: c.primary);
  }
  return switch (s) {
    'payroll' => (icon: Icons.account_balance_wallet_outlined, accent: c.blue),
    'rental' => (icon: Icons.home_outlined, accent: c.orange),
    'rrsp_matching' => (icon: Icons.savings_outlined, accent: c.purple),
    'insurance' => (icon: Icons.health_and_safety_outlined, accent: c.info),
    'tax_refund' => (icon: Icons.receipt_long_outlined, accent: c.success),
    'marketplace_sale' => (icon: Icons.storefront_outlined, accent: c.warning),
    'gift' => (icon: Icons.card_giftcard, accent: c.warning),
    'refund' => (icon: Icons.replay, accent: c.warning),
    'bonus' => (icon: Icons.star_outline, accent: c.warning),
    'freelance' => (icon: Icons.work_outline, accent: c.warning),
    _ => (icon: Icons.payments_outlined, accent: c.primary),
  };
}

/// RN ForecastBridge.tsx forecastChangeText.
String forecastChangeText(BudgetController c, int recorded, int yearEnd) {
  final change = yearEnd - recorded;
  if (change < 0) return '${savingsMoney(c, -change)} decrease expected';
  if (change > 0) return '${savingsMoney(c, change)} more expected';
  return 'No further net change expected';
}

/// RN SavingsProjectionView.tsx monthRowMeta: the right-hand figure and the
/// caption of one month row.
({int amount, String caption}) projectionMonthMeta(
  BudgetController c,
  ProjectionMonth m,
  int paceMonthly,
) {
  String money(int v) => savingsMoney(c, v);
  String goalNote() {
    if (m.targetCents == null) return '';
    final pct = m.goalAttainmentPct == null
        ? ''
        : '${m.goalAttainmentPct}% of ';
    return ' · $pct${money(m.targetCents!)} goal';
  }

  final b = m.breakdown;
  if (b != null && m.status != MonthStatus.actual) {
    return (
      amount: m.projectedNet,
      caption:
          '${money(b.income)} income − ${money(b.recurring)} payments − '
          '${money(b.spending)} spending'
          ' · income: ${b.incomeSource}, spending: ${b.spendingSource}'
          '${m.status == MonthStatus.current ? ' · recorded net ${money(m.actualNet ?? 0)}' : ''}'
          '${m.targetCents != null ? ' · goal ${money(m.targetCents!)}' : ''}',
    );
  }
  final oneOff = m.oneOffIncome != 0
      ? ' · incl. ${money(m.oneOffIncome)} one-off'
      : '';
  switch (m.status) {
    case MonthStatus.actual:
      return (
        amount: m.actualNet ?? 0,
        caption: '${m.hasData ? 'Saved$oneOff' : 'No data'}${goalNote()}',
      );
    case MonthStatus.current:
      return (
        amount: m.actualNet ?? 0,
        caption:
            '${m.targetCents != null ? 'So far${goalNote()}' : 'So far this month'}'
            '$oneOff',
      );
    case MonthStatus.future:
      if (m.projectionSource == 'entered') {
        return (
          amount: m.projectedNet,
          caption:
              'From your entries'
              '${m.spendingLogged ? '' : ' · no spending logged yet'}'
              '${m.targetCents != null ? ' · goal ${money(m.targetCents!)}' : ''}'
              '$oneOff',
        );
      }
      return (
        amount: m.projectedNet,
        caption: m.targetCents != null
            ? 'Your goal'
            : m.projectionSource == 'goal'
            ? 'From your savings goal'
            : 'At your recent pace (${money(paceMonthly)})',
      );
  }
}

/// RN goalPerformanceSummary.
String? goalPerformanceSummary(GoalPerformance p) {
  if (p.monthsTracked == 0) return null;
  final word = p.monthsTracked == 1 ? 'month' : 'months';
  final rate = p.hitRatePct != null ? ' (${p.hitRatePct}%)' : '';
  final avg = p.medianAttainmentPct != null
      ? ' — typically ${p.medianAttainmentPct}% of target.'
      : p.avgAttainmentPct != null
      ? ' — averaging ${p.avgAttainmentPct}% of target.'
      : '.';
  return 'You hit your goal in ${p.monthsHit} of ${p.monthsTracked} '
      '$word$rate$avg';
}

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

  String _m(int minor) => savingsMoney(widget.controller, minor);

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final header = widget.header;
        return Scaffold(
          appBar: header == null ? AppBar(title: const Text('Savings')) : null,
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
                    // RN SavingsView: FilterTabs inside the pinned band, no
                    // active dot; a label shrinks rather than wraps.
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: SbSegmentControl<_Tab>(
                        key: const ValueKey('savings-tabs'),
                        segments: _tabLabels,
                        selected: _tab,
                        scaleDown: true,
                        labelKey: (t) => ValueKey('savings-tab-${t.name}'),
                        onChanged: (t) => setState(() => _tab = t),
                      ),
                    ),
                    Expanded(
                      child: Align(
                        alignment: Alignment.topCenter,
                        // RN ResponsiveLayout maxWidth 700 (iPad).
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 700),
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
                      ),
                    ),
                  ],
                ),
        );
      },
    );
  }

  // ---------------------------------------------------------------- overview

  /// RN SavingsOverviewView: hero, Income, Spending, Total savings trend,
  /// Goals.
  List<Widget> _overview(BudgetController c) {
    final o = c.savingsOverviewFor(_year, _month);
    final sb = SbTheme.of(context);
    final trend = savingsTrend(c.savings, _year, 12, 12);
    Widget stat(String label, int value, Key? key) => Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: SbType.caption2.style.copyWith(color: sb.textSecondary),
          ),
          Text(
            _m(value),
            key: key,
            style: SbType.subheadline.style.copyWith(
              fontWeight: FontWeight.w600,
              color: SbText.signed(context, value),
            ),
          ),
        ],
      ),
    );
    return [
      _card(
        key: const ValueKey('savings-overview-hero'),
        children: [
          Text('Total savings this month', style: SbText.label(context)),
          Text(
            _m(o.netSavings),
            key: const ValueKey('savings-overview-net'),
            style: SbType.largeTitle.style.copyWith(
              color: SbText.signed(context, o.netSavings, accentPositive: true),
            ),
          ),
          const SizedBox(height: SbSpace.md),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: SbSpace.sm,
            children: [
              stat(
                'Cash flow this month',
                o.cashFlow,
                const ValueKey('savings-overview-cash-flow'),
              ),
              stat(
                'Savings YTD',
                o.ytdNet,
                const ValueKey('savings-overview-ytd'),
              ),
              stat(
                'Cash flow YTD',
                o.ytdCashFlow,
                const ValueKey('savings-overview-ytd-cash-flow'),
              ),
            ],
          ),
        ],
      ),
      _card(
        key: const ValueKey('savings-overview-income'),
        children: [
          _sectionHeader(
            context,
            'Income',
            _m(o.income.total),
            valueKey: const ValueKey('savings-overview-income-total'),
          ),
          if (o.income.bySource.isEmpty)
            Text(
              'No income recorded this month.',
              style: SbText.label(context),
            ),
          if (o.income.irregular > 0) ...[
            _row(
              context,
              'Regular',
              _m(o.income.regular),
              key: const ValueKey('savings-overview-income-regular'),
            ),
            _row(
              context,
              'One-off',
              _m(o.income.irregular),
              key: const ValueKey('savings-overview-income-irregular'),
            ),
          ],
          for (final e in o.income.bySource.entries)
            _row(context, incomeSourceLabel(e.key), _m(e.value)),
          if (o.income.nonCash > 0)
            _row(
              context,
              'Excluded from cash flow',
              _m(o.income.nonCash),
              key: const ValueKey('savings-overview-income-non-cash'),
              small: true,
            ),
        ],
      ),
      _card(
        key: const ValueKey('savings-overview-spending'),
        children: [
          _sectionHeader(
            context,
            'Spending',
            _m(o.spendingTotal),
            valueKey: const ValueKey('savings-overview-spending-total'),
          ),
          Semantics(
            button: true,
            label: 'Monthly payments, open monthly payments',
            child: InkWell(
              key: const ValueKey('savings-overview-monthly-payments-open'),
              borderRadius: BorderRadius.circular(SbRadius.sm),
              onTap: () => _open(
                RecurringPaymentsPage(
                  controller: c,
                  year: _year,
                  month: _month,
                ),
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: _row(
                  context,
                  'Monthly payments',
                  _m(o.monthlyPayments),
                  key: const ValueKey('savings-overview-monthly-payments'),
                  caption: 'in Spending',
                  trailing: Icon(
                    Icons.chevron_right,
                    size: 18,
                    color: sb.textSecondary,
                  ),
                ),
              ),
            ),
          ),
          _row(
            context,
            'Spendings',
            _m(o.spendings),
            key: const ValueKey('savings-overview-spendings'),
          ),
        ],
      ),
      HomeCashflowTrend(
        title: 'Total savings trend',
        showTotals: false,
        cardKey: const ValueKey('savings-overview-trend'),
        chartKey: const ValueKey('savings-trend-chart'),
        trend: trend,
        year: _year,
        viewedPeriod: monthKey(_year, _month),
        currentPeriod: c.currentMonth,
        money: _m,
        axisMoney: (minor) => formatMoney(
          Money(minor, currency: c.view.currency),
          displayCurrency: c.view.currency,
          abbreviate: true,
        ),
        onMonthTap: (y, m) => setState(() {
          _year = y;
          _month = m;
        }),
      ),
      if (o.goals.isNotEmpty)
        _card(
          key: const ValueKey('savings-overview-goals'),
          children: [
            _sectionHeader(context, 'Goals', ''),
            for (final g in o.goals)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: SbSpace.xs),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            g.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: SbType.bodyMedium.style.copyWith(
                              color: sb.textPrimary,
                            ),
                          ),
                          Text(
                            '${_m(g.current)} / ${_m(g.target)}',
                            style: SbType.caption2.style.copyWith(
                              color: sb.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (g.monthlyAllocation != null)
                      Text(
                        '${_m(g.monthlyAllocation!)}/mo',
                        style: SbText.label(context),
                      ),
                  ],
                ),
              ),
          ],
        ),
    ];
  }

  // ------------------------------------------------------------------ income

  /// RN SavingsIncomeView: Add / Copy / Import (AI), Total income, rows.
  List<Widget> _income(BudgetController c) {
    final ledger = c.savings;
    final sb = SbTheme.of(context);
    final scheme = Theme.of(context).colorScheme;
    final entries = ledger.incomeIn(monthKey(_year, _month));
    final total = entries.fold(0, (s, e) => s + e.amount);
    Future<void> applyTemplates() => _run(context, () async {
      final r = await c.applyIncomeTemplates(_year, _month);
      if (mounted) {
        _toast(context, 'Added ${r.created}, already there ${r.skipped}');
      }
    });
    return [
      Padding(
        padding: const EdgeInsets.only(bottom: SbSpace.base),
        child: Row(
          spacing: SbSpace.md,
          children: [
            _cta(
              context,
              key: const ValueKey('savings-add-income'),
              icon: Icons.add_circle_outline,
              label: 'Add',
              onPressed: c.saving
                  ? null
                  : () => _open(
                      IncomeForm(
                        controller: c,
                        date: dateForDay(_year, _month, 1),
                      ),
                    ),
            ),
            // RN "Copy" (copy a month) has no Flutter action; the slot hosts
            // the existing apply-recurring-income action (deviation D2).
            _cta(
              context,
              key: const ValueKey('savings-apply-templates'),
              icon: Icons.event_repeat,
              label: 'Recurring',
              onPressed: c.saving || ledger.templates.isEmpty
                  ? null
                  : applyTemplates,
            ),
            _cta(
              context,
              key: const ValueKey('savings-income-ai-import'),
              icon: Icons.auto_awesome_outlined,
              label: 'Import (AI)',
              filled: true,
              onPressed: () => _open(
                SavingsImportPage(
                  controller: c,
                  initialScope: SavingsImportScope.income,
                ),
              ),
            ),
          ],
        ),
      ),
      if (entries.isEmpty)
        Padding(
          key: const ValueKey('savings-income-empty'),
          padding: const EdgeInsets.symmetric(vertical: SbSpace.xxl),
          child: Text(
            'No income recorded this month.',
            textAlign: TextAlign.center,
            style: SbType.body.style.copyWith(color: sb.textSecondary),
          ),
        )
      else ...[
        Container(
          margin: const EdgeInsets.only(bottom: SbSpace.sm),
          padding: const EdgeInsets.symmetric(
            vertical: SbSpace.md,
            horizontal: SbSpace.base,
          ),
          decoration: BoxDecoration(
            color: sb.backgroundSecondary,
            borderRadius: BorderRadius.circular(SbRadius.lg),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'Total income',
                  style: SbType.body.style.copyWith(
                    fontWeight: FontWeight.w600,
                    color: sb.textPrimary,
                  ),
                ),
              ),
              Text(
                _m(total),
                key: const ValueKey('savings-income-total'),
                style: SbType.headline.style.copyWith(
                  fontWeight: FontWeight.w700,
                  color: scheme.primary,
                ),
              ),
            ],
          ),
        ),
        ClipRRect(
          borderRadius: BorderRadius.circular(SbRadius.lg),
          child: ColoredBox(
            color: sb.backgroundSecondary,
            child: Column(
              children: [
                for (var i = 0; i < entries.length; i++)
                  _incomeRow(c, entries[i], first: i == 0),
              ],
            ),
          ),
        ),
      ],
      const SizedBox(height: SbSpace.lg),
      SbSectionHeader('Recurring income'),
      _card(
        key: const ValueKey('savings-recurring-income'),
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Saved monthly: '
                  '${_m(recurringPayments(ledger).savedMonthlyIncome)}',
                  style: SbType.body.style.copyWith(color: sb.textPrimary),
                ),
              ),
              IconButton(
                key: const ValueKey('savings-add-template'),
                tooltip: 'Add recurring income',
                onPressed: c.saving
                    ? null
                    : () => _open(IncomeForm(controller: c, template: true)),
                icon: const Icon(Icons.add),
              ),
            ],
          ),
          for (final t in ledger.templates)
            InkWell(
              key: ValueKey('savings-template-${t.id}'),
              onTap: () =>
                  _open(IncomeForm(controller: c, template: true, existing: t)),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: _row(
                  context,
                  t.label,
                  _m(t.amount),
                  caption:
                      '${incomeSourceLabel(t.sourceType)}'
                      '${t.dayOfMonth == null ? '' : ' · day ${t.dayOfMonth}'}'
                      '${t.active ? '' : ' · paused'}',
                ),
              ),
            ),
        ],
      ),
    ];
  }

  Widget _incomeRow(
    BudgetController c,
    SavingsIncome e, {
    required bool first,
  }) {
    final sb = SbTheme.of(context);
    final style = _sourceStyle(context, e.sourceType);
    final meta = [
      incomeSourceLabel(e.sourceType),
      formatIsoMonthDay(e.date),
      if (e.excludedFromCashflow) 'Not in cash flow',
    ].join(' · ');
    return Semantics(
      button: true,
      label: '${e.label}. $meta. ${_m(e.amount)}',
      excludeSemantics: true,
      child: InkWell(
        key: ValueKey('savings-income-${e.id}'),
        onTap: () => _open(IncomeForm(controller: c, entry: e)),
        child: Container(
          padding: const EdgeInsets.fromLTRB(
            SbSpace.base,
            SbSpace.md,
            SbSpace.md,
            SbSpace.md,
          ),
          decoration: BoxDecoration(
            border: first
                ? null
                : Border(
                    top: BorderSide(color: sb.borderColor, width: sbHairline),
                  ),
          ),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                margin: const EdgeInsets.only(right: SbSpace.md),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: style.accent.withValues(alpha: 0.14),
                ),
                child: Icon(
                  style.icon,
                  size: 22,
                  color: Theme.of(context).colorScheme.primary,
                ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      e.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SbType.bodyMedium.style.copyWith(
                        color: sb.textPrimary,
                      ),
                    ),
                    Text(
                      meta,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SbText.label(context),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: SbSpace.sm),
              Text(
                _m(e.amount),
                key: ValueKey('savings-income-amount-${e.id}'),
                style: SbType.subheadline.style.copyWith(
                  fontWeight: FontWeight.w600,
                  color: Theme.of(context).colorScheme.primary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // -------------------------------------------------------------- projection

  /// RN SavingsProjectionView (forecast mode): hero + ForecastBridge,
  /// scenarios, forecast range, goal performance, month-by-month chart,
  /// monthly forecast and goals.
  List<Widget> _projection(BudgetController c) {
    final p = c.savingsProjectionFor(_year, scenario: _scenario);
    final sb = SbTheme.of(context);
    final scheme = Theme.of(context).colorScheme;
    final yearEnds = [for (final s in p.scenarios) s.projectedYearEnd];
    final low = yearEnds.reduce(math.min), high = yearEnds.reduce(math.max);
    final perf = goalPerformanceSummary(p.goalPerformance);
    final grey = SbType.caption1.style.copyWith(color: sb.textSecondary);
    return [
      _card(
        key: const ValueKey('savings-projection-hero'),
        children: [
          Text('Estimated total at end of ${p.year}', style: grey),
          Text(
            _m(p.projectedYearEnd),
            key: const ValueKey('savings-projection-year-end'),
            style: SbType.largeTitle.style.copyWith(
              color: SbText.signed(
                context,
                p.projectedYearEnd,
                accentPositive: true,
              ),
            ),
          ),
          Text(
            'Cash flow ${_m(p.projectedCashFlowYearEnd)}',
            key: const ValueKey('savings-projection-cash-flow-year-end'),
            style: SbType.subheadline.style.copyWith(
              fontWeight: FontWeight.w600,
              color: sb.textPrimary,
            ),
          ),
          const SizedBox(height: SbSpace.md),
          _ForecastBridge(
            recorded: p.actualToDate,
            yearEnd: p.projectedYearEnd,
            hasCurrentMonth: p.currentMonth != null,
            money: _m,
          ),
          const SizedBox(height: SbSpace.sm),
          Text(
            'Based on recorded income and expenses, not your bank balance.',
            style: grey,
          ),
        ],
      ),
      _card(
        key: const ValueKey('savings-projection-methods'),
        gap: SbSpace.sm,
        children: [
          Semantics(
            header: true,
            child: Text(
              'Savings forecast · scenarios',
              style: SbType.headline.style.copyWith(color: sb.textPrimary),
            ),
          ),
          Text(
            'Your selection applies across the app and is saved on this '
            'device.',
            style: grey,
          ),
          for (final s in p.scenarios)
            _scenarioTile(c, s, p.actualToDate, s.scenario == _scenario),
        ],
      ),
      _card(
        key: const ValueKey('savings-forecast-assumptions'),
        gap: SbSpace.xs,
        children: [
          Text(
            'Forecast range',
            style: SbType.headline.style.copyWith(color: sb.textPrimary),
          ),
          Text(
            '${_m(low)} – ${_m(high)}',
            key: const ValueKey('savings-forecast-range'),
            style: SbType.body.style.copyWith(color: sb.textPrimary),
          ),
          Text(
            'Scenario range, not a guarantee · ${p.sampleMonths} completed '
            'months of history',
            style: grey,
          ),
          if (p.goalGap != null)
            Text(
              '${_m(p.goalGap!.abs())} '
              '${p.goalGap! >= 0 ? 'above' : 'below'} your year goal',
              key: const ValueKey('savings-projection-goal-gap'),
              style: SbType.body.style.copyWith(color: sb.textPrimary),
            ),
          if (p.requiredMonthly != null)
            Text(
              'Additional net needed per open month: '
              '${_m(p.requiredMonthly!)}',
              key: const ValueKey('savings-projection-required-monthly'),
              style: grey,
            ),
          for (final w in p.warnings) Text(w, style: grey),
        ],
      ),
      if (perf != null)
        _card(
          key: const ValueKey('savings-projection-goal-performance-card'),
          gap: SbSpace.sm,
          children: [
            Row(
              spacing: SbSpace.sm,
              children: [
                Icon(
                  Icons.emoji_events_outlined,
                  size: 18,
                  color: scheme.primary,
                ),
                Text(
                  'Goal performance',
                  style: SbType.headline.style.copyWith(color: sb.textPrimary),
                ),
              ],
            ),
            if (p.yearGoal != null) ...[
              _Progress(
                value: math.max(0, p.actualToDate),
                max: math.max(math.max(p.yearGoal!, p.actualToDate), 1),
                height: 8,
                color: sb.pastelTeal,
              ),
              Text(
                '${_m(p.actualToDate)} saved so far this year · '
                '${p.yearGoal! - p.actualToDate > 0 ? '${_m(p.yearGoal! - p.actualToDate)} to go' : '${_m((p.yearGoal! - p.actualToDate).abs())} past goal'}',
                key: const ValueKey(
                  'savings-projection-goal-performance-amount',
                ),
                style: SbType.caption1.style.copyWith(
                  fontWeight: FontWeight.w600,
                  color: sb.textPrimary,
                ),
              ),
            ],
            Text(
              perf,
              key: const ValueKey('savings-projection-goal-performance'),
              style: SbType.body.style.copyWith(color: sb.textSecondary),
            ),
          ],
        ),
      _monthChart(c, p),
      _card(
        key: const ValueKey('savings-projection-month-list'),
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Monthly forecast and goals',
                  style: SbType.headline.style.copyWith(color: sb.textPrimary),
                ),
              ),
            ],
          ),
          if (p.monthsWithTarget == 0 && p.monthsRemaining > 0)
            Padding(
              padding: const EdgeInsets.only(top: SbSpace.xs),
              child: Text(
                'Goals are benchmarks, not forecast income. Tap a month to set '
                'a goal without changing its forecast.',
                key: const ValueKey('savings-projection-no-goals-hint'),
                style: grey,
              ),
            ),
          for (final m in p.months) _monthRow(c, m, p.paceMonthly),
        ],
      ),
    ];
  }

  Widget _scenarioTile(
    BudgetController c,
    ScenarioResult s,
    int recorded,
    bool selected,
  ) {
    final sb = SbTheme.of(context);
    final scheme = Theme.of(context).colorScheme;
    final change = s.projectedYearEnd - recorded;
    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: selected
            ? sb.pastelTeal.withValues(alpha: 0x14 / 255)
            : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(SbRadius.md),
          side: BorderSide(
            color: selected ? scheme.primary : sb.borderColor,
            width: selected ? 1.5 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: ValueKey('savings-scenario-select-${s.scenario.name}'),
          onTap: () => setState(() => _scenario = s.scenario),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: SbSpace.base,
              vertical: SbSpace.md,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: SbSpace.xxs,
              children: [
                Text(
                  s.scenario.label,
                  style: SbType.caption1.style.copyWith(
                    fontWeight: FontWeight.w600,
                    color: selected ? scheme.primary : sb.textPrimary,
                  ),
                ),
                Text(
                  _m(s.projectedYearEnd),
                  key: ValueKey('savings-scenario-${s.scenario.name}'),
                  style: SbType.caption2.style.copyWith(
                    color: sb.textSecondary,
                  ),
                ),
                Text(
                  forecastChangeText(c, recorded, s.projectedYearEnd),
                  key: ValueKey('scenario-change-${s.scenario.method}'),
                  style: SbType.caption2.style.copyWith(
                    color: change < 0 ? sb.errorText : scheme.primary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// RN "YYYY month by month": recorded months solid, the current and future
  /// months as the lighter Forecast bars (PROJECTED_ALPHA).
  Widget _monthChart(BudgetController c, SavingsProjection p) {
    final sb = SbTheme.of(context);
    final bars = <SbBar>[
      for (final m in p.months)
        () {
          final forecast = m.status != MonthStatus.actual;
          final value = forecast ? m.projectedNet : (m.actualNet ?? 0);
          final base = value < 0 ? sb.chartNegative : sb.pastelTeal;
          return (
            value: value,
            color: forecast ? base.withAlpha(0x66) : base,
            label: _shortMonths[m.month - 1],
            outline: null,
          );
        }(),
    ];
    Widget legend(Color color, String label) => Row(
      mainAxisSize: MainAxisSize.min,
      spacing: SbSpace.xs,
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        Text(
          label,
          style: SbType.caption2.style.copyWith(color: sb.textSecondary),
        ),
      ],
    );
    return _card(
      key: const ValueKey('savings-projection-chart'),
      gap: SbSpace.sm,
      children: [
        Text(
          '${p.year} month by month',
          style: SbType.headline.style.copyWith(color: sb.textPrimary),
        ),
        Row(
          spacing: SbSpace.base,
          children: [
            legend(sb.pastelTeal, 'Saved'),
            legend(sb.pastelTeal.withAlpha(0x66), 'Forecast'),
          ],
        ),
        SbBarChart(
          bars: bars,
          allowNegative: true,
          axisLabel: (minor) => formatMoney(
            Money(minor, currency: c.view.currency),
            displayCurrency: c.view.currency,
            abbreviate: true,
          ),
          semanticsLabel:
              'Savings by month, ${p.year}: '
              '${[for (final b in bars) '${b.label} ${_m(b.value)}'].join(', ')}',
        ),
      ],
    );
  }

  Widget _monthRow(BudgetController c, ProjectionMonth m, int pace) {
    final sb = SbTheme.of(context);
    final meta = projectionMonthMeta(c, m, pace);
    final current = m.status == MonthStatus.current;
    final tone = m.goalHit == null
        ? null
        : m.goalAttainmentPct != null
        ? m.goalAttainmentPct! >= 100
        : m.goalHit!;
    // RN monthGoalTone: hit success, near/miss chartNegative; AC-UI-01 text
    // colours (U3): positive accent, negative errorText.
    final color = tone == true
        ? Theme.of(context).colorScheme.primary
        : tone == false || meta.amount < 0
        ? sb.errorText
        : m.status == MonthStatus.future
        ? sb.textSecondary
        : sb.textPrimary;
    final noData = m.status == MonthStatus.actual && !m.hasData;
    return Padding(
      padding: const EdgeInsets.only(top: SbSpace.xs),
      child: Material(
        color: current
            ? sb.pastelTeal.withValues(alpha: 0x0F / 255)
            : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(SbRadius.md),
          side: current
              ? BorderSide(color: sb.pastelTeal.withValues(alpha: 0x66 / 255))
              : BorderSide.none,
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: ValueKey('savings-projection-month-${m.month}'),
          onTap: () => _target(c, m),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: SbSpace.base,
              vertical: SbSpace.md,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _monthNames[m.month - 1],
                        style: SbType.body.style.copyWith(
                          fontWeight: current
                              ? FontWeight.w600
                              : FontWeight.w500,
                          color: sb.textPrimary,
                        ),
                      ),
                      Text(
                        meta.caption,
                        key: ValueKey(
                          'savings-projection-month-caption-${m.month}',
                        ),
                        style: SbType.caption2.style.copyWith(
                          color: sb.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: SbSpace.sm),
                Text(
                  noData ? '—' : _m(meta.amount),
                  key: ValueKey('savings-projection-amount-${m.month}'),
                  style: SbType.body.style.copyWith(
                    fontWeight: FontWeight.w600,
                    color: color,
                  ),
                ),
                Icon(Icons.chevron_right, size: 16, color: sb.textSecondary),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// RN ProjectionTargetModal.tsx (opened from SavingsProjectionView.tsx
  /// :928-946): sheet with ✕ + "Month year", caption, "Savings goal"
  /// input, "Apply to all N remaining months" toggle, "Set Month goal" /
  /// "Set goal for N months" and, with a goal set, a destructive "Clear this
  /// goal" / "Clear all remaining goals" action.
  Future<void> _target(BudgetController c, ProjectionMonth month) async {
    final result = await showSbSheet<({String? text, bool all})>(
      context: context,
      builder: (_) => _TargetSheet(
        year: _year,
        month: month.month,
        currency: c.view.currency,
        initial: month.targetCents == null
            ? ''
            : Money(
                month.targetCents!,
                currency: c.view.currency,
              ).toDecimalString(),
        hasTarget: month.targetCents != null,
      ),
    );
    if (result == null || !mounted) return;
    final months = result.all
        ? [for (var m = month.month; m <= 12; m++) m]
        : [month.month];
    await _run(
      context,
      () => c.setSavingsTargets(
        _year,
        months,
        result.text == null ? null : _parse(c, result.text!),
      ),
    );
  }

  // ------------------------------------------------------------------- goals

  /// RN SavingsGoalsView: "Savings goals", goal cards, full-width Add goal.
  List<Widget> _goals(BudgetController c) {
    final goals = c.savings.goals;
    final sb = SbTheme.of(context);
    final add = SizedBox(
      width: double.infinity,
      child: FilledButton.icon(
        key: const ValueKey('savings-add-goal'),
        style: FilledButton.styleFrom(
          // AC-UI-01: RN pastel fill + white is < 4.5:1 (U5 D1).
          backgroundColor: Theme.of(context).colorScheme.primary,
          foregroundColor: Theme.of(context).colorScheme.onPrimary,
          minimumSize: const Size.fromHeight(52),
          shape: const StadiumBorder(),
        ),
        onPressed: c.saving ? null : () => _open(GoalForm(controller: c)),
        icon: const Icon(Icons.add_circle_outline),
        label: Text(
          'Add goal',
          style: SbType.headline.style.copyWith(
            fontFamily: _appFont(context),
            color: Theme.of(context).colorScheme.onPrimary,
          ),
        ),
      ),
    );
    return [
      Padding(
        padding: const EdgeInsets.only(bottom: SbSpace.md),
        child: Semantics(
          header: true,
          child: Text(
            'Savings goals',
            style: SbType.title3.style.copyWith(
              fontWeight: FontWeight.w600,
              color: sb.textPrimary,
            ),
          ),
        ),
      ),
      if (goals.isEmpty)
        _card(
          key: const ValueKey('savings-goals-empty'),
          gap: SbSpace.xs,
          children: [
            Icon(Icons.flag_outlined, size: 72, color: sb.pastelTeal),
            const SizedBox(height: SbSpace.sm),
            Text(
              'No savings goals yet',
              textAlign: TextAlign.center,
              style: SbType.title3.style.copyWith(
                fontWeight: FontWeight.w700,
                color: sb.textPrimary,
              ),
            ),
            Text(
              'Build a safety pillow or set a custom goal, and we’ll pace '
              'your monthly savings toward it.',
              textAlign: TextAlign.center,
              style: SbType.body.style.copyWith(color: sb.textSecondary),
            ),
            const SizedBox(height: SbSpace.lg),
            add,
          ],
        )
      else ...[
        for (final g in goals) _goalCard(c, g),
        const SizedBox(height: SbSpace.sm),
        add,
      ],
    ];
  }

  Widget _goalCard(BudgetController c, SavingsGoal g) {
    final sb = SbTheme.of(context);
    final pace = g.status == SavingsGoalStatus.achieved
        ? 'Fully funded'
        : (g.paceCents ?? 0) > 0
        ? 'Set aside ${_m(g.paceCents!)}/mo to stay on track'
        : (g.monthlyAllocation ?? 0) > 0
        ? 'Allocating ${_m(g.monthlyAllocation!)}/mo'
        : null;
    return Padding(
      key: ValueKey('savings-goal-${g.id}'),
      padding: const EdgeInsets.only(bottom: SbSpace.md),
      child: SbCard(
        variant: SbCardVariant.surface,
        padding: const EdgeInsets.all(SbSpace.lg),
        onTap: () => _open(GoalForm(controller: c, goal: g)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: SbSpace.sm,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: SbSpace.xxs,
                    children: [
                      Text(
                        g.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: SbType.headline.style.copyWith(
                          color: sb.textPrimary,
                        ),
                      ),
                      Text(
                        [
                          g.type == 'emergency_fund'
                              ? 'Safety pillow'
                              : 'Custom goal',
                          if (g.status != SavingsGoalStatus.active)
                            g.status.name,
                        ].join(' · '),
                        style: SbText.label(context),
                      ),
                    ],
                  ),
                ),
                // RN edits status in the goal form; Flutter keeps the
                // existing actions menu in the chevron's place (D4).
                _goalMenu(c, g),
              ],
            ),
            Text.rich(
              key: ValueKey('savings-goal-amount-${g.id}'),
              TextSpan(
                children: [
                  TextSpan(
                    text: _m(g.current),
                    style: SbType.title3.style.copyWith(
                      fontWeight: FontWeight.w700,
                      color: sb.textPrimary,
                    ),
                  ),
                  TextSpan(
                    text: ' of ${_m(g.target)}',
                    style: SbType.body.style.copyWith(color: sb.textSecondary),
                  ),
                ],
              ),
            ),
            _Progress(
              value: g.current,
              max: g.target,
              height: 8,
              color: g.status == SavingsGoalStatus.achieved
                  ? sb.success
                  : sb.pastelTeal,
            ),
            if (pace != null) Text(pace, style: SbText.label(context)),
          ],
        ),
      ),
    );
  }

  Widget _goalMenu(BudgetController c, SavingsGoal g) =>
      PopupMenuButton<String>(
        tooltip: 'Goal actions',
        icon: Icon(Icons.more_horiz, color: SbTheme.of(context).textSecondary),
        onSelected: (action) => _run(context, () async {
          switch (action) {
            case 'achieved':
              await c.setSavingsGoalStatus(g.id, SavingsGoalStatus.achieved);
            case 'archived':
              await c.setSavingsGoalStatus(g.id, SavingsGoalStatus.archived);
            case 'active':
              await c.setSavingsGoalStatus(g.id, SavingsGoalStatus.active);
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
            const PopupMenuItem(value: 'archived', child: Text('Archive')),
          if (g.status != SavingsGoalStatus.active)
            const PopupMenuItem(value: 'active', child: Text('Reopen')),
          const PopupMenuItem(value: 'delete', child: Text('Delete')),
        ],
      );
}

/// RN ProgressBar / goal progressTrack: a rounded track (divider) with a fill
/// at value/max, clamped 0..1.
class _Progress extends StatelessWidget {
  const _Progress({
    required this.value,
    required this.max,
    required this.height,
    required this.color,
  });
  final int value, max;
  final double height;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final ratio = max <= 0 ? 0.0 : (value / max).clamp(0.0, 1.0).toDouble();
    return ClipRRect(
      borderRadius: BorderRadius.circular(height / 2),
      child: SizedBox(
        height: height,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(color: SbTheme.of(context).divider),
            FractionallySizedBox(
              alignment: Alignment.centerLeft,
              widthFactor: ratio,
              child: ColoredBox(color: color),
            ),
          ],
        ),
      ),
    );
  }
}

/// RN ForecastBridge.tsx: net saved so far → expected change → estimated
/// year-end total, each with a bar on one shared scale.
class _ForecastBridge extends StatelessWidget {
  const _ForecastBridge({
    required this.recorded,
    required this.yearEnd,
    required this.hasCurrentMonth,
    required this.money,
  });
  final int recorded, yearEnd;
  final bool hasCurrentMonth;
  final String Function(int minor) money;

  @override
  Widget build(BuildContext context) {
    final sb = SbTheme.of(context);
    final change = yearEnd - recorded;
    final decreasing = change < 0;
    // Text colour: AC-UI-01 accent / errorText (RN primary / chartNegative).
    final changeText = decreasing
        ? sb.errorText
        : Theme.of(context).colorScheme.primary;
    final changeBar = decreasing ? sb.chartNegative : sb.pastelTeal;
    final low = math.min(0, math.min(recorded, yearEnd));
    final span = math.max(1, math.max(0, math.max(recorded, yearEnd)) - low);
    Widget bar(int value, Color color) => ClipRRect(
      borderRadius: BorderRadius.circular(5),
      child: SizedBox(
        height: 10,
        child: LayoutBuilder(
          builder: (context, box) => Stack(
            children: [
              Positioned.fill(child: ColoredBox(color: sb.divider)),
              Positioned(
                left: box.maxWidth * (math.min(0, value) - low) / span,
                width: box.maxWidth * value.abs() / span,
                top: 0,
                bottom: 0,
                child: ColoredBox(color: color),
              ),
            ],
          ),
        ),
      ),
    );
    Widget line(String label, Widget value) => Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: SbType.caption1.style.copyWith(color: sb.textPrimary),
          ),
        ),
        value,
      ],
    );
    return Column(
      key: const ValueKey('forecast-bridge'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: SbSpace.sm,
      children: [
        line(
          'Net saved so far',
          Text(
            money(recorded),
            key: const ValueKey('savings-projection-to-date'),
            style: SbType.subheadline.style.copyWith(
              fontWeight: FontWeight.w600,
              color: SbText.signed(context, recorded),
            ),
          ),
        ),
        bar(recorded, sb.textTertiary),
        Container(
          padding: const EdgeInsets.only(left: SbSpace.md),
          decoration: BoxDecoration(
            border: Border(left: BorderSide(color: changeBar, width: 3)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // RN prefixes ↑/↓/→ glyphs; an icon avoids a font without them.
              Row(
                spacing: SbSpace.xs,
                children: [
                  Icon(
                    decreasing
                        ? Icons.arrow_downward
                        : change > 0
                        ? Icons.arrow_upward
                        : Icons.arrow_forward,
                    size: 14,
                    color: changeText,
                  ),
                  Flexible(
                    child: Text(
                      decreasing
                          ? 'Expected decrease'
                          : change > 0
                          ? 'Expected additional savings'
                          : 'No further net change',
                      style: SbType.caption1.style.copyWith(
                        fontWeight: FontWeight.w600,
                        color: changeText,
                      ),
                    ),
                  ),
                ],
              ),
              Text(
                '${change < 0
                    ? '−'
                    : change > 0
                    ? '+'
                    : ''}'
                '${money(change.abs())}',
                key: const ValueKey('forecast-remaining-change'),
                style: SbType.title2.style.copyWith(
                  fontWeight: FontWeight.w700,
                  color: changeText,
                ),
              ),
              Text(
                hasCurrentMonth
                    ? 'Rest of this month + future months'
                    : 'Remaining months',
                style: SbType.caption2.style.copyWith(color: sb.textSecondary),
              ),
            ],
          ),
        ),
        line(
          '= Estimated year-end total',
          Text(
            money(yearEnd),
            style: SbType.subheadline.style.copyWith(
              fontWeight: FontWeight.w700,
              color: yearEnd < 0 ? sb.errorText : changeText,
            ),
          ),
        ),
        bar(yearEnd, yearEnd < 0 ? sb.chartNegative : changeBar),
        if (decreasing)
          Text(
            '${recorded > 0 ? 'From now to year end, this scenario expects remaining expenses to exceed additional income. That could use part of your recorded savings.' : 'From now to year end, remaining expenses are forecast to exceed additional income, reducing your annual net total.'}'
            ' Your recorded savings have not changed.',
            key: const ValueKey('forecast-decrease-explanation'),
            style: SbType.caption2.style.copyWith(color: sb.textSecondary),
          ),
      ],
    );
  }
}

/// RN SavingsMonthlyView (embedded in Spending → Monthly through
/// BudgetMonthlyPaymentsView): the month's total with Manage, Add and Import,
/// then the payments due that month. Distribution and loan details stay on
/// the Monthly payments screen (proposal P-U6-3).
class MonthlyPaymentsSection extends StatelessWidget {
  const MonthlyPaymentsSection({
    super.key,
    required this.controller,
    required this.year,
    required this.month,
  });
  final BudgetController controller;
  final int year, month;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final sb = SbTheme.of(context);
    final scheme = Theme.of(context).colorScheme;
    final view = recurringPayments(c.savings, year: year, month: month);
    final due = [
      for (final p in view.items)
        if (p.active && view.countsInMonth(p)) p,
    ];
    String m(int v) => savingsMoney(c, v);
    void open(Widget page) =>
        Navigator.of(context)
            .push(MaterialPageRoute<void>(builder: (_) => page));
    final label = '${_monthNames[month - 1]} $year';
    return Column(
      key: const ValueKey('savings-monthly'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(SbSpace.base),
          decoration: BoxDecoration(
            color: sb.backgroundSecondary,
            borderRadius: BorderRadius.circular(SbRadius.lg),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Monthly payments · $label',
                      style: SbText.label(context),
                    ),
                    Text(
                      m(view.total),
                      key: const ValueKey('savings-monthly-total'),
                      style: SbType.title2.style.copyWith(
                        fontWeight: FontWeight.w700,
                        color: sb.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
              FilledButton.icon(
                key: const ValueKey('monthly-payments-manage'),
                style: FilledButton.styleFrom(
                  // AC-UI-01: RN pastel fill + white is < 4.5:1 (U5 D1).
                  backgroundColor: Theme.of(context).colorScheme.primary,
                  foregroundColor: Theme.of(context).colorScheme.onPrimary,
                  minimumSize: const Size(0, 48),
                  shape: const StadiumBorder(),
                ),
                onPressed: () => open(
                  RecurringPaymentsPage(
                    controller: c,
                    year: year,
                    month: month,
                  ),
                ),
                icon: const Icon(Icons.tune, size: 16),
                label: Text(
                  'Manage',
                  style: SbType.caption1.style.copyWith(
                    fontFamily: _appFont(context),
                    fontWeight: FontWeight.w600,
                    color: scheme.onPrimary,
                  ),
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: SbSpace.md),
          child: Row(
            spacing: SbSpace.md,
            children: [
              _cta(
                context,
                key: const ValueKey('monthly-payments-add'),
                icon: Icons.add,
                label: 'Add',
                onPressed: c.saving
                    ? null
                    : () => open(RecurringPaymentForm(controller: c)),
              ),
              _cta(
                context,
                key: const ValueKey('monthly-payments-import'),
                icon: Icons.auto_awesome_outlined,
                label: 'Import',
                onPressed: () => open(
                  SavingsImportPage(
                    controller: c,
                    initialScope: SavingsImportScope.recurring,
                  ),
                ),
              ),
            ],
          ),
        ),
        if (due.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: SbSpace.xl),
            child: Column(
              spacing: SbSpace.xs,
              children: [
                Text(
                  'No monthly payments in $label.',
                  key: const ValueKey('monthly-payments-empty'),
                  textAlign: TextAlign.center,
                  style: SbType.body.style.copyWith(color: sb.textSecondary),
                ),
                Text(
                  'Add one, or import a bill, statement or loan schedule.',
                  textAlign: TextAlign.center,
                  style: SbType.footnote.style.copyWith(
                    color: sb.textSecondary,
                  ),
                ),
              ],
            ),
          )
        else
          _card(
            key: const ValueKey('savings-monthly-list'),
            children: [
              for (final p in due)
                InkWell(
                  key: ValueKey('savings-monthly-item-${p.id}'),
                  onTap: c.saving
                      ? null
                      : () => open(
                          RecurringPaymentForm(controller: c, payment: p),
                        ),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 48),
                    child: _row(
                      context,
                      p.label,
                      m(p.amount),
                      caption: [
                        p.groupLabel ?? 'Other',
                        if (p.dayOfMonth != null) 'day ${p.dayOfMonth}',
                      ].join(' · '),
                    ),
                  ),
                ),
            ],
          ),
      ],
    );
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
  const SavingsImportPage({
    required this.controller,
    this.initialScope = SavingsImportScope.all,
    super.key,
  });
  final BudgetController controller;

  /// RN SavingsImport `scope`: income from the Income tab, recurring from
  /// Monthly payments.
  final SavingsImportScope initialScope;

  @override
  State<SavingsImportPage> createState() => _SavingsImportPageState();
}

class _SavingsImportPageState extends State<SavingsImportPage> {
  final _text = TextEditingController();
  late SavingsImportScope _scope = widget.initialScope;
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

/// Body of [_SavingsPageState._target] (RN ProjectionTargetModal.tsx).
class _TargetSheet extends StatefulWidget {
  const _TargetSheet({
    required this.year,
    required this.month,
    required this.currency,
    required this.initial,
    required this.hasTarget,
  });
  final int year, month;
  final String currency, initial;
  final bool hasTarget;

  @override
  State<_TargetSheet> createState() => _TargetSheetState();
}

class _TargetSheetState extends State<_TargetSheet> {
  late final _amount = TextEditingController(text: widget.initial);
  bool _all = false;

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sb = SbTheme.of(context);
    final name = _monthNames[widget.month - 1];
    final remaining = 13 - widget.month;
    return SbSheetScaffold(
      title: '$name ${widget.year}',
      closeTooltip: 'Cancel',
      closeKey: const ValueKey('projection-target-cancel'),
      children: [
        Text(
          'How much do you want to keep this month? It feeds your projected '
          'year-end total — you can change it any time.',
          style: SbType.caption1.style.copyWith(color: sb.textSecondary),
        ),
        TextField(
          key: const ValueKey('field-target'),
          controller: _amount,
          keyboardType: const TextInputType.numberWithOptions(
            decimal: true,
            signed: true,
          ),
          decoration: InputDecoration(
            labelText: 'Savings goal (${widget.currency})',
            hintText: '0',
          ),
        ),
        if (remaining > 1)
          SwitchListTile(
            key: const ValueKey('projection-target-apply-all'),
            contentPadding: EdgeInsets.zero,
            value: _all,
            onChanged: (v) => setState(() => _all = v),
            title: Text(
              'Apply to all $remaining remaining months',
              style: SbType.body.style.copyWith(fontWeight: FontWeight.w500),
            ),
            subtitle: Text(
              'Sets the same goal for $name–December ${widget.year}.',
              style: SbType.caption2.style.copyWith(color: sb.textSecondary),
            ),
          ),
        FilledButton(
          key: const ValueKey('projection-target-save'),
          onPressed: () =>
              Navigator.of(context).pop((text: _amount.text, all: _all)),
          child: Text(
            _all ? 'Set goal for $remaining months' : 'Set $name goal',
          ),
        ),
        if (widget.hasTarget)
          TextButton.icon(
            key: const ValueKey('projection-target-clear'),
            onPressed: () => Navigator.of(context).pop((text: null, all: _all)),
            icon: Icon(Icons.delete_outline, size: 16, color: sb.errorText),
            label: Text(
              _all ? 'Clear all remaining goals' : 'Clear this goal',
              style: SbType.body.style.copyWith(color: sb.errorText),
            ),
          ),
      ],
    );
  }
}
