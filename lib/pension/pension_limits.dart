import '../savings/savings_model.dart' show roundDiv;

/// CRA contribution-room maths for pension / registered accounts
/// (SB-PENSION-1). Port of RN `e112797`
/// `src/features/budget/local/savings/savingsLimits.ts`. All amounts are
/// integer minor units (SB-BUD-1). The one rounding rule is [roundDiv]
/// (JavaScript `Math.round` evaluated exactly on integers), replacing RN's
/// floating `Math.round(0.18 * x)` and `Math.round(a / b * 100)`.

typedef YearLimits = ({
  int tfsa,
  int rrspMax,
  int mpLimit,
  int fhsaAnnual,
  int fhsaLifetime,
});

/// savingsLimits.ts:6-12 (CAD cents).
const Map<int, YearLimits> savingsLimits = {
  2025: (
    tfsa: 700000,
    rrspMax: 3249000,
    mpLimit: 3381000,
    fhsaAnnual: 800000,
    fhsaLifetime: 4000000,
  ),
  2026: (
    tfsa: 700000,
    rrspMax: 3381000,
    mpLimit: 3520500,
    fhsaAnnual: 800000,
    fhsaLifetime: 4000000,
  ),
};

/// savingsLimits.ts:14-15.
const rrspOverContributionBuffer = 200000;
const roomOverContribution = 'ROOM_OVER_CONTRIBUTION';

class LimitsNotConfigured implements Exception {
  const LimitsNotConfigured(this.year);
  final int year;
  @override
  String toString() =>
      'Savings limits not configured for $year — verify at canada.ca and add '
      'to SAVINGS_LIMITS';
}

/// savingsLimits.ts:63-69.
YearLimits requireLimitsForYear(int year) =>
    savingsLimits[year] ?? (throw LimitsNotConfigured(year));

class RoomInputs {
  const RoomInputs({
    required this.year,
    this.startingRoom,
    this.annualLimitOverride,
    this.priorEarnedIncome,
    this.pensionAdjustment,
    this.usedThisYear = 0,
    this.usedRegular = 0,
    this.usedManual = 0,
    this.usedSelf = 0,
    this.usedEmployer = 0,
    this.priorYearWithdrawals = 0,
    this.contributionsSinceAsOf = 0,
    this.roomAsOfDate,
    this.totalLifetimeContributions = 0,
    this.annualGoal,
  });
  final int year;
  final int? startingRoom,
      annualLimitOverride,
      priorEarnedIncome,
      pensionAdjustment,
      annualGoal;
  final int usedThisYear, usedRegular, usedManual, usedSelf, usedEmployer;
  final int priorYearWithdrawals, contributionsSinceAsOf;
  final int totalLifetimeContributions;
  final String? roomAsOfDate;
}

/// savingsLimits.ts:33-44.
class RoomResult {
  const RoomResult({
    required this.roomRemaining,
    required this.annualLimit,
    required this.used,
    required this.usedRegular,
    required this.usedManual,
    required this.usedSelf,
    required this.usedEmployer,
    required this.warnings,
    required this.goal,
    required this.goalContributed,
    required this.goalRemaining,
    required this.goalPct,
  });
  final int roomRemaining, annualLimit, used;
  final int usedRegular, usedManual, usedSelf, usedEmployer;
  final List<String> warnings;
  final int? goal;
  final int goalContributed, goalRemaining, goalPct;
}

RoomResult _result(
  RoomInputs i, {
  required int roomRemaining,
  required int annualLimit,
  required bool over,
}) {
  final used = i.usedThisYear;
  // goalProgress, savingsLimits.ts:46-61.
  final goal = i.annualGoal;
  final hasGoal = goal != null && goal > 0;
  final pct = hasGoal ? roundDiv(used * 100, goal) : 0;
  return RoomResult(
    roomRemaining: roomRemaining,
    annualLimit: annualLimit,
    used: used,
    usedRegular: i.usedRegular,
    usedManual: i.usedManual,
    usedSelf: i.usedSelf,
    usedEmployer: i.usedEmployer,
    warnings: List.unmodifiable([if (over) roomOverContribution]),
    goal: goal,
    goalContributed: used,
    goalRemaining: hasGoal ? (goal - used < 0 ? 0 : goal - used) : 0,
    goalPct: pct > 100 ? 100 : pct,
  );
}

/// savingsLimits.ts:71-93.
RoomResult tfsaRoom(RoomInputs i) {
  final l = requireLimitsForYear(i.year);
  final annualLimit = i.annualLimitOverride ?? l.tfsa;
  final room =
      (i.startingRoom ?? annualLimit) + i.priorYearWithdrawals - i.usedThisYear;
  return _result(
    i,
    roomRemaining: room,
    annualLimit: annualLimit,
    over: room < 0,
  );
}

/// savingsLimits.ts:95-125. 18 % of prior earned income is `roundDiv(18x, 100)`.
RoomResult rrspRoom(RoomInputs i) {
  final l = requireLimitsForYear(i.year);
  final annualLimit = i.annualLimitOverride ?? l.rrspMax;
  final int room;
  if (i.startingRoom != null) {
    final reduction = i.roomAsOfDate != null
        ? i.contributionsSinceAsOf
        : i.usedThisYear;
    room = i.startingRoom! - reduction;
  } else {
    final eighteen = roundDiv(18 * (i.priorEarnedIncome ?? 0), 100);
    room =
        (eighteen < l.rrspMax ? eighteen : l.rrspMax) -
        (i.pensionAdjustment ?? 0) -
        i.usedThisYear;
  }
  return _result(
    i,
    roomRemaining: room,
    annualLimit: annualLimit,
    over: room < -rrspOverContributionBuffer,
  );
}

/// savingsLimits.ts:127-149.
RoomResult fhsaRoom(RoomInputs i) {
  final l = requireLimitsForYear(i.year);
  return _result(
    i,
    roomRemaining: l.fhsaLifetime - i.totalLifetimeContributions,
    annualLimit: i.annualLimitOverride ?? l.fhsaAnnual,
    over: i.totalLifetimeContributions > l.fhsaLifetime,
  );
}

/// savingsLimits.ts:151-169 (DPSP / RPP).
RoomResult dcPensionRoom(RoomInputs i) {
  final l = requireLimitsForYear(i.year);
  final annualLimit = i.annualLimitOverride ?? l.mpLimit;
  return _result(
    i,
    roomRemaining: annualLimit - i.usedThisYear,
    annualLimit: annualLimit,
    over: i.usedThisYear > annualLimit,
  );
}

/// savingsLimits.ts:171-175.
int pensionAdjustmentFromDc(int year, int dcContributions) {
  final l = savingsLimits[year];
  if (l == null) return dcContributions;
  return dcContributions < l.mpLimit ? dcContributions : l.mpLimit;
}
