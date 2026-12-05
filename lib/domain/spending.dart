/// Spending detail for AC-BUD-04: returns, tags, claims, tax, discounts, bulk
/// edits and filters over the operation-log transactions.
///
/// Behaviour reference is RN e112797; each section cites the file it ports.
/// Amounts stay integer minor units; every rounding step is explicit integer
/// arithmetic (no doubles touch money).
library;

import 'budget_controller.dart';
import 'money.dart';
import 'operations.dart';
import 'state.dart';
import 'validation.dart';

export 'tags.dart';

// ------------------------------------------------------------ row readers --

/// Typed readers for the optional expense detail fields.
extension SpendingDetail on BudgetEntity {
  Money? _optionalMoney(String field) =>
      fields[field] == null ? null : Money.fromJson(fields[field]);
  Money get _zero => Money(0, currency: amount.currency);

  /// Stored tag list (empty when the row has none).
  List<String> get tags => normalizeTags(fields['tags']);

  /// Discount/sale savings (RN `saved_amount`, api/budget.ts:487).
  Money get saved => _optionalMoney('saved') ?? _zero;

  /// Sales tax included in [amount] (RN `tax_amount`, api/budget.ts:489).
  Money get tax => _optionalMoney('tax') ?? _zero;

  /// Pre-tax price the editor shows: amount − tax (budgetTaxEntry.ts:11-15).
  Money get subtotal => amount - tax;

  /// Insurance claim kind; non-null makes the row a claim (api/budget.ts:493).
  String? get claimType => fields['claimType'] as String?;
  bool get isClaim => kind == 'expense' && claimType != null;

  /// What the insurer returned (api/budget.ts:495).
  Money get reimbursed => _optionalMoney('reimbursed') ?? _zero;

  /// Reimbursement counted for the row, clamped to 0..amount (claims.ts:169-171).
  Money get reimbursedCapped {
    final value = reimbursed.minor.clamp(0, amount.minor);
    return Money(value, currency: amount.currency);
  }

  bool get claimSettled => fields['claimSettled'] == true;
  String? get claimFollowUpDate => fields['claimFollowUpDate'] as String?;
  String? get reimbursedDate => fields['reimbursedDate'] as String?;

  /// Cost to the household. A claim's `amount` is what was paid (tax
  /// inclusive); its net cost is paid − reimbursed, which is what budget
  /// totals count (owner rule, localBudgetApi.ts:308-320).
  Money get netAmount => isClaim ? amount - reimbursedCapped : amount;
}

// ------------------------------------------------------------------ claims --
// Port of src/features/budget/claims/claims.ts.

const claimTypeLabels = {
  'health': 'Health',
  'pet': 'Pet',
  'car': 'Car',
  'property': 'Property',
};

/// `denied` = settled with nothing back (claims.ts:20-31).
enum ClaimStatus { pending, partial, reimbursed, denied }

const claimStatusLabels = {
  ClaimStatus.pending: 'Awaiting reimbursement',
  ClaimStatus.partial: 'Partially reimbursed',
  ClaimStatus.reimbursed: 'Reimbursed',
  ClaimStatus.denied: 'Not covered',
};

/// claims.ts:52-60.
ClaimStatus claimStatus(BudgetEntity t) {
  if (!t.isClaim) return ClaimStatus.pending;
  final reimbursed = t.reimbursed.minor < 0 ? 0 : t.reimbursed.minor;
  if (reimbursed > 0 && reimbursed >= t.amount.minor) {
    return ClaimStatus.reimbursed;
  }
  if (reimbursed <= 0) {
    return t.claimSettled ? ClaimStatus.denied : ClaimStatus.pending;
  }
  return ClaimStatus.partial;
}

/// Share of [paidMinor] returned, as a whole percent rounded half up; a
/// partial reimbursement is clamped to 1..99 (claims.ts:68-73).
int? reimbursedPercent(int paidMinor, int reimbursedMinor) {
  if (paidMinor <= 0 || reimbursedMinor <= 0) return null;
  if (reimbursedMinor >= paidMinor) return 100;
  final paid = BigInt.from(paidMinor);
  final percent =
      ((BigInt.from(reimbursedMinor) * BigInt.from(200) + paid) ~/
              (paid * BigInt.two))
          .toInt();
  return percent.clamp(1, 99);
}

/// "62% reimbursed", or "Fully reimbursed" at 100 (claims.ts:84-86).
String formatReimbursedPercent(int percent) =>
    percent >= 100 ? 'Fully reimbursed' : '$percent% reimbursed';

/// Still waiting on the insurer (claims.ts:93-101).
bool isClaimPending(BudgetEntity t) =>
    t.isClaim &&
    !t.claimSettled &&
    (t.reimbursed.minor < 0 ? 0 : t.reimbursed.minor) < t.amount.minor;

/// Follow-up date that drives UI: only on a still-pending claim with a valid
/// date (claims.ts:139-145).
String? effectiveClaimFollowUpDate(BudgetEntity t) {
  final value = t.claimFollowUpDate;
  return isIsoDate(value) && isClaimPending(t) ? value : null;
}

/// Days from today used to prefill a new claim's follow-up (claims.ts:104).
const claimFollowUpDefaultDays = 14;

/// Local calendar day `YYYY-MM-DD` (claims.ts:111-113).
String localDateKey(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-'
    '${date.month.toString().padLeft(2, '0')}-'
    '${date.day.toString().padLeft(2, '0')}';

/// Today + 14 days in local calendar terms; crosses month and year ends
/// (claims.ts:116-119).
String defaultClaimFollowUpDate(DateTime from) => localDateKey(
  DateTime(from.year, from.month, from.day + claimFollowUpDefaultDays),
);

class ClaimTypeStats {
  const ClaimTypeStats(
    this.type,
    this.count,
    this.spent,
    this.reimbursed,
    this.outstanding,
  );
  final String type;
  final int count;
  final Money spent, reimbursed, outstanding;
}

class ClaimStats {
  const ClaimStats({
    required this.count,
    required this.spent,
    required this.reimbursed,
    required this.outstanding,
    required this.pendingCount,
    required this.deniedCount,
    required this.byType,
  });
  final int count, pendingCount, deniedCount;

  /// What was paid (not net), reimbursed capped at paid, and paid − reimbursed
  /// over claims that are not settled (claims.ts:168-212).
  final Money spent, reimbursed, outstanding;
  final List<ClaimTypeStats> byType;
}

ClaimStats calculateClaimStats(Iterable<BudgetEntity> rows, String currency) {
  final claims = rows.where((t) => !t.deleted && t.isClaim).toList();
  final zero = Money(0, currency: currency);
  Money sum(Iterable<Money> values) => values.fold(zero, (a, b) => a + b);
  Money outstanding(Iterable<BudgetEntity> of) => sum(
    of.where((c) => !c.claimSettled).map((c) => c.amount - c.reimbursedCapped),
  );
  return ClaimStats(
    count: claims.length,
    spent: sum(claims.map((c) => c.amount)),
    reimbursed: sum(claims.map((c) => c.reimbursedCapped)),
    outstanding: outstanding(claims),
    pendingCount: claims
        .where((c) => claimStatus(c) == ClaimStatus.pending)
        .length,
    deniedCount: claims
        .where((c) => claimStatus(c) == ClaimStatus.denied)
        .length,
    byType: [
      for (final type in claimTypes)
        if (claims.where((c) => c.claimType == type).toList() case final typed
            when typed.isNotEmpty)
          ClaimTypeStats(
            type,
            typed.length,
            sum(typed.map((c) => c.amount)),
            sum(typed.map((c) => c.reimbursedCapped)),
            outstanding(typed),
          ),
    ],
  );
}

// --------------------------------------------------------------------- tax --
// Port of src/screens/budget/budgetTaxEntry.ts. Rates are carried as integer
// thousandths of a percent (9.975 % = 9975) so no float touches money.

const taxPercentMaxMilli = 30000; // TAX_PERCENT_MAX = 30 (budgetTaxEntry.ts:41)
const taxPercentStepMilli =
    25; // TAX_PERCENT_STEP = 0.025 (budgetTaxEntry.ts:47)

/// One tax row: a rate applied to the pre-tax subtotal, or a fixed amount
/// copied off the slip (budgetTaxEntry.ts:25-38).
class TaxLine {
  const TaxLine.percent(this.milliPercent) : fixed = null;
  const TaxLine.amount(Money this.fixed) : milliPercent = 0;
  final int milliPercent;
  final Money? fixed;
}

/// Parses a typed rate ("5", "9.975") into thousandths of a percent. Rejects
/// signs, more than three decimals, rates above 30 % and rates off the
/// 0.025 % grid (budgetTaxEntry.ts:40-47).
int parseTaxPercent(String input) {
  final match = RegExp(r'^(\d{1,2})(?:\.(\d{1,3}))?$').firstMatch(input.trim());
  if (match == null) throw const FormatException('tax.invalid_percent');
  final milli =
      int.parse(match[1]!) * 1000 +
      int.parse((match[2] ?? '').padRight(3, '0'));
  if (milli > taxPercentMaxMilli) {
    throw const FormatException('tax.percent_out_of_range');
  }
  if (milli % taxPercentStepMilli != 0) {
    throw const FormatException('tax.percent_off_step');
  }
  return milli;
}

/// "5%", "9.975%" (budgetTaxEntry.ts:115-117).
String formatTaxPercent(int milliPercent) {
  final whole = milliPercent ~/ 1000;
  final fraction = (milliPercent % 1000)
      .toString()
      .padLeft(3, '0')
      .replaceFirst(RegExp(r'0+$'), '');
  return fraction.isEmpty ? '$whole%' : '$whole.$fraction%';
}

/// One row's tax; a rate rounds half up on the subtotal, a non-positive
/// amount counts as nothing (budgetTaxEntry.ts:100-107).
Money taxLineAmount(TaxLine line, Money subtotal) {
  final zero = Money(0, currency: subtotal.currency);
  if (line.fixed case final fixed?) {
    if (fixed.currency != subtotal.currency) {
      throw ArgumentError('money.currency_mismatch');
    }
    return fixed.minor > 0 ? fixed : zero;
  }
  if (subtotal.minor <= 0 || line.milliPercent <= 0) return zero;
  final denominator = BigInt.from(100000);
  final value =
      (BigInt.from(subtotal.minor) *
              BigInt.from(line.milliPercent) *
              BigInt.two +
          denominator) ~/
      (denominator * BigInt.two);
  if (value > BigInt.from(Money.maxMinor)) throw RangeError('money.overflow');
  return Money(value.toInt(), currency: subtotal.currency);
}

/// Every row combined: the single stored `tax` (budgetTaxEntry.ts:110-112).
Money totalTax(Iterable<TaxLine> lines, Money subtotal) => lines.fold(
  Money(0, currency: subtotal.currency),
  (sum, line) => sum + taxLineAmount(line, subtotal),
);

/// What is recorded: amount = subtotal + total tax, tax = total tax
/// (budgetTaxEntry.ts:11-15). Overflow throws `money.overflow`.
({Money amount, Money tax}) applyTax(Money subtotal, Iterable<TaxLine> lines) {
  final tax = totalTax(lines, subtotal);
  return (amount: subtotal + tax, tax: tax);
}

// -------------------------------------------------------- write assembling --

/// The complete expense-detail patch an editor writes: every detail field is
/// present, `null` meaning cleared. Mirrors RN `buildExpenseRow` /
/// `updateExpense` (localBudgetApi.ts:220-270, 1036-1088): claim fields are
/// dropped when the row is not a claim, a follow-up date is kept only while
/// the claim is still pending, and `claimSettled` is written only when true.
Map<String, Object?> expenseDetailFields({
  required Money amount,
  List<String> tags = const [],
  Money? saved,
  Money? tax,
  String? claimType,
  Money? reimbursed,
  String? reimbursedDate,
  String? claimFollowUpDate,
  bool claimSettled = false,
}) {
  final errors = <ValidationError>[];
  void error(String code, String field) =>
      errors.add(ValidationError('validation.$code', field));
  if (claimType != null && !claimTypes.contains(claimType)) {
    error('invalid_value', 'claimType');
  }
  if (claimFollowUpDate != null && !isIsoDate(claimFollowUpDate)) {
    error('invalid_value', 'claimFollowUpDate');
  }
  if (reimbursedDate != null && !isIsoDate(reimbursedDate)) {
    error('invalid_value', 'reimbursedDate');
  }
  if (errors.isNotEmpty) throw DomainException(errors);
  final claim = claimType != null;
  final back = claim ? (reimbursed?.minor ?? 0) : 0;
  final pending = claim && !claimSettled && back < amount.minor;
  final stored = normalizeTags(tags);
  Object? money(Money? value) =>
      value == null || value.minor == 0 ? null : value.toJson();
  return {
    'tags': stored.isEmpty ? null : stored,
    'saved': money(saved),
    'tax': money(tax),
    'claimType': claimType,
    'reimbursed': claim ? money(reimbursed) : null,
    'reimbursedDate': claim ? reimbursedDate : null,
    'claimFollowUpDate': pending ? claimFollowUpDate : null,
    'claimSettled': claim && claimSettled ? true : null,
  };
}

/// Every detail field cleared, for income and transfers.
Map<String, Object?> clearedDetailFields() => {
  for (final field in spendingDetailFields) field: null,
};

// ----------------------------------------------------------------- returns --
// Port of localBudgetApi.ts:1240-1310 (`returnExpense`) and
// BudgetReturnSheet.tsx.

enum ReturnOutcome { removed, reduced }

class ReturnPlan {
  const ReturnPlan(this.outcome, this.returned, this.fields);
  final ReturnOutcome outcome;

  /// What actually comes off the spending: min(refund, amount).
  final Money returned;

  /// Patch for a reduced spending; null when the spending is removed.
  final Map<String, Object?>? fields;
}

/// A purchase taken back. All of it (or more) removes the spending; part of it
/// shrinks it with tax scaled to match (rounded half up); the discount is
/// kept. Claims, income and transfers cannot be returned.
ReturnPlan planReturn(BudgetEntity t, Money refund, String returnDate) {
  final errors = <ValidationError>[];
  void error(String code, String field) =>
      errors.add(ValidationError('validation.$code', field));
  if (t.deleted || t.entity != EntityKind.transaction) {
    error('not_found', 'transaction');
  } else if (t.kind != 'expense') {
    error('not_allowed', 'kind');
  } else if (t.isClaim) {
    // "A claim cannot be returned" (localBudgetApi.ts:1263).
    error('not_allowed', 'claimType');
  }
  try {
    refund.validate();
    if (refund.minor <= 0) error('not_positive', 'amount');
    if (refund.currency != t.amount.currency) {
      error('currency_mismatch', 'amount');
    }
  } catch (_) {
    error('invalid_money', 'amount');
  }
  if (!isIsoDate(returnDate)) error('invalid_value', 'returnDate');
  if (errors.isNotEmpty) throw DomainException(errors);

  final before = t.amount.minor;
  if (refund.minor >= before) {
    return ReturnPlan(ReturnOutcome.removed, t.amount, null);
  }
  final after = before - refund.minor;
  final tax = t.fields['tax'] == null ? null : t.tax.minor;
  int? scaledTax;
  if (tax != null && tax != 0) {
    final b = BigInt.from(before);
    scaledTax =
        ((BigInt.from(tax) * BigInt.from(after) * BigInt.two + b) ~/
                (b * BigInt.two))
            .toInt();
  }
  return ReturnPlan(ReturnOutcome.reduced, refund, {
    'amount': Money(after, currency: t.amount.currency).toJson(),
    if (tax != null)
      'tax': scaledTax == null || scaledTax == 0
          ? null
          : Money(scaledTax, currency: t.amount.currency).toJson(),
  });
}

// Port of src/features/budget/returns.ts (findReturnCandidates). The Flutter
// row has no store field, so the RN `vendor` criterion is not ported.

const returnWindowDays = 180;

class ReturnCandidate {
  const ReturnCandidate(this.transaction, this.exact, this.score);
  final BudgetEntity transaction;

  /// Every query word and the amount (±1 minor unit) match.
  final bool exact;
  final double score;
}

int? _dayNumber(String? date) => isIsoDate(date)
    ? DateTime.utc(
            int.parse(date!.substring(0, 4)),
            int.parse(date.substring(5, 7)),
            int.parse(date.substring(8, 10)),
          ).millisecondsSinceEpoch ~/
          86400000
    : null;

List<ReturnCandidate> findReturnCandidates(
  Iterable<BudgetEntity> rows, {
  String text = '',
  int? amountMinor,
  String? date,
  int limit = 20,
}) {
  final queryWords = _words(text);
  final returnDay = _dayNumber(date);
  if (queryWords.isEmpty && amountMinor == null) return const [];
  final out = <ReturnCandidate>[];
  for (final t in rows) {
    if (t.deleted || t.kind != 'expense' || t.isClaim) continue;
    final spentDay = _dayNumber(t.date);
    // Nothing can be returned before it was bought (returns.ts:73-74).
    if (returnDay != null && spentDay != null && spentDay > returnDay) continue;
    final haystack = _fold(
      '${t.fields['payee'] ?? ''} ${t.fields['note'] ?? ''} ${t.tags.join(' ')}',
    );
    final textMatch =
        queryWords.isNotEmpty && queryWords.every(haystack.contains);
    final titleWords = _words('${t.fields['payee'] ?? ''}');
    final partial = queryWords.where(haystack.contains).length;
    final amount = t.amount.minor;
    final amountMatch =
        amountMinor != null && (amount - amountMinor).abs() <= 1;
    final amountFits =
        amountMinor != null && amountMinor > 0 && amountMinor < amount;
    if (queryWords.isNotEmpty && partial == 0 && !amountMatch) continue;
    if (queryWords.isEmpty && !amountMatch) continue;
    var score = 0.0;
    if (textMatch) {
      score += 50;
    } else if (queryWords.isNotEmpty) {
      score += partial / queryWords.length * 25;
    }
    if (textMatch &&
        titleWords.isNotEmpty &&
        queryWords.every((w) => titleWords.any((x) => x.startsWith(w)))) {
      score += 10;
    }
    if (amountMatch) {
      score += 40;
    } else if (amountFits) {
      score += 5;
    }
    if (returnDay != null && spentDay != null) {
      final age = returnDay - spentDay;
      score += age <= returnWindowDays
          ? 10 * (1 - age / returnWindowDays)
          : -10;
    }
    out.add(ReturnCandidate(t, textMatch && amountMatch, score));
  }
  out.sort((a, b) {
    if (a.exact != b.exact) return a.exact ? -1 : 1;
    final score = b.score.compareTo(a.score);
    if (score != 0) return score;
    return _byDateDesc(a.transaction, b.transaction);
  });
  return List.unmodifiable(out.take(limit));
}

// -------------------------------------------------------------- tag usage --

class TagUsage {
  TagUsage(this.key, this.name, this.total, this.firstDate, this.lastDate);
  final String key;

  /// The most recently used spelling.
  String name;
  int count = 1;

  /// Net total of the spendings carrying it (tags.ts:109-110).
  Money total;
  String firstDate, lastDate;
}

/// Every tag in use, most recently used first, then most used, then A–Z
/// (tags.ts:120-156).
List<TagUsage> summarizeTags(Iterable<BudgetEntity> rows) {
  final byKey = <String, TagUsage>{};
  for (final t in rows) {
    if (t.deleted || t.kind != 'expense') continue;
    for (final name in t.tags) {
      final key = name.toLowerCase();
      final usage = byKey[key];
      if (usage == null) {
        byKey[key] = TagUsage(key, name, t.netAmount, t.date, t.date);
        continue;
      }
      usage
        ..count += 1
        ..total = usage.total + t.netAmount;
      if (t.date.compareTo(usage.firstDate) < 0) usage.firstDate = t.date;
      if (t.date.compareTo(usage.lastDate) >= 0) {
        usage
          ..lastDate = t.date
          ..name = name;
      }
    }
  }
  return byKey.values.toList()..sort((a, b) {
    final date = b.lastDate.compareTo(a.lastDate);
    if (date != 0) return date;
    if (a.count != b.count) return b.count - a.count;
    return _fold(a.name).compareTo(_fold(b.name));
  });
}

/// Tags on the selected spendings with how many carry each, most common
/// first (bulkEditSpendings.ts:63-78).
List<({String key, String name, int count})> tagsOnSelection(
  Iterable<BudgetEntity> rows,
  Set<String> selectedIds,
) {
  final byKey = <String, ({String key, String name, int count})>{};
  for (final t in rows) {
    if (!selectedIds.contains(t.id)) continue;
    for (final name in t.tags) {
      final key = name.toLowerCase();
      final entry = byKey[key];
      byKey[key] = (
        key: key,
        name: entry?.name ?? name,
        count: (entry?.count ?? 0) + 1,
      );
    }
  }
  return byKey.values.toList()..sort((a, b) {
    if (a.count != b.count) return b.count - a.count;
    return a.name.compareTo(b.name);
  });
}

// ------------------------------------------------------------------ filters --
// Port of src/screens/budget/spendingFilters.ts.

enum SpendingSort { newest, oldest, amountDesc, amountAsc, name }

const spendingSortLabels = {
  SpendingSort.newest: 'Newest',
  SpendingSort.oldest: 'Oldest',
  SpendingSort.amountDesc: 'Amount ↓',
  SpendingSort.amountAsc: 'Amount ↑',
  SpendingSort.name: 'Name A–Z',
};

/// Stands for spendings with no (known) category (spendingFilters.ts:23).
const uncategorizedKey = '__none__';

class SpendingFilter {
  const SpendingFilter({
    this.query = '',
    this.categoryIds = const {},
    this.tagKeys = const {},
    this.claimTypes = const {},
    this.sort = SpendingSort.newest,
  });
  final String query;
  final Set<String> categoryIds, tagKeys, claimTypes;
  final SpendingSort sort;

  SpendingFilter copyWith({
    String? query,
    Set<String>? categoryIds,
    Set<String>? tagKeys,
    Set<String>? claimTypes,
    SpendingSort? sort,
  }) => SpendingFilter(
    query: query ?? this.query,
    categoryIds: categoryIds ?? this.categoryIds,
    tagKeys: tagKeys ?? this.tagKeys,
    claimTypes: claimTypes ?? this.claimTypes,
    sort: sort ?? this.sort,
  );
}

/// Filter-button badge (spendingFilters.ts:60-68).
int activeFilterCount(SpendingFilter f) =>
    (f.query.trim().isNotEmpty ? 1 : 0) +
    (f.categoryIds.isNotEmpty ? 1 : 0) +
    (f.tagKeys.isNotEmpty ? 1 : 0) +
    (f.claimTypes.isNotEmpty ? 1 : 0) +
    (f.sort != SpendingSort.newest ? 1 : 0);

/// spendingFilters.ts:31-38.
String spendingCategoryKey(String? categoryId, [Set<String>? knownIds]) {
  if (categoryId == null || categoryId.isEmpty) return uncategorizedKey;
  if (knownIds != null &&
      knownIds.isNotEmpty &&
      !knownIds.contains(categoryId)) {
    return uncategorizedKey;
  }
  return categoryId;
}

/// Newest spent date first, then most recently recorded, then id.
int _byDateDesc(BudgetEntity a, BudgetEntity b) {
  final date = b.date.compareTo(a.date);
  if (date != 0) return date;
  final created = b.createdAt.compareTo(a.createdAt);
  return created != 0 ? created : a.id.compareTo(b.id);
}

String _claimSearchText(String? type) {
  if (type == null) return '';
  final label = claimTypeLabels[type] ?? type;
  return '$label ${label}s claim claims insurance';
}

/// Live expenses matching [filter], in its sort order. Every query word must
/// match payee, note, tags, category name or claim words; categories, tags
/// and claim types each match ANY selected value (spendingFilters.ts:96-138).
List<BudgetEntity> applySpendingFilter(
  Iterable<BudgetEntity> rows,
  SpendingFilter filter, {
  Set<String>? knownCategoryIds,
  Map<String, String> categoryNames = const {},
}) {
  final words = _words(filter.query);
  final filtered = rows.where((t) {
    if (t.deleted || t.kind != 'expense') return false;
    if (filter.categoryIds.isNotEmpty &&
        !filter.categoryIds.contains(
          spendingCategoryKey(t.categoryId, knownCategoryIds),
        )) {
      return false;
    }
    final tags = t.tags;
    if (filter.tagKeys.isNotEmpty &&
        !tags.any((tag) => filter.tagKeys.contains(tag.toLowerCase()))) {
      return false;
    }
    if (filter.claimTypes.isNotEmpty &&
        !filter.claimTypes.contains(t.claimType)) {
      return false;
    }
    if (words.isEmpty) return true;
    final haystack = _fold(
      '${t.fields['payee'] ?? ''} ${t.fields['note'] ?? ''} '
      '${tags.join(' ')} ${categoryNames[t.categoryId] ?? ''} '
      '${_claimSearchText(t.claimType)}',
    );
    return words.every(haystack.contains);
  }).toList()..sort(_byDateDesc);
  int byName(BudgetEntity a, BudgetEntity b) =>
      _fold('${a.fields['payee'] ?? ''}')
          .compareTo(_fold('${b.fields['payee'] ?? ''}'));
  switch (filter.sort) {
    case SpendingSort.newest:
      break;
    case SpendingSort.oldest:
      return List.unmodifiable(filtered.reversed);
    case SpendingSort.amountDesc:
      filtered.sort((a, b) {
        final v = b.netAmount.minor.compareTo(a.netAmount.minor);
        return v != 0 ? v : _byDateDesc(a, b);
      });
    case SpendingSort.amountAsc:
      filtered.sort((a, b) {
        final v = a.netAmount.minor.compareTo(b.netAmount.minor);
        return v != 0 ? v : _byDateDesc(a, b);
      });
    case SpendingSort.name:
      filtered.sort((a, b) {
        final v = byName(a, b);
        return v != 0 ? v : _byDateDesc(a, b);
      });
  }
  return List.unmodifiable(filtered);
}

// --------------------------------------------------------------- discounts --

/// Month totals of discounts saved and tax paid on live expenses (RN
/// api/budget.ts:183 `savedCents`; assistant monthOverview.ts:49).
({Money saved, Money tax}) spendingExtras(BudgetView view, String month) {
  if (!isMonth(month)) throw ArgumentError('invalid month $month');
  var saved = Money(0, currency: view.currency);
  var tax = Money(0, currency: view.currency);
  for (final t in view.transactions) {
    if (t.deleted || t.kind != 'expense' || !t.date.startsWith('$month-')) {
      continue;
    }
    saved += t.saved;
    tax += t.tax;
  }
  return (saved: saved, tax: tax);
}

// ------------------------------------------------------------- bulk edits --
// Port of src/screens/budget/bulkEditSpendings.ts. The RN `store` edit has no
// Flutter field to target and is not ported.

sealed class BulkEdit {
  const BulkEdit();
}

/// RN `name`: the visible name, here the payee.
class BulkRename extends BulkEdit {
  const BulkRename(this.payee);
  final String payee;
}

class BulkCategory extends BulkEdit {
  const BulkCategory(this.categoryId);
  final String categoryId;
}

class BulkDate extends BulkEdit {
  const BulkDate(this.date);
  final String date;
}

/// Tags merge rather than set: add joins each row's own tags, remove takes
/// those off (bulkEditSpendings.ts:15-20).
class BulkTags extends BulkEdit {
  const BulkTags({this.add = const [], this.remove = const []});
  final List<String> add, remove;
}

/// The patch one bulk edit sends for every row, or null when not applicable
/// (blank name; tags apply per row) (bulkEditSpendings.ts:35-52).
Map<String, Object?>? bulkEditPatch(BulkEdit edit) => switch (edit) {
  BulkRename(:final payee) =>
    payee.trim().isEmpty ? null : {'payee': payee.trim()},
  BulkCategory(:final categoryId) => {'categoryId': categoryId},
  BulkDate(:final date) => {'date': date},
  BulkTags() => null,
};

/// The tag change a bulk edit asks for, or null when it changes nothing
/// (bulkEditSpendings.ts:55-60).
({List<String> add, List<String> remove})? bulkTagChange(BulkEdit edit) {
  if (edit is! BulkTags) return null;
  final add = normalizeTags(edit.add);
  final remove = normalizeTags(edit.remove);
  return add.isEmpty && remove.isEmpty ? null : (add: add, remove: remove);
}

// ---------------------------------------------------------------- actions --

/// Spending actions written through the controller's durable op log.
extension SpendingActions on BudgetController {
  BudgetEntity _liveExpense(String id) {
    final row = view.transactions
        .where((t) => t.id == id && !t.deleted && t.kind == 'expense')
        .firstOrNull;
    if (row == null) {
      throw DomainException([
        const ValidationError('validation.not_found', 'transaction'),
      ]);
    }
    return row;
  }

  /// Records a return on one spending (localBudgetApi.ts:1249-1310).
  Future<ReturnPlan> returnTransaction(
    String id,
    Money refund,
    String returnDate,
  ) async {
    final row = view.transactions.where((t) => t.id == id).firstOrNull;
    if (row == null) {
      throw DomainException([
        const ValidationError('validation.not_found', 'transaction'),
      ]);
    }
    final plan = planReturn(row, refund, returnDate);
    await edit(
      entity: EntityKind.transaction,
      id: id,
      fields: plan.fields,
      delete: plan.outcome == ReturnOutcome.removed,
    );
    return plan;
  }

  /// Applies one bulk edit to every selected spending in one durable write.
  /// Returns how many rows changed; an inapplicable edit writes nothing.
  Future<int> bulkEditSpendings(Set<String> ids, BulkEdit edit) async {
    if (ids.isEmpty) return 0;
    final rows = [for (final id in ids.toList()..sort()) _liveExpense(id)];
    final edits = <BudgetEdit>[];
    if (edit is BulkTags) {
      final change = bulkTagChange(edit);
      if (change == null) return 0;
      final removeKeys = {for (final t in change.remove) t.toLowerCase()};
      // Household spelling per key so "bathroom" files under "Bathroom"
      // (localBudgetApi.ts:1124-1132).
      final spelling = <String, String>{};
      for (final t in view.transactions.where((t) => !t.deleted)) {
        for (final tag in t.tags) {
          spelling.putIfAbsent(tag.toLowerCase(), () => tag);
        }
      }
      for (final row in rows) {
        final current = row.tags;
        final next = normalizeTags([
          ...current.where((t) => !removeKeys.contains(t.toLowerCase())),
          for (final t in change.add) spelling[t.toLowerCase()] ?? t,
        ]);
        if (next.length == current.length &&
            Iterable.generate(next.length)
                .every((i) => next[i] == current[i])) {
          continue;
        }
        edits.add((
          entity: EntityKind.transaction,
          id: row.id,
          fields: {'tags': next.isEmpty ? null : next},
          delete: false,
        ));
      }
    } else {
      final patch = bulkEditPatch(edit);
      if (patch == null) return 0;
      if (edit is BulkDate && !isIsoDate(edit.date)) {
        throw DomainException([
          const ValidationError('validation.invalid_value', 'date'),
        ]);
      }
      if (edit is BulkCategory &&
          !view.categories.any(
            (c) => c.id == edit.categoryId && !c.deleted && !c.archived,
          )) {
        throw DomainException([
          const ValidationError('validation.invalid_value', 'categoryId'),
        ]);
      }
      for (final row in rows) {
        if (patch.entries.every((e) => row.fields[e.key] == e.value)) continue;
        edits.add((
          entity: EntityKind.transaction,
          id: row.id,
          fields: patch,
          delete: false,
        ));
      }
    }
    await editBatch(edits);
    return edits.length;
  }

  /// Deletes every selected spending in one durable write.
  Future<int> bulkDeleteSpendings(Set<String> ids) async {
    if (ids.isEmpty) return 0;
    final rows = [for (final id in ids.toList()..sort()) _liveExpense(id)];
    await editBatch([
      for (final row in rows)
        (
          entity: EntityKind.transaction,
          id: row.id,
          fields: null,
          delete: true,
        ),
    ]);
    return rows.length;
  }
}

// ----------------------------------------------------------------- helpers --

const _accents = {
  'à': 'a', 'á': 'a', 'â': 'a', 'ã': 'a', 'ä': 'a', 'å': 'a', //
  'ç': 'c', 'è': 'e', 'é': 'e', 'ê': 'e', 'ë': 'e', //
  'ì': 'i', 'í': 'i', 'î': 'i', 'ï': 'i', 'ñ': 'n', //
  'ò': 'o', 'ó': 'o', 'ô': 'o', 'õ': 'o', 'ö': 'o', //
  'ù': 'u', 'ú': 'u', 'û': 'u', 'ü': 'u', 'ý': 'y', 'ÿ': 'y',
};

/// Lower-case with common Latin accents removed; RN strips combining marks
/// after NFD (spendingFilters.ts:70-75), which Dart core cannot do in general.
String _fold(String text) {
  final lower = text.toLowerCase();
  final out = StringBuffer();
  for (final rune in lower.runes) {
    final char = String.fromCharCode(rune);
    out.write(_accents[char] ?? char);
  }
  return out.toString();
}

List<String> _words(String text) =>
    _fold(text)
        .trim()
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .toList();
