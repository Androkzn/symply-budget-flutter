/// Pure port of the pinned Ionic and canonical RN mortgage engine.
///
/// Money is in dollars; nominal rates are decimals (0.05 means 5%). Carry
/// unrounded balances and rates internally, rounding only displayed money.
/// This preserves the reference formulas, including their final-row true-up.
library;

import 'dart:math' as math;

enum Compounding { semiAnnual, monthly }

enum RateType { fixed, variableArm, variableVrm }

enum PaymentFrequency {
  monthly(12),
  semiMonthly(24),
  biweekly(26),
  weekly(52),
  accelBiweekly(26),
  accelWeekly(52);

  const PaymentFrequency(this.paymentsPerYear);
  final int paymentsPerYear;
  bool get isAccelerated => this == accelBiweekly || this == accelWeekly;
}

int paymentsPerYear(PaymentFrequency frequency) => frequency.paymentsPerYear;
bool isAccelerated(PaymentFrequency frequency) => frequency.isAccelerated;

/// JavaScript Math.round compatibility, including negative half-cent ties.
/// Dart's round() rounds negative ties away from zero instead.
double roundCents(double amount) => (amount * 100 + 0.5).floor() / 100;

double periodicRate(double nominalAnnual, int n, Compounding compounding) =>
    compounding == Compounding.semiAnnual
    ? math.pow(1 + nominalAnnual / 2, 2 / n).toDouble() - 1
    : nominalAnnual / n;

double effectiveAnnualRate(
  double nominalAnnual,
  int n,
  Compounding compounding,
) =>
    math.pow(1 + periodicRate(nominalAnnual, n, compounding), n).toDouble() - 1;

double levelPayment(double principal, double i, num nPayments) {
  if (nPayments <= 0) return 0;
  if (i == 0) return principal / nPayments;
  return principal * i / (1 - math.pow(1 + i, -nPayments));
}

/// Unclamped closed form, as in the reference. May be negative after payoff.
double balanceAfter(double principal, double i, double pmt, num k) {
  if (k <= 0) return principal;
  if (i == 0) return principal - pmt * k;
  final growth = math.pow(1 + i, k).toDouble();
  return principal * growth - pmt * (growth - 1) / i;
}

/// Fractional periods remaining; null at/above the VRM interest-only trigger.
double? remainingPeriods(double principal, double i, double pmt) {
  if (i == 0) return pmt > 0 ? principal / pmt : null;
  final x = principal * i / pmt;
  if (x >= 1) return null;
  return -math.log(1 - x) / math.log(1 + i);
}

double totalInterest(double pmt, num nPayments, double principal) =>
    pmt * nPayments - principal;

class PeriodTotals {
  const PeriodTotals({
    required this.interest,
    required this.principal,
    required this.endBalance,
  });
  final double interest;
  final double principal;
  final double endBalance;
}

/// Reference forecast approximation. Uses count * payment even past payoff;
/// use schedule rows for a final-payment true-up, rather than this aggregate.
PeriodTotals interestOverPeriods(
  double startBalance,
  double i,
  double pmt,
  num count,
) {
  final n = math.max(0, count);
  final endBalance = math.max(0.0, balanceAfter(startBalance, i, pmt, n));
  final principal = math.max(0.0, startBalance - endBalance);
  return PeriodTotals(
    interest: math.max(0.0, pmt * n - principal),
    principal: principal,
    endBalance: endBalance,
  );
}

double interestShareOfPayment(double i, num nPayments, num k) =>
    i == 0 ? 0 : 1 - math.pow(1 + i, -(nPayments - k + 1)).toDouble();

int crossoverPayment(double i, int nPayments) {
  if (i == 0) return 1;
  final k = nPayments + 1 - math.log(2) / math.log(1 + i);
  return math.max(1, math.min(nPayments, k.ceil()));
}

/// Supply actual remaining periods at the NEW frequency, never original N-k.
double reAmortizePayment(
  double balance,
  double newNominalAnnual,
  num remainingPeriodsAtNewFreq,
  int n,
  Compounding compounding,
) => levelPayment(
  balance,
  periodicRate(newNominalAnnual, n, compounding),
  remainingPeriodsAtNewFreq,
);

/// Actual/365 simple interest, including odd first periods and leap years.
/// The caller supplies actual elapsed days; the denominator remains 365.
/// This primitive does not implement a dated variable-rate schedule.
double dailySimpleInterest(double balance, double annualRate, num days) =>
    balance * annualRate * days / 365;

/// Reference bisection in [0, 1] nominal annual rate, 200 iterations.
double solveNominalRate(
  double principal,
  double targetPayment,
  int n,
  num nPayments,
  Compounding compounding,
) {
  if (targetPayment <= principal / nPayments) return 0;
  var lo = 0.0;
  var hi = 1.0;
  for (var iter = 0; iter < 200; iter++) {
    final mid = (lo + hi) / 2;
    final pmt = levelPayment(
      principal,
      periodicRate(mid, n, compounding),
      nPayments,
    );
    if (pmt > targetPayment) {
      hi = mid;
    } else {
      lo = mid;
    }
  }
  return (lo + hi) / 2;
}

class ScheduleRow {
  const ScheduleRow({
    required this.index,
    required this.interest,
    required this.principal,
    required this.balance,
  });
  final int index;
  final double interest;
  final double principal;
  final double balance;
}

/// Exact reference schedule. Accelerated labels alone use the base frequency;
/// pass monthly payment / 2 (biweekly) or / 4 (weekly) as paymentOverride.
/// The last contractual row trues up ALL remaining principal, even for an
/// underpaying override. This is not an assurance that a VRM amortizes: check
/// remainingPeriods separately before presenting a payoff forecast.
List<ScheduleRow> buildSchedule({
  required double principal,
  required double nominalAnnual,
  required PaymentFrequency frequency,
  required Compounding compounding,
  required int amortizationMonths,
  double? paymentOverride,
}) {
  final n = paymentsPerYear(frequency);
  final i = periodicRate(nominalAnnual, n, compounding);
  final nPayments = (amortizationMonths / 12 * n).round();
  final pmt = roundCents(
    paymentOverride ?? levelPayment(principal, i, nPayments),
  );
  final rows = <ScheduleRow>[];
  var balance = principal;
  for (var k = 1; k <= nPayments; k++) {
    final interestRaw = balance * i;
    var principalPart = pmt - interestRaw;
    if (k == nPayments || principalPart >= balance) {
      principalPart = balance;
      rows.add(
        ScheduleRow(
          index: k,
          interest: roundCents(interestRaw),
          principal: roundCents(principalPart),
          balance: 0,
        ),
      );
      break;
    }
    balance -= principalPart;
    rows.add(
      ScheduleRow(
        index: k,
        interest: roundCents(interestRaw),
        principal: roundCents(principalPart),
        balance: roundCents(balance),
      ),
    );
  }
  return List.unmodifiable(rows);
}

class EquityBreakdown {
  const EquityBreakdown({
    required this.downPayment,
    required this.paydownEquity,
    required this.appreciationEquity,
    required this.totalEquity,
    required this.hasAppreciation,
  });
  final double downPayment;
  final double paydownEquity;
  final double appreciationEquity;
  final double totalEquity;
  final bool hasAppreciation;
}

/// Financed premiums do not count as paydown. Negative equity is preserved.
EquityBreakdown equityBreakdown({
  double? price,
  double? downPayment,
  required double originalPrincipal,
  double? currentValue,
  required double balance,
}) {
  final hasPurchase = price != null && downPayment != null;
  final down = hasPurchase ? downPayment : 0.0;
  final paydownBase = hasPurchase ? price - downPayment : originalPrincipal;
  final paydownEquity = paydownBase - balance;
  final hasAppreciation = hasPurchase && currentValue != null;
  final appreciation = hasAppreciation ? currentValue - price : 0.0;
  return EquityBreakdown(
    downPayment: down,
    paydownEquity: paydownEquity,
    appreciationEquity: appreciation,
    totalEquity: currentValue != null
        ? currentValue - balance
        : down + paydownEquity + appreciation,
    hasAppreciation: hasAppreciation,
  );
}
