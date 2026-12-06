// SB-AI-2: sales-tax attribution. Port of RN e112797
// src/features/budget/local/ai/taxAttribution.ts (identical on the Worker,
// backend/.../receipt/tax-attribution.ts). Splits a receipt's sales tax back
// onto each line so an expense is stored tax-inclusive and the lines reconcile
// to the total charged.
//
// Source order: printed tax with per-line flags, printed single total spread
// across lines, flags with the region rate table, else zero tax. Fuel is the
// exception: a pump price already contains its tax, so it is reported but
// never added a second time.
//
// Money is integer minor units. RN does the share arithmetic in floating
// point; here rates are integers (parts per 100000, so 9.975% is 9975) and the
// shares are exact BigInt ratios, rounded half up like JS Math.round.

/// Rate denominator: 100000 = 100%.
const int taxRateScale = 100000;

class TaxRule {
  const TaxRule(this.label, this.rate);
  final String label;

  /// Parts per [taxRateScale] (GST 5% = 5000).
  final int rate;
}

class TaxProfile {
  const TaxProfile(this.region, this.rates);
  final String region;

  /// Flag letter as printed on receipts -> rule.
  final Map<String, TaxRule> rates;
}

class TaxableLine {
  const TaxableLine({
    required this.amount,
    this.taxBase,
    this.taxCodes = const [],
    this.taxIncluded = false,
  });

  /// Pre-tax price paid, minor units (>= 0).
  final int amount;

  /// Amount used for rate/weight (defaults to [amount]).
  final int? taxBase;
  final List<String> taxCodes;

  /// The printed price already contains this line's sales tax (fuel).
  final bool taxIncluded;
}

/// One tax line read from the receipt summary/legend.
class TaxComponentInput {
  const TaxComponentInput({
    this.code,
    this.label = '',
    this.ratePercentThousandths,
    this.amount = 0,
    this.included = false,
  });
  final String? code;
  final String label;

  /// Printed rate in thousandths of a percent (9.975% = 9975); RN
  /// `rate_percent`. Null when none is printed.
  final int? ratePercentThousandths;

  /// Printed tax amount, minor units.
  final int amount;

  /// Printed as already inside the prices ("FUEL INCLUDES GST").
  final bool included;
}

enum TaxSource {
  printedCoded('printed-coded'),
  printedSpread('printed-spread'),
  profileRates('profile-rates'),
  none('none');

  const TaxSource(this.wire);
  final String wire;
}

class TaxBreakdownEntry {
  const TaxBreakdownEntry(this.label, this.amount);
  final String label;
  final int amount;
}

class TaxAttribution {
  const TaxAttribution({
    required this.lineTaxes,
    required this.lineIncludedTaxes,
    required this.totalTax,
    required this.breakdown,
    required this.source,
  });
  final List<int> lineTaxes;

  /// The part of each line tax the printed price already contains.
  final List<int> lineIncludedTaxes;
  final int totalTax;
  final List<TaxBreakdownEntry> breakdown;
  final TaxSource source;
}

String _norm(String code) => code.trim().toUpperCase();

final RegExp _volumeUnit = RegExp(
  r'^(l|lt|ltr|litres?|liters?|g|gal|gallons?|imp\.? ?gal|us ?gal)\.?$',
  caseSensitive: false,
);
final RegExp _fuelName = RegExp(
  r'\b(fuel|gas|gasoline|petrol|diesel|unleaded|regular|mid-?grade|plus|premium|super|supreme|e10|e15|e85)\b',
  caseSensitive: false,
);

/// taxAttribution.ts:104-117 `isFuelLine`. The model's `is_fuel` is trusted
/// first; otherwise a line counts only when it states a volume AND reads like
/// a fuel grade.
bool isFuelLine({
  bool? isFuel,
  String? name,
  String? rawName,
  num? quantity,
  String? unit,
}) {
  if (isFuel == true) return true;
  final measured =
      quantity != null &&
      quantity > 0 &&
      _volumeUnit.hasMatch(unit?.trim() ?? '');
  return measured && _fuelName.hasMatch('${rawName ?? ''} ${name ?? ''}');
}

/// Exact `num / den` rounded half up (JS `Math.round` for non-negatives).
int _roundDiv(BigInt num, BigInt den) {
  if (num <= BigInt.zero) return 0;
  return ((num * BigInt.two + den) ~/ (den * BigInt.two)).toInt();
}

/// Largest-remainder split of [total] across [weights] so the parts sum
/// exactly to [total]. Zero/blank weights split evenly (remainder to the
/// earliest lines). taxAttribution.ts:135-160.
List<int> distributeMinor(int total, List<BigInt> weights) {
  final n = weights.length;
  if (n == 0) return [];
  if (total <= 0) return List.filled(n, 0);
  final w = [for (final x in weights) x < BigInt.zero ? BigInt.zero : x];
  final sumW = w.fold(BigInt.zero, (s, x) => s + x);
  if (sumW <= BigInt.zero) {
    final base = total ~/ n;
    final rem = total - base * n;
    return [for (var i = 0; i < n; i++) base + (i < rem ? 1 : 0)];
  }
  final bt = BigInt.from(total);
  final floors = [for (final x in w) ((bt * x) ~/ sumW).toInt()];
  final fracs = [for (final x in w) (bt * x) % sumW];
  var remainder = total - floors.fold(0, (s, v) => s + v);
  final order = List<int>.generate(n, (i) => i)
    ..sort((a, b) {
      final c = fracs[b].compareTo(fracs[a]);
      return c != 0 ? c : a.compareTo(b);
    });
  for (var k = 0; k < order.length && remainder > 0; k++) {
    floors[order[k]] += 1;
    remainder -= 1;
  }
  return floors;
}

/// Tax weight of [base] at a rate in parts per [taxRateScale]: charged on top,
/// or carved out of an inclusive price. Exact ratio scaled by [_shareScale].
const int _shareScale = 1000;
BigInt _taxShare(int base, int rate, bool included) {
  final den = BigInt.from(included ? taxRateScale + rate : taxRateScale);
  return (BigInt.from(base) * BigInt.from(rate) * BigInt.from(_shareScale)) ~/
      den;
}

/// taxAttribution.ts:171-315 `attributeItemTaxes`.
TaxAttribution attributeItemTaxes(
  List<TaxableLine> lines,
  List<TaxComponentInput> taxSummary,
  TaxProfile? profile,
) {
  final lineTaxes = List<int>.filled(lines.length, 0);
  final lineIncluded = List<int>.filled(lines.length, 0);
  final byLabel = <String, int>{};
  void addBreakdown(String label, int amount) {
    if (amount <= 0) return;
    byLabel[label] = (byLabel[label] ?? 0) + amount;
  }

  void addLineTax(int i, int amount, bool included) {
    lineTaxes[i] += amount;
    if (included || lines[i].taxIncluded) lineIncluded[i] += amount;
  }

  final lineCodes = [
    for (final l in lines) {for (final c in l.taxCodes) _norm(c)},
  ];
  final all = List<int>.generate(lines.length, (i) => i);

  final components = taxSummary
      .where(
        (t) =>
            t.amount > 0 ||
            (t.ratePercentThousandths != null && t.ratePercentThousandths! > 0),
      )
      .toList();

  var usedPrintedAmount = false;
  var anyCodedTarget = false;

  if (components.isNotEmpty) {
    for (final comp in components) {
      final code = comp.code != null && comp.code!.isNotEmpty
          ? _norm(comp.code!)
          : null;

      List<int> target;
      if (code != null) {
        target = all.where((i) => lineCodes[i].contains(code)).toList();
        if (target.isNotEmpty) anyCodedTarget = true;
      } else {
        target = all;
      }
      // A printed tax with no matching flagged line still has to land somewhere.
      if (target.isEmpty) target = all;
      if (target.isEmpty) continue;

      // Tax inside a price belongs on the fuel, tax on top on everything else.
      final included = comp.included;
      final sameKind = target.where((i) => lines[i].taxIncluded == included);
      if (sameKind.isNotEmpty) target = sameKind.toList();

      final baseWeights = [
        for (final i in target) lines[i].taxBase ?? lines[i].amount,
      ];
      var amount = 0;
      List<BigInt> shareWeights = [for (final w in baseWeights) BigInt.from(w)];
      if (comp.amount > 0) {
        amount = comp.amount;
        usedPrintedAmount = true;
      } else if (comp.ratePercentThousandths != null &&
          comp.ratePercentThousandths! > 0) {
        final rate = comp.ratePercentThousandths!;
        shareWeights = [
          for (final (k, i) in target.indexed)
            _taxShare(
              baseWeights[k] < 0 ? 0 : baseWeights[k],
              rate,
              included || lines[i].taxIncluded,
            ),
        ];
        amount = _roundDiv(
          shareWeights.fold(BigInt.zero, (s, v) => s + v),
          BigInt.from(_shareScale),
        );
      }
      if (amount <= 0) continue;

      final parts = distributeMinor(amount, shareWeights);
      for (final (k, i) in target.indexed) {
        addLineTax(i, parts[k], included);
      }
      addBreakdown(comp.label.isNotEmpty ? comp.label : 'Tax', amount);
    }

    final totalTax = lineTaxes.fold(0, (s, v) => s + v);
    if (totalTax > 0) {
      return TaxAttribution(
        lineTaxes: lineTaxes,
        lineIncludedTaxes: lineIncluded,
        totalTax: totalTax,
        breakdown: _sortBreakdown(byLabel),
        source: usedPrintedAmount
            ? (anyCodedTarget
                  ? TaxSource.printedCoded
                  : TaxSource.printedSpread)
            : TaxSource.profileRates,
      );
    }
  }

  // Tertiary: no usable printed tax; derive from the region rate table.
  if (profile != null) {
    var any = false;
    for (final (i, line) in lines.indexed) {
      final codes = lineCodes[i];
      if (codes.isEmpty) continue;
      final rules = [
        for (final c in codes)
          if (profile.rates[c] != null) profile.rates[c]!,
      ];
      // A tax-included price holds every one of its taxes at once.
      final combined = rules.fold(0, (s, r) => s + r.rate);
      final base = line.taxBase ?? line.amount;
      for (final rule in rules) {
        final den = BigInt.from(
          line.taxIncluded ? taxRateScale + combined : taxRateScale,
        );
        final t = _roundDiv(BigInt.from(base) * BigInt.from(rule.rate), den);
        if (t > 0) {
          addLineTax(i, t, false);
          addBreakdown(rule.label, t);
          any = true;
        }
      }
    }
    if (any) {
      return TaxAttribution(
        lineTaxes: lineTaxes,
        lineIncludedTaxes: lineIncluded,
        totalTax: lineTaxes.fold(0, (s, v) => s + v),
        breakdown: _sortBreakdown(byLabel),
        source: TaxSource.profileRates,
      );
    }
  }

  return TaxAttribution(
    lineTaxes: lineTaxes,
    lineIncludedTaxes: lineIncluded,
    totalTax: 0,
    breakdown: const [],
    source: TaxSource.none,
  );
}

List<TaxBreakdownEntry> _sortBreakdown(Map<String, int> map) {
  final entries = [
    for (final e in map.entries) TaxBreakdownEntry(e.key, e.value),
  ];
  // Stable on insertion order for ties, like JS Array.sort.
  final idx = {for (final (i, e) in entries.indexed) e: i};
  entries.sort((a, b) {
    final c = b.amount.compareTo(a.amount);
    return c != 0 ? c : idx[a]!.compareTo(idx[b]!);
  });
  return entries;
}

/// taxAttribution.ts:333-350 `linePaidAmounts`: the printed price plus tax
/// charged on top (tax already inside the price is not added twice).
/// [printedTotal] repairs a model that stripped included tax off a fuel line:
/// when putting it back reconciles the lines to the printed total, it goes
/// back.
List<int> linePaidAmounts(
  List<TaxableLine> lines,
  TaxAttribution attribution, {
  int? printedTotal,
}) {
  int included(int i) => i < attribution.lineIncludedTaxes.length
      ? attribution.lineIncludedTaxes[i]
      : 0;
  int tax(int i) =>
      i < attribution.lineTaxes.length ? attribution.lineTaxes[i] : 0;
  final paid = [
    for (final (i, l) in lines.indexed) l.amount + tax(i) - included(i),
  ];
  final includedTotal = [for (var i = 0; i < lines.length; i++) included(i)]
      .fold(0, (s, v) => s + v);
  if (includedTotal > 0 && printedTotal != null) {
    final sum = paid.fold(0, (s, v) => s + v);
    if (sum + includedTotal == printedTotal) {
      return [for (final (i, p) in paid.indexed) p + included(i)];
    }
  }
  return paid;
}

// ---------------------------------------------------------------------------
// Province / state rate tables (tertiary fallback only; a printed amount
// always wins). Rates in parts per 100000.
// ---------------------------------------------------------------------------

const _gst = TaxRule('GST', 5000);

const Map<String, Map<String, TaxRule>> _caProfiles = {
  'AB': {'G': _gst},
  'BC': {
    'G': _gst,
    'P': TaxRule('PST', 7000),
    'L': TaxRule('PST Liquor', 10000),
  },
  'MB': {'G': _gst, 'P': TaxRule('PST', 7000)},
  'NB': {'H': TaxRule('HST', 15000)},
  'NL': {'H': TaxRule('HST', 15000)},
  'NS': {'H': TaxRule('HST', 14000)},
  'NT': {'G': _gst},
  'NU': {'G': _gst},
  'ON': {'H': TaxRule('HST', 13000)},
  'PE': {'H': TaxRule('HST', 15000)},
  'QC': {'G': _gst, 'P': TaxRule('QST', 9975)},
  'SK': {'G': _gst, 'P': TaxRule('PST', 6000)},
  'YT': {'G': _gst},
};

const Map<String, String> _caNameToCode = {
  'ALBERTA': 'AB',
  'BRITISH COLUMBIA': 'BC',
  'MANITOBA': 'MB',
  'NEW BRUNSWICK': 'NB',
  'NEWFOUNDLAND AND LABRADOR': 'NL',
  'NEWFOUNDLAND': 'NL',
  'NOVA SCOTIA': 'NS',
  'NORTHWEST TERRITORIES': 'NT',
  'NUNAVUT': 'NU',
  'ONTARIO': 'ON',
  'PRINCE EDWARD ISLAND': 'PE',
  'QUEBEC': 'QC',
  'SASKATCHEWAN': 'SK',
  'YUKON': 'YT',
};

/// Approximate US state base sales-tax rate (parts per 100000).
const Map<String, int> _usStateRate = {
  'AL': 4000,
  'AK': 0,
  'AZ': 5600,
  'AR': 6500,
  'CA': 7250,
  'CO': 2900,
  'CT': 6350,
  'DE': 0,
  'FL': 6000,
  'GA': 4000,
  'HI': 4000,
  'ID': 6000,
  'IL': 6250,
  'IN': 7000,
  'IA': 6000,
  'KS': 6500,
  'KY': 6000,
  'LA': 4450,
  'ME': 5500,
  'MD': 6000,
  'MA': 6250,
  'MI': 6000,
  'MN': 6880,
  'MS': 7000,
  'MO': 4230,
  'MT': 0,
  'NE': 5500,
  'NV': 6850,
  'NH': 0,
  'NJ': 6630,
  'NM': 5130,
  'NY': 4000,
  'NC': 4750,
  'ND': 5000,
  'OH': 5750,
  'OK': 4500,
  'OR': 0,
  'PA': 6000,
  'RI': 7000,
  'SC': 6000,
  'SD': 4500,
  'TN': 7000,
  'TX': 6250,
  'UT': 6100,
  'VT': 6000,
  'VA': 5300,
  'WA': 6500,
  'WV': 6000,
  'WI': 5000,
  'WY': 4000,
  'DC': 6000,
};

const Map<String, String> _usNameToCode = {
  'ALABAMA': 'AL',
  'ALASKA': 'AK',
  'ARIZONA': 'AZ',
  'ARKANSAS': 'AR',
  'CALIFORNIA': 'CA',
  'COLORADO': 'CO',
  'CONNECTICUT': 'CT',
  'DELAWARE': 'DE',
  'FLORIDA': 'FL',
  'GEORGIA': 'GA',
  'HAWAII': 'HI',
  'IDAHO': 'ID',
  'ILLINOIS': 'IL',
  'INDIANA': 'IN',
  'IOWA': 'IA',
  'KANSAS': 'KS',
  'KENTUCKY': 'KY',
  'LOUISIANA': 'LA',
  'MAINE': 'ME',
  'MARYLAND': 'MD',
  'MASSACHUSETTS': 'MA',
  'MICHIGAN': 'MI',
  'MINNESOTA': 'MN',
  'MISSISSIPPI': 'MS',
  'MISSOURI': 'MO',
  'MONTANA': 'MT',
  'NEBRASKA': 'NE',
  'NEVADA': 'NV',
  'NEW HAMPSHIRE': 'NH',
  'NEW JERSEY': 'NJ',
  'NEW MEXICO': 'NM',
  'NEW YORK': 'NY',
  'NORTH CAROLINA': 'NC',
  'NORTH DAKOTA': 'ND',
  'OHIO': 'OH',
  'OKLAHOMA': 'OK',
  'OREGON': 'OR',
  'PENNSYLVANIA': 'PA',
  'RHODE ISLAND': 'RI',
  'SOUTH CAROLINA': 'SC',
  'SOUTH DAKOTA': 'SD',
  'TENNESSEE': 'TN',
  'TEXAS': 'TX',
  'UTAH': 'UT',
  'VERMONT': 'VT',
  'VIRGINIA': 'VA',
  'WASHINGTON': 'WA',
  'WEST VIRGINIA': 'WV',
  'WISCONSIN': 'WI',
  'WYOMING': 'WY',
  'DISTRICT OF COLUMBIA': 'DC',
};

/// taxAttribution.ts:392-414 `getTaxProfile`: null when the region is unknown.
TaxProfile? getTaxProfile(String? country, String? stateProvince) {
  if (stateProvince == null || stateProvince.isEmpty) return null;
  final raw = stateProvince.trim().toUpperCase();
  final ctry = (country ?? '').trim().toUpperCase();

  if (ctry == 'CA' ||
      ctry == 'CANADA' ||
      (ctry.isEmpty && _caProfiles.containsKey(raw))) {
    final code = _caProfiles.containsKey(raw) ? raw : _caNameToCode[raw];
    final rates = code == null ? null : _caProfiles[code];
    if (rates != null) return TaxProfile(code!, rates);
  }

  if (ctry == 'US' || ctry == 'USA' || ctry == 'UNITED STATES') {
    final code = _usStateRate.containsKey(raw) ? raw : _usNameToCode[raw];
    final rate = code == null ? null : _usStateRate[code];
    if (rate != null && rate > 0) {
      // US receipts print one combined tax: every common single flag letter
      // resolves to it.
      final rule = TaxRule('Sales Tax', rate);
      return TaxProfile(code!, {
        for (final k in const ['S', 'T', 'A', 'B', 'X', '1']) k: rule,
      });
    }
  }
  return null;
}
