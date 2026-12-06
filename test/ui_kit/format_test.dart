import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/domain/money.dart';
import 'package:symply_budget_flutter/ui_kit/format.dart';

// Expected strings are RN src/utils/money.ts formatMoney outputs
// (toLocaleString in the currency locale) and RN toLocaleDateString shapes.
void main() {
  test('money: display currency uses its local symbol, 0 decimals', () {
    expect(formatMoney(const Money(200000)), r'$2,000');
    expect(formatMoney(const Money(-233400)), r'-$2,334');
    expect(formatMoney(const Money(0)), r'$0');
    expect(formatMoney(const Money(1234)), r'$12');
    expect(formatMoney(const Money(8650)), r'$87');
    expect(formatMoney(const Money(-8650)), r'-$87');
  });

  test('money: decimals: 2 and the currency cap', () {
    expect(formatMoney(const Money(1234), decimals: 2), r'$12.34');
    expect(
      formatMoney(const Money(1200000005), decimals: 2),
      r'$12,000,000.05',
    );
    expect(
      formatMoney(const Money(1234, currency: 'JPY'), decimals: 2),
      '¥1,234',
    );
  });

  test('money: other currencies against the display currency', () {
    expect(
      formatMoney(const Money(500, currency: 'USD'), displayCurrency: 'CAD'),
      r'US$5',
    );
    expect(
      formatMoney(const Money(500, currency: 'CAD'), displayCurrency: 'USD'),
      r'CA$5',
    );
    expect(
      formatMoney(const Money(500, currency: 'EUR'), displayCurrency: 'CAD'),
      '€5',
    );
    expect(
      formatMoney(const Money(123456789, currency: 'CHF'), decimals: 2),
      'CHF1’234’567.89',
    );
  });

  test('money: abbreviate', () {
    expect(formatMoney(const Money(1250000), abbreviate: true), r'$13k');
    expect(formatMoney(const Money(150000), abbreviate: true), r'$1.5k');
    expect(formatMoney(const Money(99900), abbreviate: true), r'$999');
  });

  test('dates', () {
    expect(formatMonthDay(DateTime(2026, 11, 30)), 'Nov 30');
    expect(formatMonthDayYear(DateTime(2026, 11, 30)), 'Nov 30, 2026');
    expect(formatMonthYear(2026, 12), 'December 2026');
    expect(formatIsoMonthDay('2026-12-01'), 'Dec 1');
    expect(formatIsoMonthDay('not a date'), 'not a date');
  });

  test(r'money: RN budgetFormat summaries ("$6,236", sign first)', () {
    expect(formatMinor(623550, 'CAD', displayCurrency: 'CAD'), r'$6,236');
    expect(formatMinor(-233449, 'CAD', displayCurrency: 'CAD'), r'-$2,334');
    expect(formatMinor(-233450, 'CAD', displayCurrency: 'CAD'), r'-$2,335');
    expect(formatMinor(0, 'CAD', displayCurrency: 'CAD'), r'$0');
    expect(formatIsoMonthDay('2026-11-30'), 'Nov 30');
    expect(formatIsoMonthDay('2026-11-01', withYear: true), 'Nov 1, 2026');
  });
}
