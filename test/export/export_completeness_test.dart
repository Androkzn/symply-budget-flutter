// AC-DATA-01 / SB-DATA-1 export half: every ledger kind is exported, the
// output is deterministic, the CSV parses back and the XLSX reads back.
//
// No spreadsheet reader package is in pubspec, so the XLSX is read back with
// `archive` (already a dependency) and the cell grammar the writer emits; the
// independent readers are the SYMPLY_EXPORT_VALIDATION_DIR artifacts in
// budget_export_test.dart and the host check in scripts/e2e/data_journey.py.
import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/domain/budget_controller.dart';
import 'package:symply_budget_flutter/export/budget_export.dart';

import '../budget_ui/budget_home_test.dart' show uuid;
import 'budget_export_test.dart' show at, fixture;

Map<String, Object> _m(int minor) => Money(minor).toJson();

/// The base fixture plus one live record of every newer kind.
Future<BudgetController> fullFixture() async {
  final c = await fixture();
  final cat = uuid(101);
  Future<void> put(EntityKind kind, String id, Map<String, Object?> f) =>
      c.edit(entity: kind, id: id, fields: f);
  await put(EntityKind.monthGoal, '2026-12', {'plannedBudget': _m(90000)});
  await put(EntityKind.subBudget, '$cat:2026-12', {
    'limitType': 'amount',
    'amount': _m(5000),
  });
  await put(EntityKind.plannedItem, uuid(201), {
    'title': 'Roof, "new"',
    'timeframe': '1_year',
    'priority': 'high',
    'status': 'planned',
    'estimatedMin': _m(100000),
  });
  await put(EntityKind.savingsIncome, uuid(301), {
    'sourceType': 'payroll',
    'label': 'Salary',
    'amount': _m(400000),
    'date': '2026-12-01',
  });
  await put(EntityKind.savingsSpending, uuid(302), {
    'label': 'Rent',
    'amount': _m(150000),
    'date': '2026-12-01',
  });
  await put(EntityKind.savingsGoal, uuid(303), {
    'type': 'custom',
    'name': 'Trip',
    'target': _m(10000),
    'current': _m(0),
    'status': 'active',
  });
  await put(EntityKind.savingsRecurring, uuid(304), {
    'label': 'Rent',
    'amount': _m(150000),
    'isEssential': true,
    'active': true,
    'isAutomated': false,
    'scopeType': 'all_year',
    'source': 'manual',
  });
  await put(EntityKind.savingsIncomeTemplate, uuid(305), {
    'sourceType': 'payroll',
    'label': 'Salary',
    'amount': _m(400000),
    'active': true,
  });
  await put(EntityKind.savingsTarget, uuid(306), {
    'period': '2026-12',
    'target': _m(20000),
  });
  await put(EntityKind.pensionAccount, uuid(401), {
    'accountType': 'tfsa',
    'isEmployerPlan': false,
    'balanceBase': _m(300000),
    'isRoomOnly': false,
  });
  await put(EntityKind.pensionTransaction, uuid(402), {
    'accountId': uuid(401),
    'type': 'contribution',
    'kind': 'regular',
    'contributor': 'self',
    'period': '2026-12',
    'amount': _m(1000),
    'date': '2026-12-02',
    'source': 'manual',
  });
  await put(EntityKind.wish, uuid(501), {
    'title': 'Bike',
    'estimate': _m(90000),
    'status': 'active',
    'order': 0,
  });
  await put(EntityKind.wishEntry, uuid(502), {
    'wishId': uuid(501),
    'kind': 'note',
    'body': '=HYPERLINK("x")',
  });
  expect(c.view.invalid, isEmpty);
  return c;
}

/// RFC 4180 reader for one CSV section (quotes, doubled quotes, CR/LF).
List<List<String>> parseCsv(String text) {
  final rows = <List<String>>[];
  var row = <String>[];
  final cell = StringBuffer();
  var quoted = false;
  for (var i = 0; i < text.length; i++) {
    final ch = text[i];
    if (quoted) {
      if (ch == '"' && i + 1 < text.length && text[i + 1] == '"') {
        cell.write('"');
        i++;
      } else if (ch == '"') {
        quoted = false;
      } else {
        cell.write(ch);
      }
    } else if (ch == '"') {
      quoted = true;
    } else if (ch == ',') {
      row.add(cell.toString());
      cell.clear();
    } else if (ch == '\n') {
      row.add(cell.toString());
      cell.clear();
      rows.add(row);
      row = <String>[];
    } else {
      cell.write(ch);
    }
  }
  expect(quoted, isFalse, reason: 'unterminated quote');
  if (cell.isNotEmpty || row.isNotEmpty) rows.add([...row, cell.toString()]);
  return rows;
}

/// Splits the bundle into `name -> rows` and checks the header lines.
Map<String, List<List<String>>> parseBundle(String text) {
  expect(text, startsWith('# symply-budget-export v1\n'));
  final out = <String, List<List<String>>>{};
  final marker = RegExp(r'^===== ([a-z0-9_\-]+)\.csv =====\n', multiLine: true);
  final matches = marker.allMatches(text).toList();
  for (var i = 0; i < matches.length; i++) {
    final end = i + 1 < matches.length ? matches[i + 1].start : text.length;
    var body = text.substring(matches[i].end, end);
    if (i + 1 < matches.length) {
      expect(body, endsWith('\n\n'));
      body = body.substring(0, body.length - 1);
    }
    out[matches[i].group(1)!] = parseCsv(body);
  }
  return out;
}

String _unxml(String s) => s
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&apos;', "'")
    .replaceAll('&amp;', '&');

int _col(String ref) {
  var n = 0;
  for (final u in RegExp('[A-Z]+').firstMatch(ref)!.group(0)!.codeUnits) {
    n = n * 26 + u - 64;
  }
  return n - 1;
}

/// Reads every sheet back as `name -> rows of cell text` ('' for empty).
Map<String, List<List<String>>> readXlsx(List<int> bytes) {
  final zip = ZipDecoder().decodeBytes(bytes, verify: true);
  String part(String name) =>
      utf8.decode(zip.findFile(name)!.content as List<int>);
  final workbook = part('xl/workbook.xml');
  final rels = part('xl/_rels/workbook.xml.rels');
  final out = <String, List<List<String>>>{};
  for (final sheet in RegExp(
    r'<sheet name="([^"]*)" sheetId="\d+" r:id="(rId\d+)"/>',
  ).allMatches(workbook)) {
    final target = RegExp(
      'Id="${sheet.group(2)}" Type="[^"]*" Target="([^"]*)"',
    ).firstMatch(rels)!.group(1)!;
    final xml = part('xl/$target');
    final rows = <List<String>>[];
    for (final row in RegExp(
      r'<row r="\d+">(.*?)</row>',
      dotAll: true,
    ).allMatches(xml)) {
      final cells = <String>[];
      for (final c in RegExp(
        r'<c r="([A-Z]+\d+)"[^>]*>(?:<v>([^<]*)</v>|<is><t xml:space="preserve">([^<]*)</t></is>)</c>',
      ).allMatches(row.group(1)!)) {
        final index = _col(c.group(1)!);
        while (cells.length < index) {
          cells.add('');
        }
        cells.add(_unxml(c.group(2) ?? c.group(3)!));
      }
      rows.add(cells);
    }
    out[_unxml(sheet.group(1)!)] = rows;
  }
  return out;
}

String _text(Object? v) => v == null ? '' : '$v';

void main() {
  test('every EntityKind is exported by exactly the sections that own it', () {
    final covered = {for (final kinds in exportSectionKinds.values) ...kinds};
    expect(covered, EntityKind.values.toSet());
    expect(exportSectionKinds.keys.toSet(), ExportSection.values.toSet());
  });

  test('all sections: every live record of every kind appears once, with '
      'every schema field as a column', () async {
    final c = await fullFixture();
    final tables = budgetExportTables(
      c.view,
      selected: ExportSection.values.toSet(),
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
      'Month Goals',
      'Sub-budgets',
      'Planned Items',
      'Savings Income',
      'Savings Spending',
      'Savings Goals',
      'Recurring Payments',
      'Income Templates',
      'Savings Targets',
      'Registered Accounts',
      'Registered Transactions',
      'Wishes',
      'Wish Entries',
    ]);
    final byName = {for (final t in tables) t.name: t};
    const owned = {
      EntityKind.monthGoal: 'Month Goals',
      EntityKind.subBudget: 'Sub-budgets',
      EntityKind.plannedItem: 'Planned Items',
      EntityKind.savingsIncome: 'Savings Income',
      EntityKind.savingsSpending: 'Savings Spending',
      EntityKind.savingsGoal: 'Savings Goals',
      EntityKind.savingsRecurring: 'Recurring Payments',
      EntityKind.savingsIncomeTemplate: 'Income Templates',
      EntityKind.savingsTarget: 'Savings Targets',
      EntityKind.pensionAccount: 'Registered Accounts',
      EntityKind.pensionTransaction: 'Registered Transactions',
      EntityKind.wish: 'Wishes',
      EntityKind.wishEntry: 'Wish Entries',
    };
    for (final MapEntry(key: kind, value: name) in owned.entries) {
      final table = byName[name]!;
      expect(
        table.rows.map((r) => r.first),
        c.view.of(kind).map((e) => e.id),
        reason: '$kind',
      );
      for (final field in entityFieldSchema(kind).entries) {
        expect(
          table.headers,
          contains(field.value ? '${field.key}_minor' : field.key),
          reason: '$kind.${field.key}',
        );
      }
    }
    final pension = byName['Registered Accounts']!;
    final row = pension.rows.single;
    expect(row[pension.headers.indexOf('balanceBase_minor')], 300000);
    expect(row[pension.headers.indexOf('balanceBase_currency')], 'CAD');
    expect(row[pension.headers.indexOf('isRoomOnly')], 0);
  });

  test(
    'deterministic: the same ledger exports identical CSV and XLSX bytes',
    () async {
      final c = await fullFixture();
      List<ExportTable> tables() => budgetExportTables(
        c.view,
        selected: ExportSection.values.toSet(),
        exportedAt: at,
      );
      expect(
        csvBundleText(tables(), exportedAt: at),
        csvBundleText(tables(), exportedAt: at),
      );
      final first = workbookXlsx(tables());
      await Future<void>.delayed(const Duration(milliseconds: 2100));
      expect(workbookXlsx(tables()), first);
    },
  );

  test('CSV parses back to exactly the exported tables (formula cells are '
      'neutralised, quotes and newlines survive)', () async {
    final c = await fullFixture();
    final tables = budgetExportTables(
      c.view,
      selected: ExportSection.values.toSet(),
      exportedAt: at,
    );
    final parsed = parseBundle(csvBundleText(tables, exportedAt: at));
    expect(parsed, hasLength(tables.length));
    for (final t in tables) {
      final rows = parsed[t.name.toLowerCase().replaceAll(' ', '_')]!;
      expect(rows.first, t.headers, reason: t.name);
      expect(rows.length - 1, t.rows.length, reason: t.name);
      for (var r = 0; r < t.rows.length; r++) {
        for (var i = 0; i < t.headers.length; i++) {
          final want = _text(t.rows[r][i]);
          final got = rows[r + 1][i];
          expect(
            RegExp(r'^\s*[=+\-@]').hasMatch(want) ? got.substring(1) : got,
            want,
            reason: '${t.name}[$r].${t.headers[i]}',
          );
        }
      }
    }
    final entry = parsed['wish_entries']!;
    expect(entry[1][entry[0].indexOf('body')], "'=HYPERLINK(\"x\")");
  });

  test('XLSX reads back: one sheet per table, every cell equal', () async {
    final c = await fullFixture();
    final tables = budgetExportTables(
      c.view,
      selected: ExportSection.values.toSet(),
      exportedAt: at,
    );
    final sheets = readXlsx(workbookXlsx(tables));
    expect(sheets.keys, tables.map((t) => t.name));
    for (final t in tables) {
      final rows = sheets[t.name]!;
      expect(rows.first, t.headers, reason: t.name);
      expect(rows.length - 1, t.rows.length, reason: t.name);
      for (var r = 0; r < t.rows.length; r++) {
        final want = t.rows[r].map(_text).toList();
        final got = [...rows[r + 1]];
        while (got.length < want.length) {
          got.add('');
        }
        expect(got, want, reason: '${t.name}[$r]');
      }
    }
  });
}
