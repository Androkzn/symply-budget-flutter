// SB-AI-2: the purchase date of a receipt, read from what the paper PRINTS.
// Port of RN e112797 packages/contracts/src/receipt-date.ts (the same rules
// run on the Worker). Pure; no clock of its own (callers pass `now`).

/// How far back a printed date is still believed (receipt-date.ts:36).
const int receiptDateMaxAgeMonths = 13;

/// Countries whose all-numeric dates are month-first. Canada is absent on
/// purpose: its chains print both orders (receipt-date.ts:45).
const Set<String> _monthFirstCountries = {'US', 'PR', 'GU', 'VI', 'AS', 'MP'};

/// Countries with no reliable convention: the recency rule decides.
const Set<String> _mixedOrderCountries = {'CA'};

/// English and French month words, no diacritics. An exact word list, not a
/// prefix match: "MARGARINE 2 25" is a product line (receipt-date.ts:57-80).
final Map<String, int> _monthWords = () {
  const table = <int, String>{
    1: 'JAN JANUARY JANV JANVIER',
    2: 'FEB FEBRUARY FEV FEVR FEVRIER',
    3: 'MAR MARCH MARS',
    4: 'APR APRIL AVR AVRIL',
    5: 'MAY MAI',
    6: 'JUN JUNE JUIN',
    7: 'JUL JULY JUIL JUILLET',
    8: 'AUG AUGUST AOU AOUT',
    9: 'SEP SEPT SEPTEMBER SEPTEMBRE',
    10: 'OCT OCTOBER OCTOBRE',
    11: 'NOV NOVEMBER NOVEMBRE',
    12: 'DEC DECEMBER DECEMBRE',
  };
  return {
    for (final e in table.entries)
      for (final w in e.value.split(' ')) w: e.key,
  };
}();

final RegExp _isoDate = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$');
final RegExp _yearFirst = RegExp(
  r'(?:^|\D)(\d{4})[-/.](\d{1,2})[-/.](\d{1,2})(?!\d)',
);
final RegExp _dayMonthName = RegExp(
  r'(?:^|[^0-9A-Z])(\d{1,2})(?:ST|ND|RD|TH)?[\s\-./,]*([A-Z]{3,9})\.?[\s\-./,]*(\d{4}|\d{2})(?!\d)',
);
final RegExp _monthNameDay = RegExp(
  r'(?:^|[^A-Z])([A-Z]{3,9})\.?[\s\-./,]*(\d{1,2})(?:ST|ND|RD|TH)?[\s\-./,]+(\d{4}|\d{2})(?!\d)',
);
final RegExp _numeric = RegExp(
  r'(?:^|\D)(\d{1,2})[-/.](\d{1,2})[-/.](\d{4}|\d{2})(?!\d)',
);

/// Why the date is what it is (receipt-date.ts:93-101).
enum ReceiptDateBasis { printed, printedAmbiguous, model, none }

class ResolvedReceiptDate {
  const ResolvedReceiptDate(this.date, this.basis);

  /// `YYYY-MM-DD`, or null when nothing usable was found.
  final String? date;
  final ReceiptDateBasis basis;
}

class PrintedReceiptDate {
  const PrintedReceiptDate(this.date, {required this.ambiguous});
  final String date;
  final bool ambiguous;
}

const _diacritics = {
  'À': 'A',
  'Á': 'A',
  'Â': 'A',
  'Ã': 'A',
  'Ä': 'A',
  'Å': 'A',
  'Ç': 'C',
  'È': 'E',
  'É': 'E',
  'Ê': 'E',
  'Ë': 'E',
  'Ì': 'I',
  'Í': 'I',
  'Î': 'I',
  'Ï': 'I',
  'Ñ': 'N',
  'Ò': 'O',
  'Ó': 'O',
  'Ô': 'O',
  'Õ': 'O',
  'Ö': 'O',
  'Ù': 'U',
  'Ú': 'U',
  'Û': 'U',
  'Ü': 'U',
  'Ý': 'Y',
  'Ÿ': 'Y',
};

/// Upper-case and strip accents (the RN `normalize('NFD')` + mark removal,
/// for the Latin letters a Canadian or European receipt prints).
String _fold(String value) {
  final up = value.toUpperCase();
  final b = StringBuffer();
  for (final r in up.runes) {
    final ch = String.fromCharCode(r);
    b.write(_diacritics[ch] ?? ch);
  }
  return b.toString();
}

int _fullYear(String raw) {
  final n = int.parse(raw);
  return raw.length == 2 ? 2000 + n : n;
}

/// A real calendar day as a local-midnight DateTime, or null (31 Feb, month 13).
DateTime? _calendarDate(int year, int month, int day) {
  if (month < 1 || month > 12 || day < 1 || day > 31) return null;
  final date = DateTime(year, month, day);
  if (date.year != year || date.month != month || date.day != day) return null;
  return date;
}

String _toYmd(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// Not in the future (a day of timezone slack) and not older than the window.
bool _isPlausible(DateTime date, DateTime now) {
  if (date.isAfter(now.add(const Duration(days: 1)))) return false;
  final oldest = DateTime(
    now.year,
    now.month - receiptDateMaxAgeMonths,
    now.day,
  );
  return !date.isBefore(oldest);
}

DateTime? _plausible(int year, int month, int day, DateTime now) {
  final date = _calendarDate(year, month, day);
  return date != null && _isPlausible(date, now) ? date : null;
}

/// receipt-date.ts:149-250 `parsePrintedReceiptDate`. Null means "no opinion".
PrintedReceiptDate? parsePrintedReceiptDate(
  String? printed, {
  String? country,
  required DateTime now,
}) {
  if (printed == null || printed.isEmpty) return null;
  final text = _fold(printed);

  final ymd = _yearFirst.firstMatch(text);
  if (ymd != null) {
    final date = _plausible(
      int.parse(ymd[1]!),
      int.parse(ymd[2]!),
      int.parse(ymd[3]!),
      now,
    );
    return date == null
        ? null
        : PrintedReceiptDate(_toYmd(date), ambiguous: false);
  }

  for (final (pattern, dayIdx, monthIdx) in [
    (_dayMonthName, 1, 2),
    (_monthNameDay, 2, 1),
  ]) {
    for (final hit in pattern.allMatches(text)) {
      final month = _monthWords[hit[monthIdx]!];
      if (month == null) continue;
      final date = _plausible(
        _fullYear(hit[3]!),
        month,
        int.parse(hit[dayIdx]!),
        now,
      );
      return date == null
          ? null
          : PrintedReceiptDate(_toYmd(date), ambiguous: false);
    }
  }

  final numeric = _numeric.firstMatch(text);
  if (numeric == null) return null;
  final a = int.parse(numeric[1]!);
  final b = int.parse(numeric[2]!);
  final c = numeric[3]!;

  final year = _fullYear(c);
  final monthFirst = _plausible(year, a, b, now);
  final dayFirst = _plausible(year, b, a, now);

  // YY/MM/DD, only when neither day/month order works (receipt-date.ts:216).
  if (monthFirst == null && dayFirst == null && c.length == 2) {
    final date = _plausible(2000 + a, b, int.parse(c), now);
    return date == null
        ? null
        : PrintedReceiptDate(_toYmd(date), ambiguous: false);
  }

  // One reading only, or both orders agree (receipt-date.ts:224).
  if (monthFirst == null || dayFirst == null || a == b) {
    final date = monthFirst ?? dayFirst;
    return date == null
        ? null
        : PrintedReceiptDate(_toYmd(date), ambiguous: false);
  }

  final cc = country?.trim().toUpperCase() ?? '';
  final DateTime date;
  if (_monthFirstCountries.contains(cc)) {
    date = monthFirst;
  } else if (cc.isNotEmpty && !_mixedOrderCountries.contains(cc)) {
    date = dayFirst;
  } else {
    // Mixed or unknown convention: the reading nearest today (the later one,
    // as neither is in the future).
    date = !monthFirst.isBefore(dayFirst) ? monthFirst : dayFirst;
  }
  return PrintedReceiptDate(_toYmd(date), ambiguous: true);
}

/// receipt-date.ts:262-282 `resolveReceiptPurchaseDate`: the printed string
/// wins when it parses, else the model's ISO reading on shape alone.
ResolvedReceiptDate resolveReceiptPurchaseDate({
  String? printed,
  String? iso,
  String? country,
  required DateTime now,
}) {
  final parsed = parsePrintedReceiptDate(printed, country: country, now: now);
  if (parsed != null) {
    return ResolvedReceiptDate(
      parsed.date,
      parsed.ambiguous
          ? ReceiptDateBasis.printedAmbiguous
          : ReceiptDateBasis.printed,
    );
  }
  final m = iso == null ? null : _isoDate.firstMatch(iso.trim());
  if (m != null &&
      _calendarDate(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!)) !=
          null) {
    return ResolvedReceiptDate(m[0], ReceiptDateBasis.model);
  }
  return const ResolvedReceiptDate(null, ReceiptDateBasis.none);
}
