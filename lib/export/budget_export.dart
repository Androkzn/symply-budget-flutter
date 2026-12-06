// RN e112797: exportSelection, budgetLedgerExport and xlsxWriter. Flutter's
// supported ledger schema differs; only actual supported tables are exported.
// Every EntityKind belongs to exactly one section ([exportSectionKinds]); RN
// exportSelection.ts:63-163 lists planning, sub-budgets, income, recurring,
// savings goals, registered accounts and wishes as sections of their own.
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import '../domain/budget.dart';

enum ExportSection {
  summary,
  accounts,
  spending,
  income,
  transfers,
  categories,
  monthlyBudgets,
  // Appended: saved selections are keyed by name and new sections default on.
  planning,
  savings,
  pension,
  wishes,
}

/// Which ledger kinds each section exports. Together they cover every
/// [EntityKind]; test/export/budget_export_test.dart pins that.
const exportSectionKinds = <ExportSection, List<EntityKind>>{
  ExportSection.summary: [EntityKind.settings],
  ExportSection.accounts: [EntityKind.account],
  ExportSection.spending: [EntityKind.transaction],
  ExportSection.income: [EntityKind.transaction],
  ExportSection.transfers: [EntityKind.transaction],
  ExportSection.categories: [EntityKind.categoryGroup, EntityKind.category],
  ExportSection.monthlyBudgets: [EntityKind.monthBudget],
  ExportSection.planning: [
    EntityKind.monthGoal,
    EntityKind.subBudget,
    EntityKind.plannedItem,
  ],
  ExportSection.savings: [
    EntityKind.savingsIncome,
    EntityKind.savingsSpending,
    EntityKind.savingsGoal,
    EntityKind.savingsRecurring,
    EntityKind.savingsIncomeTemplate,
    EntityKind.savingsTarget,
  ],
  ExportSection.pension: [
    EntityKind.pensionAccount,
    EntityKind.pensionTransaction,
  ],
  ExportSection.wishes: [EntityKind.wish, EntityKind.wishEntry],
};

const _kindTableNames = <EntityKind, String>{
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

/// One row per live record of [kind], sorted by id; one column per schema
/// field (Money split into `_minor` and `_currency`), then any extra stored
/// field in name order. Nested values are canonical JSON, so the same ledger
/// always produces the same bytes.
ExportTable _kindTable(BudgetView view, EntityKind kind) {
  final schema = entityFieldSchema(kind);
  final records = [...view.of(kind).where((e) => !e.deleted)]
    ..sort((a, b) => a.id.compareTo(b.id));
  final extra = <String>{
    for (final r in records)
      ...r.fields.keys.where((k) => !schema.containsKey(k)),
  }.toList()..sort();
  Object? plain(Object? value) => switch (value) {
    null => null,
    bool b => b ? 1 : 0,
    num() || String() => value,
    _ => canonicalJson(value),
  };
  return ExportTable(
    _kindTableNames[kind]!,
    [
      'id',
      for (final f in schema.entries)
        ...(f.value ? ['${f.key}_minor', '${f.key}_currency'] : [f.key]),
      ...extra,
    ],
    [
      for (final r in records)
        [
          r.id,
          for (final f in schema.entries)
            ...(f.value
                ? switch (r.fields[f.key]) {
                    null => [null, null],
                    final money => [
                      Money.fromJson(money).minor,
                      Money.fromJson(money).currency,
                    ],
                  }
                : [plain(r.fields[f.key])]),
          for (final k in extra) plain(r.fields[k]),
        ],
    ],
  );
}

extension ExportSectionLabel on ExportSection {
  String get label => switch (this) {
    ExportSection.summary => 'Summary',
    ExportSection.accounts => 'Accounts',
    ExportSection.spending => 'Spending',
    ExportSection.income => 'Income',
    ExportSection.transfers => 'Transfers',
    ExportSection.categories => 'Categories',
    ExportSection.monthlyBudgets => 'Monthly Budgets',
    ExportSection.planning => 'Planning',
    ExportSection.savings => 'Savings',
    ExportSection.pension => 'Registered Accounts',
    ExportSection.wishes => 'Wishes',
  };
}

class ExportTable {
  ExportTable(this.name, this.headers, Iterable<List<Object?>> rows)
    : rows = List.unmodifiable(rows.map((r) => List<Object?>.unmodifiable(r)));
  final String name;
  final List<String> headers;
  final List<List<Object?>> rows;
}

List<ExportTable> budgetExportTables(
  BudgetView view, {
  required Set<ExportSection> selected,
  required DateTime exportedAt,
}) {
  if (view.invalid.isNotEmpty || selected.isEmpty) {
    throw StateError('The selected budget cannot be exported.');
  }
  final accountNames = {for (final a in view.accounts) a.id: a.name};
  final categoryNames = {for (final c in view.categories) c.id: c.name};
  final tables = <ExportTable>[];
  if (selected.contains(ExportSection.summary)) {
    tables.add(
      ExportTable(
        'Summary',
        const ['field', 'value'],
        [
          ['budget_name', view.settings?.fields['name'] ?? ''],
          ['currency', view.currency],
          ['exported_at', exportedAt.toUtc().toIso8601String()],
          ['accounts', view.accounts.length],
          ['categories', view.categories.length],
          for (final kind in ['expense', 'income', 'transfer'])
            [kind, view.transactions.where((t) => t.kind == kind).length],
        ],
      ),
    );
  }
  if (selected.contains(ExportSection.accounts)) {
    tables.add(
      ExportTable(
        'Accounts',
        const [
          'id',
          'name',
          'type',
          'currency',
          'opening_balance_minor',
          'current_balance_minor',
          'archived',
        ],
        [
          for (final a in view.accounts)
            [
              a.id,
              a.name,
              a.type,
              view.currency,
              a.openingMinor,
              accountBalance(view, a.id).minor,
              a.archived ? 1 : 0,
            ],
        ],
      ),
    );
  }
  for (final entry in {
    ExportSection.spending: 'expense',
    ExportSection.income: 'income',
    ExportSection.transfers: 'transfer',
  }.entries) {
    if (!selected.contains(entry.key)) continue;
    tables.add(
      ExportTable(
        entry.key.label,
        const [
          'id',
          'date',
          'kind',
          'amount_minor',
          'currency',
          'account_id',
          'account_name',
          'category_id',
          'category_name',
          'destination_account_id',
          'destination_account_name',
          'payee',
          'note',
        ],
        [
          for (final t in view.transactions.where((t) => t.kind == entry.value))
            [
              t.id,
              t.date,
              t.kind,
              t.amount.minor,
              t.amount.currency,
              t.accountId,
              accountNames[t.accountId] ?? '',
              t.categoryId ?? '',
              categoryNames[t.categoryId] ?? '',
              t.toAccountId ?? '',
              accountNames[t.toAccountId] ?? '',
              t.fields['payee'] ?? '',
              t.fields['note'] ?? '',
            ],
        ],
      ),
    );
  }
  if (selected.contains(ExportSection.categories)) {
    tables.add(
      ExportTable(
        'Category Groups',
        const ['id', 'name', 'order'],
        [
          for (final g in view.categoryGroups) [g.id, g.name, g.order],
        ],
      ),
    );
    tables.add(
      ExportTable(
        'Categories',
        const ['id', 'name', 'group_id', 'order', 'archived'],
        [
          for (final c in view.categories)
            [c.id, c.name, c.groupId, c.order, c.archived ? 1 : 0],
        ],
      ),
    );
  }
  if (selected.contains(ExportSection.monthlyBudgets)) {
    tables.add(
      ExportTable(
        'Monthly Budgets',
        const [
          'id',
          'month',
          'category_id',
          'category_name',
          'amount_minor',
          'currency',
        ],
        [
          for (final b in view.monthBudgets)
            [
              b.id,
              b.month,
              b.categoryId,
              categoryNames[b.categoryId] ?? '',
              b.amount.minor,
              b.amount.currency,
            ],
        ],
      ),
    );
  }
  for (final section in const [
    ExportSection.planning,
    ExportSection.savings,
    ExportSection.pension,
    ExportSection.wishes,
  ]) {
    if (!selected.contains(section)) continue;
    for (final kind in exportSectionKinds[section]!) {
      tables.add(_kindTable(view, kind));
    }
  }
  return List.unmodifiable(tables);
}

/// Same quoting/formula policy as RN, additionally handling whitespace prefixes.
String csvCell(Object? value) {
  if (value == null) return '';
  var text = '$value';
  if (RegExp(r'^[\s]*[=+\-@]').hasMatch(text) ||
      RegExp(r'^[\t\r]').hasMatch(text)) {
    text = "'$text";
  }
  if (RegExp('[",\n\r]').hasMatch(text)) {
    text = '"${text.replaceAll('"', '""')}"';
  }
  return text;
}

String tableCsv(ExportTable table) =>
    '${[table.headers.map(csvCell).join(','), ...table.rows.map((row) => row.map(csvCell).join(','))].join('\n')}\n';

/// RN's shareable CSV text shape: one file containing labeled CSV sections.
/// This adapter exports the actual Flutter ledger schema, not a fabricated RN
/// household snapshot or tables that have not been implemented yet.
String csvBundleText(List<ExportTable> tables, {required DateTime exportedAt}) {
  _validate(tables);
  return '# symply-budget-export v1\n'
      '# exported_at=${exportedAt.toUtc().toIso8601String()}\n'
      '# Amounts are integer cents unless noted.\n\n'
      '${tables.map((table) => '===== ${table.name.toLowerCase().replaceAll(' ', '_')}.csv =====\n${tableCsv(table)}').join('\n')}';
}

String budgetExportFileName(
  DateTime day,
  String budgetName, {
  required bool xlsx,
}) {
  var slug = budgetName
      .toLowerCase()
      .replaceAll(RegExp('[^a-z0-9]+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  if (slug.length > 40) {
    slug = slug.substring(0, 40).replaceAll(RegExp(r'-+$'), '');
  }
  return 'symply-budget-${day.toUtc().toIso8601String().substring(0, 10)}${slug.isEmpty ? '' : '-$slug'}.${xlsx ? 'xlsx' : 'csv.txt'}';
}

const _mainNs = 'http://schemas.openxmlformats.org/spreadsheetml/2006/main';
const _relNs =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
const _packageRelNs =
    'http://schemas.openxmlformats.org/package/2006/relationships';
const _xmlStart = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>';
String _xml(String value) => value
    .replaceAll(RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F]'), '')
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&apos;');
String _column(int index) {
  var result = '';
  for (var n = index; n >= 0; n = n ~/ 26 - 1) {
    result = String.fromCharCode(65 + n % 26) + result;
  }
  return result;
}

String _cell(String ref, Object? value, {bool header = false}) {
  if (value == null) return '';
  // Excel preserves at most 15 decimal digits. Larger exact integers must be
  // literal text, rather than silently rounding money near Money.maxMinor.
  if (!header && value is int && value.abs() <= 999999999999999) {
    return '<c r="$ref"><v>$value</v></c>';
  }
  return '<c r="$ref"${header ? ' s="1"' : ''} t="inlineStr"><is><t xml:space="preserve">${_xml('$value')}</t></is></c>';
}

String _sheet(ExportTable table) {
  final last = '${_column(table.headers.length - 1)}${table.rows.length + 1}';
  return '$_xmlStart<worksheet xmlns="$_mainNs">'
      '<dimension ref="A1:$last"/><sheetViews><sheetView workbookViewId="0">'
      '<pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/>'
      '</sheetView></sheetViews><sheetFormatPr defaultRowHeight="15"/>'
      '<cols>${[for (var i = 0; i < table.headers.length; i++) '<col min="${i + 1}" max="${i + 1}" width="${(table.headers[i].length + 4).clamp(10, 40)}" customWidth="1"/>'].join()}</cols>'
      '<sheetData><row r="1">${[for (var i = 0; i < table.headers.length; i++) _cell('${_column(i)}1', table.headers[i], header: true)].join()}</row>'
      '${[
        for (var r = 0; r < table.rows.length; r++) '<row r="${r + 2}">${[for (var c = 0; c < table.headers.length; c++) _cell('${_column(c)}${r + 2}', table.rows[r][c])].join()}</row>',
      ].join()}'
      '</sheetData><autoFilter ref="A1:$last"/></worksheet>';
}

Uint8List workbookXlsx(List<ExportTable> tables) {
  _validate(tables);
  final archive = Archive();
  void add(String path, String xml) {
    final data = utf8.encode(xml);
    archive.addFile(ArchiveFile(path, data.length, data));
  }

  add(
    '[Content_Types].xml',
    '$_xmlStart<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
        '<Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>'
        '${[for (var i = 1; i <= tables.length; i++) '<Override PartName="/xl/worksheets/sheet$i.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>'].join()}</Types>',
  );
  add(
    '_rels/.rels',
    '$_xmlStart<Relationships xmlns="$_packageRelNs"><Relationship Id="rId1" Type="$_relNs/officeDocument" Target="xl/workbook.xml"/></Relationships>',
  );
  add(
    'xl/workbook.xml',
    '$_xmlStart<workbook xmlns="$_mainNs" xmlns:r="$_relNs"><sheets>${[for (var i = 0; i < tables.length; i++) '<sheet name="${_xml(tables[i].name)}" sheetId="${i + 1}" r:id="rId${i + 1}"/>'].join()}</sheets></workbook>',
  );
  add(
    'xl/_rels/workbook.xml.rels',
    '$_xmlStart<Relationships xmlns="$_packageRelNs">${[for (var i = 1; i <= tables.length; i++) '<Relationship Id="rId$i" Type="$_relNs/worksheet" Target="worksheets/sheet$i.xml"/>'].join()}'
        '<Relationship Id="rId${tables.length + 1}" Type="$_relNs/styles" Target="styles.xml"/></Relationships>',
  );
  add(
    'xl/styles.xml',
    '$_xmlStart<styleSheet xmlns="$_mainNs"><fonts count="2"><font><sz val="11"/><name val="Calibri"/></font><font><b/><sz val="11"/><name val="Calibri"/></font></fonts>'
        '<fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills>'
        '<borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders>'
        '<cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>'
        '<cellXfs count="2"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/><xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0" applyFont="1"/></cellXfs>'
        '<cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>',
  );
  for (var i = 0; i < tables.length; i++) {
    add('xl/worksheets/sheet${i + 1}.xml', _sheet(tables[i]));
  }
  // A fixed entry time (the DOS epoch) makes equal tables produce equal bytes;
  // the export time is in the Summary sheet, not in zip metadata.
  return Uint8List.fromList(
    ZipEncoder().encode(archive, modified: DateTime.utc(1980))!,
  );
}

void _validate(List<ExportTable> tables) {
  if (tables.isEmpty) throw StateError('Choose at least one export section.');
  final names = <String>{};
  for (final table in tables) {
    if (table.name.isEmpty ||
        table.name.length > 31 ||
        RegExp(r'[:\\/?*\[\]]').hasMatch(table.name) ||
        !names.add(table.name.toLowerCase()) ||
        table.headers.isEmpty ||
        table.headers.length > 16384 ||
        table.rows.length > 1048575 ||
        table.rows.any((r) => r.length != table.headers.length)) {
      throw StateError('The export table is invalid.');
    }
  }
}
