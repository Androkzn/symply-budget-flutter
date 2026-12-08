import '../domain/budget.dart';
import '../savings/savings_model.dart'
    show freshSeededUuid, monthKey, roundDiv, seededUuid;
import 'pension_limits.dart';

/// Read models and projections for pension / registered accounts
/// (SB-PENSION-1). Behaviour reference: RN `e112797`
/// `src/features/budget/local/savings/localRegisteredProjector.ts` and
/// `localRegisteredApi.ts`. Amounts are integer minor units (SB-BUD-1).
///
/// Ownership: an account belongs to a household member (`memberId`, null for
/// the household); every transaction belongs to an account, so a contribution
/// belongs to its account's member. Member totals are sums of account totals.
///
/// Balance: RN stores `balance_cents` and adjusts it on each write. Here the
/// balance is DERIVED — `balanceBase` plus every live transaction's signed
/// amount (contribution +, withdrawal −) — so concurrent contributions on two
/// devices both count after a merge. RN's "set balance" and "recompute"
/// writes are expressed through `balanceBase` (see pension_actions.dart).

int _minor(Object? money) => Money.fromJson(money).minor;
int? _minorOrNull(Object? money) => money == null ? null : _minor(money);

const registeredTypeLabels = {
  'tfsa': 'TFSA',
  'rrsp': 'RRSP',
  'fhsa': 'FHSA',
  'dpsp': 'DPSP',
  'rpp': 'Pension',
};

bool isDcPension(String type) => type == 'dpsp' || type == 'rpp';

class PensionAccount {
  PensionAccount._(this.entity);
  final BudgetEntity entity;
  Map<String, Object?> get _f => entity.fields;
  String get id => entity.id;
  String? get memberId => _f['memberId'] as String?;
  String get accountType => _f['accountType'] as String;
  String? get institution => _f['institution'] as String?;
  bool get isEmployerPlan => _f['isEmployerPlan'] == true;
  String? get employerName => _f['employerName'] as String?;
  int get balanceBase => _minor(_f['balanceBase']);
  int? get startingRoom => _minorOrNull(_f['startingRoom']);
  int? get annualLimitOverride => _minorOrNull(_f['annualLimitOverride']);
  int? get regularContribution => _minorOrNull(_f['regularContribution']);
  int? get annualGoal => _minorOrNull(_f['annualGoal']);
  int? get annualGoalPct => _f['annualGoalPct'] as int?;
  bool get isRoomOnly => _f['isRoomOnly'] == true;
  int? get employerMatch => _minorOrNull(_f['employerMatch']);
  String? get recurringStartMonth => _f['recurringStartMonth'] as String?;
  String? get roomAsOfDate => _f['roomAsOfDate'] as String?;
  int? get priorEarnedIncome => _minorOrNull(_f['priorEarnedIncome']);
  int? get pensionAdjustment => _minorOrNull(_f['pensionAdjustment']);
  int get createdAt => entity.createdAt;
  String get label => registeredTypeLabels[accountType] ?? accountType;
}

class PensionTransaction {
  PensionTransaction._(this.entity, this.fields, this.id);
  PensionTransaction._entity(BudgetEntity e) : this._(e, e.fields, e.id);

  /// A recurring leg not yet written (materialized on read, RN
  /// localRegisteredProjector.ts:285).
  PensionTransaction.virtual(Map<String, Object?> fields, String id)
    : this._(null, Map.unmodifiable(fields), id);
  final BudgetEntity? entity;
  final Map<String, Object?> fields;
  final String id;
  String get accountId => fields['accountId'] as String;
  bool get isContribution => fields['type'] == 'contribution';
  String get type => fields['type'] as String;
  String get kind => fields['kind'] as String;
  String get contributor => fields['contributor'] as String;
  int get amount => _minor(fields['amount']);
  String get date => fields['date'] as String;
  int? get taxYear => fields['taxYear'] as int?;
  String? get period => fields['period'] as String?;
  String get source => fields['source'] as String;
  String? get importBatchId => fields['importBatchId'] as String?;
  String? get notes => fields['notes'] as String?;
  bool get isVirtual => entity == null;

  /// localRegisteredProjector.ts:27-29.
  int get year => taxYear ?? int.parse(date.substring(0, 4));
  int get signed => isContribution ? amount : -amount;
}

/// Deterministic id for a monthly regular leg. RN names materialized legs
/// `reg_tx_<account>_<contributor>:<period>` (localRegisteredProjector.ts:239);
/// backfill and "apply regular" use the same key here so every device writes
/// the same entity for one account, contributor and month.
///
/// With [view], a tombstoned id is skipped ([freshSeededUuid]): tombstones are
/// absorbing, and RN writes backfilled/applied legs under fresh ids
/// (localRegisteredApi.ts:673, :842).
String regularLegId(
  String accountId,
  String contributor,
  String period, {
  BudgetView? view,
}) {
  final seed = 'pension-regular|$accountId|$contributor|$period';
  return view == null
      ? seededUuid(seed)
      : freshSeededUuid(view, EntityKind.pensionTransaction, seed);
}

/// Deterministic id for a member's room-only line (RN uses a random id,
/// localRegisteredApi.ts:459; seeded here so two devices converge on one).
/// A cleared line's tombstone is absorbing, so a re-created line skips
/// tombstoned ids ([freshSeededUuid]), as RN's random id does.
String memberLineId(BudgetView view, String? memberId, String accountType) =>
    freshSeededUuid(
      view,
      EntityKind.pensionAccount,
      'pension-line|${memberId ?? ''}|$accountType',
    );

class PensionLedger {
  PensionLedger._(
    this.view,
    this.accounts,
    this.transactions,
    this.currentMonth,
  );

  factory PensionLedger.from(BudgetView view, {required String currentMonth}) {
    int byCreated(BudgetEntity a, BudgetEntity b) {
      final t = a.createdAt.compareTo(b.createdAt);
      return t != 0 ? t : a.id.compareTo(b.id);
    }

    final accounts = [
      for (final e
          in view
              .of(EntityKind.pensionAccount)
              .where((e) => !e.deleted)
              .toList()
            ..sort(byCreated))
        PensionAccount._(e),
    ];
    final ids = {for (final a in accounts) a.id};
    // Rows of a deleted account are ignored (localRegisteredApi.ts:324-327).
    final txs =
        [
          for (final e in view.of(EntityKind.pensionTransaction))
            if (!e.deleted && ids.contains(e.fields['accountId']))
              PensionTransaction._entity(e),
        ]..sort((a, b) {
          final d = a.date.compareTo(b.date);
          return d != 0 ? d : a.id.compareTo(b.id);
        });
    return PensionLedger._(
      view,
      List.unmodifiable(accounts),
      List.unmodifiable(txs),
      currentMonth,
    );
  }

  final BudgetView view;

  /// Oldest first, then id (localRegisteredProjector.ts:286-289).
  final List<PensionAccount> accounts;

  /// Written rows only, by date then id.
  final List<PensionTransaction> transactions;
  final String currentMonth;
  String get currency => view.currency;

  PensionAccount? accountById(String id) =>
      accounts.where((a) => a.id == id).firstOrNull;

  /// localRegisteredApi.ts:83-97: the member's line of a type, a real account
  /// before a room-only line, then oldest.
  PensionAccount? memberLine(String? memberId, String accountType) {
    final lines =
        accounts
            .where(
              (a) => a.memberId == memberId && a.accountType == accountType,
            )
            .toList()
          ..sort((a, b) {
            final r = (a.isRoomOnly ? 1 : 0) - (b.isRoomOnly ? 1 : 0);
            if (r != 0) return r;
            final c = a.createdAt.compareTo(b.createdAt);
            return c != 0 ? c : a.id.compareTo(b.id);
          });
    return lines.firstOrNull;
  }

  /// Recurring legs due up to [currentMonth] that are not yet written
  /// (localRegisteredProjector.ts:191-262), keyed by their deterministic id.
  late final Map<String, Map<String, Object?>> pendingRegular = () {
    final out = <String, Map<String, Object?>>{};
    final now =
        int.parse(currentMonth.substring(0, 4)) * 12 +
        int.parse(currentMonth.substring(5, 7)) -
        1;
    for (final a in accounts) {
      if (!a.isRoomOnly || a.recurringStartMonth == null) continue;
      final regular = a.regularContribution ?? 0;
      final match = a.employerMatch ?? 0;
      if (regular <= 0 && match <= 0) continue;
      final start =
          int.parse(a.recurringStartMonth!.substring(0, 4)) * 12 +
          int.parse(a.recurringStartMonth!.substring(5, 7)) -
          1;
      final seen = {
        for (final t in transactions)
          if (t.accountId == a.id && t.kind == 'regular')
            '${t.contributor}:${t.period}',
      };
      for (var idx = start; idx <= now; idx++) {
        final y = idx ~/ 12, m = idx % 12 + 1;
        final period = monthKey(y, m);
        for (final (who, amount) in [('self', regular), ('employer', match)]) {
          if (amount <= 0 || !seen.add('$who:$period')) continue;
          final id = regularLegId(a.id, who, period);
          // A deleted auto leg stays deleted: its tombstone absorbs the
          // deterministic id (RN reg_tx_<account>_<key>, projector.ts:239).
          if (view.isTombstoned(EntityKind.pensionTransaction, id)) continue;
          out[id] = {
            'accountId': a.id,
            'type': 'contribution',
            'kind': 'regular',
            'contributor': who,
            'amount': Money(amount, currency: currency).toJson(),
            'date': '$period-01',
            'taxYear': y,
            'period': period,
            'notes': null,
            'source': 'manual',
            'importBatchId': null,
          };
        }
      }
    }
    return Map<String, Map<String, Object?>>.unmodifiable(out);
  }();

  /// Written rows plus the pending recurring legs: what every view reads.
  late final List<PensionTransaction> effective = List.unmodifiable([
    ...transactions,
    for (final e in pendingRegular.entries)
      PensionTransaction.virtual(e.value, e.key),
  ]);

  List<PensionTransaction> transactionsOf(String accountId) => [
    for (final t in effective)
      if (t.accountId == accountId) t,
  ];

  /// localRegisteredProjector.ts:31-41 plus the stored base.
  int balanceOf(String accountId) {
    final a = accountById(accountId);
    if (a == null) return 0;
    return transactionsOf(accountId)
        .fold(a.balanceBase, (s, t) => s + t.signed);
  }

  /// Signed sum of the written rows only (used to express RN's absolute
  /// balance writes as a base).
  int writtenDelta(String accountId) => transactions
      .where((t) => t.accountId == accountId)
      .fold(0, (s, t) => s + t.signed);
}

// -------------------------------------------------------------- projections

/// localRegisteredProjector.ts:43-59; `Math.round(base * pct / 100)` exactly.
int? effectiveGoal(PensionAccount a, int year) {
  final pct = a.annualGoalPct;
  if (pct != null && pct > 0) {
    return roundDiv(pensionGoalBase(a, year) * pct, 100);
  }
  return a.annualGoal;
}

/// The room base a percent goal resolves against (localRegisteredProjector.ts
/// :43-59): starting room, else the override, else the year's type limit.
/// Also feeds the "Goal this year" preview (PensionEntrySheet.tsx:186-193).
int pensionGoalBase(PensionAccount a, int year) {
  final l = savingsLimits[year];
  final typeLimit = switch (a.accountType) {
    'rrsp' => l?.rrspMax,
    'tfsa' => l?.tfsa,
    'fhsa' => l?.fhsaAnnual,
    _ => l?.mpLimit,
  };
  return a.startingRoom ?? a.annualLimitOverride ?? typeLimit ?? 0;
}

/// localRegisteredProjector.ts:61-88.
int? _rrspPensionAdjustment(PensionLedger l, PensionAccount a, int year) {
  if (a.pensionAdjustment != null) return a.pensionAdjustment;
  if (a.memberId == null) return null;
  final dc = {
    for (final x in l.accounts)
      if (x.memberId == a.memberId && isDcPension(x.accountType)) x.id,
  };
  if (dc.isEmpty) return null;
  var prior = 0;
  for (final t in l.effective) {
    if (dc.contains(t.accountId) && t.isContribution && t.year == year - 1) {
      prior += t.amount;
    }
  }
  return prior == 0 ? null : pensionAdjustmentFromDc(year - 1, prior);
}

class PensionRoom {
  const PensionRoom(this.account, this.year, this.result, this.balance);
  final PensionAccount account;
  final int year;
  final RoomResult result;
  final int balance;
}

/// localRegisteredProjector.ts:90-188.
PensionRoom projectRoom(PensionLedger l, PensionAccount a, int year) {
  requireLimitsForYear(year);
  final pa = a.accountType == 'rrsp'
      ? _rrspPensionAdjustment(l, a, year)
      : a.pensionAdjustment;
  var used = 0, regular = 0, manual = 0, self = 0, employer = 0;
  var priorWithdrawals = 0, sinceAsOf = 0, lifetime = 0;
  final asOf = a.roomAsOfDate;
  for (final t in l.transactionsOf(a.id)) {
    if (t.isContribution) {
      lifetime += t.amount;
      if (t.year == year) {
        used += t.amount;
        if (t.kind == 'regular') {
          regular += t.amount;
        } else {
          manual += t.amount;
        }
        if (t.contributor == 'employer') {
          employer += t.amount;
        } else {
          self += t.amount;
        }
      }
      if (asOf != null && t.date.compareTo(asOf) >= 0) sinceAsOf += t.amount;
    } else if (int.parse(t.date.substring(0, 4)) < year) {
      priorWithdrawals += t.amount;
    }
  }
  final inputs = RoomInputs(
    year: year,
    startingRoom: a.startingRoom,
    annualLimitOverride: a.annualLimitOverride,
    priorEarnedIncome: a.priorEarnedIncome,
    pensionAdjustment: pa,
    usedThisYear: used,
    usedRegular: regular,
    usedManual: manual,
    usedSelf: self,
    usedEmployer: employer,
    priorYearWithdrawals: priorWithdrawals,
    contributionsSinceAsOf: sinceAsOf,
    roomAsOfDate: asOf,
    totalLifetimeContributions: lifetime,
    annualGoal: effectiveGoal(a, year),
  );
  final result = switch (a.accountType) {
    'tfsa' => tfsaRoom(inputs),
    'rrsp' => rrspRoom(inputs),
    'fhsa' => fhsaRoom(inputs),
    _ => dcPensionRoom(inputs),
  };
  return PensionRoom(a, year, result, l.balanceOf(a.id));
}

class PensionTotals {
  int balance = 0,
      roomRemaining = 0,
      contributedSelf = 0,
      contributedEmployer = 0,
      goal = 0,
      goalContributed = 0,
      goalPct = 0;
  int get contributed => contributedSelf + contributedEmployer;
}

class PensionGroup {
  PensionGroup(this.memberId);

  /// Null is the household (no owner).
  final String? memberId;
  final totals = PensionTotals();
  final accounts = <PensionRoom>[];
}

class PensionOverview {
  PensionOverview(this.year);
  final int year;
  final totals = PensionTotals();
  final groups = <PensionGroup>[];
  final warnings = <String>[];

  /// pensionScope.ts:9-23: every account row, optionally one member's.
  List<PensionRoom> lines({String? memberId, bool all = true}) => [
    for (final g in groups)
      if (all || g.memberId == memberId) ...g.accounts,
  ];
  PensionGroup? group(String? memberId) =>
      groups.where((g) => g.memberId == memberId).firstOrNull;
}

void _add(PensionTotals t, PensionRoom r) {
  final res = r.result;
  t.balance += r.balance;
  t.contributedSelf += res.usedSelf;
  t.contributedEmployer += res.usedEmployer;
  if (!isDcPension(r.account.accountType)) t.roomRemaining += res.roomRemaining;
  if (res.goal != null) {
    t.goal += res.goal!;
    t.goalContributed += res.goalContributed;
  }
}

void _pct(PensionTotals t) {
  final p = t.goal > 0 ? roundDiv(t.goalContributed * 100, t.goal) : 0;
  t.goalPct = p > 100 ? 100 : p;
}

/// localRegisteredProjector.ts:282-348. Groups keep first-account order; each
/// group also carries the same totals as the household figure, so member
/// totals sum exactly to the household totals.
PensionOverview projectOverview(PensionLedger l, int year) {
  requireLimitsForYear(year);
  final o = PensionOverview(year);
  final warnings = <String>{};
  for (final a in l.accounts) {
    final room = projectRoom(l, a, year);
    _add(o.totals, room);
    warnings.addAll(room.result.warnings);
    var g = o.group(a.memberId);
    if (g == null) o.groups.add(g = PensionGroup(a.memberId));
    _add(g.totals, room);
    g.accounts.add(room);
  }
  _pct(o.totals);
  for (final g in o.groups) {
    _pct(g.totals);
  }
  o.warnings.addAll(warnings);
  return o;
}

/// localRegisteredApi.ts:613-640: a member line's regular legs per month.
List<({int month, int self, int employer})> memberMonthly(
  PensionLedger l,
  String? memberId,
  String accountType,
  int year,
) {
  final self = List.filled(12, 0), employer = List.filled(12, 0);
  final a = l.memberLine(memberId, accountType);
  if (a != null) {
    for (final t in l.transactionsOf(a.id)) {
      if (!t.isContribution || t.kind != 'regular') continue;
      final p = t.period;
      if (p == null || !p.startsWith('$year-')) continue;
      final m = int.parse(p.substring(5, 7));
      if (t.contributor == 'employer') {
        employer[m - 1] += t.amount;
      } else {
        self[m - 1] += t.amount;
      }
    }
  }
  return [
    for (var i = 0; i < 12; i++)
      (month: i + 1, self: self[i], employer: employer[i]),
  ];
}

/// PensionContributionsView.tsx:85-91: rows with contributions this year or a
/// recurring amount.
List<PensionRoom> contributionLines(
  PensionOverview o, {
  String? memberId,
  bool all = true,
}) => [
  for (final r in o.lines(memberId: memberId, all: all))
    if (r.result.usedSelf > 0 ||
        r.result.usedEmployer > 0 ||
        (r.account.regularContribution ?? 0) > 0 ||
        (r.account.employerMatch ?? 0) > 0)
      r,
];

/// Contribution totals per member read straight from the transactions (the
/// ownership view), for checking they agree with the overview groups.
Map<String?, int> contributionsByMember(PensionLedger l, int year) {
  final out = <String?, int>{};
  for (final t in l.effective) {
    if (!t.isContribution || t.year != year) continue;
    final owner = l.accountById(t.accountId)!.memberId;
    out[owner] = (out[owner] ?? 0) + t.amount;
  }
  return out;
}
