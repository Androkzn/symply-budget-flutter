// U5 AC-UI-PARITY-SPENDING: the RN Spent tab sections (BudgetSpendingsView
// .tsx) with data, empty, and in the RN whole-unit money format.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:symply_budget_flutter/budget_ui/spending_list_page.dart';
import 'package:symply_budget_flutter/budget_ui/spending_tab.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/domain/budget_controller.dart';
import 'package:symply_budget_flutter/theme/sb_theme.dart';
import 'package:symply_budget_flutter/ui_kit/ui_kit.dart';

String uuid(int value) =>
    '00000000-0000-4000-8000-${value.toString().padLeft(12, '0')}';
final accountId = uuid(3);
final food = uuid(5);

class Harness {
  int next = 100;
  late final controller = BudgetController(
    state: BudgetState.fold([]),
    deviceId: uuid(1),
    memberId: uuid(2),
    now: () => DateTime(2026, 11, 30),
    nextId: () => uuid(next++),
    persist: (_) async {},
  );
  final ids = <String, String>{};

  Future<void> base() async {
    await controller.edit(
      entity: EntityKind.account,
      id: accountId,
      fields: {
        'name': 'Chequing',
        'type': 'chequing',
        'openingBalance': const Money(1000000).toJson(),
        'archived': false,
      },
    );
    await controller.edit(
      entity: EntityKind.categoryGroup,
      id: uuid(4),
      fields: {'name': 'Everyday', 'order': 0},
    );
    await controller.edit(
      entity: EntityKind.category,
      id: food,
      fields: {
        'name': 'Home Improvement',
        'groupId': uuid(4),
        'order': 0,
        'archived': false,
      },
    );
  }

  Future<void> add(
    String payee,
    int minor,
    String date, {
    String kind = 'expense',
    String? category,
    Map<String, Object?> detail = const {},
  }) async {
    final id = controller.newId();
    ids[payee] = id;
    await controller.edit(
      entity: EntityKind.transaction,
      id: id,
      fields: {
        'kind': kind,
        'amount': Money(minor).toJson(),
        'date': date,
        'accountId': accountId,
        'categoryId': category ?? food,
        'payee': payee,
        ...detail,
      },
    );
  }

  /// Reference-like November: taxed grout, a pet claim, a tagged knife, an
  /// older claim, and an income row.
  Future<void> seed() async {
    await base();
    await add(
      'Grout',
      433400,
      '2026-11-29',
      detail: {
        'tax': const Money(22000).toJson(),
        'saved': const Money(8900).toJson(),
      },
    );
    await add('Vet', 12000, '2026-11-28', detail: {'claimType': 'pet'});
    await add(
      'Utility Knife',
      1500,
      '2026-11-27',
      detail: {
        'tags': ['Bathroom renovation'],
      },
    );
    await add(
      'Old claim',
      5000,
      '2026-10-02',
      detail: {
        'claimType': 'health',
        'reimbursed': const Money(5000).toJson(),
        'claimSettled': true,
      },
    );
    await add('Payroll', 300000, '2026-11-01', kind: 'income');
  }
}

class Taps {
  int seeAll = 0, filter = 0, select = 0, claims = 0;
  final edited = <String>[];
}

Future<Taps> pump(WidgetTester tester, Harness h, String month) async {
  final taps = Taps();
  final view = h.controller.view;
  await tester.pumpWidget(
    MaterialApp(
      theme: buildSymplyTheme(Brightness.light),
      home: Scaffold(
        body: SingleChildScrollView(
          child: SpentView(
            view: view,
            data: spentMonth(view, month, h.controller.summary(month)),
            money: (m) => formatMoney(m, displayCurrency: view.currency),
            busy: false,
            onEdit: (t) => taps.edited.add(t.id),
            onSeeAll: () => taps.seeAll++,
            onFilter: () => taps.filter++,
            onSelect: () => taps.select++,
            onClaims: () => taps.claims++,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return taps;
}

String text(WidgetTester tester, String key) =>
    tester.widget<Text>(find.byKey(ValueKey(key))).data!;

void main() {
  test(
    'spentMonth: expenses newest first, other kinds apart, RN figures',
    () async {
      final h = Harness();
      await h.seed();
      final view = h.controller.view;
      final data = spentMonth(view, '2026-11', h.controller.summary('2026-11'));
      expect(data.expenses.map((t) => t.fields['payee']), [
        'Grout',
        'Vet',
        'Utility Knife',
      ]);
      expect(data.other.map((t) => t.fields['payee']), ['Payroll']);
      expect(data.totalSpent.minor, 433400 + 12000 + 1500);
      expect(data.saved.minor, 8900);
      expect(data.tax.minor, 22000);
      // useClaimsSummary: this month's count / per type, plus every month.
      expect(data.claims.count, 1);
      expect(data.claims.pendingCount, 1);
      expect(data.claims.byType, {'pet': 1});
      expect(data.claims.totalCount, 2);
    },
  );

  testWidgets('with data: sections in RN order, RN money, row chips', (
    tester,
  ) async {
    final h = Harness();
    await h.seed();
    final taps = await pump(tester, h, '2026-11');

    // Order: Total spent, extras card, claims link, SPENT THIS MONTH.
    final ys = [
      'spending-total-card',
      'spending-extras-card',
      'spending-open-claims',
      'spending-spent-section',
      'spending-other-section',
    ].map((k) => tester.getTopLeft(find.byKey(ValueKey(k))).dy).toList();
    expect([...ys]..sort(), ys);

    expect(text(tester, 'spending-total'), r'$4,469');
    expect(find.text('Total spent'), findsOneWidget);
    // Saved / Taxes in whole units; Deposits is never tracked (P-U5-2).
    expect(find.text(r'$89'), findsOneWidget);
    expect(find.text(r'$220'), findsOneWidget);
    expect(find.byKey(const ValueKey('spending-extras-saved')), findsOneWidget);
    expect(find.byKey(const ValueKey('spending-extras-taxes')), findsOneWidget);
    expect(find.text('Deposits'), findsNothing);

    // Claims: one pet claim this month, one pending.
    expect(find.text('Insurance claims'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('spending-claims-none-this-month')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('spending-claims-type-pet')),
      findsOneWidget,
    );
    expect(find.text('1 pending'), findsOneWidget);

    // Section header, toolbar, rows.
    expect(find.text('SPENT THIS MONTH'), findsOneWidget);
    expect(find.text('INCOME & TRANSFERS'), findsOneWidget);
    expect(text(tester, 'spending-amount-${h.ids['Grout']}'), r'$4,334');
    expect(text(tester, 'spending-amount-${h.ids['Utility Knife']}'), r'$15');
    expect(find.text('Nov 29'), findsOneWidget);
    expect(find.text('Tax'), findsOneWidget);
    expect(find.text('No tax'), findsNWidgets(2));
    expect(find.text('Claim · Pet'), findsOneWidget);
    expect(find.text('# Bathroom renovation'), findsOneWidget);
    expect(find.text('Home Improvement'), findsNWidgets(4));

    await tester.tap(find.byKey(const ValueKey('spending-see-all')));
    await tester.tap(find.byKey(const ValueKey('spending-filter')));
    await tester.tap(find.byKey(const ValueKey('spending-select')));
    await tester.tap(find.byKey(const ValueKey('spending-open-claims')));
    await tester.tap(find.byKey(ValueKey('spending-row-${h.ids['Vet']}')));
    expect([taps.seeAll, taps.filter, taps.select, taps.claims], [1, 1, 1, 1]);
    expect(taps.edited, [h.ids['Vet']]);
    expect(find.byTooltip('Edit Vet on 2026-11-28'), findsOneWidget);
  });

  testWidgets('claims only in other months: "None this month · N in all"', (
    tester,
  ) async {
    final h = Harness();
    await h.seed();
    // October holds the settled health claim: per-type row, nothing pending.
    await pump(tester, h, '2026-10');
    expect(
      find.byKey(const ValueKey('spending-claims-type-health')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('spending-claims-pending')), findsNothing);
    await pump(tester, h, '2026-12');
    expect(
      text(tester, 'spending-claims-none-this-month'),
      'None this month · 2 in all',
    );
  });

  testWidgets('empty month: RN empty copy, no total, extras or list', (
    tester,
  ) async {
    final h = Harness();
    await h.base();
    await pump(tester, h, '2026-11');
    expect(find.byKey(const ValueKey('spending-empty')), findsOneWidget);
    expect(
      find.text(
        'Nothing spent this month yet. Tap + to record something you paid for.',
      ),
      findsOneWidget,
    );
    for (final key in [
      'spending-total-card',
      'spending-extras-card',
      'spending-open-claims',
      'spending-spent-section',
    ]) {
      expect(find.byKey(ValueKey(key)), findsNothing, reason: key);
    }
  });

  testWidgets('a row without a known category shows the RN amber badge', (
    tester,
  ) async {
    final h = Harness();
    await h.base();
    await h.add('Orphan', 700, '2026-11-03', category: uuid(99));
    await pump(tester, h, '2026-11');
    expect(
      find.byKey(const ValueKey('spending-missing-category')),
      findsOneWidget,
    );
    expect(text(tester, 'spending-amount-${h.ids['Orphan']}'), r'$7');
  });

  testWidgets('Monthly placeholder names the month (proposal P-U5-1)', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildSymplyTheme(Brightness.light),
        home: const Scaffold(
          body: MonthlyPlaceholder(monthLabel: 'November 2026'),
        ),
      ),
    );
    expect(find.text('Monthly payments · November 2026'), findsOneWidget);
  });

  testWidgets(
    'list entry points: Select starts selecting, claims span months',
    (tester) async {
      final h = Harness();
      await h.seed();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildSymplyTheme(Brightness.light),
          home: SpendingListPage(
            controller: h.controller,
            month: '2026-11',
            initialSelecting: true,
            initialAllMonths: true,
            initialFilter: const SpendingFilter(claimTypes: {'pet', 'health'}),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('0 selected'), findsOneWidget);
      expect(find.byKey(ValueKey('select-${h.ids['Vet']}')), findsOneWidget);
      expect(
        find.byKey(ValueKey('select-${h.ids['Old claim']}')),
        findsOneWidget,
      );
      expect(find.byKey(ValueKey('select-${h.ids['Grout']}')), findsNothing);
    },
  );
}
