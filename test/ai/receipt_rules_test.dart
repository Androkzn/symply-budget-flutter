// AC-AI-02 / SB-AI-2 receipt-draft rules. Ports RN e112797 cases:
// packages/contracts/__tests__/receipt-date.test.ts,
// src/screens/budget/__tests__/receiptCurrencyChoice.test.ts, plus the tax,
// fee and name rules of buildReceiptDraft.ts / taxAttribution.ts /
// feeAttribution.ts. Money is integer minor units.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/ai/receipts/receipt_currency.dart';
import 'package:symply_budget_flutter/ai/receipts/receipt_date.dart';
import 'package:symply_budget_flutter/ai/receipts/receipt_draft.dart';
import 'package:symply_budget_flutter/ai/receipts/receipt_fees.dart';
import 'package:symply_budget_flutter/ai/receipts/receipt_tax.dart';
import 'package:symply_budget_flutter/ai/ai_entitlement.dart';
import 'package:symply_budget_flutter/ai/receipts/receipt_extractor.dart';
import 'package:symply_budget_flutter/ai/receipts/receipt_session.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/domain/budget_controller.dart';

// The day after the Home Depot receipt was printed (receipt-date.test.ts:11).
final _now = DateTime(2026, 10, 4, 10);

PrintedReceiptDate? _parse(String printed, [String? country]) =>
    parsePrintedReceiptDate(printed, country: country, now: _now);

const _cats = [
  ReceiptCategory('g', 'Groceries'),
  ReceiptCategory('h', 'Home'),
  ReceiptCategory('f', 'Fuel'),
];

void main() {
  group('parsePrintedReceiptDate (receipt-date.test.ts)', () {
    test('files a month-first receipt under the day it was bought', () {
      for (final c in ['CA', 'US', null]) {
        final r = _parse('10/03/26', c)!;
        expect((r.date, r.ambiguous), ('2026-10-03', true));
      }
    });
    test('ignores time and day-of-week noise', () {
      expect(_parse('SAT 10/03/2026 14:22')?.date, '2026-10-03');
      expect(_parse('10-03-26  2:22 PM')?.date, '2026-10-03');
    });
    test('year-first as printed', () {
      for (final (s, d) in [
        ('2026-10-03', '2026-10-03'),
        ('2026/10/03 14:22', '2026-10-03'),
        ('2026.3.10', '2026-03-10'),
      ]) {
        final r = _parse(s)!;
        expect((r.date, r.ambiguous), (d, false));
      }
    });
    test('spelled months, English or French', () {
      expect(_parse('03 OCT 2026')?.date, '2026-10-03');
      expect(_parse('3-Oct-26')?.date, '2026-10-03');
      expect(_parse('Oct 3, 2026')?.date, '2026-10-03');
      expect(_parse('October 3rd 2026')?.date, '2026-10-03');
      expect(_parse('03 OCTOBRE 2026')?.date, '2026-10-03');
      expect(_parse('10 mars 2026')?.date, '2026-03-10');
      expect(_parse('1er août 2026'), isNull);
      expect(_parse('01 août 2026')?.date, '2026-08-01');
    });
    test('a product line is not a month', () {
      expect(_parse('MARGARINE 2 25'), isNull);
      expect(_parse('DECAF 12 26'), isNull);
    });
    test('a part over 12 settles the order', () {
      final a = _parse('25/09/26', 'US')!;
      expect((a.date, a.ambiguous), ('2026-09-25', false));
      final b = _parse('09/25/26', 'GB')!;
      expect((b.date, b.ambiguous), ('2026-09-25', false));
    });
    test('identical parts are unambiguous', () {
      final r = _parse('05/05/26')!;
      expect((r.date, r.ambiguous), ('2026-05-05', false));
    });
    test('two-digit year printed first', () {
      final r = _parse('26/10/03')!;
      expect((r.date, r.ambiguous), ('2026-10-03', false));
    });
    test('both orders real: US month-first, elsewhere day-first', () {
      expect(_parse('03/10/26', 'US')?.date, '2026-03-10');
      expect(_parse('03/10/26', 'GB')?.date, '2026-10-03');
      expect(_parse('10/03/26', 'GB')?.date, '2026-03-10');
    });
    test('Canada or unknown country: the reading nearest today', () {
      expect(_parse('03/10/26', 'CA')?.date, '2026-10-03');
      expect(_parse('03/10/26', null)?.date, '2026-10-03');
      expect(_parse('03/10/26', '')?.date, '2026-10-03');
    });
    test('a future reading is dropped', () {
      final r = _parse('11/09/26', 'US')!;
      expect((r.date, r.ambiguous), ('2026-09-11', false));
    });
    test('tomorrow is accepted (timezone slack), the day after is not', () {
      expect(_parse('2026-10-05')?.date, '2026-10-05');
      expect(_parse('2026-10-06'), isNull);
    });
    test('no opinion on stale, impossible or missing dates', () {
      expect(_parse('2004-07-26'), isNull);
      expect(_parse('2026-02-30'), isNull);
      expect(_parse('13/13/26'), isNull);
      expect(_parse('no date here'), isNull);
      expect(parsePrintedReceiptDate(null, now: _now), isNull);
      expect(parsePrintedReceiptDate('', now: _now), isNull);
    });
  });

  group('resolveReceiptPurchaseDate', () {
    test('printed beats the model when they disagree', () {
      final a = resolveReceiptPurchaseDate(
        printed: '10/03/26',
        iso: '2026-03-10',
        country: 'CA',
        now: _now,
      );
      expect(
        (a.date, a.basis),
        ('2026-10-03', ReceiptDateBasis.printedAmbiguous),
      );
      final b = resolveReceiptPurchaseDate(
        printed: 'Oct 3, 2026',
        iso: '2026-03-10',
        now: _now,
      );
      expect((b.date, b.basis), ('2026-10-03', ReceiptDateBasis.printed));
    });
    test('falls back to the model reading', () {
      for (final printed in ['yesterday', null]) {
        final r = resolveReceiptPurchaseDate(
          printed: printed,
          iso: '2026-10-03',
          now: _now,
        );
        expect((r.date, r.basis), ('2026-10-03', ReceiptDateBasis.model));
      }
    });
    test('an old model date passes through; a bad one yields none', () {
      final old = resolveReceiptPurchaseDate(iso: '2004-07-26', now: _now);
      expect((old.date, old.basis), ('2004-07-26', ReceiptDateBasis.model));
      for (final iso in ['10/03/26', '2026-13-40', null]) {
        final r = resolveReceiptPurchaseDate(iso: iso, now: _now);
        expect((r.date, r.basis), (null, ReceiptDateBasis.none));
      }
    });
  });

  group('resolveScanCurrency (receiptCurrencyChoice.test.ts)', () {
    test('printed currency wins over everything', () {
      expect(
        resolveScanCurrency(
          printed: 'USD',
          receiptCountry: 'CA',
          memberCountry: 'CA',
          memberCurrency: 'CAD',
        ),
        'USD',
      );
    });
    test('symbol or alias normalises', () {
      expect(resolveScanCurrency(printed: '£', memberCurrency: 'CAD'), 'GBP');
      expect(
        resolveScanCurrency(printed: 'us\$', memberCurrency: 'CAD'),
        'USD',
      );
    });
    test('a bare dollar sign decides nothing', () {
      expect(normalizeReceiptCurrency('\$'), isNull);
      expect(resolveScanCurrency(printed: '\$', memberCurrency: 'CAD'), 'CAD');
    });
    test('falls back to the member currency', () {
      expect(resolveScanCurrency(printed: null, memberCurrency: 'CAD'), 'CAD');
    });
    test(
      'infers from the address when the member is demonstrably elsewhere',
      () {
        expect(
          resolveScanCurrency(
            receiptCountry: 'US',
            memberCountry: 'CA',
            memberCurrency: 'CAD',
          ),
          'USD',
        );
      },
    );
    test('does not infer when the member is in that country', () {
      expect(
        resolveScanCurrency(
          receiptCountry: 'CA',
          memberCountry: 'CA',
          memberCurrency: 'CAD',
        ),
        'CAD',
      );
    });
    test('does not infer when the home country is unknown', () {
      expect(
        resolveScanCurrency(
          receiptCountry: 'CA',
          memberCountry: null,
          memberCurrency: 'USD',
        ),
        'USD',
      );
    });
    test('ignores a country whose currency cannot be displayed', () {
      expect(
        resolveScanCurrency(
          receiptCountry: 'NO',
          memberCountry: 'CA',
          memberCurrency: 'CAD',
        ),
        'CAD',
      );
    });
  });

  group('exchange rate (currencyConversion.ts)', () {
    test('parseRate accepts either separator and bounds the band', () {
      expect(ExchangeRate.parse('1.37'), isNotNull);
      expect(ExchangeRate.parse('1,37'), isNotNull);
      expect(ExchangeRate.parse('.5'), isNotNull);
      for (final bad in [
        '',
        '0',
        'abc',
        '1.2.3',
        '-1',
        '0.00001',
        '100001',
        null,
      ]) {
        expect(ExchangeRate.parse(bad), isNull, reason: '$bad');
      }
    });
    test('converts per line in the target minor unit, half up', () {
      final r = ExchangeRate.parse('1.37')!;
      int c(int v, String from, String to) =>
          convertMinor(v, r, from: from, to: to, exponents: Money.exponents);
      expect(c(1000, 'USD', 'CAD'), 1370);
      expect(c(1, 'USD', 'CAD'), 1); // 1.37 -> 1
      expect(c(50, 'USD', 'CAD'), 69); // 68.5 -> 69
      expect(c(1000, 'USD', 'JPY'), 14); // 10.00 * 1.37 = 13.7 -> whole yen
      expect(c(1000, 'JPY', 'CAD'), 137000); // 1000 yen * 1.37 = 1370.00 CAD
      expect(c(0, 'USD', 'CAD'), 0);
    });
    test('needsConversion', () {
      expect(needsConversion('USD', 'CAD'), isTrue);
      expect(needsConversion('CAD', 'CAD'), isFalse);
      expect(needsConversion(null, 'CAD'), isFalse);
    });
  });

  group('tax attribution (taxAttribution.ts)', () {
    TaxAttribution run(
      List<TaxableLine> lines,
      List<TaxComponentInput> summary, [
      TaxProfile? profile,
    ]) => attributeItemTaxes(lines, summary, profile);

    test('printed coded tax splits by price and sums to the cent', () {
      final a = run(
        [
          const TaxableLine(amount: 1000, taxCodes: ['G']),
          const TaxableLine(amount: 2000, taxCodes: ['G']),
          const TaxableLine(amount: 500),
        ],
        [const TaxComponentInput(code: 'G', label: 'GST', amount: 151)],
      );
      expect(a.source, TaxSource.printedCoded);
      expect(a.lineTaxes, [50, 101, 0]);
      expect(a.totalTax, 151);
      expect(a.breakdown.single.label, 'GST');
    });
    test('printed unlabelled total spreads across all lines', () {
      final a = run(
        [const TaxableLine(amount: 1000), const TaxableLine(amount: 3000)],
        [const TaxComponentInput(label: 'Tax', amount: 100)],
      );
      expect(a.source, TaxSource.printedSpread);
      expect(a.lineTaxes, [25, 75]);
    });
    test('largest remainder gives leftover cents deterministically', () {
      final a = run(
        [
          const TaxableLine(amount: 100),
          const TaxableLine(amount: 100),
          const TaxableLine(amount: 100),
        ],
        [const TaxComponentInput(amount: 10)],
      );
      expect(a.lineTaxes, [4, 3, 3]);
      expect(a.totalTax, 10);
    });
    test('region rate table when only flags are printed', () {
      final bc = getTaxProfile('CA', 'BC');
      final a = run(
        [
          const TaxableLine(amount: 1000, taxCodes: ['G', 'P']),
          const TaxableLine(amount: 1000, taxCodes: ['G']),
        ],
        const [],
        bc,
      );
      expect(a.source, TaxSource.profileRates);
      expect(a.lineTaxes, [120, 50]);
      expect(a.breakdown.map((b) => (b.label, b.amount)), [
        ('GST', 100),
        ('PST', 70),
      ]);
    });
    test('profile lookup: code, name, US single flag, unknown', () {
      expect(getTaxProfile('CA', 'quebec')?.region, 'QC');
      expect(getTaxProfile('CA', 'QC')!.rates['P']!.rate, 9975);
      expect(getTaxProfile('US', 'TX')!.rates['S']!.rate, 6250);
      expect(getTaxProfile('US', 'OR'), isNull); // no sales tax
      expect(getTaxProfile('CA', 'ZZ'), isNull);
      expect(getTaxProfile('CA', null), isNull);
    });
    test('nothing to go on means zero tax', () {
      final a = run([const TaxableLine(amount: 500)], const []);
      expect(a.source, TaxSource.none);
      expect(a.totalTax, 0);
    });
    test('fuel keeps its included tax out of the paid amount', () {
      final lines = [
        const TaxableLine(amount: 7500, taxIncluded: true),
        const TaxableLine(amount: 200, taxCodes: ['G']),
      ];
      final a = run(lines, [
        const TaxComponentInput(label: 'GST', amount: 357, included: true),
        const TaxComponentInput(code: 'G', label: 'GST', amount: 10),
      ]);
      expect(a.lineTaxes, [357, 10]);
      expect(a.lineIncludedTaxes, [357, 0]);
      expect(linePaidAmounts(lines, a), [7500, 210]);
    });
    test('a printed total puts back included tax a model stripped', () {
      final lines = [const TaxableLine(amount: 7143, taxIncluded: true)];
      final a = run(lines, [
        const TaxComponentInput(label: 'GST', amount: 357, included: true),
      ]);
      expect(linePaidAmounts(lines, a), [7143]);
      expect(linePaidAmounts(lines, a, printedTotal: 7500), [7500]);
      expect(linePaidAmounts(lines, a, printedTotal: 9999), [7143]);
    });
    test('isFuelLine: model flag, else volume AND fuel name', () {
      expect(isFuelLine(isFuel: true), isTrue);
      expect(isFuelLine(name: 'Regular', quantity: 45.3, unit: 'L'), isTrue);
      expect(
        isFuelLine(name: 'PREMIUM GROUND BEEF', quantity: 1, unit: 'kg'),
        isFalse,
      );
      expect(isFuelLine(name: 'MILK 4L', quantity: 4, unit: 'L'), isFalse);
    });
  });

  group('fee attribution (feeAttribution.ts)', () {
    FeeLineInput line(
      String raw,
      int amount, {
      String? code,
      List<String> tax = const [],
      String? date,
      int saved = 0,
    }) => FeeLineInput(
      rawName: raw,
      name: raw,
      amount: amount,
      rawCode: code,
      taxCodes: tax,
      lineDate: date,
      savedAmount: saved,
    );

    test('classifies fee kinds', () {
      expect(classifyFeeKind('Bottle Deposit'), FeeKind.deposit);
      expect(classifyFeeKind('CRV'), FeeKind.crv);
      expect(classifyFeeKind('Bag fee'), FeeKind.bag);
      expect(classifyFeeKind('Enviro levy'), FeeKind.environmental);
      expect(classifyFeeKind('Milk'), isNull);
    });
    test('a deposit attaches to its product and leaves the tax base', () {
      final p = attachFeesAndMerge([
        line('COLA 12PK', 899, tax: ['G']),
        line('BOTTLE DEPOSIT', 120),
      ]).single;
      expect(p.amount, 1019);
      expect(p.depositAmount, 120);
      expect(p.taxBase, 899);
      expect(p.fees.single.kind, FeeKind.deposit);
    });
    test('summary rows are dropped', () {
      final out = attachFeesAndMerge([
        line('MILK', 500),
        line('SUBTOTAL', 500),
        line('GST', 25),
        line('TOTAL', 525),
        line('VISA', 525),
      ]);
      expect(out.map((p) => p.rawName), ['MILK']);
    });
    test('a discount line saves on its parent, by referenced code', () {
      final out = attachFeesAndMerge([
        line('CHEESE', 700, code: '0123'),
        line('TOMATO', 300, code: '0456'),
        line('TPD/0123', 100),
      ]);
      expect(out.first.savedAmount, 100);
      expect(out.last.savedAmount, 0);
    });
    test('same code or name merges, lines dated apart do not', () {
      final merged = attachFeesAndMerge([
        line('APPLE', 100, code: '9'),
        line('APPLE', 150, code: '9', tax: ['g']),
      ]);
      expect(merged.single.amount, 250);
      expect(merged.single.taxCodes, ['G']);
      final apart = attachFeesAndMerge([
        line('VET VISIT', 8000, date: '2026-01-02'),
        line('VET VISIT', 8000, date: '2026-02-03'),
        line('VET VISIT', 500, date: '2026-02-03'),
      ]);
      expect(apart.map((p) => p.amount), [8000, 8500]);
    });
    test('normalizeReceiptCode keeps digits only', () {
      expect(normalizeReceiptCode('ab-12 3'), '123');
      expect(normalizeReceiptCode('abc'), isNull);
      expect(normalizeReceiptCode(null), isNull);
    });
  });

  group('item names (ensureNameSuggestions)', () {
    test('title case is always offered, de-duplicated case-insensitively', () {
      expect(ensureNameSuggestions('MILK 2L', ['Whole Milk', 'whole milk']), [
        'Whole Milk',
        'Milk 2l',
      ]);
      expect(ensureNameSuggestions('MILK 2L', ['milk 2l']), ['milk 2l']);
    });
    test('capped at 7, the title replacing the last', () {
      final seven = [for (var i = 0; i < 9; i++) 'Alt $i'];
      final out = ensureNameSuggestions('MILK', seven);
      expect(out, hasLength(7));
      expect(out.last, 'Milk');
    });
  });

  group('buildReceiptDraft with the rules', () {
    String today = '2026-10-04';

    test('printed tax is added on top and totals reconcile', () {
      final d = buildReceiptDraft(
        const RawReceipt(
          vendor: 'Mart',
          country: 'CA',
          region: 'BC',
          taxSummary: [TaxComponentInput(code: 'G', label: 'GST', amount: 50)],
          items: [
            RawReceiptItem(name: 'Soap', amount: 1000, taxCodes: ['G']),
            RawReceiptItem(name: 'Rice', amount: 500),
          ],
        ),
        _cats,
        today: today,
      );
      expect(d.taxSource, TaxSource.printedCoded);
      expect(d.regionKnown, isTrue);
      expect(d.items.map((i) => i.amount), [1050, 500]);
      expect(d.items.map((i) => i.tax), [50, 0]);
      expect(d.totalAmount, 1550);
      expect(d.taxAmount, 50);
      expect(d.subtotalAmount, 1500);
      expect(d.taxBreakdown.single.label, 'GST');
    });
    test('region rates apply when no tax is printed', () {
      final d = buildReceiptDraft(
        const RawReceipt(
          country: 'CA',
          region: 'ON',
          items: [
            RawReceiptItem(name: 'Pen', amount: 1000, taxCodes: ['H']),
          ],
        ),
        _cats,
        today: today,
      );
      expect(d.taxSource, TaxSource.profileRates);
      expect(d.items.single.amount, 1130);
      expect(d.items.single.tax, 130);
    });
    test('fuel price already holds its tax', () {
      final d = buildReceiptDraft(
        const RawReceipt(
          taxSummary: [
            TaxComponentInput(label: 'GST', amount: 357, included: true),
          ],
          total: 7500,
          items: [
            RawReceiptItem(
              name: 'Regular',
              amount: 7143,
              quantity: 50.2,
              unit: 'L',
              category: 'Fuel',
            ),
          ],
        ),
        _cats,
        today: today,
      );
      expect(d.items.single.amount, 7500);
      expect(d.items.single.tax, 357);
      expect(d.items.single.categoryId, 'f');
    });
    test('fees attach, summary rows go, names get suggestions', () {
      final d = buildReceiptDraft(
        const RawReceipt(
          items: [
            RawReceiptItem(name: 'COLA 12PK', amount: 899),
            RawReceiptItem(name: 'BOTTLE DEPOSIT', amount: 120),
            RawReceiptItem(name: 'TOTAL', amount: 1019),
          ],
        ),
        _cats,
        today: today,
      );
      expect(d.items, hasLength(1));
      expect(d.items.single.amount, 1019);
      expect(d.items.single.depositAmount, 120);
      expect(d.items.single.nameSuggestions, ['Cola 12pk']);
    });
    test('category suggestions skip the chosen one, max 3, only real ones', () {
      final d = buildReceiptDraft(
        const RawReceipt(
          items: [
            RawReceiptItem(
              name: 'Hammer',
              amount: 900,
              category: 'Home',
              categorySuggestions: ['Home', 'Fuel', 'Nope', 'Groceries'],
            ),
          ],
        ),
        _cats,
        today: today,
      );
      expect(d.items.single.categoryId, 'h');
      expect(d.items.single.categorySuggestions.map((c) => c.id), ['f', 'g']);
    });
    test('the printed date decides day/month order', () {
      final d = buildReceiptDraft(
        const RawReceipt(
          purchaseDate: '2026-03-10',
          purchaseDatePrinted: '10/03/26',
          country: 'CA',
          items: [RawReceiptItem(name: 'Pen', amount: 100)],
        ),
        _cats,
        today: today,
      );
      expect(d.purchaseDate, '2026-10-03');
      expect(d.dateBasis, ReceiptDateBasis.printedAmbiguous);
    });
    test('no usable date falls back to today; a future ISO is refused', () {
      for (final iso in [null, '2099-01-01']) {
        final d = buildReceiptDraft(
          RawReceipt(
            purchaseDate: iso,
            items: const [RawReceiptItem(name: 'Pen', amount: 100)],
          ),
          _cats,
          today: today,
        );
        expect(d.purchaseDate, today);
        expect(d.dateBasis, ReceiptDateBasis.none);
      }
    });
    test('currency is only what the receipt named, normalised', () {
      ReceiptDraft b(String? c) => buildReceiptDraft(
        RawReceipt(
          currency: c,
          country: 'US',
          items: const [RawReceiptItem(name: 'Pen', amount: 100)],
        ),
        _cats,
        today: today,
      );
      expect(b('us\$').receiptCurrency, 'USD');
      expect(b('eur').receiptCurrency, 'EUR');
      expect(b('\$').receiptCurrency, isNull);
      expect(b('XYZ').receiptCurrency, isNull);
      expect(b(null).receiptCurrency, isNull); // never from the country
    });
    test('resolveReceiptCategoryIds fills ids from names only', () {
      final d = ReceiptDraft(
        vendor: 'v',
        purchaseDate: today,
        items: const [
          ReceiptDraftItem(
            rawName: 'a',
            name: 'a',
            amount: 1,
            categoryName: 'home',
          ),
          ReceiptDraftItem(
            rawName: 'b',
            name: 'b',
            amount: 1,
            categoryId: 'x',
            categoryName: 'Home',
          ),
          ReceiptDraftItem(rawName: 'c', name: 'c', amount: 1),
        ],
      );
      final r = resolveReceiptCategoryIds(d, _cats);
      expect(r.items.map((i) => i.categoryId), ['h', 'x', null]);
      expect(r.items.first.categoryName, 'Home');
    });
    test('convertReceiptDraft converts once, line by line', () {
      final d = buildReceiptDraft(
        const RawReceipt(
          currency: 'USD',
          items: [
            RawReceiptItem(name: 'A', amount: 333, saved: 100, tax: 33),
            RawReceiptItem(name: 'B', amount: 333),
          ],
        ),
        _cats,
        today: today,
      );
      final c = convertReceiptDraft(
        d,
        ExchangeRate.parse('1.5')!,
        to: 'CAD',
        exponents: Money.exponents,
      );
      expect(c.items.map((i) => i.amount), [500, 500]); // 499.5 -> 500
      expect(c.items.first.saved, 150);
      expect(c.items.first.tax, 50); // 49.5 -> 50
      expect(c.receiptCurrency, isNull);
      expect(c.totalAmount, 1000);
      // Same currency: untouched.
      expect(
        identical(
          convertReceiptDraft(
            c,
            ExchangeRate.parse('2')!,
            to: 'CAD',
            exponents: Money.exponents,
          ),
          c,
        ),
        isTrue,
      );
    });
  });

  group('foreign receipt at confirm', () {
    String id(int v) =>
        '00000000-0000-4000-8000-${v.toString().padLeft(12, '0')}';

    Future<(ReceiptDraftSession, BudgetController, List<Object?>)> rig() async {
      var n = 10;
      var ms = 0;
      final persists = <Object?>[];
      final c = BudgetController(
        state: BudgetState.fold([]),
        deviceId: id(1),
        memberId: id(2),
        persist: (s) async => persists.add(s),
        now: () => DateTime.utc(2026, 6, 15, 0, 0, 0, ms += 10),
        nextId: () => id(n++),
      );
      await c.addAccount('Chequing', const Money(0));
      final g = c.newId();
      await c.edit(
        entity: EntityKind.categoryGroup,
        id: g,
        fields: {'name': 'Living', 'order': 0},
      );
      await c.edit(
        entity: EntityKind.category,
        id: c.newId(),
        fields: {
          'groupId': g,
          'name': 'Groceries',
          'order': 0,
          'archived': false,
        },
      );
      persists.clear();
      final s = ReceiptDraftSession(
        controller: c,
        extractor: FakeReceiptExtractor(
          receipt: const RawReceipt(
            vendor: 'Diner',
            currency: 'USD',
            items: [RawReceiptItem(name: 'Lunch', amount: 1000)],
          ),
        ),
        gate: () => const AiGateDecision.allow(),
      );
      await s.scan(ReceiptImage(Uint8List.fromList([1, 2, 3])));
      return (s, c, persists);
    }

    test('without a rate it is rejected and nothing is written', () async {
      final (s, _, persists) = await rig();
      await expectLater(
        s.confirm(),
        throwsA(
          isA<ReceiptConfirmException>().having(
            (e) => e.code,
            'code',
            'exchange_rate_required',
          ),
        ),
      );
      expect(persists, isEmpty);
    });

    test(
      'with the member rate the line is converted once on confirm',
      () async {
        final (s, c, _) = await rig();
        expect(s.draft!.receiptCurrency, 'USD');
        final r = await s.confirm(exchangeRate: ExchangeRate.parse('1.37'));
        expect(r.written, 1);
        final tx = c.view.transactions.where((t) => t.kind == 'expense').single;
        expect(tx.amount.minor, 1370);
        expect(tx.amount.currency, c.view.currency);
      },
    );
  });
}
