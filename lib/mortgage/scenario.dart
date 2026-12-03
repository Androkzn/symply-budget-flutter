import 'dart:math' as math;

import 'amortization.dart';

/// All money is dollars and rates are decimals. Seed from a reconciled balance.
class ScenarioSeed {
  const ScenarioSeed({
    required this.currentBalance,
    required this.currentEquity,
    required this.currentPayment,
    required this.currentNominal,
    required this.frequency,
    required this.compounding,
    required this.remainingAmortizationMonths,
    required this.paymentsToMaturity,
  });
  final double currentBalance;
  final double currentEquity;
  final double currentPayment;
  final double currentNominal;
  final PaymentFrequency frequency;
  final Compounding compounding;
  final int remainingAmortizationMonths;
  final int paymentsToMaturity;
}

class RateScenario {
  const RateScenario({
    required this.nominal,
    required this.paymentDollars,
    required this.paymentDeltaDollars,
    required this.interestToMaturityDollars,
    required this.balanceAtMaturityDollars,
    required this.equityAtMaturityDollars,
    required this.totalInterestToPayoffDollars,
    required this.keepPaymentPayoffMonths,
  });
  final double nominal;
  final double paymentDollars;
  final double paymentDeltaDollars;
  final double interestToMaturityDollars;
  final double balanceAtMaturityDollars;
  final double equityAtMaturityDollars;
  final double totalInterestToPayoffDollars;
  final int? keepPaymentPayoffMonths;
}

/// Periodic hypothetical projection, matching both clients. Actual/365 and
/// future rate changes are not inferred for this constant-rate scenario.
RateScenario computeRateScenario(ScenarioSeed seed, double nominal) {
  final n = paymentsPerYear(seed.frequency);
  final i = periodicRate(nominal, n, seed.compounding);
  final amortPeriods = math.max(
    1,
    (seed.remainingAmortizationMonths / 12 * n).round(),
  );
  final payment = roundCents(
    reAmortizePayment(
      seed.currentBalance,
      nominal,
      amortPeriods,
      n,
      seed.compounding,
    ),
  );
  final maturity = interestOverPeriods(
    seed.currentBalance,
    i,
    payment,
    seed.paymentsToMaturity,
  );
  final payoff = interestOverPeriods(
    seed.currentBalance,
    i,
    payment,
    amortPeriods,
  );
  final keepPeriods = remainingPeriods(
    seed.currentBalance,
    i,
    seed.currentPayment,
  );
  return RateScenario(
    nominal: nominal,
    paymentDollars: payment,
    paymentDeltaDollars: roundCents(payment - seed.currentPayment),
    interestToMaturityDollars: roundCents(maturity.interest),
    balanceAtMaturityDollars: roundCents(maturity.endBalance),
    equityAtMaturityDollars: roundCents(
      seed.currentEquity + seed.currentBalance - maturity.endBalance,
    ),
    totalInterestToPayoffDollars: roundCents(payoff.interest),
    keepPaymentPayoffMonths: keepPeriods == null
        ? null
        : (keepPeriods / n * 12).round(),
  );
}

List<double> buildRateLadder(
  double currentNominal, {
  int spanBps = 300,
  int stepBps = 25,
}) {
  if (stepBps <= 0) {
    throw ArgumentError.value(stepBps, 'stepBps', 'Must be positive');
  }
  final center = (currentNominal * 10000 + 0.5).floor();
  final lo = math.max(50, center - spanBps);
  final hi = math.min(2500, center + spanBps);
  return [for (var bps = lo; bps <= hi; bps += stepBps) bps / 10000];
}
