import '../domain/budget.dart';
import '../domain/budget_controller.dart';
import '../savings/savings_model.dart' show monthKey, seededUuid;
import 'pension_import.dart';
import 'pension_limits.dart';
import 'pension_model.dart';

export 'pension_import.dart';
export 'pension_limits.dart';
export 'pension_model.dart';

/// Keeps a field unchanged in a patch (RN `undefined`); `null` clears it.
class _Keep {
  const _Keep();
}

const keep = _Keep();

/// One account of a reviewed import (RN `RegisteredImportAccountInput`,
/// PensionImportScreen.tsx:184-197).
class RegisteredImportAccount {
  const RegisteredImportAccount({
    required this.accountType,
    this.existingAccountId,
    this.memberId,
    this.institution,
    this.isEmployerPlan = false,
    this.employerName,
    this.balance,
    this.contributions = const [],
  });
  final String? accountType;
  final String? existingAccountId;
  final String? memberId;
  final String? institution;
  final bool isEmployerPlan;
  final String? employerName;
  final int? balance;
  final List<DraftContribution> contributions;
}

typedef MonthEntry = ({int month, int self, int employer});

/// Pension / registered-account writes and reads over the shared operation
/// log (SB-PENSION-1). Every write is a normal `BudgetOp` of a pension entity
/// kind, committed with [BudgetController.editBatch] so a multi-row change is
/// all or nothing and an invalid one writes nothing. Behaviour reference: RN
/// `e112797` `src/features/budget/local/savings/localRegisteredApi.ts`.
extension PensionActions on BudgetController {
  PensionLedger get pension =>
      PensionLedger.from(view, currentMonth: currentMonth);

  /// localRegisteredApi.ts:258-266 (without the write; see
  /// [materializePensionRecurring]).
  PensionOverview pensionOverviewFor(int year) =>
      projectOverview(pension, year);

  PensionRoom pensionRoomFor(String accountId, int year) {
    final l = pension;
    return projectRoom(l, _account(l, accountId), year);
  }

  List<MonthEntry> pensionMemberMonthly(
    String? memberId,
    String accountType,
    int year,
  ) => memberMonthly(pension, memberId, accountType, year);

  Map<String, Object> _m(int minor) =>
      Money(minor, currency: view.currency).toJson();
  Map<String, Object>? _mn(int? minor) => minor == null ? null : _m(minor);

  int _minorOf(Money m, String field) {
    if (m.currency != view.currency) {
      throw DomainException([
        ValidationError('validation.currency_mismatch', field),
      ]);
    }
    return m.minor;
  }

  static Never _reject(String code, String field) =>
      throw DomainException([ValidationError('validation.$code', field)]);

  static PensionAccount _account(PensionLedger l, String id) =>
      l.accountById(id) ??
      (throw ArgumentError('Registered account not found'));

  static void _memberLineType(String type) {
    if (type != 'tfsa' && type != 'rrsp') {
      _reject('invalid_value', 'accountType');
    }
  }

  static String? _clean(String? v) {
    final t = v?.trim();
    return t == null || t.isEmpty ? null : t;
  }

  /// localRegisteredApi.ts:99-101.
  static int? _norm(int? v) => v == null || v <= 0 ? null : v;

  Map<String, Object?> _fields(PensionAccount a) =>
      Map<String, Object?>.of(a.entity.fields);

  BudgetEdit _upsert(EntityKind kind, String id, Map<String, Object?> f) =>
      (entity: kind, id: id, fields: f, delete: false);
  BudgetEdit _delete(EntityKind kind, String id) =>
      (entity: kind, id: id, fields: null, delete: true);

  /// Every account field, so a re-created seeded id never revives stale ones.
  Map<String, Object?> _accountRow({
    required String accountType,
    String? memberId,
    String? institution,
    bool isEmployerPlan = false,
    String? employerName,
    int balanceBase = 0,
    int? startingRoom,
    int? annualLimitOverride,
    int? regularContribution,
    int? annualGoal,
    int? annualGoalPct,
    bool isRoomOnly = false,
    int? employerMatch,
    String? recurringStartMonth,
    String? roomAsOfDate,
    int? priorEarnedIncome,
    int? pensionAdjustment,
  }) => {
    'memberId': memberId,
    'accountType': accountType,
    'institution': _clean(institution),
    'isEmployerPlan': isEmployerPlan,
    'employerName': _clean(employerName),
    'balanceBase': _m(balanceBase),
    'startingRoom': _mn(startingRoom),
    'annualLimitOverride': _mn(annualLimitOverride),
    'regularContribution': _mn(regularContribution),
    'annualGoal': _mn(annualGoal),
    'annualGoalPct': annualGoalPct,
    'isRoomOnly': isRoomOnly,
    'employerMatch': _mn(employerMatch),
    'recurringStartMonth': recurringStartMonth,
    'roomAsOfDate': roomAsOfDate,
    'priorEarnedIncome': _mn(priorEarnedIncome),
    'pensionAdjustment': _mn(pensionAdjustment),
  };

  Map<String, Object?> _txRow({
    required String accountId,
    required int amount,
    required String date,
    String type = 'contribution',
    String kind = 'manual',
    String contributor = 'self',
    int? taxYear,
    String? period,
    String? notes,
    String source = 'manual',
    String? importBatchId,
  }) => {
    'accountId': accountId,
    'type': type,
    'kind': kind,
    'contributor': contributor,
    'amount': _m(amount),
    'date': date,
    'taxYear': taxYear,
    'period': period,
    'notes': _clean(notes),
    'source': source,
    'importBatchId': importBatchId,
  };

  // ------------------------------------------------------------- recurring

  /// localRegisteredApi.ts:224-241: write the recurring legs due up to this
  /// month. Ids are deterministic, so two devices doing this offline converge.
  Future<int> materializePensionRecurring() async {
    final pending = pension.pendingRegular;
    if (pending.isEmpty) return 0;
    await editBatch([
      for (final e in pending.entries)
        _upsert(EntityKind.pensionTransaction, e.key, e.value),
    ]);
    return pending.length;
  }

  // -------------------------------------------------------------- accounts

  /// localRegisteredApi.ts:104-133, 268-288; idempotent by [id].
  Future<String> createPensionAccount({
    String? id,
    required String accountType,
    String? memberId,
    String? institution,
    bool isEmployerPlan = false,
    String? employerName,
    Money? balance,
    Money? startingRoom,
    Money? annualLimitOverride,
    Money? regularContribution,
    Money? annualGoal,
    String? roomAsOfDate,
    Money? priorEarnedIncome,
    Money? pensionAdjustment,
  }) async {
    final accountId = id ?? newId();
    if (pension.accountById(accountId) != null) return accountId;
    int? mm(Money? m, String f) => m == null ? null : _minorOf(m, f);
    await editBatch([
      _upsert(
        EntityKind.pensionAccount,
        accountId,
        _accountRow(
          accountType: accountType,
          memberId: memberId,
          institution: institution,
          isEmployerPlan: isEmployerPlan,
          employerName: employerName,
          balanceBase: mm(balance, 'balance') ?? 0,
          startingRoom: mm(startingRoom, 'startingRoom'),
          annualLimitOverride: mm(annualLimitOverride, 'annualLimitOverride'),
          regularContribution: mm(regularContribution, 'regularContribution'),
          annualGoal: mm(annualGoal, 'annualGoal'),
          roomAsOfDate: roomAsOfDate,
          priorEarnedIncome: mm(priorEarnedIncome, 'priorEarnedIncome'),
          pensionAdjustment: mm(pensionAdjustment, 'pensionAdjustment'),
        ),
      ),
    ]);
    return accountId;
  }

  /// localRegisteredApi.ts:139-178, 290-317. [keep] leaves a field; null
  /// clears it. Changing [memberId] moves the account and all its
  /// contributions to that member. A [balance] is absolute (RN stores it), so
  /// the base becomes `balance - current transaction sum`.
  Future<void> updatePensionAccount(
    String id, {
    Object? memberId = keep,
    Object? accountType = keep,
    Object? institution = keep,
    Object? isEmployerPlan = keep,
    Object? employerName = keep,
    Object? balance = keep,
    Object? startingRoom = keep,
    Object? annualLimitOverride = keep,
    Object? regularContribution = keep,
    Object? annualGoal = keep,
    Object? roomAsOfDate = keep,
    Object? priorEarnedIncome = keep,
    Object? pensionAdjustment = keep,
  }) async {
    final l = pension;
    final a = _account(l, id);
    final f = <String, Object?>{};
    void put(String k, Object? v) {
      if (v is _Keep) return;
      f[k] = v is Money ? _m(_minorOf(v, k)) : v;
    }

    put('memberId', memberId);
    if (accountType is! _Keep && accountType != null) {
      f['accountType'] = accountType;
    }
    put(
      'institution',
      institution is String ? _clean(institution) : institution,
    );
    if (isEmployerPlan is bool) f['isEmployerPlan'] = isEmployerPlan;
    put(
      'employerName',
      employerName is String ? _clean(employerName) : employerName,
    );
    if (balance is Money) {
      final target = _minorOf(balance, 'balance');
      f['balanceBase'] = _m(target - (l.balanceOf(id) - a.balanceBase));
    }
    put('startingRoom', startingRoom);
    put('annualLimitOverride', annualLimitOverride);
    put('regularContribution', regularContribution);
    put('annualGoal', annualGoal);
    put('roomAsOfDate', roomAsOfDate);
    put('priorEarnedIncome', priorEarnedIncome);
    put('pensionAdjustment', pensionAdjustment);
    if (f.isEmpty) return;
    await editBatch([_upsert(EntityKind.pensionAccount, id, f)]);
  }

  /// localRegisteredApi.ts:319-336: the account and all its rows.
  Future<void> deletePensionAccount(String id) async {
    final l = pension;
    _account(l, id);
    await editBatch([
      _delete(EntityKind.pensionAccount, id),
      for (final t in l.transactions)
        if (t.accountId == id) _delete(EntityKind.pensionTransaction, t.id),
    ]);
  }

  // ---------------------------------------------------------- member lines

  /// localRegisteredApi.ts:338-499: set or clear a member's TFSA/RRSP room,
  /// goal (amount or percent, capped at 100) and recurring amounts. Returns
  /// the line id, or null when the line ends up absent. [keep] leaves a value.
  Future<String?> setMemberLine({
    required String memberId,
    required String accountType,
    Object? room = keep,
    Object? goal = keep,
    Object? goalPct = keep,
    Object? regularContribution = keep,
    Object? employerMatch = keep,
  }) async {
    _memberLineType(accountType);
    int? money(Object? v, String f) =>
        _norm(v is Money ? _minorOf(v, f) : null);
    final l = pension;
    final existing = l.memberLine(memberId, accountType);
    final effRoom = room is _Keep
        ? existing?.startingRoom
        : money(room, 'startingRoom');
    var effGoal = existing?.annualGoal;
    var effPct = existing?.annualGoalPct;
    if (goal is! _Keep || goalPct is! _Keep) {
      final pct = goalPct is int ? _norm(goalPct) : null;
      final cents = goal is _Keep ? null : money(goal, 'annualGoal');
      if (pct != null) {
        effPct = pct > 100 ? 100 : pct;
        effGoal = null;
      } else {
        effGoal = cents;
        effPct = null;
      }
    }
    final roomOnly = existing?.isRoomOnly ?? true;
    final effRegular = roomOnly && regularContribution is! _Keep
        ? money(regularContribution, 'regularContribution')
        : existing?.regularContribution;
    final effMatch = roomOnly && employerMatch is! _Keep
        ? money(employerMatch, 'employerMatch')
        : existing?.employerMatch;
    final recurring = roomOnly && (effRegular != null || effMatch != null);
    final effStart = roomOnly
        ? (recurring ? existing?.recurringStartMonth ?? currentMonth : null)
        : existing?.recurringStartMonth;
    final hasAnything =
        effRoom != null ||
        effGoal != null ||
        effPct != null ||
        effRegular != null ||
        effMatch != null;

    if (existing != null) {
      if (!hasAnything &&
          existing.isRoomOnly &&
          l.transactions.every((t) => t.accountId != existing.id)) {
        // REGISTERED_MEMBER_LINE_CLEAR (:406-427).
        await editBatch([_delete(EntityKind.pensionAccount, existing.id)]);
        return null;
      }
      await editBatch([
        _upsert(EntityKind.pensionAccount, existing.id, {
          ..._fields(existing),
          'startingRoom': _mn(effRoom),
          'annualGoal': _mn(effGoal),
          'annualGoalPct': effPct,
          'regularContribution': _mn(effRegular),
          'employerMatch': _mn(effMatch),
          'recurringStartMonth': effStart,
        }),
      ]);
      return existing.id;
    }
    if (!hasAnything) return null;
    final id = memberLineId(view, memberId, accountType);
    await editBatch([
      _upsert(
        EntityKind.pensionAccount,
        id,
        _accountRow(
          accountType: accountType,
          memberId: memberId,
          startingRoom: effRoom,
          regularContribution: effRegular,
          annualGoal: effGoal,
          annualGoalPct: effPct,
          isRoomOnly: true,
          employerMatch: effMatch,
          recurringStartMonth: effStart,
        ),
      ),
    ]);
    return id;
  }

  /// The member's line, or the edit creating an empty room-only one
  /// (ensureRoomOnlyAccount, localRegisteredApi.ts:186-213).
  (String, BudgetEdit?) _ensureLine(
    PensionLedger l,
    String memberId,
    String accountType,
  ) {
    final line = l.memberLine(memberId, accountType);
    if (line != null) return (line.id, null);
    final id = memberLineId(view, memberId, accountType);
    return (
      id,
      _upsert(
        EntityKind.pensionAccount,
        id,
        _accountRow(
          accountType: accountType,
          memberId: memberId,
          isRoomOnly: true,
        ),
      ),
    );
  }

  /// localRegisteredApi.ts:501-611: a manual contribution owned by
  /// [memberId], plus an optional employer leg; idempotent by [id]. The date
  /// defaults to today and fixes the tax year.
  Future<String> addMemberContribution({
    String? id,
    required String memberId,
    required String accountType,
    required Money amount,
    String contributor = 'self',
    Money? employerAmount,
    String? date,
  }) async {
    _memberLineType(accountType);
    final cents = _minorOf(amount, 'amount');
    if (cents <= 0) _reject('not_positive', 'amount');
    final employer = employerAmount == null
        ? 0
        : _minorOf(employerAmount, 'employerAmount');
    if (employer < 0) _reject('negative', 'employerAmount');
    final txId = id ?? newId();
    final l = pension;
    if (l.transactions.any((t) => t.id == txId)) return txId;
    final (lineId, create) = _ensureLine(l, memberId, accountType);
    final day = date ?? today;
    final year = int.parse(day.substring(0, 4));
    await editBatch([
      ?create,
      _upsert(
        EntityKind.pensionTransaction,
        txId,
        _txRow(
          accountId: lineId,
          amount: cents,
          date: day,
          contributor: contributor,
          taxYear: year,
        ),
      ),
      if (employer > 0)
        _upsert(
          EntityKind.pensionTransaction,
          newId(),
          _txRow(
            accountId: lineId,
            amount: employer,
            date: day,
            contributor: 'employer',
            taxYear: year,
          ),
        ),
    ]);
    return txId;
  }

  /// localRegisteredApi.ts:642-722: replace a member line's regular legs for
  /// [year] with [entries] (month 1-12; amounts ≤ 0 are skipped). RN then
  /// recomputes the balance from the rows alone (:706), so the base is reset.
  Future<String> backfillMemberContributions({
    required String memberId,
    required String accountType,
    required int year,
    required List<MonthEntry> entries,
  }) async {
    _memberLineType(accountType);
    if (year < 1900 || year > 9999) _reject('invalid_value', 'year');
    final l = pension;
    final (lineId, create) = _ensureLine(l, memberId, accountType);
    final rows = <String, Map<String, Object?>>{};
    for (final e in entries) {
      if (e.month < 1 || e.month > 12) continue;
      final period = monthKey(year, e.month);
      for (final (who, amount) in [
        ('self', e.self),
        ('employer', e.employer),
      ]) {
        if (amount <= 0) continue;
        rows[regularLegId(lineId, who, period, view: view)] = _txRow(
          accountId: lineId,
          amount: amount,
          date: '$period-01',
          kind: 'regular',
          contributor: who,
          taxYear: year,
          period: period,
        );
      }
    }
    final line = l.accountById(lineId);
    await editBatch([
      ?create,
      for (final t in l.transactions)
        if (t.accountId == lineId &&
            t.isContribution &&
            t.kind == 'regular' &&
            (t.period?.startsWith('$year-') ?? false) &&
            !rows.containsKey(t.id))
          _delete(EntityKind.pensionTransaction, t.id),
      for (final r in rows.entries)
        _upsert(EntityKind.pensionTransaction, r.key, r.value),
      if (line != null && line.balanceBase != 0)
        _upsert(EntityKind.pensionAccount, lineId, {'balanceBase': _m(0)}),
    ]);
    return lineId;
  }

  /// localRegisteredApi.ts:724-807: delete a member line's contributions of
  /// [year]; a room-only line also stops recurring, and is removed when
  /// nothing (room, goal, rows) remains. Returns whether the line remains.
  Future<bool> deleteMemberContributions({
    required String memberId,
    required String accountType,
    required int year,
  }) async {
    final l = pension;
    final line = l.memberLine(memberId, accountType);
    if (line == null) return false;
    final rows = l.transactions.where((t) => t.accountId == line.id);
    final drop = [
      for (final t in rows)
        if (t.isContribution && t.year == year) t.id,
    ];
    final remaining = rows.length - drop.length;
    final hasRoom = (line.startingRoom ?? 0) > 0;
    final hasGoal = line.annualGoal != null || line.annualGoalPct != null;
    final removeLine =
        line.isRoomOnly && !hasRoom && !hasGoal && remaining == 0;
    await editBatch([
      for (final id in drop) _delete(EntityKind.pensionTransaction, id),
      if (removeLine)
        _delete(EntityKind.pensionAccount, line.id)
      else
        _upsert(EntityKind.pensionAccount, line.id, {
          if (line.isRoomOnly) ...{
            'regularContribution': null,
            'employerMatch': null,
            'recurringStartMonth': null,
          },
          'balanceBase': _m(0),
        }),
    ]);
    return !removeLine;
  }

  /// localRegisteredApi.ts:816-881: the account's regular self leg for one
  /// month, once. Returns whether it was created.
  Future<bool> applyRegularContribution(
    String accountId, {
    required int year,
    required int month,
  }) async {
    if (month < 1 || month > 12) _reject('invalid_value', 'month');
    final l = pension;
    final a = _account(l, accountId);
    final amount = a.regularContribution;
    if (amount == null) return false;
    final period = monthKey(year, month);
    if (l.transactions.any(
      (t) =>
          t.accountId == accountId &&
          t.kind == 'regular' &&
          t.period == period &&
          t.contributor == 'self',
    )) {
      return false;
    }
    await editBatch([
      _upsert(
        EntityKind.pensionTransaction,
        regularLegId(accountId, 'self', period, view: view),
        _txRow(
          accountId: accountId,
          amount: amount,
          date: '$period-01',
          kind: 'regular',
          taxYear: year,
          period: period,
        ),
      ),
    ]);
    return true;
  }

  // ---------------------------------------------------------- transactions

  /// localRegisteredApi.ts:883-936; idempotent by [id].
  Future<String> addPensionTransaction(
    String accountId, {
    String? id,
    required String type,
    required Money amount,
    required String date,
    String kind = 'manual',
    String contributor = 'self',
    int? taxYear,
    String? notes,
  }) async {
    final l = pension;
    _account(l, accountId);
    final txId = id ?? newId();
    if (l.transactions.any((t) => t.id == txId)) return txId;
    if (kind != 'manual') _reject('invalid_value', 'kind');
    await editBatch([
      _upsert(
        EntityKind.pensionTransaction,
        txId,
        _txRow(
          accountId: accountId,
          amount: _minorOf(amount, 'amount'),
          date: date,
          type: type,
          contributor: contributor,
          taxYear: taxYear,
          notes: notes,
        ),
      ),
    ]);
    return txId;
  }

  /// localRegisteredApi.ts:938-965.
  Future<void> deletePensionTransaction(String accountId, String txId) async {
    final l = pension;
    _account(l, accountId);
    if (!l.transactions.any((t) => t.id == txId && t.accountId == accountId)) {
      throw ArgumentError('Registered transaction not found');
    }
    await editBatch([_delete(EntityKind.pensionTransaction, txId)]);
  }

  // ---------------------------------------------------------------- import

  List<DraftRegisteredAccount> analyzeRegisteredImport(String text) =>
      parseRegisteredStatementText(
        text,
        exponent: Money.exponents[view.currency]!,
      );

  /// localRegisteredApi.ts:987-1145. Accounts without a type are skipped;
  /// contributions need an amount > 0 and a date and are tagged `ai_import`
  /// with [batchId]. A new account's id and every row id derive from
  /// [batchId], so confirming the same batch twice writes nothing new. A
  /// stated balance overrides the derived one when rows were added (:1077,
  /// :1127-1130). Everything is validated and written in one batch.
  Future<({List<String> createdAccountIds, int transactionCount})>
  commitRegisteredImport(
    String batchId,
    List<RegisteredImportAccount> accounts,
  ) async {
    if (!isUuid(batchId)) _reject('invalid_value', 'importBatchId');
    final l = pension;
    final history = {
      for (final op in operations) '${op.entity.name}|${op.entityId}',
    };
    final edits = <BudgetEdit>[];
    final created = <String>[];
    final added = <String, int>{};
    final overrides = <String, int>{};
    var count = 0;
    for (final (i, input) in accounts.indexed) {
      final type = input.accountType;
      if (type == null) continue;
      final existing = input.existingAccountId == null
          ? null
          : l.accountById(input.existingAccountId!);
      final String accountId;
      if (existing != null) {
        accountId = existing.id;
        // Merged like updateAccount (:1011-1026); a repeat changes nothing.
        final f = _fields(existing)
          ..['institution'] = _clean(input.institution) ?? existing.institution
          ..['isEmployerPlan'] = input.isEmployerPlan
          ..['employerName'] =
              _clean(input.employerName) ?? existing.employerName;
        if (input.memberId != null) f['memberId'] = input.memberId;
        edits.add(_upsert(EntityKind.pensionAccount, accountId, f));
      } else {
        accountId = seededUuid('pension-import|$batchId|account|$i');
        if (!history.contains('${EntityKind.pensionAccount.name}|$accountId')) {
          edits.add(
            _upsert(
              EntityKind.pensionAccount,
              accountId,
              _accountRow(
                accountType: type,
                memberId: input.memberId,
                institution: input.institution,
                isEmployerPlan: input.isEmployerPlan,
                employerName: input.employerName,
                balanceBase: input.balance ?? 0,
              ),
            ),
          );
        }
        created.add(accountId);
      }
      for (final (j, c) in input.contributions.indexed) {
        if (c.amount <= 0 || c.date.isEmpty) continue;
        final txId = seededUuid('pension-import|$batchId|tx|$i|$j');
        if (history.contains('${EntityKind.pensionTransaction.name}|$txId')) {
          continue;
        }
        edits.add(
          _upsert(
            EntityKind.pensionTransaction,
            txId,
            _txRow(
              accountId: accountId,
              amount: c.amount,
              date: c.date,
              contributor: c.contributor,
              taxYear: isIsoDate(c.date)
                  ? int.parse(c.date.substring(0, 4))
                  : null,
              source: 'ai_import',
              importBatchId: batchId,
            ),
          ),
        );
        added[accountId] = (added[accountId] ?? 0) + c.amount;
        count++;
      }
      // Only when this commit adds rows, so a repeat writes nothing.
      if ((added[accountId] ?? 0) > 0 && input.balance != null) {
        overrides[accountId] = input.balance!;
      }
    }
    // Balance override: base = stated balance - every row after the commit.
    for (final MapEntry(key: id, value: target) in overrides.entries) {
      final a = l.accountById(id);
      final after =
          (a == null ? 0 : l.balanceOf(id) - a.balanceBase) + (added[id] ?? 0);
      edits.add(
        _upsert(EntityKind.pensionAccount, id, {
          'balanceBase': _m(target - after),
        }),
      );
    }
    await editBatch(edits);
    return (createdAccountIds: created, transactionCount: count);
  }

  /// localRegisteredApi.ts:1147-1180: remove the batch's rows; affected
  /// accounts' balances are recomputed from the remaining rows (base reset).
  Future<int> undoRegisteredImport(String batchId) async {
    final l = pension;
    final rows = [
      for (final t in l.transactions)
        if (t.importBatchId == batchId) t,
    ];
    if (rows.isEmpty) return 0;
    await editBatch([
      for (final t in rows) _delete(EntityKind.pensionTransaction, t.id),
      for (final id in {for (final t in rows) t.accountId})
        _upsert(EntityKind.pensionAccount, id, {'balanceBase': _m(0)}),
    ]);
    return rows.length;
  }
}

/// Years the room maths is configured for, ascending.
List<int> get pensionYears => savingsLimits.keys.toList()..sort();
