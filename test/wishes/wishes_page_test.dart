import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/domain/budget_controller.dart';
import 'package:symply_budget_flutter/wishes/wish_actions.dart';
import 'package:symply_budget_flutter/wishes/wishes_page.dart';

String _id(int v) => '00000000-0000-4000-8000-${v.toString().padLeft(12, '0')}';

BudgetController _controller() {
  var n = 10;
  var ms = 0;
  return BudgetController(
    state: BudgetState.fold([]),
    deviceId: _id(1),
    memberId: _id(2),
    persist: (_) async {},
    now: () => DateTime.utc(2026, 12, 3, 0, 0, 0, ms += 10),
    nextId: () => _id(n++),
  );
}

Future<void> _mount(WidgetTester tester, BudgetController c) async {
  tester.view.physicalSize = const Size(900, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(c.dispose);
  await tester.pumpWidget(MaterialApp(home: WishesPage(controller: c)));
  await tester.pumpAndSettle();
}

Future<void> _enter(WidgetTester tester, String field, String value) async {
  await tester.enterText(find.byKey(ValueKey('field-$field')), value);
  await tester.pump();
}

Future<void> _tapTooltip(WidgetTester tester, String tip) async {
  await tester.tap(find.byTooltip(tip));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('empty states per tab', (tester) async {
    final c = _controller();
    await _mount(tester, c);
    expect(find.text('Dream a little'), findsOneWidget);
    await tester.tap(find.text('Achieved'));
    await tester.pumpAndSettle();
    expect(find.text('Nothing achieved yet'), findsOneWidget);
    await tester.tap(find.text('Archived'));
    await tester.pumpAndSettle();
    expect(find.text('Nothing archived'), findsOneWidget);
  });

  testWidgets('create validates then saves; semantics describe the wish', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    final c = _controller();
    await _mount(tester, c);
    expect(find.bySemanticsLabel('New wish'), findsWidgets);
    await tester.tap(find.text('New wish'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Give your wish a name'), findsOneWidget);
    expect(c.wishes.active, isEmpty);

    await _enter(tester, 'title', 'Bike');
    await _enter(tester, 'estimate', 'abc');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Enter a valid amount'), findsOneWidget);
    await _enter(tester, 'estimate', '450.50');
    await _enter(tester, 'targetDate', '2027-02-30');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Use YYYY-MM-DD'), findsOneWidget);
    await _enter(tester, 'targetDate', '2027-05-01');
    await _enter(tester, 'notes', 'red one');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    final w = c.wishes.active.single;
    expect(
      [w.title, w.notes, w.estimate, w.targetDate],
      ['Bike', 'red one', const Money(45050), '2027-05-01'],
    );
    expect(find.text('Bike'), findsOneWidget);
    expect(
      find.bySemanticsLabel(
        RegExp(r'Bike, active, CAD 450\.50 · by 2027-05-01'),
      ),
      findsOneWidget,
    );
    expect(find.byTooltip('Mark Bike achieved'), findsOneWidget);
    expect(find.byTooltip('Edit Bike'), findsOneWidget);
    expect(find.byTooltip('Delete Bike'), findsOneWidget);
    handle.dispose();
  });

  testWidgets('edit prefilled wish and clear estimate', (tester) async {
    final c = _controller();
    final id = await c.addWish(
      title: 'Bike',
      estimate: const Money(1000),
      notes: 'n',
    );
    await _mount(tester, c);
    await _tapTooltip(tester, 'Edit Bike');
    expect(find.text('Edit wish'), findsOneWidget);
    expect(find.widgetWithText(TextFormField, '10.00'), findsOneWidget);
    await _enter(tester, 'title', 'E-bike');
    await _enter(tester, 'estimate', '');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    final w = c.wishes.wish(id)!;
    expect([w.title, w.estimate, w.notes], ['E-bike', null, 'n']);
    expect(find.text('E-bike'), findsOneWidget);
  });

  testWidgets('complete moves between tabs and reopen returns', (tester) async {
    final c = _controller();
    final id = await c.addWish(title: 'Bike');
    await _mount(tester, c);
    await _tapTooltip(tester, 'Mark Bike achieved');
    expect(c.wishes.wish(id)!.status, WishStatus.achieved);
    expect(find.text('Bike'), findsNothing);
    expect(find.text('Dream a little'), findsOneWidget);
    await tester.tap(find.text('Achieved'));
    await tester.pumpAndSettle();
    expect(find.text('Bike'), findsOneWidget);
    await _tapTooltip(tester, 'Reopen Bike');
    expect(c.wishes.wish(id)!.status, WishStatus.active);
  });

  testWidgets('reorder buttons change order', (tester) async {
    final c = _controller();
    await c.addWish(title: 'A');
    await c.addWish(title: 'B');
    await _mount(tester, c);
    expect(
      tester.getTopLeft(find.text('B')).dy <
          tester.getTopLeft(find.text('A')).dy,
      isTrue,
    );
    await _tapTooltip(tester, 'Move A up');
    expect(c.wishes.active.map((w) => w.title), ['A', 'B']);
  });

  testWidgets('delete requires confirmation; cancel keeps the wish', (
    tester,
  ) async {
    final c = _controller();
    final id = await c.addWish(title: 'Bike');
    await _mount(tester, c);
    await _tapTooltip(tester, 'Delete Bike');
    expect(find.text('Delete wish?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(c.wishes.wish(id), isNotNull);
    await _tapTooltip(tester, 'Delete Bike');
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(c.wishes.wish(id), isNull);
    expect(find.text('Dream a little'), findsOneWidget);
  });

  testWidgets('detail feed: add note and link, reject bad url', (tester) async {
    final c = _controller();
    final id = await c.addWish(title: 'Bike');
    await _mount(tester, c);
    await tester.tap(find.text('Bike'));
    await tester.pumpAndSettle();
    await _enter(tester, 'note', 'check sizes');
    await _tapTooltip(tester, 'Send note');
    expect(find.text('check sizes'), findsOneWidget);
    await _tapTooltip(tester, 'Add link');
    await _enter(tester, 'url', 'javascript:alert(1)');
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    expect(c.wishes.entries(id).where((e) => e.isLink), isEmpty);
    expect(
      find.textContaining('url: validation.invalid_value'),
      findsOneWidget,
    );
    await tester.pump(const Duration(seconds: 5)); // let the snackbar leave
    await tester.pumpAndSettle();
    await _tapTooltip(tester, 'Add link');
    await _enter(tester, 'url', 'https://shop.example/bike');
    await _enter(tester, 'linkTitle', 'Shop');
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    expect(find.text('Shop'), findsOneWidget);
    expect(c.wishes.entries(id).length, 2);
  });
}
