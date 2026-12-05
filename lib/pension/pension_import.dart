/// Registered-statement import, first (deterministic, offline) rung. Port of
/// RN `e112797` `src/features/budget/local/ai/normalizeRegisteredDraftLocal.ts`
/// `parseRegisteredStatementText` (:84-110), used by the local ladder before
/// any AI provider (localImportLadder.ts:519). One deliberate difference for
/// SB-BUD-1: the balance is parsed as an exact decimal and rounded half-up to
/// the currency's minor unit instead of `Math.round(parseFloat(x) * 100)`
/// (PensionImportScreen.tsx:57-60).
library;

class DraftContribution {
  const DraftContribution({
    required this.amount,
    required this.date,
    this.contributor = 'self',
  });
  final int amount;
  final String date;
  final String contributor;
}

class DraftRegisteredAccount {
  const DraftRegisteredAccount({
    required this.accountType,
    this.institution,
    this.isEmployerPlan = false,
    this.employerName,
    this.balance,
    this.contributions = const [],
  });

  /// Null when the statement names no supported type; the review screen
  /// defaults it to RRSP (PensionImportScreen.tsx:87).
  final String? accountType;
  final String? institution;
  final bool isEmployerPlan;
  final String? employerName;
  final int? balance;
  final List<DraftContribution> contributions;
}

final _typeRe = RegExp(
  r'\b(tfsa|rrsp|fhsa|dpsp|rpp|pension)\b',
  caseSensitive: false,
);
final _moneyRe = RegExp(r'\$?\s*([\d,]+\.\d{2}|\d[\d,]*)');
final _employerRe = RegExp(
  r'employer|group|pension|dpsp|rpp',
  caseSensitive: false,
);

/// normalizeRegisteredDraftLocal.ts:33-40: "pension" means an RPP.
String? registeredTypeOf(String raw) {
  final s = raw.trim().toLowerCase();
  if (s == 'pension') return 'rpp';
  return const ['tfsa', 'rrsp', 'fhsa', 'dpsp', 'rpp'].contains(s) ? s : null;
}

/// Exact `toCents(num(x))`: digits and one dot, half-up at [exponent].
int? _minor(String raw, int exponent) {
  final cleaned = raw.replaceAll(RegExp(r'[^0-9.]'), '');
  final m = RegExp(r'^(\d+)(?:\.(\d*))?').firstMatch(cleaned);
  if (m == null) return null;
  final frac = m[2] ?? '';
  final padded = frac.padRight(exponent + 1, '0');
  var value = BigInt.parse('${m[1]}${padded.substring(0, exponent)}');
  if (int.parse(padded[exponent]) >= 5) value += BigInt.one;
  return value.isValidInt ? value.toInt() : null;
}

/// One draft account per line naming a registered type; its first number is
/// the balance. Contributions are never found by this rung (RN parity).
List<DraftRegisteredAccount> parseRegisteredStatementText(
  String text, {
  int exponent = 2,
}) => [
  for (final line in text.split(RegExp(r'\r?\n')))
    if (_typeRe.firstMatch(line) case final type?)
      DraftRegisteredAccount(
        accountType: registeredTypeOf(type[1]!),
        isEmployerPlan: _employerRe.hasMatch(line),
        balance: switch (_moneyRe.firstMatch(line)) {
          final m? => _minor(m[1]!, exponent),
          null => null,
        },
      ),
];
