// SB-AI-2: which currency a scanned receipt is in, and what converting it
// means. Port of RN e112797 src/config/currencies.ts (normalizeCurrencyCode
// :148, currencyForCountry :195), src/screens/budget/receiptCurrencyChoice.ts
// (resolveScanCurrency), src/utils/currencyConversion.ts (parseRate,
// convertCents, needsConversion) and the Worker's receipt/currency.ts.
//
// The exchange-rate SERVICE (RN `@services/exchangeRates getExchangeRate`) has
// no operation in specification/openapi.yaml, so nothing here fetches a rate:
// a rate is only ever one the member typed. Without one a foreign receipt
// stays rejected at confirm (`exchange_rate_required`).

/// Currencies the ecosystem can display (currencies.ts CURRENCY_BY_CODE).
const Set<String> receiptSupportedCurrencies = {
  'USD',
  'CAD',
  'EUR',
  'GBP',
  'AUD',
  'JPY',
  'CNY',
  'INR',
  'CHF',
  'MXN',
  'BRL',
};

const Map<String, String> _aliases = {
  'us\$': 'USD',
  'us': 'USD',
  'ca\$': 'CAD',
  'c\$': 'CAD',
  '€': 'EUR',
  '£': 'GBP',
  'a\$': 'AUD',
  'rmb': 'CNY',
  '₹': 'INR',
  'mx\$': 'MXN',
  'r\$': 'BRL',
};

/// A loose code/symbol -> supported currency, or null. A bare "$" is
/// deliberately nothing: USD, CAD, AUD and MXN all print it, so guessing would
/// silently convert a domestic receipt (currencies.ts:131-146).
String? normalizeReceiptCurrency(String? raw) {
  final key = raw?.trim().toLowerCase();
  if (key == null || key.isEmpty) return null;
  final up = key.toUpperCase();
  if (receiptSupportedCurrencies.contains(up)) return up;
  return _aliases[key];
}

const Map<String, String> _countryCurrency = {
  'US': 'USD', 'USA': 'USD', 'CA': 'CAD', 'CAN': 'CAD',
  'GB': 'GBP', 'UK': 'GBP', 'GBR': 'GBP', 'AU': 'AUD', 'AUS': 'AUD',
  'JP': 'JPY', 'JPN': 'JPY', 'CN': 'CNY', 'CHN': 'CNY',
  'IN': 'INR', 'IND': 'INR', 'CH': 'CHF', 'CHE': 'CHF',
  'MX': 'MXN', 'MEX': 'MXN', 'BR': 'BRL', 'BRA': 'BRL',
  // Eurozone.
  'AT': 'EUR', 'BE': 'EUR', 'HR': 'EUR', 'CY': 'EUR', 'EE': 'EUR',
  'FI': 'EUR', 'FR': 'EUR', 'DE': 'EUR', 'GR': 'EUR', 'IE': 'EUR',
  'IT': 'EUR', 'LV': 'EUR', 'LT': 'EUR', 'LU': 'EUR', 'MT': 'EUR',
  'NL': 'EUR', 'PT': 'EUR', 'SK': 'EUR', 'SI': 'EUR', 'ES': 'EUR',
};

String? currencyForCountry(String? country) {
  final key = country?.trim().toUpperCase();
  if (key == null || key.isEmpty) return null;
  return _countryCurrency[key];
}

/// receiptCurrencyChoice.ts `resolveScanCurrency`: printed currency decides;
/// else the store's country, but only when it disagrees with a KNOWN home
/// country; else the member's own currency (conversion becomes a no-op).
/// Being too cautious costs a tap; being too confident silently multiplies a
/// whole shop by an exchange rate.
String resolveScanCurrency({
  String? printed,
  String? receiptCountry,
  String? memberCountry,
  required String memberCurrency,
}) {
  final p = normalizeReceiptCurrency(printed);
  if (p != null) return p;
  final rc = receiptCountry?.trim().toUpperCase();
  final mc = memberCountry?.trim().toUpperCase();
  if (rc != null && rc.isNotEmpty && mc != null && mc.isNotEmpty && rc != mc) {
    final abroad = currencyForCountry(rc);
    if (abroad != null) return abroad;
  }
  return memberCurrency;
}

/// currencyConversion.ts `needsConversion`.
bool needsConversion(String? from, String? to) =>
    from != null &&
    to != null &&
    from.isNotEmpty &&
    to.isNotEmpty &&
    from != to;

/// An exact decimal exchange rate (multiply a `from` amount by it), kept as a
/// ratio so no floating point touches money. Only [ExchangeRate.parse] makes
/// one.
class ExchangeRate {
  const ExchangeRate._(this.numerator, this.denominator);
  final BigInt numerator;
  final BigInt denominator;

  /// currencyConversion.ts:40-60 `parseRate`: a plain decimal with either
  /// separator ("1.37", "1,37"). Null when unusable: not a number, or outside
  /// the 0.0001..100000 band (a rate left at 0 is a typo, not a currency).
  static ExchangeRate? parse(String? input) {
    final cleaned = input?.trim().replaceFirst(',', '.');
    if (cleaned == null || cleaned.isEmpty) return null;
    if (!RegExp(r'^\d*\.?\d+$').hasMatch(cleaned)) return null;
    final dot = cleaned.indexOf('.');
    final digits = dot < 0 ? cleaned : cleaned.replaceFirst('.', '');
    final scale = dot < 0 ? 0 : cleaned.length - dot - 1;
    final num = BigInt.parse(digits);
    final den = BigInt.from(10).pow(scale);
    // MIN_RATE 0.0001 <= num/den <= MAX_RATE 100000.
    if (num * BigInt.from(10000) < den) return null;
    if (num > den * BigInt.from(100000)) return null;
    return ExchangeRate._(num, den);
  }
}

/// currencyConversion.ts:81-95 `convertCents`, in each currency's own minor
/// unit: source minor units -> target minor units, rounded half up, one line at
/// a time (never a running total, so the lines keep adding up). RN stores yen
/// as 100 "cents" and snaps to whole yen; here JPY's exponent is 0, so the same
/// whole-yen result falls out of the exponent arithmetic. [exponents] are the
/// currencies' decimal digits (the domain `Money.exponents`); an unknown
/// source currency reads as 2 digits like every supported non-yen currency.
int convertMinor(
  int minor,
  ExchangeRate rate, {
  required String from,
  required String to,
  required Map<String, int> exponents,
}) {
  if (minor <= 0) return 0;
  final fe = exponents[from] ?? 2;
  final te = exponents[to] ?? 2;
  final num = BigInt.from(minor) * rate.numerator * BigInt.from(10).pow(te);
  final den = rate.denominator * BigInt.from(10).pow(fe);
  return ((num * BigInt.two + den) ~/ (den * BigInt.two)).toInt();
}
