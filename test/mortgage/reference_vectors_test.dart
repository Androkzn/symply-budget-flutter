import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/mortgage/mortgage.dart';

double d(dynamic value) => (value as num).toDouble();
int integer(dynamic value) => (value as num).toInt();
Compounding comp(dynamic value) =>
    value == 'semi_annual' ? Compounding.semiAnnual : Compounding.monthly;
PaymentFrequency freq(dynamic value) => switch (value) {
  'monthly' => PaymentFrequency.monthly,
  'semi_monthly' => PaymentFrequency.semiMonthly,
  'biweekly' => PaymentFrequency.biweekly,
  'weekly' => PaymentFrequency.weekly,
  'accel_biweekly' => PaymentFrequency.accelBiweekly,
  'accel_weekly' => PaymentFrequency.accelWeekly,
  _ => throw ArgumentError.value(value),
};

Map<String, dynamic> rowMap(ScheduleRow row) => {
  'index': row.index,
  'interest': row.interest,
  'principal': row.principal,
  'balance': row.balance,
};

Object? execute(String operation, List<dynamic> a) {
  switch (operation) {
    case 'periodicRate':
      return periodicRate(d(a[0]), integer(a[1]), comp(a[2]));
    case 'levelPayment':
      return levelPayment(d(a[0]), d(a[1]), d(a[2]));
    case 'balanceAfter':
      return balanceAfter(d(a[0]), d(a[1]), d(a[2]), d(a[3]));
    case 'remainingPeriods':
      return remainingPeriods(d(a[0]), d(a[1]), d(a[2]));
    case 'dailySimpleInterest':
      return dailySimpleInterest(d(a[0]), d(a[1]), d(a[2]));
    case 'reAmortizePayment':
      return reAmortizePayment(
        d(a[0]),
        d(a[1]),
        d(a[2]),
        integer(a[3]),
        comp(a[4]),
      );
    case 'solveNominalRate':
      return solveNominalRate(
        d(a[0]),
        d(a[1]),
        integer(a[2]),
        d(a[3]),
        comp(a[4]),
      );
    case 'effectiveAnnualRate':
      return effectiveAnnualRate(d(a[0]), integer(a[1]), comp(a[2]));
    case 'roundCents':
      return roundCents(d(a[0]));
    case 'scheduleSnapshot':
      final p = a[0] as Map<String, dynamic>;
      final rows = buildSchedule(
        principal: d(p['principal']),
        nominalAnnual: d(p['nominalAnnual']),
        frequency: freq(p['frequency']),
        compounding: comp(p['compounding']),
        amortizationMonths: integer(p['amortizationMonths']),
        paymentOverride: p['paymentOverride'] == null
            ? null
            : d(p['paymentOverride']),
      );
      return {
        'length': rows.length,
        'rows': [rowMap(rows.first), rowMap(rows[59]), rowMap(rows.last)],
      };
    case 'computeRateScenario':
      final p = a[0] as Map<String, dynamic>;
      final result = computeRateScenario(
        ScenarioSeed(
          currentBalance: d(p['currentBalance']),
          currentEquity: d(p['currentEquity']),
          currentPayment: d(p['currentPayment']),
          currentNominal: d(p['currentNominal']),
          frequency: freq(p['frequency']),
          compounding: comp(p['compounding']),
          remainingAmortizationMonths: integer(
            p['remainingAmortizationMonths'],
          ),
          paymentsToMaturity: integer(p['paymentsToMaturity']),
        ),
        d(a[1]),
      );
      return {
        'nominal': result.nominal,
        'paymentDollars': result.paymentDollars,
        'paymentDeltaDollars': result.paymentDeltaDollars,
        'interestToMaturityDollars': result.interestToMaturityDollars,
        'balanceAtMaturityDollars': result.balanceAtMaturityDollars,
        'equityAtMaturityDollars': result.equityAtMaturityDollars,
        'totalInterestToPayoffDollars': result.totalInterestToPayoffDollars,
        'keepPaymentPayoffMonths': result.keepPaymentPayoffMonths,
      };
    case 'buildRateLadder':
      return buildRateLadder(
        d(a[0]),
        spanBps: integer(a[1]),
        stepBps: integer(a[2]),
      );
    case 'walkReconciled':
      return walkReconciled(d(a[0]), [
        for (final s in a[1] as List<dynamic>)
          switch (s['kind']) {
            'payments' => PaymentStep(
              i: d(s['i']),
              payment: d(s['payment']),
              count: integer(s['count']),
            ),
            'lump' => LumpStep(d(s['amount'])),
            'anchor' => AnchorStep(d(s['balance'])),
            _ => throw ArgumentError.value(s),
          },
      ]);
    case 'reconcileCurrentBalance':
      final p = a[0] as Map<String, dynamic>;
      final result = reconcileCurrentBalance(
        originalPrincipal: d(p['originalPrincipal']),
        i: d(p['i']),
        payment: d(p['payment']),
        termStartDate: p['termStartDate'] as String,
        statements: [
          for (final s in p['statements'] as List<dynamic>)
            StatementAnchor(
              statementDate: s['statementDate'] as String,
              closingBalance: d(s['closingBalance']),
            ),
        ],
        lumpEvents: [
          for (final e in p['lumpEvents'] as List<dynamic>)
            LumpEvent(
              eventDate: e['eventDate'] as String,
              amount: d(e['amount']),
            ),
        ],
        paymentsPerYearN: integer(p['paymentsPerYearN']),
        asOf: p['asOf'] as String,
      );
      return {
        'currentBalance': result.currentBalance,
        'status': result.status.name,
        'balanceAsOf': result.balanceAsOf,
        'hasAnchor': result.hasAnchor,
        'paymentsSinceAnchor': result.paymentsSinceAnchor,
      };
    case 'equityBreakdown':
      final p = a[0] as Map<String, dynamic>;
      final result = equityBreakdown(
        price: p['price'] == null ? null : d(p['price']),
        downPayment: p['downPayment'] == null ? null : d(p['downPayment']),
        originalPrincipal: d(p['originalPrincipal']),
        currentValue: p['currentValue'] == null ? null : d(p['currentValue']),
        balance: d(p['balance']),
      );
      return {
        'downPayment': result.downPayment,
        'paydownEquity': result.paydownEquity,
        'appreciationEquity': result.appreciationEquity,
        'totalEquity': result.totalEquity,
        'hasAppreciation': result.hasAppreciation,
      };
    default:
      throw UnsupportedError(operation);
  }
}

void compare(Object? actual, dynamic expected, String location) {
  if (expected is num) {
    // Far below a cent for balances and displayed cents; also tight enough
    // to distinguish Canadian conversion from nominal / payments-per-year.
    expect(actual, closeTo(expected, 1e-7), reason: location);
  } else if (expected is Map) {
    expect(actual, isA<Map>(), reason: location);
    final map = actual as Map;
    expect(map.keys.toSet(), expected.keys.toSet(), reason: location);
    for (final key in expected.keys) {
      compare(map[key], expected[key], '$location.$key');
    }
  } else if (expected is List) {
    expect(actual, isA<List>(), reason: location);
    final list = actual as List;
    expect(list.length, expected.length, reason: location);
    for (var i = 0; i < expected.length; i++) {
      compare(list[i], expected[i], '$location[$i]');
    }
  } else {
    expect(actual, expected, reason: location);
  }
}

void main() {
  final fixture = jsonDecode(
    File('test/mortgage/fixtures/reference_vectors.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  group('AC-MORT-01 verified Ionic + RN vectors', () {
    for (final vector in fixture['vectors'] as List<dynamic>) {
      final v = vector as Map<String, dynamic>;
      test(v['id'] as String, () {
        compare(
          execute(v['operation'] as String, v['args'] as List<dynamic>),
          v['expected'],
          v['id'] as String,
        );
      });
    }
  });
}
