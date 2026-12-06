import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:symply_budget_flutter/app_theme.dart';
import 'package:symply_budget_flutter/domain/money.dart';
import 'package:symply_budget_flutter/ui_kit/ui_kit.dart';

Widget _app(Widget home, {Brightness brightness = Brightness.light}) =>
    MaterialApp(
      theme: symplyTheme(brightness),
      home: Scaffold(body: home),
    );

void main() {
  testWidgets('light theme carries the RN clean tokens', (tester) async {
    late BuildContext ctx;
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (c) {
            ctx = c;
            return const SizedBox();
          },
        ),
      ),
    );
    final c = SbTheme.of(ctx);
    expect(c.primary, const Color(0xFF14B8A6));
    expect(c.backgroundSecondary, const Color(0xFFF8FDFC));
    expect(c.appBackgroundGradient.colors, const [
      Color(0xFFFFFFFF),
      Color(0xFFEAF8F1),
      Color(0xFFD9F2E6),
    ]);
    expect(Theme.of(ctx).scaffoldBackgroundColor, Colors.transparent);
    // The page route paints AppBackground under the transparent scaffold.
    final backgrounds = find.byType(SbAppBackground);
    expect(backgrounds, findsOneWidget);
  });

  testWidgets('dark theme carries RN buildDark tokens', (tester) async {
    late BuildContext ctx;
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (c) {
            ctx = c;
            return const SizedBox();
          },
        ),
        brightness: Brightness.dark,
      ),
    );
    expect(
      SbTheme.of(ctx).appBackgroundGradient.colors.first,
      const Color(0xFF0A1325),
    );
  });

  testWidgets('shared widgets render with labels', (tester) async {
    var segment = 'spent';
    var taps = 0;
    await tester.pumpWidget(
      _app(
        ListView(
          children: [
            const SbHeaderLogo(height: 116, vertical: true),
            const SbHeaderLogo(title: 'Savings'),
            const SbGradientText('Plan. Spend. Save.'),
            const SbSectionHeader('Spent this month', action: 'See all'),
            SbCard(child: Text(formatMoney(const Money(200000)))),
            StatefulBuilder(
              builder: (context, setState) => SbSegmentControl<String>(
                segments: const {'spent': 'Spent', 'monthly': 'Monthly'},
                selected: segment,
                onChanged: (v) => setState(() => segment = v),
              ),
            ),
            const SbChip('Non-Alcoholic Beer', variant: SbChipVariant.error),
            SbGradientButton(
              label: 'Sign in with Email',
              onPressed: () => taps++,
            ),
            SbSecondaryButton(label: 'Filter', onPressed: () {}),
            SbFab(label: 'Add', icon: Icons.add, onPressed: () {}),
            SbCircleIconButton(
              icon: Icons.settings,
              tooltip: 'Settings',
              onPressed: () {},
            ),
          ],
        ),
      ),
    );
    expect(find.bySemanticsLabel('Symply Budget'), findsOneWidget);
    expect(find.bySemanticsLabel('Savings'), findsOneWidget);
    expect(find.text('SPENT THIS MONTH'), findsOneWidget);
    expect(find.text(r'$2,000'), findsOneWidget);
    expect(find.bySemanticsLabel('Settings'), findsOneWidget);
    await tester.tap(find.text('Monthly'));
    await tester.pump();
    expect(segment, 'monthly');
    await tester.tap(find.text('Sign in with Email'));
    expect(taps, 1);
  });

  testWidgets('SbText roles and SbStat follow RN SavingsStatCell', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        const Column(
          children: [
            SbStat(label: 'Left', value: r'-$2,334', minor: -233400),
            SbStat(label: 'Budget', value: r'$2,000', minor: 200000),
            SbStat(
              label: 'Expected',
              value: r'+$1,472',
              minor: 147200,
              accentPositive: true,
            ),
          ],
        ),
      ),
    );
    final ctx = tester.element(find.text('Left'));
    final c = SbTheme.of(ctx);
    TextStyle style(String text) => tester.widget<Text>(find.text(text)).style!;
    // Small grey caption1 label, bold title3 value.
    expect(style('Left').fontSize, 12);
    expect(style('Left').color, c.textSecondary);
    expect(style(r'$2,000').fontSize, 20);
    expect(style(r'$2,000').fontWeight, FontWeight.w700);
    expect(style(r'$2,000').color, c.textPrimary);
    // Signed colours: AA-safe negative, accent positive on request.
    expect(style(r'-$2,334').color, c.errorText);
    expect(style(r'+$1,472').color, Theme.of(ctx).colorScheme.primary);
  });

  testWidgets('cards: CardTheme and SbCard surface carry the hairline edge', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        const SbCard(variant: SbCardVariant.surface, child: Text('surface')),
      ),
    );
    final ctx = tester.element(find.text('surface'));
    final c = SbTheme.of(ctx);
    final shape = Theme.of(ctx).cardTheme.shape! as RoundedRectangleBorder;
    expect(shape.borderRadius, BorderRadius.circular(16));
    expect(shape.side.color, c.borderColor);
    expect(shape.side.width, sbHairline);
    expect(Theme.of(ctx).cardTheme.color, c.backgroundSecondary);
    final box =
        tester
                .widget<DecoratedBox>(
                  find
                      .ancestor(
                        of: find.text('surface'),
                        matching: find.byType(DecoratedBox),
                      )
                      .first,
                )
                .decoration
            as BoxDecoration;
    expect(box.color, c.backgroundSecondary);
    expect(box.border, Border.all(color: c.borderColor, width: sbHairline));
    expect(box.boxShadow, c.shadowCard.boxShadows);
  });

  testWidgets('SbMonthHeader.year: RN unit=year arrows and the bare row', (
    tester,
  ) async {
    var year = 2026;
    await tester.pumpWidget(
      _app(
        StatefulBuilder(
          builder: (context, setState) => SbMonthHeader.year(
            label: '$year',
            pinned: false,
            onPrev: () => setState(() => year--),
            onNext: null,
          ),
        ),
      ),
    );
    expect(find.text('2026'), findsOneWidget);
    expect(find.byTooltip('Previous year'), findsOneWidget);
    expect(find.byTooltip('Next year'), findsOneWidget);
    final band = tester.widget<Container>(
      find
          .ancestor(of: find.text('2026'), matching: find.byType(Container))
          .first,
    );
    expect(band.color, isNull);
    await tester.tap(find.byTooltip('Previous year'));
    await tester.pump();
    expect(find.text('2025'), findsOneWidget);
    await tester.tap(find.byTooltip('Next year'));
    await tester.pump();
    expect(find.text('2025'), findsOneWidget);
  });
}
