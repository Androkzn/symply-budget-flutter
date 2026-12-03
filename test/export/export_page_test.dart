import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:symply_budget_flutter/export/budget_export.dart';
import 'package:symply_budget_flutter/export/export_page.dart';

import '../budget_ui/budget_home_test.dart' show Harness;

class Preferences implements ExportPreferences {
  Set<ExportSection>? saved;
  bool failRead = false;
  bool failWrite = false;
  final writes = <Set<ExportSection>>[];
  @override
  Future<Set<ExportSection>?> read() async {
    if (failRead) throw StateError('secret-storage-details');
    return saved;
  }

  @override
  Future<void> write(Set<ExportSection> sections) async {
    if (failWrite) throw StateError('secret-storage-details');
    writes.add(sections);
    saved = sections;
  }
}

Future<void> mount(
  WidgetTester tester,
  Harness h, {
  Preferences? preferences,
  ExportShare? share,
}) async {
  tester.view.physicalSize = const Size(800, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(h.controller.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: BudgetExportPage(
        controller: h.controller,
        preferences: preferences,
        share: share ?? (_, _) async {},
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> tap(WidgetTester tester, String label) async {
  final f = find.text(label);
  await tester.ensureVisible(f);
  await tester.tap(f);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('all sections selected initially; disable all prevents sharing', (
    tester,
  ) async {
    var shares = 0;
    await mount(
      tester,
      Harness(),
      share: (_, _) async {
        shares++;
      },
    );
    expect(
      tester
          .widgetList<CheckboxListTile>(find.byType(CheckboxListTile))
          .every((w) => w.value!),
      isTrue,
    );
    await tap(tester, 'Disable all');
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
    expect(shares, 0);
    await tap(tester, 'Enable all');
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNotNull,
    );
  });
  testWidgets('saved selection is used and unselected tables absent from CSV', (
    tester,
  ) async {
    final prefs = Preferences()..saved = {ExportSection.spending};
    BudgetExportArtifact? result;
    Rect? origin;
    await mount(
      tester,
      Harness(),
      preferences: prefs,
      share: (a, r) async {
        result = a;
        origin = r;
      },
    );
    await tap(tester, 'CSV text (.csv.txt)');
    await tap(tester, 'Share export');
    expect(result!.name, endsWith('.csv.txt'));
    final csv = utf8.decode(result!.bytes);
    expect(csv, contains('===== spending.csv ====='));
    expect(csv, isNot(contains('accounts.csv')));
    expect(csv, isNot(contains('income.csv')));
    expect(origin!.width, greaterThan(0));
    expect(origin!.height, greaterThan(0));
  });
  testWidgets(
    'Excel format shares real ZIP workbook with explicit MIME and name',
    (tester) async {
      BudgetExportArtifact? result;
      await mount(
        tester,
        Harness(),
        share: (a, _) async {
          result = a;
        },
      );
      await tap(tester, 'Share export');
      expect(result!.name, endsWith('.xlsx'));
      expect(
        result!.mimeType,
        'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
      );
      expect(result!.bytes.take(2), [80, 75]);
    },
  );
  testWidgets(
    'pending share prevents duplicate submissions and selection changes',
    (tester) async {
      final pending = Completer<void>();
      var calls = 0;
      await mount(
        tester,
        Harness(),
        share: (_, _) {
          calls++;
          return pending.future;
        },
      );
      await tap(tester, 'Share export');
      expect(calls, 1);
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
      expect(
        tester
            .widgetList<CheckboxListTile>(find.byType(CheckboxListTile))
            .every((w) => w.onChanged == null),
        isTrue,
      );
      pending.complete();
      await tester.pumpAndSettle();
      expect(find.text('Share export'), findsOneWidget);
    },
  );
  testWidgets('share error is sanitized and allows retry', (tester) async {
    var calls = 0;
    await mount(
      tester,
      Harness(),
      share: (_, _) async {
        if (++calls == 1) throw StateError('secret-token');
      },
    );
    await tap(tester, 'Share export');
    expect(find.textContaining('could not be exported'), findsOneWidget);
    expect(find.textContaining('secret-token'), findsNothing);
    await tap(tester, 'Share export');
    expect(calls, 2);
    expect(find.textContaining('could not be exported'), findsNothing);
  });
  testWidgets(
    'unreadable saved preference never silently exports all sections',
    (tester) async {
      await mount(
        tester,
        Harness(),
        preferences: Preferences()..failRead = true,
      );
      expect(
        find.textContaining('saved selection could not be loaded'),
        findsOneWidget,
      );
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
      await tap(tester, 'Spending');
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNotNull,
      );
    },
  );
  testWidgets(
    'selection writes survive reopen and save failures keep explicit choice',
    (tester) async {
      final prefs = Preferences();
      await mount(tester, Harness(), preferences: prefs);
      await tap(tester, 'Disable all');
      await tap(tester, 'Spending');
      expect(prefs.saved, {ExportSection.spending});
      prefs.failWrite = true;
      await tap(tester, 'Income');
      expect(
        find.textContaining('selection could not be saved'),
        findsOneWidget,
      );
      expect(
        tester
            .widgetList<CheckboxListTile>(find.byType(CheckboxListTile))
            .where((w) => w.value!)
            .length,
        2,
      );
      expect(prefs.saved, {ExportSection.spending});
    },
  );
  testWidgets(
    'memory lock removes export controls and never shares stale plaintext',
    (tester) async {
      final h = Harness();
      var calls = 0;
      await mount(
        tester,
        h,
        share: (_, _) async {
          calls++;
        },
      );
      h.controller.lock();
      await tester.pumpAndSettle();
      expect(find.text('Budget unavailable'), findsOneWidget);
      expect(find.text('Share export'), findsNothing);
      expect(calls, 0);
    },
  );
}
