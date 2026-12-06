// SB-AI-2: fee / rebate attribution. Port of RN e112797
// src/features/budget/local/ai/feeAttribution.ts (identical rules on the
// Worker, backend/.../receipt/fee-attribution.ts). Fees are never their own
// expenses: they attach to the parent product. Integer minor units only.

enum FeeKind { deposit, environmental, bag, crv, other }

class ReceiptFee {
  const ReceiptFee(this.kind, this.label, this.amount);
  final FeeKind kind;
  final String label;
  final int amount;
}

/// A line before attribution (RN `FeeLineInput`).
class FeeLineInput {
  const FeeLineInput({
    required this.rawName,
    required this.name,
    required this.amount,
    this.rawCode,
    this.savedAmount = 0,
    this.quantity,
    this.unit,
    this.taxCodes = const [],
    this.taxIncluded = false,
    this.fees = const [],
    this.nameSuggestions = const [],
    this.categoryId,
    this.categoryName,
    this.categorySuggestions = const [],
    this.lineDate,
  });
  final String rawName;
  final String? rawCode;
  final String name;
  final int amount;
  final int savedAmount;
  final num? quantity;
  final String? unit;
  final List<String> taxCodes;
  final bool taxIncluded;
  final List<ReceiptFee> fees;
  final List<String> nameSuggestions;
  final String? categoryId;
  final String? categoryName;
  final List<({String id, String name})> categorySuggestions;
  final String? lineDate;
}

/// A product after fees are attached (RN `AttachedProduct`).
class AttachedProduct {
  AttachedProduct({
    required this.rawName,
    required this.rawCode,
    required this.name,
    required this.quantity,
    required this.unit,
    required this.amount,
    required this.savedAmount,
    required this.taxCodes,
    required this.taxIncluded,
    required this.fees,
    required this.depositAmount,
    required this.taxBase,
    required this.nameSuggestions,
    required this.categoryId,
    required this.categoryName,
    required this.categorySuggestions,
    required this.lineDate,
  });
  final String rawName;
  final String? rawCode;
  final String name;
  final num? quantity;
  final String? unit;
  int amount;
  int savedAmount;
  List<String> taxCodes;
  bool taxIncluded;
  final List<ReceiptFee> fees;

  /// Persisted: sum of deposit + crv fees.
  int depositAmount;

  /// Pre-tax amount used for tax weights (refundable deposits excluded).
  int taxBase;
  final List<String> nameSuggestions;
  final String? categoryId;
  final String? categoryName;
  final List<({String id, String name})> categorySuggestions;
  final String? lineDate;
}

/// feeAttribution.ts:67 `normalizeCode`: digits only, or null.
String? normalizeReceiptCode(String? value) {
  if (value == null) return null;
  final digits = value.replaceAll(RegExp(r'\D'), '');
  return digits.isEmpty ? null : digits;
}

String _squash(String s) => s
    .toLowerCase()
    .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

FeeKind? classifyFeeKind(String name) {
  final n = _squash(name);
  if (n.isEmpty) return null;
  if (RegExp(r'\bcrv\b').hasMatch(n)) return FeeKind.crv;
  if (RegExp(r'\b(container\s+)?deposit\b').hasMatch(n) ||
      RegExp(r'\bbottle\s+deposit\b').hasMatch(n)) {
    return FeeKind.deposit;
  }
  if (RegExp(r'\bbag\b').hasMatch(n) &&
      RegExp(r'\b(fee|levy|charge)\b').hasMatch(n)) {
    return FeeKind.bag;
  }
  if (RegExp(r'\b(recycling|enviro|environmental|eco)\b').hasMatch(n)) {
    return FeeKind.environmental;
  }
  return null;
}

String? extractReferencedCode(String name, String? rawCode) {
  final tpd = RegExp(r'tpd[/\s-]*(\d+)', caseSensitive: false).firstMatch(name);
  if (tpd?[1] != null) return tpd![1];
  return normalizeReceiptCode(rawCode);
}

bool looksLikeDiscountLine(String name) {
  final n = name.toLowerCase();
  return RegExp(r'\btpd\b').hasMatch(n) ||
      RegExp(r'\barcp\b').hasMatch(n) ||
      RegExp(r'\byou saved\b').hasMatch(n) ||
      RegExp(r'^savings$').hasMatch(n.trim());
}

bool looksLikeSummaryRow(String name) => RegExp(
  r'^(subtotal|total|grand total|tax|hst|gst|pst|amount tendered|change|payment|visa|mastercard|debit|cash|loyalty|points)\b',
).hasMatch(_squash(name));

int _depositMinor(List<ReceiptFee> fees) => fees
    .where((f) => f.kind == FeeKind.deposit || f.kind == FeeKind.crv)
    .fold(0, (s, f) => s + (f.amount > 0 ? f.amount : 0));

int _taxBaseMinor(int amount, List<ReceiptFee> fees) {
  final deposits = fees
      .where((f) => f.kind == FeeKind.deposit)
      .fold(0, (s, f) => s + (f.amount > 0 ? f.amount : 0));
  final v = amount - deposits;
  return v < 0 ? 0 : v;
}

List<String> _mergeTaxCodes(List<String> a, List<String> b) {
  final seen = <String>{};
  final out = <String>[];
  for (final code in [...a, ...b]) {
    final c = code.trim().toUpperCase();
    if (c.isEmpty || !seen.add(c)) continue;
    out.add(c);
  }
  return out;
}

bool _sameFee(ReceiptFee a, ReceiptFee b) =>
    a.kind == b.kind &&
    a.amount == b.amount &&
    a.label.trim().toLowerCase() == b.label.trim().toLowerCase();

void _addFee(List<ReceiptFee> fees, ReceiptFee fee) {
  if (fee.amount <= 0) return;
  if (fees.any((f) => _sameFee(f, fee))) return;
  fees.add(fee);
}

String _productKey(AttachedProduct p) {
  // Lines dated apart are separate events, never one product bought twice.
  final day = p.lineDate != null ? '@${p.lineDate}' : '';
  final code = normalizeReceiptCode(p.rawCode);
  if (code != null) return 'code:$code$day';
  final n = p.rawName.trim().toLowerCase();
  return 'name:${n.isNotEmpty ? n : p.name.trim().toLowerCase()}$day';
}

AttachedProduct _toProduct(FeeLineInput line) {
  final fees = line.fees.where((f) => f.amount > 0).toList();
  return AttachedProduct(
    rawName: line.rawName,
    rawCode: normalizeReceiptCode(line.rawCode),
    name: line.name,
    quantity: line.quantity,
    unit: line.unit,
    amount: line.amount,
    savedAmount: line.savedAmount,
    taxCodes: line.taxCodes,
    taxIncluded: line.taxIncluded,
    fees: fees,
    depositAmount: _depositMinor(fees),
    taxBase: _taxBaseMinor(line.amount, fees),
    nameSuggestions: [...line.nameSuggestions],
    categoryId: line.categoryId,
    categoryName: line.categoryName,
    categorySuggestions: [...line.categorySuggestions],
    lineDate: line.lineDate,
  );
}

AttachedProduct? _findParent(List<AttachedProduct> products, String? ref) {
  if (ref != null) {
    for (final p in products) {
      if (p.rawCode == ref) return p;
    }
  }
  return products.isEmpty ? null : products.last;
}

/// feeAttribution.ts:199-242 `attachFeesAndMerge`: drop summary rows, attach
/// fee/rebate lines to the parent product, then collapse products sharing a
/// raw code (or identical raw name when there is no code) and line date.
List<AttachedProduct> attachFeesAndMerge(List<FeeLineInput> lines) {
  final products = <AttachedProduct>[];
  for (final line in lines) {
    final label = line.rawName.isNotEmpty ? line.rawName : line.name;
    if (looksLikeSummaryRow(label)) continue;

    final feeKind = classifyFeeKind(label);
    final isDiscount = looksLikeDiscountLine(label);
    final referenced = extractReferencedCode(label, line.rawCode);

    if (feeKind != null && !isDiscount) {
      final parent = _findParent(products, referenced);
      if (parent == null) {
        products.add(_toProduct(line));
        continue;
      }
      _addFee(
        parent.fees,
        ReceiptFee(
          feeKind,
          line.name.isNotEmpty ? line.name : label,
          line.amount,
        ),
      );
      parent.amount += line.amount;
      parent.savedAmount += line.savedAmount;
      parent.taxCodes = _mergeTaxCodes(parent.taxCodes, line.taxCodes);
      parent.depositAmount = _depositMinor(parent.fees);
      parent.taxBase = _taxBaseMinor(parent.amount, parent.fees);
      continue;
    }

    if (isDiscount) {
      final parent = _findParent(products, referenced);
      if (parent == null) continue;
      parent.savedAmount += line.savedAmount > 0
          ? line.savedAmount
          : line.amount;
      continue;
    }

    products.add(_toProduct(line));
  }

  final byKey = <String, AttachedProduct>{};
  final order = <String>[];
  for (final product in products) {
    final key = _productKey(product);
    final existing = byKey[key];
    if (existing == null) {
      byKey[key] = AttachedProduct(
        rawName: product.rawName,
        rawCode: product.rawCode,
        name: product.name,
        quantity: product.quantity,
        unit: product.unit,
        amount: product.amount,
        savedAmount: product.savedAmount,
        taxCodes: product.taxCodes,
        taxIncluded: product.taxIncluded,
        fees: [...product.fees],
        depositAmount: product.depositAmount,
        taxBase: product.taxBase,
        nameSuggestions: product.nameSuggestions,
        categoryId: product.categoryId,
        categoryName: product.categoryName,
        categorySuggestions: product.categorySuggestions,
        lineDate: product.lineDate,
      );
      order.add(key);
      continue;
    }
    existing.amount += product.amount;
    existing.savedAmount += product.savedAmount;
    existing.taxCodes = _mergeTaxCodes(existing.taxCodes, product.taxCodes);
    existing.taxIncluded = existing.taxIncluded || product.taxIncluded;
    for (final fee in product.fees) {
      _addFee(existing.fees, fee);
    }
    existing.depositAmount = _depositMinor(existing.fees);
    existing.taxBase = _taxBaseMinor(existing.amount, existing.fees);
  }
  return [for (final k in order) byKey[k]!];
}
