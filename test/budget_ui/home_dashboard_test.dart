// AC-UI-PARITY-HOME: the RN BudgetDashboardView cards (Left donut, Savings
// summary, Cashflow trend, Spending by category) render their data in the
// RN money format, and each shows its RN empty state.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:symply_budget_flutter/app_theme.dart';
import 'package:symply_budget_flutter/budget_ui/home_dashboard.dart';
import 'package:symply_budget_flutter/domain/money.dart';
import 'package:symply_budget_flutter/domain/projections.dart';
import 'package:symply_budget_flutter/savings/savings_projections.dart';
import 'package:symply_budget_flutter/ui_kit/ui_kit.dart';

Widget _app(Widget child, {Brightness brightness = Brightness.light}) =>
    MaterialApp(
      theme: symplyTheme(brightness),
      home: Scaffold(body: SingleChildScrollView(child: child)),
    );

String _m(Money m) => formatMoney(m, displayCurrency: 'CAD');
String _minor(int v) => formatMinor(v, 'CAD', displayCurrency: 'CAD');
String _text(WidgetTester t, String key) =>
    t.widget<Text>(find.byKey(ValueKey(key))).data!;

Money _c(int minor) => Money(minor, currency: 'CAD');

MonthSummary _summary(Map<String, int> spentByName, {int budgeted = 0}) =>
    MonthSummary(
      month: '2026-11',
      currency: 'CAD',
      categories: [
        for (final e in spentByName.entries)
          CategoryLine(
            categoryId: 'id-${e.key}',
            groupId: 'g',
            name: e.key,
            budgeted: _c(0),
            spent: _c(e.value),
          ),
      ],
      totals: BudgetTotals(
        budgeted: _c(budgeted),
        spent: _c(spentByName.values.fold(0, (s, v) => s + v)),
        income: _c(0),
      ),
      transfers: _c(0),
    );

SavingsOverview _overview({int income = 0, int spent = 0, int nonCash = 0}) =>
    SavingsOverview(
      year: 2026,
      month: 11,
      income: IncomeTotals(
        total: income,
        regular: income,
        irregular: 0,
        nonCash: nonCash,
        bySource: const {},
      ),
      entries: const [],
      monthlyPayments: 0,
      spendings: spent,
      ytdNet: 0,
      ytdCashFlow: 0,
      goals: const [],
    );

TrendPoint _point(
  int month, {
  int income = 0,
  int spend = 0,
  int monthly = 0,
  bool logged = true,
}) => TrendPoint(
  '2026-${month.toString().padLeft(2, '0')}',
  income: income,
  monthlyPayments: monthly,
  spendings: spend,
  nonCash: 0,
  hasExpenseData: logged,
);

void main() {
  group('model', () {
    test('category rows rank by amount, fold the tail into Other, RN %', () {
      final rows = buildCategorySpendingRows(
        _summary({
          'Home Improvement': 172810,
          'Car Maintenance': 111729,
          'Groceries': 77000,
          'Alcohol & Bars': 30167,
          'Gas': 10000,
          'Beer': 7600,
          'Nothing': 0,
        }),
      );
      expect(
        [for (final r in rows) r.name],
        [
          'Home Improvement',
          'Car Maintenance',
          'Groceries',
          'Alcohol & Bars',
          'Other',
        ],
      );
      expect(rows.first.percent, 42); // 172810 / 409306
      expect(rows.last.amount, 17600);
      expect(rows.last.categoryIds, ['id-Gas', 'id-Beer']);
      expect([for (final r in rows) r.rank], [0, 1, 2, 3, 4]);
      expect(buildCategorySpendingRows(_summary({'A': 0})), isEmpty);
    });

    test('remaining days count today; past 0, future all (DV 97-111)', () {
      final today = DateTime(2026, 12, 12);
      expect(remainingDaysInMonth(2026, 12, today), (
        days: 20,
        total: 31,
        percent: 65,
      ));
      expect(remainingDaysInMonth(2026, 11, today).days, 0);
      expect(remainingDaysInMonth(2027, 2, today).days, 28);
    });

    test('saved so far skips earlier one-sided backfills (DV 734-765)', () {
      final acc = accumulatedSavings([
        _point(1, income: 1000, spend: 400),
        _point(2, income: 500, logged: false),
        _point(3, income: 0, spend: 300),
        _point(4, income: 900, logged: false),
        _point(5, income: 5000, spend: 100),
      ], '2026-04');
      expect(acc.net, 600 - 300 + 900);
      expect(acc.excluded, 1);
    });

    test('teal ramp lightens by 0.16 a step, capped at 0.72', () {
      const teal = Color(0xFF14B8A6);
      expect(categoryRampColor(teal, 0), teal);
      expect(categoryRampColor(teal, 9), categoryRampColor(teal, 5));
      expect(SbBarChart.niceStep(1600000), 400000);
    });
  });

  group('Left card', () {
    testWidgets('renders RN money, red Remaining and the donut', (t) async {
      await t.pumpWidget(
        _app(
          HomeBalanceCard(
            balance: HomeBalance(
              budget: _c(200000),
              spent: _c(433390),
              committed: _c(0),
              income: _c(12345),
              capSet: true,
            ),
            year: 2026,
            month: 11,
            today: DateTime(2026, 12, 6),
            money: _m,
          ),
        ),
      );
      expect(_text(t, 'total-Budgeted'), r'$2,000');
      expect(_text(t, 'total-Spent'), r'$4,334');
      expect(_text(t, 'home-committed'), r'$0');
      expect(_text(t, 'total-Remaining'), r'-$2,334');
      expect(_text(t, 'total-Income'), r'$123');
      expect(find.text('Left'), findsOneWidget);
      expect(find.byType(SbDonut), findsOneWidget);
      // A month already over has no "Remaining days" row.
      expect(find.byKey(const ValueKey('home-remaining-days')), findsNothing);
      final red = t
          .widget<Text>(find.byKey(const ValueKey('total-Remaining')))
          .style!
          .color;
      expect(red, SbTheme.of(t.element(find.text('Left'))).errorText);
    });

    testWidgets('no budget: RN message, no donut, keys kept', (t) async {
      await t.pumpWidget(
        _app(
          HomeBalanceCard(
            balance: HomeBalance(
              budget: _c(0),
              spent: _c(3800),
              committed: _c(0),
              income: _c(0),
              capSet: false,
            ),
            year: 2026,
            month: 12,
            today: DateTime(2026, 12, 6),
            money: _m,
          ),
        ),
      );
      expect(find.byType(SbDonut), findsNothing);
      expect(
        find.textContaining('No budget set for December 2026.'),
        findsOneWidget,
      );
      expect(_text(t, 'total-Spent'), r'$38');
      expect(_text(t, 'home-remaining-days'), '26 (84%)');
    });
  });

  group('Savings summary', () {
    testWidgets('2x2 stats in RN format; tapping opens Savings', (t) async {
      var opened = 0;
      await t.pumpWidget(
        _app(
          HomeSavingsSummary(
            overview: _overview(income: 654300, spent: 433290, nonCash: 77700),
            projection: (
              year: 2026,
              yearEnd: 2984100,
              cashFlowYearEnd: 2060400,
            ),
            money: _minor,
            onOpenOverview: () => opened++,
            onOpenProjection: () => opened++,
          ),
        ),
      );
      expect(find.text('Savings summary'), findsOneWidget);
      expect(_text(t, 'home-savings-net'), r'$2,210');
      expect(_text(t, 'home-savings-cash-flow'), r'$1,433');
      expect(find.text('Projected 2026 year-end'), findsOneWidget);
      expect(_text(t, 'home-savings-projected'), r'$29,841');
      expect(_text(t, 'home-savings-projected-cash-flow'), r'$20,604');
      await t.tap(find.text('Total savings this month'));
      await t.tap(find.text('Projected 2026 cash flow'));
      expect(opened, 2);
      await t.tap(find.byTooltip('What do these savings figures mean?'));
      await t.pumpAndSettle();
      expect(find.text('Got it'), findsOneWidget);
    });

    testWidgets('no income: RN prompt and Add income', (t) async {
      var added = false;
      await t.pumpWidget(
        _app(
          HomeSavingsSummary(
            overview: _overview(),
            projection: null,
            money: _minor,
            onAddIncome: () => added = true,
          ),
        ),
      );
      expect(
        find.text(
          'Add your income for November to see your savings for this month.',
        ),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('home-savings-net')), findsNothing);
      await t.tap(find.text('Add income'));
      expect(added, isTrue);
    });
  });

  group('Cashflow trend', () {
    testWidgets('header totals, series chips and bar tap', (t) async {
      (int, int)? tapped;
      await t.pumpWidget(
        _app(
          HomeCashflowTrend(
            trend: [
              for (var m = 1; m <= 12; m++)
                _point(
                  m,
                  income: m <= 11 ? 500000 : 0,
                  spend: m == 6 ? 1300000 : 300000,
                  logged: m <= 11,
                ),
            ],
            year: 2026,
            viewedPeriod: '2026-11',
            currentPeriod: '2026-12',
            money: _minor,
            axisMoney: (v) => formatMoney(
              Money(v, currency: 'CAD'),
              displayCurrency: 'CAD',
              abbreviate: true,
            ),
            onMonthTap: (y, m) => tapped = (y, m),
          ),
        ),
      );
      expect(find.text('Cashflow trend'), findsOneWidget);
      expect(find.text('Jan–Dec 2026'), findsOneWidget);
      // 10 months at +2,000 and June at -8,000.
      expect(_text(t, 'home-saved-so-far'), r'$12,000');
      expect(_text(t, 'home-cash-flow-so-far'), r'$12,000');
      for (final chip in ['Savings', 'Cash flow', 'Spending', 'Monthly']) {
        expect(find.text(chip), findsOneWidget);
      }
      final chart = find.byKey(const ValueKey('home-trend-chart'));
      expect(chart, findsOneWidget);
      expect(t.getSemantics(chart).label, contains(r'Jun -$8,000'));
      await t.tap(find.text('Spending'));
      await t.pump();
      expect(t.getSemantics(chart).label, startsWith('Spending by month'));
      expect(t.getSemantics(chart).label, contains(r'Jun $13,000'));
      // Tap the right edge of the plot: December's slot.
      final box = t.getRect(chart);
      await t.tapAt(Offset(box.right - 4, box.center.dy));
      expect(tapped, (2026, 12));
    });

    testWidgets('empty: RN "No cashflow history yet."', (t) async {
      await t.pumpWidget(
        _app(
          HomeCashflowTrend(
            trend: [for (var m = 1; m <= 12; m++) _point(m, logged: false)],
            year: 2026,
            viewedPeriod: '2026-11',
            currentPeriod: '2026-12',
            money: _minor,
            axisMoney: _minor,
          ),
        ),
      );
      expect(find.text('No cashflow history yet.'), findsOneWidget);
      expect(find.byType(SbBarChart), findsNothing);
      expect(_text(t, 'home-saved-so-far'), r'$0');
    });
  });

  group('Spending by category', () {
    testWidgets('rows: % of spending, RN money, donut, tap opens', (t) async {
      final summary = _summary({
        'Home Improvement': 172810,
        'Car Maintenance': 111729,
        'Alcohol & Bars': 30167,
      });
      CategorySpendRow? opened;
      await t.pumpWidget(
        _app(
          HomeCategorySpending(
            rows: buildCategorySpendingRows(summary),
            totalSpent: summary.totals.spent.minor,
            month: 11,
            money: _minor,
            onOpen: (r) => opened = r,
          ),
        ),
      );
      expect(find.text('Spending by category'), findsOneWidget);
      expect(find.text('November breakdown'), findsOneWidget);
      expect(_text(t, 'home-category-total'), r'$3,147');
      expect(find.text(r'$1,728'), findsOneWidget);
      expect(find.text('55% of spending'), findsOneWidget);
      expect(find.text('10% of spending'), findsOneWidget);
      expect(find.byType(SbDonut), findsOneWidget);
      await t.tap(find.text('Car Maintenance'));
      expect(opened?.categoryIds, ['id-Car Maintenance']);
    });

    testWidgets('empty: RN message, no total, no donut', (t) async {
      await t.pumpWidget(
        _app(
          HomeCategorySpending(
            rows: const [],
            totalSpent: 0,
            month: 11,
            money: _minor,
          ),
        ),
      );
      expect(find.text('No spending recorded this month yet.'), findsOneWidget);
      expect(find.byKey(const ValueKey('home-category-total')), findsNothing);
      expect(find.byType(SbDonut), findsNothing);
    });
  });
}
