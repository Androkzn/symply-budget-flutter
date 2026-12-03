import 'dart:math' as math;

import 'amortization.dart';

DateTime _date(String iso) =>
    DateTime.parse('${iso.substring(0, 10)}T00:00:00Z');

/// Reference approximation using whole Actual/365 payment counts. This does
/// not generate calendar payment dates, including semi-monthly due dates.
int paymentsBetween(String fromIso, String toIso, int n) {
  final days = _date(toIso).difference(_date(fromIso)).inDays;
  return days <= 0 ? 0 : (days / 365 * n).floor();
}

sealed class ReconStep {
  const ReconStep();
}

class PaymentStep extends ReconStep {
  const PaymentStep({
    required this.i,
    required this.payment,
    required this.count,
  });
  final double i;
  final double payment;
  final int count;
}

class LumpStep extends ReconStep {
  const LumpStep(this.amount);
  final double amount;
}

class AnchorStep extends ReconStep {
  const AnchorStep(this.balance);
  final double balance;
}

/// Apply ordered periodic-rate segments, prepayments and hard statement snaps.
/// Rate changes must be supplied as separate PaymentSteps by the caller.
double walkReconciled(double startBalance, List<ReconStep> steps) {
  var balance = startBalance;
  for (final step in steps) {
    switch (step) {
      case PaymentStep():
        balance = balanceAfter(balance, step.i, step.payment, step.count);
      case LumpStep():
        balance -= step.amount;
      case AnchorStep():
        balance = step.balance;
    }
  }
  return math.max(0.0, balance);
}

class StatementAnchor {
  const StatementAnchor({
    required this.statementDate,
    required this.closingBalance,
  });
  final String statementDate;
  final double closingBalance;
}

class LumpEvent {
  const LumpEvent({required this.eventDate, required this.amount});
  final String eventDate;
  final double amount;
}

class StatementFact {
  const StatementFact({required this.statementDate, this.interestPaidCents});
  final String statementDate;
  final int? interestPaidCents;
}

/// Last input wins on equal dates, matching the stable reference sort.
StatementAnchor? pickAnchor(List<StatementAnchor> statements, String asOf) {
  final cutoff = _date(asOf);
  StatementAnchor? latest;
  for (final statement in statements) {
    final date = _date(statement.statementDate);
    if (!date.isAfter(cutoff) &&
        (latest == null || !date.isBefore(_date(latest.statementDate)))) {
      latest = statement;
    }
  }
  return latest;
}

enum BalanceStatus { confirmed, estimated }

class ReconcileResult {
  const ReconcileResult({
    required this.currentBalance,
    required this.status,
    required this.balanceAsOf,
    required this.hasAnchor,
    required this.paymentsSinceAnchor,
  });
  final double currentBalance;
  final BalanceStatus status;
  final String balanceAsOf;
  final bool hasAnchor;
  final int paymentsSinceAnchor;
}

/// Exact client reconciliation: project from the latest anchor, then subtract
/// eligible lump sums without accruing their intervening interest savings.
/// Prefer walkReconciled for caller-ordered event segments. The reference marks
/// an anchored balance confirmed whenever zero whole payments have elapsed,
/// including when a later lump sum changes it; that status is preserved here.
ReconcileResult reconcileCurrentBalance({
  required double originalPrincipal,
  required double i,
  required double payment,
  required String termStartDate,
  List<StatementAnchor> statements = const [],
  List<LumpEvent> lumpEvents = const [],
  required int paymentsPerYearN,
  required String asOf,
}) {
  final anchor = pickAnchor(statements, asOf);
  final baseDate = anchor?.statementDate ?? termStartDate;
  final baseBalance = anchor?.closingBalance ?? originalPrincipal;
  final payments = paymentsBetween(baseDate, asOf, paymentsPerYearN);
  var balance = balanceAfter(baseBalance, i, payment, payments);
  for (final event in lumpEvents) {
    final date = _date(event.eventDate);
    if (date.isAfter(_date(baseDate)) && !date.isAfter(_date(asOf))) {
      balance -= event.amount;
    }
  }
  return ReconcileResult(
    currentBalance: math.max(0.0, balance),
    status: anchor != null && payments == 0
        ? BalanceStatus.confirmed
        : BalanceStatus.estimated,
    balanceAsOf: baseDate.substring(0, 10),
    hasAnchor: anchor != null,
    paymentsSinceAnchor: payments,
  );
}

class StatementActuals {
  const StatementActuals({
    required this.interest,
    required this.statementsWithInterest,
    required this.throughDate,
  });
  final double interest;
  final int statementsWithInterest;
  final String? throughDate;
}

/// Statement interest actuals win over theory. Null is absent; zero is actual.
StatementActuals sumStatementActuals(List<StatementFact> facts, String asOf) {
  var interest = 0.0;
  var count = 0;
  String? throughDate;
  for (final fact in facts) {
    if (_date(fact.statementDate).isAfter(_date(asOf))) continue;
    if (fact.interestPaidCents != null) {
      interest += fact.interestPaidCents! / 100;
      count++;
    }
    if (throughDate == null || fact.statementDate.compareTo(throughDate) > 0) {
      throughDate = fact.statementDate;
    }
  }
  return StatementActuals(
    interest: interest,
    statementsWithInterest: count,
    throughDate: throughDate,
  );
}
