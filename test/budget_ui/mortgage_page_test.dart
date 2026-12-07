import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:symply_budget_flutter/budget_ui/mortgage_page.dart';
import 'package:symply_budget_flutter/mortgage/mortgage.dart';
import 'package:symply_budget_flutter/ui_kit/format.dart';

/// Expected display for a dollar amount, matching MortgagePage._money (RN
/// money format: grouped symbol, 2 decimals).
String fmt(double value) =>
    formatMinor((roundCents(value) * 100).round(), 'CAD', decimals: 2);

Future<void> mount(
  WidgetTester tester, {
  Size size = const Size(1000, 1400),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(const MaterialApp(home: MortgagePage()));
  await tester.pumpAndSettle();
}

Future<void> enter(WidgetTester tester, String field, String value) async {
  final finder = find.byKey(ValueKey('mortgage-$field'));
  await tester.ensureVisible(finder);
  await tester.enterText(finder, value);
  await tester.pump();
}

Future<void> calculate(WidgetTester tester) async {
  final finder = find.text('Calculate');
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

String? result(WidgetTester tester, String id) =>
    tester.widget<Text>(find.byKey(ValueKey('mortgage-result-$id'))).data;

Future<void> frequency(WidgetTester tester, String value) async {
  final finder = find.byKey(const Key('mortgage-frequency'));
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
  await tester.tap(find.text(value).last);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'empty and invalid inputs show errors without fabricated results',
    (tester) async {
      await mount(tester);
      expect(find.byKey(const Key('mortgage-result-payment')), findsNothing);
      await calculate(tester);
      expect(
        find.text('Enter a CAD amount with at most 2 decimal places.'),
        findsOneWidget,
      );
      await enter(tester, 'principal', '-1');
      await enter(tester, 'rate', 'NaN');
      await enter(tester, 'amortization', '0');
      await enter(tester, 'term', '0');
      await calculate(tester);
      expect(
        find.textContaining('Enter a principal greater than 0'),
        findsOneWidget,
      );
      expect(
        find.text('Enter a finite interest rate of 0% or greater.'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Enter a positive duration'),
        findsNWidgets(2),
      );
      expect(find.byKey(const Key('mortgage-result-payment')), findsNothing);
      await enter(tester, 'principal', '500000.001');
      await enter(tester, 'rate', '-1');
      await enter(tester, 'amortization', '25');
      await enter(tester, 'term', '-1');
      await calculate(tester);
      expect(
        find.text('Enter a CAD amount with at most 2 decimal places.'),
        findsOneWidget,
      );
      expect(find.textContaining('Enter a positive duration'), findsOneWidget);
      expect(find.byKey(const Key('mortgage-result-payment')), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Canadian reference: 500000 at 5% semi-annual, 25 years, 5-year term',
    (tester) async {
      await mount(tester);
      await enter(tester, 'principal', '500,000.00');
      await calculate(tester);
      // Executable Ionic/RN reference vectors pinned by test/mortgage/fixtures.
      expect(result(tester, 'payment'), fmt(2908.02));
      expect(result(tester, 'balance'), fmt(442537.87));
      expect(result(tester, 'principal-paid'), fmt(57462.13));
      expect(
        result(tester, 'amortization-summary'),
        '300 payments · 25 years 0 months',
      );
      expect(find.textContaining('60 payments in this term.'), findsOneWidget);
      await enter(tester, 'rate', '4.5');
      expect(find.byKey(const Key('mortgage-result-payment')), findsNothing);
      await calculate(tester);
      final payment = roundCents(
        levelPayment(
          500000,
          periodicRate(.045, 12, Compounding.semiAnnual),
          300,
        ),
      );
      expect(result(tester, 'payment'), fmt(payment));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('zero interest amortizes principal and has no interest', (
    tester,
  ) async {
    await mount(tester);
    await enter(tester, 'principal', '120000');
    await enter(tester, 'rate', '0');
    await enter(tester, 'amortization', '10');
    await calculate(tester);
    expect(result(tester, 'payment'), fmt(1000.00));
    expect(result(tester, 'balance'), fmt(60000.00));
    expect(result(tester, 'principal-paid'), fmt(60000.00));
    expect(result(tester, 'term-interest'), fmt(0.00));
    expect(result(tester, 'lifetime-interest'), fmt(0.00));
    expect(
      result(tester, 'amortization-summary'),
      '120 payments · 10 years 0 months',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'accelerated frequency uses documented payment override and schedule',
    (tester) async {
      await mount(tester);
      await enter(tester, 'principal', '500000');
      await frequency(tester, 'Accelerated biweekly');
      await calculate(tester);
      expect(result(tester, 'payment'), fmt(1454.01));
      final rows = buildSchedule(
        principal: 500000,
        nominalAnnual: .05,
        frequency: PaymentFrequency.accelBiweekly,
        compounding: Compounding.semiAnnual,
        amortizationMonths: 300,
        paymentOverride: 1454.01,
      );
      expect(
        result(tester, 'balance'),
        fmt(rows[129].balance),
      );
      expect(find.textContaining('130 payments in this term.'), findsOneWidget);
      expect(rows.length, lessThan(650));
      await frequency(tester, 'Accelerated weekly');
      expect(find.byKey(const Key('mortgage-result-payment')), findsNothing);
      await calculate(tester);
      expect(result(tester, 'payment'), fmt(727.01));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('accepts previously capped principal, rates and durations', (
    tester,
  ) async {
    await mount(tester);
    await enter(tester, 'principal', '150000000');
    await enter(tester, 'rate', '0');
    await enter(tester, 'amortization', '60');
    await enter(tester, 'term', '75');
    await calculate(tester);
    expect(result(tester, 'balance'), fmt(0.00));
    expect(
      result(tester, 'amortization-summary'),
      '720 payments · 60 years 0 months',
    );
    await enter(tester, 'rate', '150.123456789');
    await enter(tester, 'amortization', '1');
    await enter(tester, 'term', '1');
    await calculate(tester);
    final expected = roundCents(
      levelPayment(
        150000000,
        periodicRate(1.50123456789, 12, Compounding.semiAnnual),
        12,
      ),
    );
    expect(result(tester, 'payment'), fmt(expected));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'fractional years and month entry preserve reference whole-month rounding',
    (tester) async {
      await mount(tester);
      await enter(tester, 'principal', '18000');
      await enter(tester, 'rate', '0');
      await enter(tester, 'amortization', '1.5');
      await enter(tester, 'term', '0.5');
      await calculate(tester);
      expect(result(tester, 'payment'), fmt(1000.00));
      expect(result(tester, 'balance'), fmt(12000.00));
      final unit = find.byKey(const Key('mortgage-duration-unit'));
      await tester.ensureVisible(unit);
      await tester.tap(unit);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Months').last);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextFormField>(
              find.byKey(const Key('mortgage-amortization')),
            )
            .controller!
            .text,
        '18',
      );
      expect(
        tester
            .widget<TextFormField>(find.byKey(const Key('mortgage-term')))
            .controller!
            .text,
        '6',
      );
      await enter(tester, 'term', '6.4');
      await calculate(tester);
      expect(result(tester, 'balance'), fmt(12000.00));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'exact-money bound and explicit schedule-resource bound are enforced',
    (tester) async {
      await mount(tester);
      await enter(tester, 'principal', '90071992547409.92');
      await calculate(tester);
      expect(
        find.textContaining('exact-money limit of CAD 90071992547409.91'),
        findsOneWidget,
      );
      await enter(tester, 'principal', '90071992547409.91');
      await enter(tester, 'rate', '0');
      await calculate(tester);
      expect(find.byKey(const Key('mortgage-result-payment')), findsOneWidget);
      await enter(tester, 'amortization', '10000');
      await calculate(tester);
      expect(
        find.textContaining('at most 100,000 scheduled payments'),
        findsOneWidget,
      );
      expect(find.byKey(const Key('mortgage-result-payment')), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'narrow safe-area form supports contract compounding and term at payoff',
    (tester) async {
      await mount(tester, size: const Size(390, 844));
      await enter(tester, 'principal', '12000');
      await enter(tester, 'rate', '12');
      await enter(tester, 'amortization', '1');
      await enter(tester, 'term', '1');
      final compounding = find.byKey(const Key('mortgage-compounding'));
      await tester.ensureVisible(compounding);
      await tester.tap(compounding);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Monthly (contract dependent)').last);
      await tester.pumpAndSettle();
      await calculate(tester);
      final expected = roundCents(
        levelPayment(12000, periodicRate(.12, 12, Compounding.monthly), 12),
      );
      expect(result(tester, 'payment'), fmt(expected));
      expect(result(tester, 'balance'), fmt(0.00));
      expect(result(tester, 'principal-paid'), fmt(12000.00));
      await tester.ensureVisible(
        find.byKey(const Key('mortgage-result-amortization-summary')),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
}
