// AC-BUD-04 component layer: the transaction editor's tags, discount, tax,
// claim and return controls, including invalid input (SB-BUD-2, SB-BUD-4).
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:symply_budget_flutter/budget_ui/budget_home.dart';
import 'package:symply_budget_flutter/domain/budget.dart';

import '../support/shell_nav.dart';

import 'package:symply_budget_flutter/domain/budget_controller.dart';

String uuid(int value) =>
    '00000000-0000-4000-8000-${value.toString().padLeft(12, '0')}';

final accountId = uuid(3);
final categoryId = uuid(5);

class Harness {
  final writes = <Map<String, Object?>>[];
  int next = 100;
  late final controller = BudgetController(
    state: BudgetState.fold([]),
    deviceId: uuid(1),
    memberId: uuid(2),
    now: () => DateTime(2026, 11, 12),
    nextId: () => uuid(next++),
    persist: (snapshot) async => writes.add(snapshot),
  );
  BudgetState get restored => BudgetState.fromJson(
    Map<String, Object?>.from(writes.last['ledger'] as Map),
  );
  BudgetEntity get only => controller.view.transactions.single;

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
    await controller.edit(
      entity: EntityKind.category,
      id: categoryId,
      fields: {
        'name': 'Groceries',
        'groupId': uuid(4),
        'order': 0,
        'archived': false,
      },
    );
  }
}

Future<Harness> mount(WidgetTester tester) async {
  final h = Harness();
  await h.seed();
  tester.view.physicalSize = const Size(1000, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(h.controller.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: BudgetHome(controller: h.controller, onLock: h.controller.lock),
    ),
  );
  await tester.pumpAndSettle();
  await tapText(tester, 'Spending');
  return h;
}

/// Spending tab (U5): the add flows sit behind the RN "+ Add" corner FAB
/// (key budget-add-menu), so an add label not on screen opens that sheet.
Future<void> tapText(WidgetTester tester, String text) async {
  final fab = find.byKey(const ValueKey('budget-add-menu'));
  if (find.text(text).evaluate().isEmpty && fab.evaluate().isNotEmpty) {
    await tester.tap(fab);
    await tester.pumpAndSettle();
  }
  final finder = find.text(text).last;
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> enter(WidgetTester tester, String name, String value) async {
  final field = find.byKey(ValueKey('field-$name'));
  await tester.ensureVisible(field);
  await tester.enterText(field, value);
  await tester.pump();
}

Future<void> select(WidgetTester tester, String label, String text) async {
  if (label == 'Transaction type') {
    // RN Type pills (BudgetItemFormScreen.tsx:1459-1514), not a dropdown.
    final pill = find.byKey(ValueKey('kind-${text.toLowerCase()}'));
    await tester.ensureVisible(pill);
    await tester.tap(pill);
    await tester.pumpAndSettle();
    return;
  }
  if (label == 'Category') {
    // RN picker row + "Select category" modal (BudgetItemFormScreen.tsx
    // :1845-1880, :2041-2190), not a dropdown.
    final row = find.byKey(const ValueKey('budget-item-category-picker'));
    await tester.ensureVisible(row);
    await tester.tap(row);
    await tester.pumpAndSettle();
    await tester.tap(
      find
          .descendant(
            of: find.byKey(const ValueKey('budget-item-category-sheet')),
            matching: find.text(text),
          )
          .last,
    );
    await tester.pumpAndSettle();
    return;
  }
  final dropdown = find.byWidgetPredicate(
    (widget) =>
        widget is DropdownButtonFormField<String> &&
        widget.decoration.labelText == label,
  );
  await tester.ensureVisible(dropdown);
  await tester.tap(dropdown);
  await tester.pumpAndSettle();
  await tester.tap(find.text(text).last);
  await tester.pumpAndSettle();
}

Future<void> toggle(WidgetTester tester, String key) async {
  final finder = find.byKey(ValueKey(key));
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> openEditor(WidgetTester tester, String payee) async {
  final edit = find.byWidgetPredicate(
    (w) => w is Tooltip && (w.message ?? '').startsWith('Edit $payee on '),
  );
  await tester.ensureVisible(edit);
  await tester.tap(edit);
  await tester.pumpAndSettle();
}

String text(WidgetTester tester, String key) =>
    tester.widget<Text>(find.byKey(ValueKey(key))).data!;

void main() {
  testWidgets('expense with tags, discount and tax rate persists exactly', (
    tester,
  ) async {
    final h = await mount(tester);
    await tapText(tester, 'Add Manually');
    expect(find.byKey(const ValueKey('field-tags')), findsOneWidget);
    await enter(tester, 'amount', '100.00');
    await enter(tester, 'payee', 'Hardware');
    await enter(tester, 'tags', '#Bathroom, roof, bathroom');
    await toggle(tester, 'switch-discount');
    await enter(tester, 'saved', '2.50');
    await select(tester, 'Sales tax', 'Rate (%)');
    await enter(tester, 'taxRate', '13');
    await tapText(tester, 'Save');
    final row = h.restored.view.transactions.single;
    expect(row.amount.minor, 11300);
    expect(row.tax.minor, 1300);
    expect(row.saved.minor, 250);
    expect(row.tags, ['Bathroom', 'roof']);
    expect(
      h.restored.fingerprint,
      BudgetState.fold(h.controller.operations).fingerprint,
    );
    // U5 RN row: payee over the chips, whole-unit amount on the right.
    expect(find.text('Hardware'), findsWidgets);
    expect(
      tester
          .widget<Text>(find.byKey(ValueKey('spending-amount-${row.id}')))
          .data,
      r'$113',
    );

    // Reopened, the row shows its pre-tax subtotal and an amount tax line;
    // saving it unchanged does not drift.
    await openEditor(tester, 'Hardware');
    expect(
      tester
          .widget<TextFormField>(find.byKey(const ValueKey('field-amount')))
          .controller!
          .text,
      '100.00',
    );
    expect(
      tester
          .widget<TextFormField>(find.byKey(const ValueKey('field-taxAmount')))
          .controller!
          .text,
      '13.00',
    );
    await tapText(tester, 'Save');
    expect(h.only.amount.minor, 11300);
    expect(h.only.tax.minor, 1300);
    expect(h.only.tags, ['Bathroom', 'roof']);
  });

  testWidgets('invalid detail input is refused in the form without a write', (
    tester,
  ) async {
    final h = await mount(tester);
    final writes = h.writes.length;
    await tapText(tester, 'Add Manually');
    await enter(tester, 'amount', '10.00');
    await enter(tester, 'tags', [for (var i = 0; i < 11; i++) 't$i'].join(','));
    await toggle(tester, 'switch-discount');
    await enter(tester, 'saved', '-1');
    await select(tester, 'Sales tax', 'Rate (%)');
    await enter(tester, 'taxRate', '30.01');
    await select(tester, 'Insurance claim', 'Health');
    await enter(tester, 'reimbursed', '10.01');
    await enter(tester, 'followUp', '2026-02-30');
    await tapText(tester, 'Save');
    expect(find.text('Use at most 10 tags.'), findsOneWidget);
    expect(find.text('Discount cannot be negative.'), findsOneWidget);
    expect(
      find.text('Enter a rate from 0 to 30% in steps of 0.025.'),
      findsOneWidget,
    );
    expect(find.text('Enter a valid date as YYYY-MM-DD.'), findsOneWidget);
    expect(h.writes.length, writes);

    // Fix the rate: reimbursed is now checked against the tax-inclusive paid.
    await enter(tester, 'taxRate', '0');
    await tapText(tester, 'Save');
    expect(
      find.text("Reimbursed can't be more than you paid."),
      findsOneWidget,
    );
    await select(tester, 'Sales tax', 'Amount from receipt');
    await enter(tester, 'taxAmount', '0.01');
    await enter(tester, 'tags', 'ok');
    await enter(tester, 'saved', '');
    await enter(tester, 'followUp', '');
    await tapText(tester, 'Save');
    expect(h.writes.length, writes + 1);
    final row = h.only;
    expect(
      (row.amount.minor, row.tax.minor, row.reimbursed.minor),
      (1001, 1, 1001),
    );
    expect(claimStatus(row), ClaimStatus.reimbursed);
    expect(row.fields.containsKey('saved'), isFalse);
    expect(row.fields.containsKey('claimFollowUpDate'), isFalse);
  });

  testWidgets('claim shows status and counts its net cost in totals', (
    tester,
  ) async {
    final h = await mount(tester);
    await tapText(tester, 'Add Manually');
    await enter(tester, 'amount', '100.00');
    await enter(tester, 'payee', 'Vet');
    await select(tester, 'Insurance claim', 'Pet');
    final followUp = tester
        .widget<TextFormField>(find.byKey(const ValueKey('field-followUp')))
        .controller!
        .text;
    expect(isIsoDate(followUp), isTrue);
    await enter(tester, 'reimbursed', '62.50');
    await tapText(tester, 'Save');
    expect(h.only.claimType, 'pet');
    expect(h.only.claimFollowUpDate, followUp);
    await goTo(tester, 'Home');
    // RN whole-unit summaries round half away from zero; the exact net
    // cost and balance are the controller's.
    expect(text(tester, 'total-Spent'), r'$38');
    expect(text(tester, 'balance-$accountId'), r'$963');
    expect(
      h.controller.summary(h.controller.currentMonth).totals.spent.minor,
      3750,
    );
    expect(accountBalance(h.controller.view, accountId).minor, 96250);
    await tapText(tester, 'Spending');
    await openEditor(tester, 'Vet');
    expect(
      text(tester, 'claim-status'),
      'Partially reimbursed · 63% reimbursed',
    );
    // A claim cannot be returned (localBudgetApi.ts:1263).
    expect(find.text('Return item'), findsNothing);
    // Settling a partial claim drops the follow-up date.
    await toggle(tester, 'switch-settled');
    await tapText(tester, 'Save');
    expect(h.only.claimSettled, isTrue);
    expect(h.only.fields.containsKey('claimFollowUpDate'), isFalse);
    // Turning the claim off clears every claim field.
    await openEditor(tester, 'Vet');
    await select(tester, 'Insurance claim', 'Not a claim');
    await tapText(tester, 'Save');
    expect(
      h.only.fields.keys.where(claimDetailFields.contains).toList(),
      isEmpty,
    );
    expect(h.only.fields.containsKey('claimType'), isFalse);
  });

  testWidgets('partial and full returns from the editor', (tester) async {
    final h = await mount(tester);
    await tapText(tester, 'Add Manually');
    await enter(tester, 'amount', '100.00');
    await enter(tester, 'payee', 'Lamps');
    await select(tester, 'Sales tax', 'Amount from receipt');
    await enter(tester, 'taxAmount', '13.00');
    await tapText(tester, 'Save');
    await openEditor(tester, 'Lamps');
    await tapText(tester, 'Return item');
    expect(
      text(tester, 'return-effect'),
      'The whole amount came back, so this spending is removed.',
    );
    // RN BudgetReturnSheet.tsx:279-287: the commit names its outcome.
    expect(find.text('Remove spending'), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('field-returnAmount')),
      '0',
    );
    await tester.pump();
    // No positive amount: the commit is disabled (RN canSubmit :127-132).
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const ValueKey('budget-return-submit')),
          )
          .onPressed,
      isNull,
    );
    expect(text(tester, 'return-effect'), 'Enter what came back.');
    await tester.enterText(
      find.byKey(const ValueKey('field-returnAmount')),
      '56.50',
    );
    await tester.pump();
    expect(text(tester, 'return-effect'), r'This spending drops to $57.');
    expect(find.text(r'Reduce to $57'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('budget-return-submit')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('budget-return-summary')), findsNothing);
    expect(h.only.amount.minor, 5650);
    expect(h.only.tax.minor, 650);
    expect(
      tester
          .widget<Text>(find.byKey(ValueKey('spending-amount-${h.only.id}')))
          .data,
      r'$57',
    );

    await openEditor(tester, 'Lamps');
    await tapText(tester, 'Return item');
    await tester.enterText(
      find.byKey(const ValueKey('field-returnAmount')),
      '80.00',
    );
    await tester.pump();
    await tapText(tester, 'Remove spending');
    expect(h.controller.view.transactions, isEmpty);
    expect(h.restored.view.transactions, isEmpty);
    expect(find.byKey(const ValueKey('spending-empty')), findsOneWidget);
  });

  testWidgets('income and transfers offer no expense detail', (tester) async {
    await mount(tester);
    await tapText(tester, 'Add Manually');
    await select(tester, 'Transaction type', 'Income');
    expect(find.byKey(const ValueKey('field-tags')), findsNothing);
    expect(find.byKey(const ValueKey('switch-discount')), findsNothing);
    expect(find.text('Insurance claim'), findsNothing);
  });
}
