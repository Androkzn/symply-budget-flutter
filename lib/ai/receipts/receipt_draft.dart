// SB-AI-2 local layer: the reviewable receipt draft. RN e112797 shapes it as
// `GroceryReceiptScanResult` (src/api/budget.ts) built by
// src/features/budget/local/ai/buildReceiptDraft.ts. Money is integer minor
// units end to end (RN carries cents; there are no floats here).

/// One extracted line. RN `GroceryReceiptItem`: `amount` is tax-inclusive,
/// `saved_amount` the discount, `tax_amount` the portion of `amount` that is
/// tax (BudgetReceiptScanScreen.tsx:1050-1052).
class ReceiptDraftItem {
  const ReceiptDraftItem({
    required this.rawName,
    required this.name,
    required this.amount,
    this.saved = 0,
    this.tax = 0,
    this.categoryId,
    this.categoryName,
    this.date,
    this.include = true,
  });
  final String rawName;
  final String name;
  final int amount;
  final int saved;
  final int tax;
  final String? categoryId;
  final String? categoryName;

  /// The line's own date when the document dates each line (RN `item_date`,
  /// buildReceiptDraft.ts:19-29); null means the receipt's date.
  final String? date;

  /// RN `DraftItem.include` (BudgetReceiptScanScreen.tsx:1119 `d.include`).
  final bool include;

  ReceiptDraftItem copyWith({
    String? name,
    int? amount,
    int? saved,
    int? tax,
    Object? categoryId = _keep,
    Object? categoryName = _keep,
    bool? include,
  }) => ReceiptDraftItem(
    rawName: rawName,
    name: name ?? this.name,
    amount: amount ?? this.amount,
    saved: saved ?? this.saved,
    tax: tax ?? this.tax,
    categoryId: identical(categoryId, _keep)
        ? this.categoryId
        : categoryId as String?,
    categoryName: identical(categoryName, _keep)
        ? this.categoryName
        : categoryName as String?,
    date: date,
    include: include ?? this.include,
  );
}

const Object _keep = Object();

/// RN `GroceryReceiptScanResult` (merchant = `vendor`).
class ReceiptDraft {
  const ReceiptDraft({
    required this.vendor,
    required this.purchaseDate,
    required this.items,
    this.categoryId,
    this.categoryName,
    this.receiptCurrency,
  });
  final String vendor;

  /// `YYYY-MM-DD`; every line without its own date lands here.
  final String purchaseDate;
  final List<ReceiptDraftItem> items;

  /// The draft-level category guess (RN `category_id`, the groceries default).
  final String? categoryId;
  final String? categoryName;

  /// The currency the receipt named, if any (buildReceiptDraft.ts:70-80). A
  /// foreign one needs a rate the local layer does not have (see gaps).
  final String? receiptCurrency;

  /// RN buildReceiptDraft.ts:262-266: totals are over the lines.
  int get totalAmount => items.fold(0, (s, i) => s + i.amount);
  int get taxAmount => items.fold(0, (s, i) => s + i.tax);
  int get subtotalAmount => totalAmount - taxAmount;
  int get savedAmount => items.fold(0, (s, i) => s + i.saved);

  Iterable<ReceiptDraftItem> get included => items.where((i) => i.include);

  ReceiptDraft copyWith({
    String? vendor,
    String? purchaseDate,
    List<ReceiptDraftItem>? items,
  }) => ReceiptDraft(
    vendor: vendor ?? this.vendor,
    purchaseDate: purchaseDate ?? this.purchaseDate,
    items: items ?? this.items,
    categoryId: categoryId,
    categoryName: categoryName,
    receiptCurrency: receiptCurrency,
  );
}

/// What an extractor returns (RN `RawReceiptDraft`, buildReceiptDraft.ts:36-72),
/// already in integer minor units. Untrusted: [buildReceiptDraft] filters it.
class RawReceiptItem {
  const RawReceiptItem({
    required this.name,
    required this.amount,
    this.rawName,
    this.saved = 0,
    this.tax = 0,
    this.category,
    this.itemDate,
  });
  final String name;
  final String? rawName;
  final int amount;
  final int saved;
  final int tax;
  final String? category;
  final String? itemDate;
}

class RawReceipt {
  const RawReceipt({
    this.vendor,
    this.purchaseDate,
    this.items = const [],
    this.currency,
  });
  final String? vendor;
  final String? purchaseDate;
  final List<RawReceiptItem> items;
  final String? currency;
}

class ReceiptCategory {
  const ReceiptCategory(this.id, this.name);
  final String id;
  final String name;
}

/// buildReceiptDraft.ts:19-29 `lineDateOf`: a real calendar date no later than
/// today, else null.
String? receiptLineDate(String? value, String today) {
  if (value == null) return null;
  final v = value.trim();
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(v);
  if (m == null) return null;
  final y = int.parse(m[1]!), mo = int.parse(m[2]!), d = int.parse(m[3]!);
  final date = DateTime.utc(y, mo, d);
  if (date.year != y || date.month != mo || date.day != d) return null;
  return v.compareTo(today) > 0 ? null : v;
}

String _titleCase(String value) => value
    .toLowerCase()
    .split(RegExp(r'\s+'))
    .map((w) => w.isEmpty ? w : '${w[0].toUpperCase()}${w.substring(1)}')
    .join(' ');

/// buildReceiptDraft.ts:175-289 `buildReceiptDraftFromRaw`, for the fields the
/// local layer carries. A line with no printed name, a negative amount, or a
/// final amount of 0 is dropped (:181-185, :246); a category the member does
/// not have falls back to Groceries (:187-188, :124-127); vendor defaults to
/// "Other" (:269). The purchase date is the model's ISO reading when it is a
/// real non-future date, else [today] (the full day/month-order rules of
/// `resolveReceiptPurchaseDate` need the printed string and country, a gap).
ReceiptDraft buildReceiptDraft(
  RawReceipt raw,
  List<ReceiptCategory> categories, {
  required String today,
}) {
  ReceiptCategory? named(String? name) {
    final n = name?.trim().toLowerCase();
    if (n == null || n.isEmpty) return null;
    for (final c in categories) {
      if (c.name.toLowerCase() == n) return c;
    }
    return null;
  }

  ReceiptCategory? grocery;
  for (final c in categories) {
    if (c.name.toLowerCase() == 'groceries') grocery = c;
  }
  grocery ??= categories
      .where((c) => RegExp('groc').hasMatch(c.name.toLowerCase()))
      .firstOrNull;

  final items = <ReceiptDraftItem>[];
  for (final r in raw.items) {
    final printed = (r.rawName ?? r.name).trim();
    if (printed.isEmpty || r.amount < 0) continue;
    final cat = named(r.category) ?? grocery;
    final item = ReceiptDraftItem(
      rawName: printed,
      name: _titleCase(r.name.trim().isEmpty ? printed : r.name.trim()),
      amount: r.amount,
      saved: r.saved < 0 ? 0 : r.saved,
      // RN never lets tax exceed the inclusive amount (:1127).
      tax: r.tax < 0 ? 0 : (r.tax > r.amount ? r.amount : r.tax),
      categoryId: cat?.id,
      categoryName: cat?.name,
      date: receiptLineDate(r.itemDate, today),
    );
    if (item.amount > 0) items.add(item);
  }
  final iso = receiptLineDate(raw.purchaseDate, today);
  final vendor = raw.vendor?.trim() ?? '';
  final currency = raw.currency?.trim().toUpperCase();
  return ReceiptDraft(
    vendor: vendor.isEmpty ? 'Other' : vendor,
    purchaseDate: iso ?? today,
    items: List.unmodifiable(items),
    categoryId: grocery?.id,
    categoryName: grocery?.name,
    receiptCurrency: currency == null || currency.isEmpty ? null : currency,
  );
}
