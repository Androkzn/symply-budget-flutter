// SB-AI-2 local layer: the reviewable receipt draft. RN e112797 shapes it as
// `GroceryReceiptScanResult` (src/api/budget.ts) built by
// src/features/budget/local/ai/buildReceiptDraft.ts. Money is integer minor
// units end to end (RN carries cents; there are no floats here). The rules it
// applies live beside it: receipt_date.dart, receipt_tax.dart,
// receipt_fees.dart, receipt_currency.dart.
import 'receipt_currency.dart';
import 'receipt_date.dart';
import 'receipt_fees.dart';
import 'receipt_tax.dart';

export 'receipt_fees.dart' show FeeKind, ReceiptFee;
export 'receipt_tax.dart' show TaxBreakdownEntry, TaxComponentInput, TaxSource;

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
    this.rawCode,
    this.nameSuggestions = const [],
    this.categorySuggestions = const [],
    this.depositAmount = 0,
    this.fees = const [],
    this.quantity,
    this.unit,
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

  /// Digits of the printed product code (RN `raw_code`).
  final String? rawCode;

  /// Alternative names, at most 7, always including the title-cased printed
  /// name (buildReceiptDraft.ts:84-100 `ensureNameSuggestions`).
  final List<String> nameSuggestions;

  /// Up to 3 other categories the member has (buildReceiptDraft.ts:157-161).
  final List<ReceiptCategory> categorySuggestions;

  /// Refundable deposit + CRV already inside [amount] (RN `deposit_amount`).
  final int depositAmount;
  final List<ReceiptFee> fees;

  /// Measured amount the line states (fuel volume, weight) and its unit.
  final num? quantity;
  final String? unit;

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
    rawCode: rawCode,
    nameSuggestions: nameSuggestions,
    categorySuggestions: categorySuggestions,
    depositAmount: depositAmount,
    fees: fees,
    quantity: quantity,
    unit: unit,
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
    this.receiptCountry,
    this.receiptRegion,
    this.taxBreakdown = const [],
    this.taxSource = TaxSource.none,
    this.regionKnown = false,
    this.dateBasis = ReceiptDateBasis.none,
  });
  final String vendor;

  /// `YYYY-MM-DD`; every line without its own date lands here.
  final String purchaseDate;
  final List<ReceiptDraftItem> items;

  /// The draft-level category guess (RN `category_id`, the groceries default).
  final String? categoryId;
  final String? categoryName;

  /// The currency the receipt NAMED, normalised (buildReceiptDraft.ts:70-80);
  /// never inferred from the store's country. A foreign one needs a
  /// member-typed rate (see receipt_currency.dart [convertReceiptDraft]).
  final String? receiptCurrency;

  /// Printed store country / region as the model read them.
  final String? receiptCountry;
  final String? receiptRegion;

  /// Tax grouped by label, largest first, and which strategy produced it.
  final List<TaxBreakdownEntry> taxBreakdown;
  final TaxSource taxSource;

  /// A tax rate table exists for the receipt's region.
  final bool regionKnown;

  /// How [purchaseDate] was decided; `none` = fell back to today.
  final ReceiptDateBasis dateBasis;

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
    Object? receiptCurrency = _keep,
  }) => ReceiptDraft(
    vendor: vendor ?? this.vendor,
    purchaseDate: purchaseDate ?? this.purchaseDate,
    items: items ?? this.items,
    categoryId: categoryId,
    categoryName: categoryName,
    receiptCurrency: identical(receiptCurrency, _keep)
        ? this.receiptCurrency
        : receiptCurrency as String?,
    receiptCountry: receiptCountry,
    receiptRegion: receiptRegion,
    taxBreakdown: taxBreakdown,
    taxSource: taxSource,
    regionKnown: regionKnown,
    dateBasis: dateBasis,
  );
}

/// What an extractor returns (RN `RawReceiptDraft`, buildReceiptDraft.ts:36-72),
/// already in integer minor units. Untrusted: [buildReceiptDraft] filters it.
///
/// Amounts are PRE-tax like RN: tax is attributed from [RawReceipt.taxSummary]
/// / [taxCodes] and added on top. [tax] is only the legacy inclusive reading
/// (the amount already holds this much tax) used when nothing else attributes
/// tax; RN's raw path ignores it.
class RawReceiptItem {
  const RawReceiptItem({
    required this.name,
    required this.amount,
    this.rawName,
    this.saved = 0,
    this.tax = 0,
    this.category,
    this.itemDate,
    this.rawCode,
    this.nameSuggestions = const [],
    this.categorySuggestions = const [],
    this.quantity,
    this.unit,
    this.isFuel,
    this.taxCodes = const [],
    this.fees = const [],
  });
  final String name;
  final String? rawName;
  final int amount;
  final int saved;
  final int tax;
  final String? category;
  final String? itemDate;
  final String? rawCode;
  final List<String> nameSuggestions;
  final List<String> categorySuggestions;
  final num? quantity;
  final String? unit;
  final bool? isFuel;
  final List<String> taxCodes;
  final List<ReceiptFee> fees;
}

class RawReceipt {
  const RawReceipt({
    this.vendor,
    this.purchaseDate,
    this.items = const [],
    this.currency,
    this.purchaseDatePrinted,
    this.country,
    this.region,
    this.taxSummary = const [],
    this.total,
  });
  final String? vendor;

  /// The model's own ISO reading of the date: a fallback.
  final String? purchaseDate;

  /// The date verbatim as printed; decides day/month order (receipt_date.dart).
  final String? purchaseDatePrinted;
  final List<RawReceiptItem> items;
  final String? currency;
  final String? country;
  final String? region;
  final List<TaxComponentInput> taxSummary;

  /// Grand total charged, minor units, when printed.
  final int? total;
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

/// buildReceiptDraft.ts:76-82 `titleCase`.
String receiptTitleCase(String value) => value
    .toLowerCase()
    .split(RegExp(r'\s+'))
    .map((w) => w.isEmpty ? w : '${w[0].toUpperCase()}${w.substring(1)}')
    .join(' ');

/// buildReceiptDraft.ts:84-100 `ensureNameSuggestions`: the given suggestions
/// de-duplicated case-insensitively, the title-cased printed name always
/// present (replacing the 7th when full), capped at 7.
List<String> ensureNameSuggestions(String rawName, List<String> suggestions) {
  final title = receiptTitleCase(rawName);
  final out = <String>[];
  final seen = <String>{};
  void add(String s) {
    final t = s.trim();
    if (t.isEmpty) return;
    if (!seen.add(t.toLowerCase())) return;
    out.add(t);
  }

  for (final s in suggestions) {
    add(s);
  }
  if (!seen.contains(title.toLowerCase())) {
    if (out.length >= 7) {
      out[6] = title;
    } else {
      out.add(title);
    }
  }
  return out.length > 7 ? out.sublist(0, 7) : out;
}

/// buildReceiptDraft.ts:291-303 `resolveReceiptCategoryIds`: a line with a
/// category name but no id gets the member's category of that name.
ReceiptDraft resolveReceiptCategoryIds(
  ReceiptDraft draft,
  List<ReceiptCategory> categories,
) {
  final byName = {for (final c in categories) c.name.toLowerCase(): c};
  return draft.copyWith(
    items: [
      for (final item in draft.items)
        if (item.categoryId != null)
          item
        else
          switch (byName[item.categoryName?.trim().toLowerCase()]) {
            final ReceiptCategory c => item.copyWith(
              categoryId: c.id,
              categoryName: c.name,
            ),
            _ => item,
          },
    ],
  );
}

/// buildReceiptDraft.ts:175-289 `buildReceiptDraftFromRaw`.
///
/// A line with no printed name, a negative amount, or a final amount of 0 is
/// dropped; summary rows ("TOTAL", "GST") are dropped, fee lines (deposit, CRV,
/// bag, eco) attach to their product and rebate lines to theirs, and lines with
/// the same code (or name) and date merge (receipt_fees.dart). Tax is
/// attributed per line (receipt_tax.dart) and added to the pre-tax price
/// unless the price already holds it (fuel). A category the member does not
/// have falls back to Groceries; vendor defaults to "Other". The purchase date
/// follows receipt_date.dart: the printed string, with country/recency rules
/// for an ambiguous day/month; else the model's ISO reading; else [today]. A
/// future ISO reading is also refused (RN passes it through; here it would
/// file the expense ahead of today).
///
/// [today] is `YYYY-MM-DD`; [now] only adds a time of day to it.
ReceiptDraft buildReceiptDraft(
  RawReceipt raw,
  List<ReceiptCategory> categories, {
  required String today,
  DateTime? now,
}) {
  final clock = now ?? _parseDay(today);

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

  final lines = <FeeLineInput>[];
  final legacyTax = <String, int>{};
  for (final r in raw.items) {
    final rawPrinted = (r.rawName ?? '').trim();
    final printed = rawPrinted.isNotEmpty ? rawPrinted : r.name.trim();
    if (printed.isEmpty || r.amount < 0) continue;
    final matched = named(r.category);
    final cat = matched ?? grocery;
    final alts = <({String id, String name})>[];
    for (final s in r.categorySuggestions) {
      final c = named(s);
      if (c != null && c.id != cat?.id) alts.add((id: c.id, name: c.name));
      if (alts.length == 3) break;
    }
    final quantity = r.quantity != null && r.quantity! > 0 ? r.quantity : null;
    final unit = r.unit != null && r.unit!.trim().isNotEmpty
        ? r.unit!.trim()
        : null;
    final fuel = isFuelLine(
      isFuel: r.isFuel,
      name: r.name,
      rawName: printed,
      quantity: quantity,
      unit: unit,
    );
    lines.add(
      FeeLineInput(
        rawName: printed,
        rawCode: normalizeReceiptCode(r.rawCode),
        name: receiptTitleCase(r.name.isNotEmpty ? r.name : printed),
        quantity: quantity,
        unit: unit,
        amount: r.amount,
        savedAmount: r.saved < 0 ? 0 : r.saved,
        taxCodes: r.taxCodes,
        taxIncluded: fuel,
        fees: r.fees,
        nameSuggestions: ensureNameSuggestions(printed, r.nameSuggestions),
        categoryId: cat?.id,
        categoryName: cat?.name,
        categorySuggestions: alts,
        lineDate: receiptLineDate(r.itemDate, today),
      ),
    );
    if (r.tax > 0) legacyTax[printed.toLowerCase()] = r.tax;
  }

  final attached = attachFeesAndMerge(lines);
  final profile = getTaxProfile(raw.country, raw.region);
  final taxable = [
    for (final l in attached)
      TaxableLine(
        amount: l.amount,
        taxBase: l.taxBase,
        taxCodes: l.taxCodes,
        taxIncluded: l.taxIncluded,
      ),
  ];
  final attribution = attributeItemTaxes(taxable, raw.taxSummary, profile);
  final paid = linePaidAmounts(taxable, attribution, printedTotal: raw.total);
  final attributed = attribution.source != TaxSource.none;

  final items = <ReceiptDraftItem>[];
  for (final (i, line) in attached.indexed) {
    var amount = paid[i];
    var tax = attribution.lineTaxes[i];
    if (!attributed) {
      // No printed or table tax: keep the extractor's inclusive reading, never
      // more tax than the amount (BudgetReceiptScanScreen.tsx:1127).
      final legacy = legacyTax[line.rawName.toLowerCase()] ?? 0;
      tax = legacy > amount ? amount : legacy;
    }
    if (line.name.isEmpty || amount <= 0) continue;
    items.add(
      ReceiptDraftItem(
        rawName: line.rawName,
        name: line.name,
        amount: amount,
        saved: line.savedAmount,
        tax: tax,
        categoryId: line.categoryId,
        categoryName: line.categoryName,
        date: line.lineDate,
        rawCode: line.rawCode,
        nameSuggestions: line.nameSuggestions,
        categorySuggestions: [
          for (final c in line.categorySuggestions)
            ReceiptCategory(c.id, c.name),
        ],
        depositAmount: line.depositAmount,
        fees: line.fees,
        quantity: line.quantity,
        unit: line.unit,
      ),
    );
  }

  final resolved = resolveReceiptPurchaseDate(
    printed: raw.purchaseDatePrinted,
    iso: raw.purchaseDate,
    country: raw.country,
    now: clock,
  );
  var date = resolved.date;
  var basis = resolved.basis;
  if (basis == ReceiptDateBasis.model && date!.compareTo(today) > 0) {
    date = null;
    basis = ReceiptDateBasis.none;
  }
  final vendor = raw.vendor?.trim() ?? '';
  return ReceiptDraft(
    vendor: vendor.isEmpty ? 'Other' : vendor,
    purchaseDate: date ?? today,
    items: List.unmodifiable(items),
    categoryId: grocery?.id,
    categoryName: grocery?.name,
    receiptCurrency: normalizeReceiptCurrency(raw.currency),
    receiptCountry: raw.country,
    receiptRegion: raw.region,
    taxBreakdown: attribution.breakdown,
    taxSource: attribution.source,
    regionKnown: profile != null,
    dateBasis: basis,
  );
}

DateTime _parseDay(String ymd) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(ymd);
  if (m == null) return DateTime.now();
  return DateTime(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
}

/// RN BudgetReceiptScanScreen.tsx:600-640: a foreign receipt is converted ONCE
/// from the printed figures at the member's rate, line by line, into the
/// budget currency (amounts, savings, tax, deposits). Each line rounds on its
/// own so the total stays the sum of the lines. The result carries no foreign
/// currency any more.
ReceiptDraft convertReceiptDraft(
  ReceiptDraft draft,
  ExchangeRate rate, {
  required String to,
  required Map<String, int> exponents,
}) {
  final from = draft.receiptCurrency;
  if (!needsConversion(from, to)) return draft;
  int c(int v) =>
      convertMinor(v, rate, from: from!, to: to, exponents: exponents);
  return draft.copyWith(
    receiptCurrency: null,
    items: [
      for (final i in draft.items)
        ReceiptDraftItem(
          rawName: i.rawName,
          name: i.name,
          amount: c(i.amount),
          saved: c(i.saved),
          tax: c(i.tax),
          categoryId: i.categoryId,
          categoryName: i.categoryName,
          date: i.date,
          include: i.include,
          rawCode: i.rawCode,
          nameSuggestions: i.nameSuggestions,
          categorySuggestions: i.categorySuggestions,
          depositAmount: c(i.depositAmount),
          fees: [
            for (final f in i.fees) ReceiptFee(f.kind, f.label, c(f.amount)),
          ],
          quantity: i.quantity,
          unit: i.unit,
        ),
    ],
  );
}
