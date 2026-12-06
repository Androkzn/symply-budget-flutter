// Display formatting that matches the reference RN app.
//
// Money: RN src/utils/money.ts formatMoney + src/config/currencies.ts
// SUPPORTED_CURRENCIES. Default 0 decimals ("$2,000", "-$2,334"); screens that
// RN formats with `decimals: 2` (mortgage, pension entry, receipts, tax,
// claims) pass `decimals: 2`. The display currency (the household's) shows its
// local symbol; another currency shows its own symbol, prefixed with two code
// letters when that symbol collides with the display currency's ("US$").
//
// Dates: RN `toLocaleDateString(undefined, {month: 'short', day: 'numeric'})`
// (BudgetSpendingsView.tsx) → "Nov 30"; with `year: 'numeric'`
// (BudgetAllSpendingScreen.tsx) → "Nov 30, 2026"; month headers
// "December 2026". Formatted for the en locale, as the RN build ships.

import '../domain/money.dart';

class _Currency {
  const _Currency(this.symbol, this.localSymbol, this.locale, this.digits);
  final String symbol;
  final String localSymbol;
  final String locale;
  final int digits;
}

// RN src/config/currencies.ts SUPPORTED_CURRENCIES (code → symbol,
// localSymbol, locale, decimalDigits).
const Map<String, _Currency> _currencies = {
  'USD': _Currency(r'$', r'$', 'en-US', 2),
  'CAD': _Currency(r'CA$', r'$', 'en-CA', 2),
  'EUR': _Currency('€', '€', 'en-IE', 2),
  'GBP': _Currency('£', '£', 'en-GB', 2),
  'AUD': _Currency(r'A$', r'$', 'en-AU', 2),
  'JPY': _Currency('¥', '¥', 'ja-JP', 0),
  'CNY': _Currency('¥', '¥', 'zh-CN', 2),
  'INR': _Currency('₹', '₹', 'en-IN', 2),
  'CHF': _Currency('CHF', 'CHF', 'de-CH', 2),
  'MXN': _Currency(r'MX$', r'$', 'es-MX', 2),
  'BRL': _Currency(r'R$', r'R$', 'pt-BR', 2),
};

// RN resolveCurrency: unknown codes fall back to USD.
_Currency _resolve(String? code) => _currencies[code] ?? _currencies['USD']!;

/// RN money.ts displaySymbol: [code] as shown when [displayCurrency] is the
/// user's currency.
String moneySymbol(String code, {String? displayCurrency}) {
  final currency = _resolve(code);
  final selected = _resolve(displayCurrency ?? code);
  if (identical(currency, selected)) return currency.localSymbol;
  if (currency.symbol == selected.localSymbol) {
    return '${code.substring(0, 2)}${currency.symbol}';
  }
  return currency.symbol;
}

/// RN formatMoney for a [Money] value (minor units of its own currency).
///
/// [decimals] is capped by the currency's digits, as RN maxDecimals does.
/// Rounds half away from zero like `Number.toLocaleString`.
String formatMoney(
  Money money, {
  int decimals = 0,
  String? displayCurrency,
  bool abbreviate = false,
}) {
  final currency = _resolve(money.currency);
  final symbol = moneySymbol(money.currency, displayCurrency: displayCurrency);
  final exponent = Money.exponents[money.currency] ?? currency.digits;
  final sign = money.minor < 0 ? '-' : '';
  final absMinor = money.minor.abs();
  var unit = 1;
  for (var i = 0; i < exponent; i++) {
    unit *= 10;
  }
  if (abbreviate && absMinor >= 1000 * unit) {
    final thousands = absMinor / unit / 1000;
    final shown = thousands >= 10
        ? thousands.round().toString()
        : ((thousands * 10).round() / 10).toStringAsFixed(1);
    return '$sign$symbol${shown}k';
  }
  final digits = decimals < currency.digits ? decimals : currency.digits;
  final shownDigits = digits < exponent ? digits : exponent;
  var scale = 1;
  for (var i = 0; i < exponent - shownDigits; i++) {
    scale *= 10;
  }
  // Half away from zero on the absolute value.
  final scaled = (absMinor + scale ~/ 2) ~/ scale;
  var whole = scaled;
  var fraction = '';
  if (shownDigits > 0) {
    var div = 1;
    for (var i = 0; i < shownDigits; i++) {
      div *= 10;
    }
    whole = scaled ~/ div;
    fraction = (scaled % div).toString().padLeft(shownDigits, '0');
  }
  final body = _group(whole.toString(), currency.locale);
  final decimalMark = currency.locale == 'pt-BR' ? ',' : '.';
  return '$sign$symbol$body${fraction.isEmpty ? '' : '$decimalMark$fraction'}';
}

/// Same as [formatMoney] for minor units of [currency].
String formatMinor(
  int minor,
  String currency, {
  int decimals = 0,
  String? displayCurrency,
}) => formatMoney(
  Money(minor, currency: currency),
  decimals: decimals,
  displayCurrency: displayCurrency,
);

String _group(String digits, String locale) {
  final separator = switch (locale) {
    'de-CH' => '’',
    'pt-BR' => '.',
    _ => ',',
  };
  if (locale == 'en-IN' && digits.length > 3) {
    // Indian grouping: last three digits, then groups of two.
    final head = digits.substring(0, digits.length - 3);
    final tail = digits.substring(digits.length - 3);
    final parts = <String>[];
    for (var end = head.length; end > 0; end -= 2) {
      parts.insert(0, head.substring(end - 2 < 0 ? 0 : end - 2, end));
    }
    return '${parts.join(separator)}$separator$tail';
  }
  final out = StringBuffer();
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) out.write(separator);
    out.write(digits[i]);
  }
  return out.toString();
}

const _shortMonths = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

const _longMonths = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];

/// "Nov 30" (RN BudgetSpendingsView.tsx list rows).
String formatMonthDay(DateTime date) =>
    '${_shortMonths[date.month - 1]} ${date.day}';

/// "Nov 30, 2026" (RN BudgetAllSpendingScreen.tsx / BudgetClaimsScreen.tsx).
String formatMonthDayYear(DateTime date) =>
    '${formatMonthDay(date)}, ${date.year}';

/// "December 2026" (RN month navigator headers).
String formatMonthYear(int year, int month) =>
    '${_longMonths[month - 1]} $year';

/// Parses an ISO `yyyy-MM-dd` calendar date and formats it like
/// [formatMonthDay]; returns [iso] unchanged when it is not a date.
String formatIsoMonthDay(String iso, {bool withYear = false}) {
  final parsed = DateTime.tryParse(iso);
  if (parsed == null) return iso;
  return withYear ? formatMonthDayYear(parsed) : formatMonthDay(parsed);
}
