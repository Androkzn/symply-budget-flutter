// AC-BUD-04 component layer: spending filters, sort and bulk actions.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:symply_budget_flutter/budget_ui/spending_list_page.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/domain/budget_controller.dart';

String uuid(int value) =>
    '00000000-0000-4000-8000-${value.toString().padLeft(12, '0')}';

final accountId = uuid(3);
final food = uuid(5);
final home = uuid(6);

class Harness {
  final writes = <Map<String, Object?>>[];
  int next = 100;
  late final controller = BudgetController(
    state: BudgetState.fold([]),
    deviceId: uuid(1),
    memberId: uuid(2),
    now: () => DateTime(2026, 12, 3),
    nextId: () => uuid(next++),
    persist: (snapshot) async => writes.add(snapshot),
  );
  BudgetState get restored => BudgetState.fromJson(
    Map<String, Object?>.from(writes.last['ledger'] as Map),
  );
  final ids = <String, String>{};
  BudgetEntity row(String payee) =>
      controller.view.transactions.firstWhere((t) => t.id == ids[payee]);

  Future<void> seed() async {
    await controller.edit(
      entity: EntityKind.account,
      id: accountId,
      fields: {
        'name': 'Chequing',
        'type': 'chequing',
        'openingBalance': const Money(100000).toJson(),
        'archived': false,
      },
    );
    await controller.edit(
      entity: EntityKind.categoryGroup,
      id: uuid(4),
      fields: {'name': 'Everyday', 'order': 0},
    );
    for (final (id, name) in [(food, 'Groceries'), (home, 'Home')]) {
      await controller.edit(
        entity: EntityKind.category,
        id: id,
        fields: {
          'name': name,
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
      String? note,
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
          'note': ?note,
          ...detail,
        },
      );
    }

    await add(
      'Costco',
      499,
      '2026-12-01',
      note: 'Milk',
      detail: {
        'tags': ['Kitchen'],
      },
    );
    await add(
      'Vet',
      12000,
      '2026-12-02',
      detail: {'claimType': 'pet', 'reimbursed': const Money(11000).toJson()},
    );
    await add(
      'Mirror',
      4500,
      '2026-12-02',
      category: home,
      detail: {
        'tags': ['Bathroom', 'Kitchen'],
        'saved': const Money(500).toJson(),
      },
    );
    await add(
      'Tiles',
      2000,
      '2026-11-30',
      category: home,
      detail: {
        'tags': ['Bathroom'],
      },
    );
    await add('Payroll', 300000, '2026-12-01', kind: 'income');
  }
}

Future<(Harness, List<BudgetEntity>)> mount(WidgetTester tester) async {
  final h = Harness();
  await h.seed();
  final opened = <BudgetEntity>[];
  tester.view.physicalSize = const Size(1000, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(h.controller.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: SpendingListPage(
        controller: h.controller,
        month: '2026-12',
        onOpen: opened.add,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (h, opened);
}

Future<void> tapText(WidgetTester tester, String text) async {
  final finder = find.text(text).last;
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

/// Payees of the spending rows in display order (same date ties fall back
/// to record time, then id: Vet was recorded before Mirror).
List<String> listed(WidgetTester tester) => [
  for (final element in find.byType(ListTile).evaluate())
    if ((element.widget as ListTile)
        case ListTile(
          key: ValueKey<String>(:final value),
          title: Text(:final data?),
        )
        when value.startsWith('spending-'))
      data.split(' · ').first,
];

Future<void> selectRows(
  WidgetTester tester,
  Harness h,
  List<String> payees,
) async {
  await tester.tap(find.byKey(const ValueKey('toggle-select')));
  await tester.pumpAndSettle();
  for (final payee in payees) {
    final tile = find.byKey(ValueKey('select-${h.ids[payee]}'));
    await tester.ensureVisible(tile);
    await tester.tap(tile);
    await tester.pumpAndSettle();
  }
}

/// RN BudgetBulkEditSheet.tsx menu rows (:136-160); "All fields" goes back.
Future<void> chooseField(WidgetTester tester, String field) async {
  final back = find.byKey(const ValueKey('budget-bulk-edit-back'));
  if (back.evaluate().isNotEmpty) {
    await tester.tap(back);
    await tester.pumpAndSettle();
  }
  await tester.tap(
    find.byKey(ValueKey('budget-bulk-edit-${field.toLowerCase()}')),
  );
  await tester.pumpAndSettle();
}

Future<void> apply(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('budget-bulk-edit-apply')));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('month list shows expenses only, newest first, net amounts', (
    tester,
  ) async {
    final (h, opened) = await mount(tester);
    expect(listed(tester), ['Vet', 'Mirror', 'Costco']);
    expect(find.text(r'Vet · $10'), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('spending-summary'))).data,
      r'Saved on discounts $5.00 · Tax $0.00 · '
      r'Claims outstanding $10.00',
    );
    await tester.tap(find.byKey(ValueKey('spending-${h.ids['Costco']}')));
    expect(opened.single.id, h.ids['Costco']);
  });

  testWidgets('filter sheet: search, pills, sort and all months (RN '
      'BudgetSpendingFilterSheet)', (tester) async {
    await mount(tester);
    Future<void> open() async {
      await tester.tap(find.byKey(const ValueKey('spending-filters')));
      await tester.pumpAndSettle();
      expect(find.text('Filter spending'), findsOneWidget);
    }

    Future<void> pill(String key) async {
      final f = find.byKey(ValueKey(key));
      await tester.ensureVisible(f);
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    Future<void> search(String text) async {
      await tester.enterText(
        find.byKey(const ValueKey('spending-search')),
        text,
      );
      await tester.pumpAndSettle();
    }

    await open();
    // Unfiltered: matching line and a disabled Reset (:120-127, :295).
    expect(find.text('3 spendings this month'), findsOneWidget);
    // Typing applies live and keeps the sheet open (:1-7).
    await search('COSTCO milk');
    expect(listed(tester), ['Costco']);
    expect(find.text('Showing 1 of 3'), findsOneWidget);
    await search('pets');
    expect(listed(tester), ['Vet']);
    await search('zzz');
    expect(find.text('No spendings match.'), findsOneWidget);
    await search('');
    // "No category" leads even at zero (BudgetSpendingsView.tsx:505-509).
    expect(
      find.byKey(const ValueKey('spending-filter-category-__none__')),
      findsOneWidget,
    );
    // Tag pick closes the sheet onto the result (:83-101).
    await pill('spending-filter-tag-bathroom');
    expect(find.text('Filter spending'), findsNothing);
    expect(listed(tester), ['Mirror']);
    expect(
      find.byKey(const ValueKey('spending-filters-badge')),
      findsOneWidget,
    );
    expect(find.text('1 of 3'), findsOneWidget);
    await open();
    await pill('spending-months-true');
    expect(listed(tester), ['Mirror', 'Tiles']);
    await open();
    await pill('spending-sort-SpendingSort.amountAsc');
    expect(listed(tester), ['Tiles', 'Mirror']);
    expect(find.text('2'), findsOneWidget); // badge: tag + sort
    await open();
    await tester.tap(find.byKey(const ValueKey('spending-filter-reset')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('spending-filter-close')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('spending-filters-badge')), findsNothing);
    expect(listed(tester), ['Vet', 'Mirror', 'Costco', 'Tiles']);
    await open();
    await pill('spending-filter-claim-pet');
    expect(listed(tester), ['Vet']);
    await open();
    await pill('spending-filter-claim-pet');
    await open();
    await pill('spending-filter-category-$food');
    await open();
    await pill('spending-sort-SpendingSort.amountDesc');
    expect(listed(tester), ['Vet', 'Costco']);
    await open();
    await pill('spending-filter-category-__none__');
    expect(listed(tester), ['Vet', 'Costco']);
  });

  testWidgets('bulk tags merge and bulk category apply in one write each', (
    tester,
  ) async {
    final (h, _) = await mount(tester);
    final writes = h.writes.length;
    await selectRows(tester, h, ['Costco', 'Mirror']);
    expect(find.text('2 selected'), findsOneWidget);
    await tapText(tester, 'Edit 2');
    await chooseField(tester, 'Tags');
    expect(find.text('#Kitchen (2)'), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('field-bulkValue')),
      'bathroom, Deck',
    );
    await tapText(tester, '#Kitchen (2)');
    expect(find.text('Tags for 2 spendings'), findsOneWidget);
    await apply(tester);
    expect(h.writes.length, writes + 1);
    expect(h.row('Costco').tags, ['Bathroom', 'Deck']); // household spelling
    expect(h.row('Mirror').tags, ['Bathroom', 'Deck']);
    expect(find.text('Select'), findsOneWidget); // selection ended

    await selectRows(tester, h, ['Costco', 'Vet']);
    await tapText(tester, 'Edit 2');
    expect(find.text('Edit 2 spendings'), findsOneWidget);
    await chooseField(tester, 'Category');
    // Category rows apply on tap (RN :228-236).
    await tester.tap(find.byKey(ValueKey('budget-bulk-edit-category-$home')));
    await tester.pumpAndSettle();
    expect(h.writes.length, writes + 2);
    expect(
      h.restored.view.transactions
          .where((t) => t.categoryId == home)
          .map((t) => t.fields['payee'])
          .toSet(),
      {'Costco', 'Vet', 'Mirror', 'Tiles'},
    );
  });

  testWidgets('invalid bulk edits are refused in the dialog', (tester) async {
    final (h, _) = await mount(tester);
    final writes = h.writes.length;
    await selectRows(tester, h, ['Costco']);
    await tapText(tester, 'Edit 1');
    await chooseField(tester, 'Name');
    await tester.enterText(
      find.byKey(const ValueKey('field-bulkValue')),
      '   ',
    );
    await apply(tester);
    expect(find.text('Enter a name.'), findsOneWidget);
    await chooseField(tester, 'Tags');
    await tester.enterText(
      find.byKey(const ValueKey('field-bulkValue')),
      ' # ',
    );
    await apply(tester);
    expect(find.text('Add or remove at least one tag.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('budget-bulk-edit-close')));
    await tester.pumpAndSettle();
    expect(h.writes.length, writes);
  });

  testWidgets('bulk date moves rows out of the month; bulk delete confirms', (
    tester,
  ) async {
    final (h, _) = await mount(tester);
    final writes = h.writes.length;
    await selectRows(tester, h, ['Costco']);
    await tapText(tester, 'Edit 1');
    await chooseField(tester, 'Date');
    // Inline calendar (RN :52-54): one month on from the row's December.
    await tester.tap(find.byTooltip('Next month'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('1').last);
    await tester.pumpAndSettle();
    await apply(tester);
    expect(listed(tester), ['Vet', 'Mirror']);
    expect(h.row('Costco').date, '2027-01-01');

    await selectRows(tester, h, ['Mirror', 'Vet']);
    await tapText(tester, 'Delete 2');
    expect(find.text('Delete 2 selected spendings?'), findsOneWidget);
    await tapText(tester, 'Cancel');
    expect(h.writes.length, writes + 1);
    await tapText(tester, 'Delete 2');
    await tapText(tester, 'Delete');
    expect(h.writes.length, writes + 2);
    expect(find.text('No spendings match.'), findsOneWidget);
    expect(h.restored.view.transactions.map((t) => t.fields['payee']).toSet(), {
      'Costco',
      'Tiles',
      'Payroll',
    });
    expect(monthSummary(h.restored.view, '2026-12').totals.spent.minor, 0);
  });
}
