import '../domain/budget.dart';

/// Deterministic savings import: pasted CSV or "label amount" lines become a
/// reviewable draft; nothing is written until the member confirms
/// (SB-AI-2). Port of RN `e112797`
/// `src/features/budget/local/ai/parseSavingsText.ts` (the local ladder's
/// first rung). Two deliberate differences, both for SB-BUD-1:
///  * amounts are parsed as exact decimals and rounded half-up to the
///    currency's minor unit, not via `parseFloat(x) * 100` (no float drift);
///  * "today" is supplied by the caller rather than read from the clock.
enum SavingsImportScope { all, income, spending, recurring }

class DraftIncome {
  const DraftIncome(this.label, this.amount, this.date);
  final String label;
  final int amount;
  final String date;

  /// RN drafts carry `source_type: 'other'` (parseSavingsText.ts:85, 131).
  String get sourceType => 'other';
}

class DraftSpending {
  const DraftSpending(this.label, this.amount, this.date, this.categoryName);
  final String label;
  final int amount;
  final String date;
  final String? categoryName;
}

class DraftRecurring {
  const DraftRecurring(this.label, this.amount, this.groupLabel);
  final String label;
  final int amount;

  /// The CSV category column doubles as the group (parseSavingsText.ts:99-101).
  final String? groupLabel;
}

class SavingsImportDraft {
  const SavingsImportDraft({
    this.income = const [],
    this.spending = const [],
    this.recurring = const [],
  });
  final List<DraftIncome> income;
  final List<DraftSpending> spending;
  final List<DraftRecurring> recurring;
  bool get isEmpty => income.isEmpty && spending.isEmpty && recurring.isEmpty;
  int get length => income.length + spending.length + recurring.length;
}

/// JavaScript `parseFloat` on the cleaned text (parseSavingsText.ts:3-9), but
/// exact: the longest decimal prefix, rounded half-up to [exponent] places.
/// Null for no number or a negative one.
int? parseImportAmount(String raw, {int exponent = 2}) {
  final cleaned = raw.replaceAll(RegExp(r'[^0-9.\-]'), '');
  final m = RegExp(r'^(-?)(\d*)(?:\.(\d*))?').firstMatch(cleaned);
  if (m == null) return null;
  final whole = m[2] ?? '', frac = m[3] ?? '';
  if (whole.isEmpty && frac.isEmpty) return null;
  final padded = frac.padRight(exponent + 1, '0');
  var value = BigInt.parse(
    '${whole.isEmpty ? '0' : whole}${padded.substring(0, exponent)}',
  );
  // Half-up on the first dropped digit is exact for a decimal literal.
  if (padded.codeUnitAt(exponent) >= 0x35) value += BigInt.one;
  if (m[1] == '-' && value > BigInt.zero) return null;
  if (value > BigInt.from(Money.maxMinor)) return null;
  return value.toInt();
}

List<String> _csvRow(String line) {
  final cells = <String>[];
  final current = StringBuffer();
  var quoted = false;
  for (final ch in line.split('')) {
    if (ch == '"') {
      quoted = !quoted;
    } else if (ch == ',' && !quoted) {
      cells.add(current.toString().trim());
      current.clear();
    } else {
      current.write(ch);
    }
  }
  cells.add(current.toString().trim());
  return cells;
}

int _find(List<String> header, String pattern) =>
    header.indexWhere((h) => RegExp(pattern).hasMatch(h));

/// parseSavingsText.ts:38-161, rule for rule.
SavingsImportDraft parseSavingsText(
  String text, {
  required String today,
  SavingsImportScope scope = SavingsImportScope.all,
  int exponent = 2,
}) {
  final income = <DraftIncome>[];
  final spending = <DraftSpending>[];
  final recurring = <DraftRecurring>[];
  final rows = text
      .split(RegExp(r'\r?\n'))
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty)
      .toList();
  SavingsImportDraft done() => SavingsImportDraft(
    income: List.unmodifiable(income),
    spending: List.unmodifiable(spending),
    recurring: List.unmodifiable(recurring),
  );
  if (rows.isEmpty) return done();
  final all = scope == SavingsImportScope.all;

  final header = _csvRow(rows.first).map((h) => h.toLowerCase()).toList();
  final csv =
      header.any(
        (h) =>
            RegExp('amount|income|spending|label|payee|category').hasMatch(h),
      ) &&
      rows.length > 1;
  if (csv) {
    final amountIdx = _find(header, 'amount|value|total');
    final labelIdx = _find(header, 'label|name|description|payee|source');
    final categoryIdx = _find(header, 'category|group');
    final dateIdx = _find(header, 'date|period');
    final typeIdx = _find(header, 'type|bucket|kind');
    String? cell(List<String> cells, int i) =>
        i >= 0 && i < cells.length ? cells[i] : null;
    for (final row in rows.skip(1)) {
      final cells = _csvRow(row);
      final label = (labelIdx >= 0 ? cell(cells, labelIdx) : cells.first)
          ?.trim();
      final rawAmount = amountIdx >= 0 ? cell(cells, amountIdx) : cells.last;
      final amount = rawAmount == null || rawAmount.isEmpty
          ? null
          : parseImportAmount(rawAmount, exponent: exponent);
      if (label == null || label.isEmpty || amount == null || amount <= 0) {
        continue;
      }
      final bucket = (cell(cells, typeIdx) ?? '').toLowerCase();
      final rawCategory = cell(cells, categoryIdx)?.trim();
      final category = rawCategory == null || rawCategory.isEmpty
          ? null
          : rawCategory;
      final rawDate = cell(cells, dateIdx);
      final date =
          rawDate != null && RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(rawDate)
          ? rawDate
          : today;
      final isRecurring = RegExp(
        'recurring|monthly|bill|payment|mortgage|rent|utility|subscription',
      ).hasMatch('$bucket $label ${category ?? ''}'.toLowerCase());
      if ((scope == SavingsImportScope.income || all) &&
          (bucket.contains('income') ||
              RegExp('payroll|salary|deposit|pay')
                  .hasMatch(label.toLowerCase()))) {
        income.add(DraftIncome(label, amount, date));
        continue;
      }
      if ((scope == SavingsImportScope.recurring || all) && isRecurring) {
        recurring.add(DraftRecurring(label, amount, category));
        continue;
      }
      if (scope == SavingsImportScope.spending || all) {
        spending.add(DraftSpending(label, amount, date, category));
      }
    }
    return done();
  }

  final line = RegExp(r'^(.+?)\s+[\$]?\s*(\d+(?:\.\d{2})?)\s*$');
  for (final row in rows) {
    final m = line.firstMatch(row);
    if (m == null) continue;
    final label = m[1]!.trim();
    final amount = parseImportAmount(m[2]!, exponent: exponent);
    if (label.isEmpty || amount == null || amount <= 0) continue;
    final lower = label.toLowerCase();
    if ((scope == SavingsImportScope.income || all) &&
        RegExp('payroll|salary|deposit|income').hasMatch(lower)) {
      income.add(DraftIncome(label, amount, today));
    } else if ((scope == SavingsImportScope.recurring || all) &&
        RegExp(
          'rent|mortgage|utility|insurance|phone|internet|subscription|monthly',
        ).hasMatch(lower)) {
      recurring.add(DraftRecurring(label, amount, null));
    } else if (scope == SavingsImportScope.spending || all) {
      spending.add(DraftSpending(label, amount, today, null));
    }
  }
  return done();
}
