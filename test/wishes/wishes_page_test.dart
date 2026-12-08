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

/// Opens the wish's detail (when [title] is set) and its ellipsis menu.
Future<void> _openMenu(WidgetTester tester, String? title) async {
  if (title != null) {
    await tester.tap(find.text(title));
    await tester.pumpAndSettle();
  }
  await _tapTooltip(tester, 'Wish actions');
}

Future<void> _menuItem(WidgetTester tester, String title, String item) async {
  await _openMenu(tester, title);
  await tester.tap(find.text(item));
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
    await tester.tap(find.byKey(const ValueKey('wishes-new-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add wish'));
    await tester.pumpAndSettle();
    expect(find.text('Give your wish a name'), findsOneWidget);
    expect(c.wishes.active, isEmpty);

    await _enter(tester, 'title', 'Bike');
    await _enter(tester, 'estimate', 'abc');
    await tester.tap(find.text('Add wish'));
    await tester.pumpAndSettle();
    expect(find.text('Enter a valid amount'), findsOneWidget);
    await _enter(tester, 'estimate', '450.50');
    await _enter(tester, 'targetDate', '2027-02-30');
    await tester.tap(find.text('Add wish'));
    await tester.pumpAndSettle();
    expect(find.text('Use YYYY-MM-DD'), findsOneWidget);
    await _enter(tester, 'targetDate', '2027-05-01');
    await _enter(tester, 'notes', 'red one');
    await tester.tap(find.text('Add wish'));
    await tester.pumpAndSettle();

    final w = c.wishes.active.single;
    expect(
      [w.title, w.notes, w.estimate, w.targetDate],
      ['Bike', 'red one', const Money(45050), '2027-05-01'],
    );
    // RN WishesView card: title, notes, cost pill ($450.50 keeps cents).
    expect(find.text('Bike'), findsOneWidget);
    expect(find.text('red one'), findsOneWidget);
    expect(find.text(r'$450.50'), findsOneWidget);
    expect(
      find.bySemanticsLabel(RegExp(r'^Bike, \$450\.50, red one$')),
      findsOneWidget,
    );
    // Per-wish actions live in the detail menu (RN WishDetailScreen).
    expect(find.byTooltip('Mark Bike achieved'), findsNothing);
    await _openMenu(tester, 'Bike');
    for (final item in [
      'Edit details',
      'Mark as achieved',
      'Archive',
      'Delete wish',
    ]) {
      expect(find.text(item), findsOneWidget);
    }
    handle.dispose();
  });

  testWidgets('whole-dollar cost drops cents; feed summary counts notes', (
    tester,
  ) async {
    final c = _controller();
    final id = await c.addWish(title: 'Boat', estimate: const Money(120000));
    await c.addWishNote(id, 'one');
    await c.addWishNote(id, 'two');
    await _mount(tester, c);
    expect(find.text(r'$1,200'), findsOneWidget);
    expect(find.text('2 notes'), findsOneWidget);
    expect(find.text('Dreaming'), findsOneWidget);
  });

  testWidgets('edit prefilled wish and clear estimate', (tester) async {
    final c = _controller();
    final id = await c.addWish(
      title: 'Bike',
      estimate: const Money(1000),
      notes: 'n',
    );
    await _mount(tester, c);
    await _menuItem(tester, 'Bike', 'Edit details');
    expect(find.text('Edit wish'), findsOneWidget);
    expect(find.widgetWithText(TextFormField, '10.00'), findsOneWidget);
    await _enter(tester, 'title', 'E-bike');
    await _enter(tester, 'estimate', '');
    await tester.tap(find.text('Save changes'));
    await tester.pumpAndSettle();
    final w = c.wishes.wish(id)!;
    expect([w.title, w.estimate, w.notes], ['E-bike', null, 'n']);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('E-bike'), findsOneWidget);
  });

  testWidgets('complete moves between tabs and reopen returns', (tester) async {
    final c = _controller();
    final id = await c.addWish(title: 'Bike');
    await _mount(tester, c);
    await _menuItem(tester, 'Bike', 'Mark as achieved');
    expect(c.wishes.wish(id)!.status, WishStatus.achieved);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Bike'), findsNothing);
    expect(find.text('Dream a little'), findsOneWidget);
    await tester.tap(find.text('Achieved'));
    await tester.pumpAndSettle();
    expect(find.text('Bike'), findsOneWidget);
    expect(find.text('Achieved'), findsNWidgets(2)); // tab + cover badge
    await _menuItem(tester, 'Bike', 'Move back to dreaming');
    expect(c.wishes.wish(id)!.status, WishStatus.active);
    await _openMenu(tester, null);
    await tester.tap(find.text('Archive'));
    await tester.pumpAndSettle();
    expect(c.wishes.wish(id)!.status, WishStatus.archived);
    await _openMenu(tester, null);
    await tester.tap(find.text('Unarchive'));
    await tester.pumpAndSettle();
    expect(c.wishes.wish(id)!.status, WishStatus.active);
  });

  testWidgets('reorder from the detail menu changes order', (tester) async {
    final c = _controller();
    await c.addWish(title: 'A');
    await c.addWish(title: 'B');
    await _mount(tester, c);
    expect(
      tester.getTopLeft(find.text('B')).dx <
          tester.getTopLeft(find.text('A')).dx,
      isTrue,
    );
    await _openMenu(tester, 'B');
    expect(
      (tester.widget(
        find
            .ancestor(
              of: find.text('Move up'),
              matching: find.byWidgetPredicate((w) => w is PopupMenuItem),
            )
            .first,
      ) as PopupMenuItem).enabled,
      isFalse,
    );
    await tester.tap(find.text('Move down'));
    await tester.pumpAndSettle();
    expect(c.wishes.active.map((w) => w.title), ['A', 'B']);
  });

  testWidgets('delete requires confirmation; cancel keeps the wish', (
    tester,
  ) async {
    final c = _controller();
    final id = await c.addWish(title: 'Bike');
    await _mount(tester, c);
    await _menuItem(tester, 'Bike', 'Delete wish');
    expect(find.text('Delete wish?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(c.wishes.wish(id), isNotNull);
    await _openMenu(tester, null);
    await tester.tap(find.text('Delete wish'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(c.wishes.wish(id), isNull);
    // RN pops back to the list after a delete.
    expect(find.text('Dream a little'), findsOneWidget);
  });

  testWidgets('detail feed: long-press menu edits and removes (RN EntryRow)', (
    tester,
  ) async {
    final c = _controller();
    final id = await c.addWish(title: 'Bike');
    final note = await c.addWishNote(id, 'first');
    final link = await c.addWishLink(id, url: 'https://a.example/x');
    await _mount(tester, c);
    await tester.tap(find.text('Bike'));
    await tester.pumpAndSettle();
    expect(find.text('You'), findsNWidgets(2));
    // Edit a note through the composer ("Editing note" banner, Save note).
    await tester.longPress(find.byKey(ValueKey('entry-$note')));
    await tester.pumpAndSettle();
    expect(find.text('Note'), findsOneWidget);
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    expect(find.text('Editing note'), findsOneWidget);
    await _enter(tester, 'note', 'second');
    await _tapTooltip(tester, 'Save note');
    expect(c.wishes.entries(id).firstWhere((e) => e.id == note).body, 'second');
    expect(find.text('Editing note'), findsNothing);
    // Edit a link through the "Edit link" sheet.
    await tester.longPress(find.byKey(ValueKey('entry-$link')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    expect(find.text('Edit link'), findsOneWidget);
    await _enter(tester, 'linkTitle', 'Shop');
    await tester.tap(find.text('Save link'));
    await tester.pumpAndSettle();
    expect(find.text('Shop'), findsOneWidget);
    // Remove.
    await tester.longPress(find.byKey(ValueKey('entry-$link')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('wish-entry-remove')));
    await tester.pumpAndSettle();
    expect(c.wishes.entries(id).map((e) => e.id), [note]);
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
    await tester.tap(find.text('Add link'));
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
    await tester.tap(find.text('Add link'));
    await tester.pumpAndSettle();
    expect(find.text('Shop'), findsOneWidget);
    expect(c.wishes.entries(id).length, 2);
  });
}
