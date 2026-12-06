// Home dashboard cards, ported from RN e112797
// src/screens/budget/BudgetDashboardView.tsx (DV) and
// src/screens/budget/SavingsTrendChart.tsx (STC). Every figure comes from
// projections the Flutter app already has: monthSummary (dashboard totals),
// monthCap/planningMonth (planning), and the savings ledger (overview, trend,
// projection). No new backend data.
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../domain/budget.dart';
import '../planning/planning_model.dart' show monthCap, planningMonth;
import '../savings/savings_model.dart' show roundDiv;
import '../savings/savings_projections.dart';
import '../theme/tokens.g.dart';
import '../ui_kit/ui_kit.dart';

// ------------------------------------------------------------------ model --

/// The Left card's figures (DV overview: plannedBudget, actualSpent,
/// committedTotal, remainingBudget).
class HomeBalance {
  const HomeBalance({
    required this.budget,
    required this.spent,
    required this.committed,
    required this.income,
    required this.capSet,
  });

  /// The month cap when set (RN plannedBudget); otherwise the sum of the
  /// category allocations, which is what this app's dashboard has always
  /// called "Budgeted" (SB-DASH-1). See NOTES deviation D1.
  final Money budget;
  final Money spent, committed, income;
  final bool capSet;
  Money get remaining => budget - spent;
  bool get hasBudget => budget.minor > 0;
}

HomeBalance homeBalance(BudgetView view, MonthSummary summary) {
  final cap = monthCap(view, summary.month);
  return HomeBalance(
    budget: cap ?? summary.totals.budgeted,
    spent: summary.totals.spent,
    committed: planningMonth(view, summary.month).committed,
    income: summary.totals.income,
    capSet: cap != null,
  );
}

/// DV 97-111 `remainingDaysInMonth`: days still ahead in [year]/[month],
/// counting today; 0 for a past month, all days for a future one.
({int days, int total, int percent}) remainingDaysInMonth(
  int year,
  int month,
  DateTime today,
) {
  final total = DateTime(year, month + 1, 0).day;
  final selected = year * 12 + (month - 1);
  final current = today.year * 12 + (today.month - 1);
  final days = selected < current
      ? 0
      : selected > current
      ? total
      : total - today.day + 1;
  return (days: days, total: total, percent: roundDiv(days * 100, total));
}

/// DV 734-765: net savings and cash flow summed from January through the
/// viewed month, skipping earlier months with income but no logged spending
/// (a one-sided backfill), and how many were skipped.
({int net, int cashFlow, int excluded}) accumulatedSavings(
  List<TrendPoint> trend,
  String viewedPeriod,
) {
  var net = 0, cashFlow = 0, excluded = 0;
  for (final p in trend) {
    if (p.period.compareTo(viewedPeriod) > 0) continue;
    final backfill = p.income != 0 && !p.hasExpenseData;
    if (backfill && p.period != viewedPeriod) {
      excluded++;
      continue;
    }
    net += p.net;
    cashFlow += p.cashFlow;
  }
  return (net: net, cashFlow: cashFlow, excluded: excluded);
}

/// One "Spending by category" row (DV CategorySpendRow).
class CategorySpendRow {
  const CategorySpendRow({
    required this.id,
    required this.name,
    required this.amount,
    required this.percent,
    required this.rank,
    required this.categoryIds,
  });
  final String id, name;

  /// Minor units spent this month.
  final int amount;

  /// RN `Math.round(share * 100)`.
  final int percent;

  /// Position in the ranking; drives the teal ramp colour.
  final int rank;

  /// The categories behind the row: one, or every one folded into "Other".
  final List<String> categoryIds;
}

/// DV 186-287 `buildCategorySpendingRows` without flagging (Flutter
/// categories have no flag yet): categories with spending, largest first
/// (ties by name), top [maxRows] with the tail folded into "Other".
List<CategorySpendRow> buildCategorySpendingRows(
  MonthSummary summary, {
  int maxRows = 5,
}) {
  final lines =
      [
        for (final l in summary.categories)
          if (l.spent.minor > 0) l,
      ]..sort((a, b) {
        final byAmount = b.spent.minor.compareTo(a.spent.minor);
        return byAmount != 0 ? byAmount : a.name.compareTo(b.name);
      });
  final total = lines.fold<int>(0, (s, l) => s + l.spent.minor);
  if (total <= 0) return const [];
  int pct(int amount) => roundDiv(amount * 100, total);
  final rows = <CategorySpendRow>[];
  final keep = lines.length <= maxRows ? lines.length : maxRows - 1;
  for (var i = 0; i < keep; i++) {
    rows.add(
      CategorySpendRow(
        id: lines[i].categoryId,
        name: lines[i].name,
        amount: lines[i].spent.minor,
        percent: pct(lines[i].spent.minor),
        rank: i,
        categoryIds: [lines[i].categoryId],
      ),
    );
  }
  if (keep < lines.length) {
    final folded = lines.sublist(keep);
    final amount = folded.fold<int>(0, (s, l) => s + l.spent.minor);
    rows.add(
      CategorySpendRow(
        id: 'other',
        name: 'Other',
        amount: amount,
        percent: pct(amount),
        rank: keep,
        categoryIds: [for (final l in folded) l.categoryId],
      ),
    );
  }
  return rows;
}

/// RN src/theme/chartPalette.ts:10 `categoryRampColor`: the brand teal mixed
/// toward white by min(index × 0.16, 0.72).
Color categoryRampColor(Color base, int index, {Color white = Colors.white}) =>
    Color.lerp(base, white, math.min(index * 0.16, 0.72))!;

String _monthName(int month) => formatMonthYear(2000, month).split(' ').first;
String _shortMonth(int month) =>
    formatMonthDay(DateTime(2000, month)).split(' ').first;

// ---------------------------------------------------------------- widgets --

/// RN `Card variant="filled"` with the dashboard's chartCard padding 20.
class _HomeCard extends StatelessWidget {
  const _HomeCard({required this.child, this.semanticsKey});
  final Widget child;
  final Key? semanticsKey;
  @override
  Widget build(BuildContext context) => Padding(
    key: semanticsKey,
    padding: const EdgeInsets.only(bottom: SbSpace.base),
    child: SbCard(
      variant: SbCardVariant.surface,
      padding: const EdgeInsets.all(SbSpace.lg),
      child: child,
    ),
  );
}

Text _title(BuildContext context, String text) => Text(
  text,
  semanticsLabel: text,
  style: SbType.title3.style.copyWith(
    fontWeight: FontWeight.w600,
    color: SbTheme.of(context).textPrimary,
  ),
);

/// DV 875-940: the "Left" donut card. The value keys `total-Budgeted`,
/// `total-Spent`, `total-Remaining` and `total-Income` are test handles kept
/// from the earlier tile layout.
class HomeBalanceCard extends StatelessWidget {
  const HomeBalanceCard({
    super.key,
    required this.balance,
    required this.year,
    required this.month,
    required this.today,
    required this.money,
  });

  final HomeBalance balance;
  final int year, month;
  final DateTime today;
  final String Function(Money) money;

  @override
  Widget build(BuildContext context) {
    final c = SbTheme.of(context);
    final b = balance;
    final days = remainingDaysInMonth(year, month, today);
    Widget row(
      String label,
      Money value, {
      Key? key,
      bool emphasize = false,
      bool signed = false,
    }) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: Text(label, style: SbText.label(context))),
          const SizedBox(width: SbSpace.sm),
          Text(
            money(value),
            key: key,
            style:
                (emphasize
                        ? SbType.subheadline.style.copyWith(
                            fontWeight: FontWeight.w700,
                          )
                        : SbType.caption1.style.copyWith(
                            fontWeight: FontWeight.w500,
                          ))
                    .copyWith(
                      color: signed && value.minor < 0
                          ? c.errorText
                          : c.textPrimary,
                    ),
          ),
        ],
      ),
    );
    final details = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        row('Budget', b.budget, key: const ValueKey('total-Budgeted')),
        row('Spent', b.spent, key: const ValueKey('total-Spent')),
        row('Committed', b.committed, key: const ValueKey('home-committed')),
        row(
          'Remaining',
          b.remaining,
          key: const ValueKey('total-Remaining'),
          emphasize: true,
          signed: true,
        ),
        if (days.days > 0)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(
              children: [
                Expanded(
                  child: Text('Remaining days', style: SbText.label(context)),
                ),
                Text(
                  '${days.days} (${days.percent}%)',
                  key: const ValueKey('home-remaining-days'),
                  style: SbType.caption1.style.copyWith(
                    fontWeight: FontWeight.w500,
                    color: c.textPrimary,
                  ),
                ),
              ],
            ),
          ),
        // Flutter-only: transaction income has no RN Home slot (NOTES D2).
        row('Income', b.income, key: const ValueKey('total-Income')),
      ],
    );
    final remaining = b.remaining.minor;
    final donut = SbDonut(
      radius: 70,
      innerRadius: 46,
      semanticsLabel: 'Left ${money(b.remaining)}',
      // DV buildDonutSlices: spent+committed teal, remaining borderColor;
      // the whole ring is the budget when both are zero.
      slices: [
        (
          value: math.max(0, b.spent.minor + b.committed.minor),
          color: c.pastelTeal,
        ),
        (value: math.max(0, remaining), color: c.borderColor),
      ],
      center: ExcludeSemantics(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Left', style: SbText.label(context)),
            Text(
              money(b.remaining),
              style: SbType.body.style.copyWith(
                fontWeight: FontWeight.w700,
                color: remaining < 0 ? c.errorText : c.textPrimary,
              ),
            ),
          ],
        ),
      ),
    );
    return _HomeCard(
      semanticsKey: const ValueKey('home-balance-card'),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final wide =
              constraints.maxWidth >= 300 &&
              MediaQuery.textScalerOf(context).scale(10) <= 15;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (b.hasBudget && wide)
                Row(
                  children: [
                    donut,
                    const SizedBox(width: SbSpace.base),
                    Expanded(child: details),
                  ],
                )
              else ...[
                if (b.hasBudget) ...[
                  Center(child: donut),
                  const SizedBox(height: SbSpace.md),
                ],
                details,
              ],
              if (!b.hasBudget)
                Padding(
                  padding: const EdgeInsets.only(top: SbSpace.md),
                  child: Text(
                    'No budget set for ${formatMonthYear(year, month)}. '
                    'Set a monthly cap in Planning to see your remaining '
                    'balance.',
                    key: const ValueKey('home-no-budget'),
                    textAlign: TextAlign.center,
                    style: SbType.body.style.copyWith(color: c.textSecondary),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

/// DV 1433-1492 SavingsStatCell: caption label (+ chevron when tappable)
/// over a bold title3 value.
class _StatCell extends StatelessWidget {
  const _StatCell({
    required this.label,
    required this.value,
    required this.minor,
    required this.onTap,
    required this.semanticsLabel,
    required this.valueKey,
  });
  final String label, value, semanticsLabel;
  final int minor;
  final VoidCallback? onTap;
  final Key valueKey;

  @override
  Widget build(BuildContext context) {
    final c = SbTheme.of(context);
    return Semantics(
      button: onTap != null,
      label: '$semanticsLabel: $label $value',
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(SbRadius.sm),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Flexible(child: Text(label, style: SbText.label(context))),
                  if (onTap != null)
                    Icon(Icons.chevron_right, size: 14, color: c.textTertiary),
                ],
              ),
              const SizedBox(height: SbSpace.xs),
              Text(
                value,
                key: valueKey,
                style: SbText.value(
                  context,
                  color: SbText.signed(context, minor),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// DV 956-1058: "Savings summary" (savings ledger overview + base-scenario
/// projection, the same figures the Savings tab shows).
class HomeSavingsSummary extends StatelessWidget {
  const HomeSavingsSummary({
    super.key,
    required this.overview,
    required this.projection,
    required this.money,
    this.onOpenOverview,
    this.onOpenProjection,
    this.onAddIncome,
  });

  final SavingsOverview overview;

  /// Base-scenario year-end figures (SavingsProjection.projectedYearEnd and
  /// projectedCashFlowYearEnd); null hides the second row.
  final ({int year, int yearEnd, int cashFlowYearEnd})? projection;
  final String Function(int minor) money;
  final VoidCallback? onOpenOverview, onOpenProjection, onAddIncome;

  static const _info =
      '“Total savings this month” is your income this month minus your '
      'recurring monthly payments and everything you spent. “Cash flow this '
      'month” leaves out income that is not cash, such as employer pension '
      'contributions.';

  @override
  Widget build(BuildContext context) {
    final c = SbTheme.of(context);
    final o = overview;
    final p = projection;
    Widget pair(Widget a, Widget b) => Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: a),
        const SizedBox(width: SbSpace.base),
        Expanded(child: b),
      ],
    );
    return _HomeCard(
      semanticsKey: const ValueKey('home-savings-summary'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Flexible(
                child: Semantics(
                  header: true,
                  child: _title(context, 'Savings summary'),
                ),
              ),
              IconButton(
                tooltip: 'What do these savings figures mean?',
                icon: Icon(
                  Icons.info_outline,
                  size: 18,
                  color: c.textSecondary,
                ),
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (context) => AlertDialog(
                    title: const Text('Savings summary'),
                    content: Text(
                      p == null
                          ? _info
                          : '$_info “Projected ${p.year} year-end” '
                                'extrapolates that to the end of the year with '
                                'the Base scenario.',
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.of(context).pop(),
                        child: const Text('Got it'),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: SbSpace.xs),
          if (o.income.total != 0) ...[
            pair(
              _StatCell(
                label: 'Total savings this month',
                value: money(o.netSavings),
                minor: o.netSavings,
                onTap: onOpenOverview,
                semanticsLabel: 'Open savings overview',
                valueKey: const ValueKey('home-savings-net'),
              ),
              _StatCell(
                label: 'Cash flow this month',
                value: money(o.cashFlow),
                minor: o.cashFlow,
                onTap: onOpenOverview,
                semanticsLabel: 'Open savings overview',
                valueKey: const ValueKey('home-savings-cash-flow'),
              ),
            ),
            if (p != null) ...[
              const SizedBox(height: SbSpace.md),
              pair(
                _StatCell(
                  label: 'Projected ${p.year} year-end',
                  value: money(p.yearEnd),
                  minor: p.yearEnd,
                  onTap: onOpenProjection,
                  semanticsLabel: 'Open savings projection',
                  valueKey: const ValueKey('home-savings-projected'),
                ),
                _StatCell(
                  label: 'Projected ${p.year} cash flow',
                  value: money(p.cashFlowYearEnd),
                  minor: p.cashFlowYearEnd,
                  onTap: onOpenProjection,
                  semanticsLabel: 'Open savings projection',
                  valueKey: const ValueKey('home-savings-projected-cash-flow'),
                ),
              ),
            ],
          ] else ...[
            Text(
              'Add your income for ${_monthName(o.month)} to see your savings '
              'for this month.',
              style: SbType.body.style.copyWith(color: c.textSecondary),
            ),
            if (onAddIncome != null)
              Align(
                alignment: Alignment.centerLeft,
                child: Padding(
                  padding: const EdgeInsets.only(top: SbSpace.md),
                  child: OutlinedButton(
                    onPressed: onAddIncome,
                    child: const Text('Add income'),
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }
}

/// STC chart series (SAVINGS_TREND_CHART_TABS).
enum TrendSeries {
  savings('Savings'),
  cashFlow('Cash flow'),
  spending('Spending'),
  monthly('Monthly');

  const TrendSeries(this.label);
  final String label;
}

/// DV 1069-1173 + STC: "Cashflow trend" over the selected year.
class HomeCashflowTrend extends StatefulWidget {
  const HomeCashflowTrend({
    super.key,
    required this.trend,
    required this.year,
    required this.viewedPeriod,
    required this.currentPeriod,
    required this.money,
    required this.axisMoney,
    this.onMonthTap,
    this.title = 'Cashflow trend',
    this.showTotals = true,
    this.cardKey = const ValueKey('home-cashflow-trend'),
    this.chartKey = const ValueKey('home-trend-chart'),
  });

  /// "Cashflow trend" on Home; RN SavingsOverviewView renders the same chart
  /// card as "Total savings trend" without the so-far totals ([showTotals]).
  final String title;
  final bool showTotals;
  final Key cardKey, chartKey;

  /// Jan–Dec of [year] (savingsTrend(ledger, year, 12, 12)).
  final List<TrendPoint> trend;
  final int year;

  /// `YYYY-MM` on screen (solid bar) and today's month (later = upcoming).
  final String viewedPeriod, currentPeriod;
  final String Function(int minor) money;
  final String Function(int minor) axisMoney;
  final void Function(int year, int month)? onMonthTap;

  @override
  State<HomeCashflowTrend> createState() => _HomeCashflowTrendState();
}

class _HomeCashflowTrendState extends State<HomeCashflowTrend> {
  var _series = TrendSeries.savings;

  /// STC dimmedBarColor (0x73 alpha) / upcomingBarColor (0x33).
  ({Color color, Color? outline}) _shade(String period, Color color) {
    final selected = period == widget.viewedPeriod;
    if (period.compareTo(widget.currentPeriod) > 0) {
      return (color: color.withAlpha(selected ? 0x73 : 0x33), outline: color);
    }
    return (color: selected ? color : color.withAlpha(0x73), outline: null);
  }

  @override
  Widget build(BuildContext context) {
    final c = SbTheme.of(context);
    final acc = accumulatedSavings(widget.trend, widget.viewedPeriod);
    final bars = <SbBar>[
      for (final p in widget.trend)
        () {
          final value = switch (_series) {
            TrendSeries.savings => p.net,
            TrendSeries.cashFlow => p.cashFlow,
            TrendSeries.spending => p.spendings,
            TrendSeries.monthly => p.monthlyPayments,
          };
          final base = switch (_series) {
            TrendSeries.spending => c.chartWarm,
            TrendSeries.monthly => c.chartCool,
            _ => value < 0 ? c.chartNegative : c.pastelTeal,
          };
          final shade = _shade(p.period, base);
          return (
            value: value,
            color: shade.color,
            label: _shortMonth(int.parse(p.period.substring(5))),
            outline: shade.outline,
          );
        }(),
    ];
    final signed =
        _series == TrendSeries.savings || _series == TrendSeries.cashFlow;
    final hasData = widget.trend.any((p) => p.income != 0 || p.spending != 0);
    return _HomeCard(
      semanticsKey: widget.cardKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Semantics(
                      header: true,
                      child: _title(context, widget.title),
                    ),
                    if (widget.showTotals) ...[
                      const SizedBox(height: SbSpace.xs),
                      Text(
                        '${_shortMonth(1)}–${_shortMonth(12)} ${widget.year}',
                        style: SbText.label(context),
                      ),
                    ],
                  ],
                ),
              ),
              if (widget.showTotals) ...[
                const SizedBox(width: SbSpace.md),
                Flexible(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text('Saved so far', style: SbText.label(context)),
                      Text(
                        widget.money(acc.net),
                        key: const ValueKey('home-saved-so-far'),
                        textAlign: TextAlign.end,
                        style: SbText.value(
                          context,
                          color: SbText.signed(
                            context,
                            acc.net,
                            accentPositive: true,
                          ),
                        ),
                      ),
                      Text('Cash flow so far', style: SbText.label(context)),
                      Text(
                        widget.money(acc.cashFlow),
                        key: const ValueKey('home-cash-flow-so-far'),
                        textAlign: TextAlign.end,
                        style: SbType.subheadline.style.copyWith(
                          fontWeight: FontWeight.w600,
                          color: SbText.signed(
                            context,
                            acc.cashFlow,
                            accentPositive: true,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
          if (widget.showTotals && acc.excluded > 0)
            Padding(
              padding: const EdgeInsets.only(top: SbSpace.xs),
              child: Text(
                'excl. ${acc.excluded} '
                '${acc.excluded == 1 ? 'month' : 'months'} w/o spend data',
                textAlign: TextAlign.end,
                style: SbText.label(context),
              ),
            ),
          const SizedBox(height: SbSpace.base),
          SbSegmentControl<TrendSeries>(
            segments: {for (final s in TrendSeries.values) s: s.label},
            selected: _series,
            onChanged: (s) => setState(() => _series = s),
          ),
          const SizedBox(height: SbSpace.base),
          if (hasData)
            SbBarChart(
              key: widget.chartKey,
              bars: bars,
              allowNegative: signed,
              axisLabel: widget.axisMoney,
              semanticsLabel:
                  '${_series.label} by month, ${widget.year}: '
                  '${[for (var i = 0; i < bars.length; i++) '${bars[i].label} ${widget.money(bars[i].value)}'].join(', ')}',
              onBarTap: widget.onMonthTap == null
                  ? null
                  : (i) => widget.onMonthTap!(
                      widget.year,
                      int.parse(widget.trend[i].period.substring(5)),
                    ),
            )
          else
            Text(
              'No cashflow history yet.',
              style: SbType.body.style.copyWith(color: c.textSecondary),
            ),
        ],
      ),
    );
  }
}

/// DV 1175-1342 + CategorySpendRowItem (DV 1494-1592): "Spending by
/// category" for the viewed month.
class HomeCategorySpending extends StatelessWidget {
  const HomeCategorySpending({
    super.key,
    required this.rows,
    required this.totalSpent,
    required this.month,
    required this.money,
    this.onOpen,
  });

  final List<CategorySpendRow> rows;
  final int totalSpent, month;
  final String Function(int minor) money;
  final ValueChanged<CategorySpendRow>? onOpen;

  @override
  Widget build(BuildContext context) {
    final c = SbTheme.of(context);
    Color colorOf(CategorySpendRow r) =>
        categoryRampColor(c.pastelTeal, r.rank, white: c.white);
    return _HomeCard(
      semanticsKey: const ValueKey('home-category-spending'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Semantics(
                      header: true,
                      child: _title(context, 'Spending by category'),
                    ),
                    const SizedBox(height: SbSpace.xxs),
                    Text(
                      '${_monthName(month)} breakdown',
                      style: SbText.label(context),
                    ),
                  ],
                ),
              ),
              if (totalSpent > 0)
                Padding(
                  padding: const EdgeInsets.only(left: SbSpace.md),
                  child: Text(
                    money(totalSpent),
                    key: const ValueKey('home-category-total'),
                    style: SbType.subheadline.style.copyWith(
                      fontWeight: FontWeight.w600,
                      color: SbText.signed(
                        context,
                        totalSpent,
                        accentPositive: true,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: SbSpace.base),
          if (rows.length > 1) ...[
            Center(
              child: SbDonut(
                radius: 52,
                innerRadius: 34,
                semanticsLabel: 'Spending by category chart',
                slices: [
                  for (final r in rows) (value: r.amount, color: colorOf(r)),
                ],
              ),
            ),
            const SizedBox(height: SbSpace.base),
          ],
          if (rows.isEmpty)
            Text(
              'No spending recorded this month yet.',
              style: SbType.body.style.copyWith(color: c.textSecondary),
            ),
          for (final r in rows)
            _CategoryRow(
              row: r,
              color: colorOf(r),
              money: money,
              onTap: onOpen == null ? null : () => onOpen!(r),
            ),
        ],
      ),
    );
  }
}

class _CategoryRow extends StatelessWidget {
  const _CategoryRow({
    required this.row,
    required this.color,
    required this.money,
    required this.onTap,
  });
  final CategorySpendRow row;
  final Color color;
  final String Function(int) money;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = SbTheme.of(context);
    final fill = math.max(row.percent, row.amount > 0 ? 4 : 0) / 100;
    return Semantics(
      button: onTap != null,
      label:
          'View ${row.name} spending: ${money(row.amount)}, '
          '${row.percent}% of spending',
      excludeSemantics: true,
      child: InkWell(
        key: ValueKey('home-category-${row.id}'),
        onTap: onTap,
        borderRadius: BorderRadius.circular(SbRadius.sm),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 7),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: color.withAlpha(0x22),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      Icons.category_outlined,
                      size: 18,
                      color: color,
                    ),
                  ),
                  const SizedBox(width: SbSpace.smd),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          row.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SbType.bodyMedium.style.copyWith(
                            color: c.textPrimary,
                          ),
                        ),
                        Text(
                          '${row.percent}% of spending',
                          style: SbText.label(context),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: SbSpace.md),
                  Text(
                    money(row.amount),
                    style: SbType.subheadline.style.copyWith(
                      fontWeight: FontWeight.w600,
                      color: c.textPrimary,
                    ),
                  ),
                  if (onTap != null)
                    Icon(Icons.chevron_right, size: 16, color: c.textTertiary),
                ],
              ),
              const SizedBox(height: SbSpace.sm),
              ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: SizedBox(
                  height: 6,
                  child: Stack(
                    children: [
                      Positioned.fill(child: ColoredBox(color: c.borderColor)),
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: FractionallySizedBox(
                          widthFactor: fill.clamp(0.0, 1.0),
                          heightFactor: 1,
                          child: ColoredBox(color: color),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
