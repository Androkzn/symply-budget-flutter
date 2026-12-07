import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/domain/budget_controller.dart';
import 'package:symply_budget_flutter/pension/pension_actions.dart';
import 'package:symply_budget_flutter/pension/pension_page.dart';
import 'package:symply_budget_flutter/ui_kit/format.dart';

String _id(int v) => '00000000-0000-4000-8000-${v.toString().padLeft(12, '0')}';

final _me = _id(2);
final _partner = _id(3);

BudgetController _controller() {
  var n = 10;
  var ms = 0;
  return BudgetController(
    state: BudgetState.fold([]),
    deviceId: _id(1),
    memberId: _me,
    persist: (_) async {},
    now: () => DateTime.utc(2026, 6, 15, 0, 0, 0, ms += 10),
    nextId: () => _id(n++),
  );
}

Future<void> _mount(WidgetTester tester, BudgetController c) async {
  tester.view.physicalSize = const Size(900, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(c.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: PensionPage(
        controller: c,
        members: {_me: 'Me', _partner: 'Partner'},
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _enter(WidgetTester tester, String field, String value) async {
  await tester.enterText(find.byKey(ValueKey('field-$field')), value);
  await tester.pump();
}

Future<void> _tapKey(WidgetTester tester, String key) async {
  await tester.ensureVisible(find.byKey(ValueKey(key)));
  await tester.tap(find.byKey(ValueKey(key)));
  await tester.pumpAndSettle();
}

String _text(WidgetTester tester, String key) =>
    tester.widget<Text>(find.byKey(ValueKey(key))).data!;

/// RN formatBudgetCurrency: whole units, symbol first.
String _cad(int minor) => formatMinor(minor, 'CAD', displayCurrency: 'CAD');

Future<void> _scope(WidgetTester tester, String member) async {
  await _tapKey(tester, 'pension-member-switcher-trigger');
  await _tapKey(tester, 'pension-member-$member');
}

void main() {
  testWidgets('room, contributions and member totals agree with the domain', (
    tester,
  ) async {
    final c = _controller();
    await _mount(tester, c);
    expect(_text(tester, 'pension-year-label'), '2026');

    await _tapKey(tester, 'pension-room-add');
    await _tapKey(tester, 'pension-entry-member-$_partner');
    await _tapKey(tester, 'pension-entry-type-rrsp');
    await _enter(tester, 'primary', '1000.50');
    await _tapKey(tester, 'pension-save');
    final line = c.pension.memberLine(_partner, 'rrsp')!;
    expect(line.startingRoom, 100050);

    await _tapKey(tester, 'pension-tab-contributions');
    await _tapKey(tester, 'pension-contribution-add');
    await _tapKey(tester, 'pension-entry-member-$_partner');
    await _tapKey(tester, 'pension-entry-type-rrsp');
    await _enter(tester, 'primary', '0');
    await _tapKey(tester, 'pension-save');
    expect(_text(tester, 'pension-entry-error'), contains('not_positive'));
    expect(c.pension.transactions, isEmpty, reason: 'nothing written');
    await _enter(tester, 'primary', '200');
    await _tapKey(tester, 'pension-entry-employer-toggle');
    await _tapKey(tester, 'pension-save');
    expect(c.pension.transactions, hasLength(2));

    final o = c.pensionOverviewFor(2026);
    expect(o.group(_partner)!.totals.contributed, 40000);
    expect(_text(tester, 'pension-contributed-${line.id}'), _cad(40000));
    expect(
      _text(tester, 'pension-split-${line.id}'),
      'You ${_cad(20000)} · Employer ${_cad(20000)}',
    );
    await _tapKey(tester, 'pension-tab-room');
    expect(
      _text(tester, 'pension-room-${line.id}'),
      '${_cad(100050 - 40000)} room remaining',
    );
    expect(
      _text(tester, 'pension-room-used-${line.id}'),
      '${_cad(40000)} of ${_cad(100050)} used',
    );
    expect(find.textContaining('CAD'), findsNothing, reason: 'RN money');

    // The header title is the scope; one member's scope lists only that
    // member's rows, without the name on each row.
    expect(_text(tester, 'pension-member-switcher-title'), 'Everyone');
    expect(find.text('RRSP · Partner'), findsOneWidget);
    await _scope(tester, _me);
    expect(_text(tester, 'pension-member-switcher-title'), 'Me');
    expect(find.byKey(ValueKey('pension-row-${line.id}')), findsNothing);
    expect(find.byKey(const ValueKey('pension-room-empty')), findsOneWidget);
    await _scope(tester, _partner);
    expect(find.byKey(ValueKey('pension-row-${line.id}')), findsOneWidget);
    expect(find.text('RRSP'), findsOneWidget);
    await _scope(tester, 'all');
    expect(_text(tester, 'pension-member-switcher-title'), 'Everyone');
  });

  testWidgets('backfill months and import refusal write as RN does', (
    tester,
  ) async {
    final c = _controller();
    await c.setMemberLine(
      memberId: _me,
      accountType: 'tfsa',
      regularContribution: const Money(5000),
    );
    await _mount(tester, c);
    await tester.pumpAndSettle();
    final line = c.pension.memberLine(_me, 'tfsa')!;
    expect(c.pension.pendingRegular, isEmpty, reason: 'materialized on open');

    await _tapKey(tester, 'pension-tab-contributions');
    await _tapKey(tester, 'pension-contribution-edit-months-${line.id}');
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('field-self-6')))
          .controller!
          .text,
      '50.00',
    );
    await _enter(tester, 'self-1', '10');
    await _enter(tester, 'employer-1', '2.5');
    await _tapKey(tester, 'pension-backfill-save');
    final months = c.pensionMemberMonthly(_me, 'tfsa', 2026);
    expect(months[0], (month: 1, self: 1000, employer: 250));
    expect(
      _text(tester, 'pension-split-${line.id}'),
      'You ${_cad(1000 + 5000)} · Employer ${_cad(250)}',
    );

    final ops = c.operations.length;
    await tester.tap(find.byTooltip('Import'));
    await tester.pumpAndSettle();
    await _enter(tester, 'import-text', 'RRSP 12,345.67');
    await _tapKey(tester, 'pension-import-analyze');
    expect(find.text('RRSP'), findsWidgets);
    await _tapKey(tester, 'pension-import-member-0-$_partner');
    await _tapKey(tester, 'pension-import-confirm');
    expect(
      _text(tester, 'pension-import-message'),
      startsWith('Nothing to add'),
    );
    expect(c.operations.length, ops, reason: 'balance-only draft not written');
  });
}
