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
}
