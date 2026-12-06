import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/domain/budget_controller.dart';
import 'package:symply_budget_flutter/export/budget_export.dart';

import '../budget_ui/budget_home_test.dart' show Harness, uuid;

final at = DateTime.utc(2026, 12, 3);

Future<BudgetController> fixture() async {
  final h = Harness();
  final c = h.controller;
  addTearDown(c.dispose);
  await c.addAccount('Cash, CAD', const Money(10000));
  await c.addAccount('Reserve', const Money(2000));
  await c.edit(
    entity: EntityKind.categoryGroup,
    id: uuid(100),
    fields: {'name': 'Everyday', 'order': 0},
  );
  await c.edit(
    entity: EntityKind.category,
    id: uuid(101),
    fields: {
      'name': 'Food',
      'groupId': uuid(100),
      'order': 0,
      'archived': false,
    },
  );
  for (final kind in ['expense', 'income', 'transfer']) {
    await c.addTransaction(
      kind: kind,
      amount: const Money(1234),
      accountId: c.view.accounts.first.id,
      categoryId: kind == 'transfer' ? null : uuid(101),
      toAccountId: kind == 'transfer' ? c.view.accounts.last.id : null,
      date: '2026-12-03',
      payee: '=dangerous()',
      note: 'quote " and\nnewline',
    );
  }
  await c.edit(
    entity: EntityKind.monthBudget,
    id: monthBudgetId(uuid(101), '2026-12'),
    fields: {'amount': const Money(5000).toJson()},
  );
  return c;
}

void main() {
  test(
    'selected spending excludes all unselected tables and private income',
    () async {
      final c = await fixture();
      final tables = budgetExportTables(
        c.view,
        selected: {ExportSection.spending},
        exportedAt: at,
      );
      expect(tables.map((t) => t.name), ['Spending']);
      expect(tables.single.rows, hasLength(1));
      expect(tables.single.rows.single[3], 1234);
      expect(tables.single.rows.single[6], 'Cash, CAD');
      expect(tables.single.rows.single[8], 'Food');
    },
  );
  test('all supported tables preserve balances, transactions and monthly allocation', () async {
    final c = await fixture();
    final tables = budgetExportTables(
      c.view,
      // Newer kinds: export_completeness_test.dart.
      selected: ExportSection.values
          .where((s) => s.index <= ExportSection.monthlyBudgets.index)
          .toSet(),
      exportedAt: at,
    );
    expect(tables.map((t) => t.name), [
      'Summary',
      'Accounts',
      'Spending',
      'Income',
      'Transfers',
      'Category Groups',
      'Categories',
      'Monthly Budgets',
    ]);
    expect(tables[1].rows.map((r) => r[5]), [8766, 3234]);
    expect(tables.last.rows.single[4], 5000);
    expect(tables.last.rows.single[2], uuid(101));
    expect(tables.last.rows.single[3], 'Food');
    expect(tables[4].rows.single[10], 'Reserve');
  });
  test('CSV escapes commas quotes line breaks and spreadsheet formulas', () {
    expect(csvCell('a,"b"\nc'), '"a,""b""\nc"');
    for (final value in ['=SUM(A1)', '+1', '-1', '@bad', '  =bad', '\tbad']) {
      expect(csvCell(value), startsWith("'"));
    }
    expect(csvCell(null), '');
    expect(csvCell(1234), '1234');
  });
  test(
    'CSV bundle is readable labeled text rather than an invented ZIP format',
    () {
      final text = csvBundleText([
        ExportTable(
          'Spending',
          ['amount_minor', 'note'],
          [
            [1234, 'safe'],
          ],
        ),
      ], exportedAt: at);
      expect(
        text,
        contains('===== spending.csv =====\namount_minor,note\n1234,safe\n'),
      );
      expect(text, contains('Amounts are integer cents'));
      expect(text, contains('2026-12-03T00:00:00.000Z'));
    },
  );
  test(
    'empty selection refuses export instead of silently including private data',
    () async {
      final c = await fixture();
      expect(
        () => budgetExportTables(c.view, selected: {}, exportedAt: at),
        throwsStateError,
      );
      expect(() => workbookXlsx([]), throwsStateError);
    },
  );
  test(
    'invalid workbook names dimensions duplicate names fail before writing',
    () {
      for (final tables in [
        [
          ExportTable('bad/name', ['a'], []),
        ],
        [
          ExportTable('Same', ['a'], []),
          ExportTable('same', ['a'], []),
        ],
        [ExportTable('Empty', [], [])],
        [
          ExportTable(
            'Mismatch',
            ['a'],
            [
              [1, 2],
            ],
          ),
        ],
      ]) {
        expect(() => workbookXlsx(tables), throwsStateError);
      }
    },
  );
  test(
    'filename includes safe budget slug and format, UTC date, bounded length',
    () {
      expect(
        budgetExportFileName(at, 'My Family / CAD', xlsx: true),
        'symply-budget-2026-12-03-my-family-cad.xlsx',
      );
      expect(
        budgetExportFileName(at, '???', xlsx: false),
        'symply-budget-2026-12-03.csv.txt',
      );
      expect(
        budgetExportFileName(at, 'a' * 100, xlsx: true).length,
        lessThan(80),
      );
    },
  );
  test('XLSX uses literal strings and exact large integers, valid package relationships', () {
    final bytes = workbookXlsx([
      ExportTable(
        'Exact',
        ['small', 'large', 'formula', 'xml'],
        [
          [1234, 9007199254740991, '=1+1', '<&"'],
        ],
      ),
    ]);
    final zip = ZipDecoder().decodeBytes(bytes, verify: true);
    final sheet = utf8.decode(
      zip.findFile('xl/worksheets/sheet1.xml')!.content as List<int>,
    );
    expect(sheet, contains('<c r="A2"><v>1234</v></c>'));
    expect(
      sheet,
      contains('t="inlineStr"><is><t xml:space="preserve">9007199254740991'),
    );
    expect(sheet, contains('=1+1'));
    expect(sheet, isNot(contains('<f>')));
    expect(sheet, contains('&lt;&amp;&quot;'));
    expect(zip.findFile('[Content_Types].xml'), isNotNull);
    expect(zip.findFile('xl/_rels/workbook.xml.rels'), isNotNull);
  });
  test(
    'writes synthetic artifacts for the independent spreadsheet reader',
    () async {
      final c = await fixture();
      final tables = budgetExportTables(
        c.view,
        selected: ExportSection.values.toSet(),
        exportedAt: at,
      );
      const output = String.fromEnvironment('SYMPLY_EXPORT_VALIDATION_DIR');
      await Directory(output).create(recursive: true);
      await File('$output/budget.xlsx').writeAsBytes(workbookXlsx(tables));
      await File('$output/budget.csv.txt')
          .writeAsString(csvBundleText(tables, exportedAt: at));
      await File('$output/exact.xlsx').writeAsBytes(
        workbookXlsx([
          ExportTable(
            'Exact',
            ['large', 'formula'],
            [
              [9007199254740991, '=1+1'],
            ],
          ),
        ]),
      );
    },
    skip: const String.fromEnvironment('SYMPLY_EXPORT_VALIDATION_DIR') == '',
  );
}
