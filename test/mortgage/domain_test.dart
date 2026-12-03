import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/mortgage/mortgage.dart';

void main() {
  test(
    'every frequency exposes the reference annual count and acceleration',
    () {
      expect(PaymentFrequency.values.map(paymentsPerYear), [
        12,
        24,
        26,
        52,
        26,
        52,
      ]);
      expect(PaymentFrequency.values.where(isAccelerated), [
        PaymentFrequency.accelBiweekly,
        PaymentFrequency.accelWeekly,
      ]);
    },
  );

  test(
    'all schedule rows preserve unrounded balances within display precision',
    () {
      for (final frequency in PaymentFrequency.values) {
        final rows = buildSchedule(
          principal: 500000,
          nominalAnnual: .05,
          frequency: frequency,
          compounding: Compounding.semiAnnual,
          amortizationMonths: 300,
        );
        final i = periodicRate(
          .05,
          paymentsPerYear(frequency),
          Compounding.semiAnnual,
        );
        final pmt = roundCents(
          levelPayment(500000, i, 25 * paymentsPerYear(frequency)),
        );
        var previous = 500000.0;
        for (final row in rows) {
          expect(row.index, inInclusiveRange(1, rows.length));
          expect(
            (previous - row.balance - row.principal).abs(),
            lessThan(.010001),
          );
          if (row != rows.last) {
            expect(row.interest + row.principal, closeTo(pmt, .000001));
          }
          previous = row.balance;
        }
        expect(rows.last.balance, 0);
      }
    },
  );

  test('schedule true-up is preserved independently of trigger detection', () {
    final rows = buildSchedule(
      principal: 100000,
      nominalAnnual: .12,
      frequency: PaymentFrequency.monthly,
      compounding: Compounding.monthly,
      amortizationMonths: 12,
      paymentOverride: 999,
    );
    expect(remainingPeriods(100000, .01, 999), isNull);
    expect(rows.first.principal, -1);
    expect(rows.first.balance, 100001);
    expect(rows.last.balance, 0);
    expect(rows.last.principal, greaterThan(100000));
  });

  test('zero rate, zero count, overshoot and early payoff match reference', () {
    expect(levelPayment(120000, 0, 0), 0);
    expect(balanceAfter(120000, 0, 1000, 0), 120000);
    expect(balanceAfter(1000, 0, 1200, 1), -200);
    expect(remainingPeriods(120000, 0, 0), isNull);
    final empty = interestOverPeriods(1000, 0, 100, -1);
    expect(empty.endBalance, 1000);
    expect(empty.interest, 0);
    final rows = buildSchedule(
      principal: 1000,
      nominalAnnual: 0,
      frequency: PaymentFrequency.monthly,
      compounding: Compounding.semiAnnual,
      amortizationMonths: 12,
      paymentOverride: 1200,
    );
    expect(rows.length, 1);
    expect(rows.single.principal, 1000);
    expect(rows.single.balance, 0);
  });

  test(
    'statement actuals include zero, exclude future facts and keep source date',
    () {
      final actual = sumStatementActuals(const [
        StatementFact(statementDate: '2025-01-01', interestPaidCents: 153112),
        StatementFact(statementDate: '2025-02-01', interestPaidCents: 0),
        StatementFact(statementDate: '2025-03-01'),
        StatementFact(statementDate: '2025-04-01', interestPaidCents: 999999),
      ], '2025-03-01');
      expect(actual.interest, 1531.12);
      expect(actual.statementsWithInterest, 2);
      expect(actual.throughDate, '2025-03-01');
      final empty = sumStatementActuals([], '2025-01-01');
      expect(empty.interest, 0);
      expect(empty.throughDate, isNull);
    },
  );

  test('date projection ignores time suffix and is timezone independent', () {
    expect(paymentsBetween('2024-01-01', '2025-01-01', 12), 12);
    expect(paymentsBetween('2025-01-01T23:00:00-08:00', '2025-01-01', 12), 0);
    expect(paymentsBetween('2025-02-01', '2025-01-01', 26), 0);
    expect(paymentsBetween('2025-01-01', '2025-01-15', 26), 0);
    expect(paymentsBetween('2025-01-01', '2025-01-16', 26), 1);
  });

  test('reconciliation clamps overpayment and absorbs lumps at anchor', () {
    final result = reconcileCurrentBalance(
      originalPrincipal: 1000,
      i: 0,
      payment: 100,
      termStartDate: '2025-01-01',
      paymentsPerYearN: 12,
      statements: const [
        StatementAnchor(statementDate: '2025-02-01', closingBalance: 900),
      ],
      lumpEvents: const [
        LumpEvent(eventDate: '2025-02-01', amount: 200),
        LumpEvent(eventDate: '2025-02-02', amount: 1000),
      ],
      asOf: '2025-02-02',
    );
    expect(result.currentBalance, 0);
    expect(result.balanceAsOf, '2025-02-01');
    // Preserves reference status even after a later lump within zero periods.
    expect(result.status, BalanceStatus.confirmed);
    expect(walkReconciled(1000, const [LumpStep(1200)]), 0);
  });

  test('interest shares, crossover and lifetime totals follow reference', () {
    final i = periodicRate(.05, 12, Compounding.semiAnnual);
    expect(interestShareOfPayment(0, 300, 1), 0);
    expect(crossoverPayment(0, 300), 1);
    expect(
      interestShareOfPayment(i, 300, 1),
      greaterThan(interestShareOfPayment(i, 300, 60)),
    );
    final crossover = crossoverPayment(i, 300);
    expect(interestShareOfPayment(i, 300, crossover), lessThan(.5));
    expect(
      roundCents(totalInterest(levelPayment(500000, i, 300), 300, 500000)),
      372407.48,
    );
  });

  test('ladder refuses a nonprogressing step', () {
    expect(() => buildRateLadder(.05, stepBps: 0), throwsArgumentError);
    expect(() => buildRateLadder(.05, stepBps: -25), throwsArgumentError);
  });
}
