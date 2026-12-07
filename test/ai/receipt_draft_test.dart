// AC-AI-02 / SB-AI-2 local layer. RN e112797 citations are in the lib files.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:symply_budget_flutter/ai/ai_entitlement.dart';
import 'package:symply_budget_flutter/ai/receipts/receipt_draft.dart';
import 'package:symply_budget_flutter/ai/receipts/receipt_extractor.dart';
import 'package:symply_budget_flutter/ai/receipts/receipt_page.dart';
import 'package:symply_budget_flutter/ai/receipts/receipt_session.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/domain/budget_controller.dart';
import 'package:symply_budget_flutter/ui_kit/format.dart';

String _id(int v) => '00000000-0000-4000-8000-${v.toString().padLeft(12, '0')}';

class Rig {
  Rig() {
    var n = 10;
    var ms = 0;
    controller = BudgetController(
      state: BudgetState.fold([]),
      deviceId: _id(1),
      memberId: _id(2),
      persist: (s) async => persists.add(s),
      now: () => DateTime.utc(2026, 6, 15, 0, 0, 0, ms += 10),
      nextId: () => _id(n++),
    );
  }
  late final BudgetController controller;
  final persists = <Map<String, Object?>>[];

  Future<void> seed() async {
    await controller.addAccount('Chequing', const Money(0));
    final g = controller.newId();
    await controller.edit(
      entity: EntityKind.categoryGroup,
      id: g,
      fields: {'name': 'Living', 'order': 0},
    );
    for (final (i, name) in ['Groceries', 'Home'].indexed) {
      await controller.edit(
        entity: EntityKind.category,
        id: controller.newId(),
        fields: {'groupId': g, 'name': name, 'order': i, 'archived': false},
      );
    }
    persists.clear();
  }

  String get digest => BudgetState.fold(controller.operations).fingerprint;
}

AiGateDecision _allow() => const AiGateDecision.allow();
final _image = ReceiptImage(Uint8List.fromList([1, 2, 3]));

ReceiptDraftSession _session(
  Rig r,
  ReceiptExtractor x, [
  AiGateDecision Function()? gate,
]) => ReceiptDraftSession(
  controller: r.controller,
  extractor: x,
  gate: gate ?? _allow,
);

void main() {
  group('draft model (buildReceiptDraftFromRaw)', () {
    const cats = [
      ReceiptCategory('g', 'Groceries'),
      ReceiptCategory('h', 'Home'),
    ];
    test('integer minor units, title case, groceries fallback, totals', () {
      final d = buildReceiptDraft(
        FakeReceiptExtractor.sampleReceipt,
        cats,
        today: '2026-06-15',
      );
      expect(d.vendor, 'Corner Market');
      expect(d.purchaseDate, '2026-01-02');
      expect(d.items.map((i) => i.name), ['Milk 2l', 'Dish Soap']);
      expect(d.items.map((i) => i.amount), [549, 399]);
      expect(d.totalAmount, 948);
      expect(d.taxAmount, 46);
      expect(d.subtotalAmount, 902);
      expect(d.savedAmount, 100);
      expect(d.categoryName, 'Groceries');
    });
    test('drops unnamed, negative and zero lines; fixes vendor and date', () {
      final d = buildReceiptDraft(
        const RawReceipt(
          vendor: '  ',
          purchaseDate: '2099-01-01',
          items: [
            RawReceiptItem(name: ' ', amount: 100),
            RawReceiptItem(name: 'a', amount: -1),
            RawReceiptItem(name: 'free', amount: 0),
            RawReceiptItem(
              name: 'tool',
              amount: 1000,
              tax: 5000,
              category: 'home',
              itemDate: '2026-02-30',
            ),
          ],
        ),
        cats,
        today: '2026-06-15',
      );
      expect(d.vendor, 'Other');
      expect(d.purchaseDate, '2026-06-15'); // future ISO date rejected
      expect(d.items, hasLength(1));
      expect(d.items.single.tax, 1000); // tax never exceeds the amount
      expect(d.items.single.categoryId, 'h');
      expect(d.items.single.date, isNull); // 02-30 is not a date
    });
  });

  group('extraction', () {
    test('scan makes an in-memory draft and writes nothing', () async {
      final r = Rig();
      await r.seed();
      final before = r.digest;
      final s = _session(r, FakeReceiptExtractor());
      await s.scan(_image);
      expect(s.state, ReceiptSessionState.review);
      expect(s.draft!.items, hasLength(2));
      s.setVendor('Edited');
      s.updateItem(0, amount: 600);
      s.removeItem(1);
      expect(r.persists, isEmpty);
      expect(r.digest, before);
    });

    test('a gate denial never reaches the extractor', () async {
      for (final reason in AiDenial.values) {
        final r = Rig();
        await r.seed();
        final x = FakeReceiptExtractor();
        final s = _session(r, x, () => AiGateDecision.deny(reason));
        await s.scan(_image);
        expect(s.state, ReceiptSessionState.denied);
        expect(s.denial, reason);
        expect(s.draft, isNull);
        expect(x.calls, 0);
        expect(r.persists, isEmpty);
      }
    });

    test('the real fail-closed gate denies with no snapshot', () async {
      final r = Rig();
      final x = FakeReceiptExtractor();
      final s = _session(
        r,
        x,
        () => evaluateAiGate(
          aiFeaturesEnabled: true,
          providerEnabled: true,
          snapshot: null,
          online: true,
          hasKey: true,
          hasCurrentConsent: true,
          now: DateTime.utc(2026),
        ),
      );
      await s.scan(_image);
      expect(s.denial, AiDenial.unknown);
      expect(x.calls, 0);
    });

    test('an extractor error leaves nothing', () async {
      final r = Rig();
      await r.seed();
      final before = r.digest;
      final s = _session(r, FakeReceiptExtractor(error: StateError('boom')));
      await s.scan(_image);
      expect(s.state, ReceiptSessionState.failed);
      expect(s.draft, isNull);
      expect(r.persists, isEmpty);
      expect(r.digest, before);
      await expectLater(s.confirm(), throwsStateError);
      expect(r.persists, isEmpty);
    });

    test('an empty extraction is a failure, not an empty draft', () async {
      final r = Rig();
      final s = _session(
        r,
        FakeReceiptExtractor(receipt: const RawReceipt(vendor: 'x')),
      );
      await s.scan(_image);
      expect(s.state, ReceiptSessionState.failed);
    });
  });

  group('cancel and kill', () {
    test('cancel drops the draft and writes nothing', () async {
      final r = Rig();
      await r.seed();
      final before = r.digest;
      final s = _session(r, FakeReceiptExtractor());
      await s.scan(_image);
      s.cancel();
      expect(s.state, ReceiptSessionState.cancelled);
      expect(s.draft, isNull);
      expect(r.persists, isEmpty);
      expect(r.digest, before);
    });

    test('cancel while extracting discards the late result', () async {
      final r = Rig();
      await r.seed();
      final s = _session(r, FakeReceiptExtractor());
      final scanning = s.scan(_image);
      s.cancel();
      await scanning;
      expect(s.state, ReceiptSessionState.cancelled);
      expect(s.draft, isNull);
    });

    test('killed mid-review: a reopened ledger has no receipt rows', () async {
      final r = Rig();
      await r.seed();
      final s = _session(r, FakeReceiptExtractor());
      await s.scan(_image);
      s.updateItem(0, amount: 700);
      // Process dies here: the session is simply gone. The vault snapshot is
      // whatever persist last saw (nothing since seeding), the draft is not
      // stored anywhere (RN receiptDraftStore.ts:18 keeps it in a variable).
      expect(r.persists, isEmpty);
      final reopened = BudgetState.fold(r.controller.operations);
      expect(
        reopened.view.transactions.where((t) => t.kind == 'expense'),
        isEmpty,
      );
      expect(reopened.fingerprint, r.digest);
    });
  });

  group('confirm', () {
    test('one editBatch writes every included line as an expense', () async {
      final r = Rig();
      await r.seed();
      final s = _session(r, FakeReceiptExtractor());
      await s.scan(_image);
      s.setVendor('Edited Mart');
      s.updateItem(0, amount: 600, name: 'Oat Milk');
      final res = await s.confirm();
      expect(res.written, 2);
      expect(r.persists, hasLength(1)); // one durable write for both rows
      final tx = r.controller.view.transactions
          .where((t) => t.kind == 'expense')
          .toList();
      expect(tx, hasLength(2));
      expect(tx.map((t) => t.amount.minor).toSet(), {600, 399});
      expect(tx.every((t) => t.fields['payee'] == 'Edited Mart'), isTrue);
      expect(tx.every((t) => t.date == '2026-01-02'), isTrue);
      expect(
        tx.map((t) => t.fields['note']),
        containsAll(['Oat Milk', 'Dish Soap']),
      );
      expect(
        r.controller.view.categories
            .where((c) => tx.first.categoryId == c.id)
            .single
            .name,
        'Groceries',
      );
      expect(s.state, ReceiptSessionState.confirmed);
    });

    test('excluded lines are not written; tax and saved are kept', () async {
      final r = Rig();
      await r.seed();
      final s = _session(r, FakeReceiptExtractor());
      await s.scan(_image);
      s.updateItem(0, include: false);
      await s.confirm();
      final tx = r.controller.view.transactions
          .where((t) => t.kind == 'expense')
          .single;
      expect(tx.amount.minor, 399);
      expect(tx.tax.minor, 46);
      expect(tx.saved.minor, 100);
    });

    test('double tap is one write', () async {
      final r = Rig();
      await r.seed();
      final s = _session(r, FakeReceiptExtractor());
      await s.scan(_image);
      final a = s.confirm();
      final b = s.confirm();
      expect(identical(a, b), isTrue);
      final ra = await a;
      final rb = await b;
      final rc = await s.confirm(); // and a late third
      expect(r.persists, hasLength(1));
      expect(ra.written, 2);
      expect(rb.written, 2);
      expect(rc.written, 2);
      expect(
        r.controller.view.transactions.where((t) => t.kind == 'expense'),
        hasLength(2),
      );
    });

    test('a replayed job on a fresh session writes nothing new', () async {
      final r = Rig();
      await r.seed();
      final first = _session(r, FakeReceiptExtractor());
      await first.scan(_image);
      await first.confirm();
      // A retry after a crash between the write and the UI update: same job.
      final replay = ReceiptDraftSession(
        controller: r.controller,
        extractor: FakeReceiptExtractor(),
        gate: _allow,
        jobId: first.jobId,
      );
      await replay.scan(_image);
      final res = await replay.confirm();
      expect(res.written, 0);
      expect(res.skipped, 2);
      expect(r.persists, hasLength(1));
      expect(
        r.controller.view.transactions.where((t) => t.kind == 'expense'),
        hasLength(2),
      );
    });

    test('confirm with no valid rows or no account writes nothing', () async {
      final r = Rig();
      final s0 = _session(r, FakeReceiptExtractor());
      await s0.scan(_image);
      await expectLater(
        s0.confirm(),
        throwsA(
          isA<ReceiptConfirmException>().having(
            (e) => e.code,
            'code',
            'account_required',
          ),
        ),
      );
      await r.seed();
      final s = _session(r, FakeReceiptExtractor());
      await s.scan(_image);
      s.updateItem(0, include: false);
      s.updateItem(1, include: false);
      await expectLater(s.confirm(), throwsA(isA<ReceiptConfirmException>()));
      expect(r.persists, isEmpty);
      expect(s.state, ReceiptSessionState.review);
      s.updateItem(1, include: true);
      expect((await s.confirm()).written, 1); // recoverable after a reject
    });

    test(
      'a failed persist leaves the draft editable and retry works',
      () async {
        var fail = true;
        var n = 10;
        final saved = <Map<String, Object?>>[];
        final c = BudgetController(
          state: BudgetState.fold([]),
          deviceId: _id(1),
          memberId: _id(2),
          persist: (s) async {
            if (fail) throw StateError('disk');
            saved.add(s);
          },
          now: () => DateTime.utc(2026, 6, 15),
          nextId: () => _id(n++),
        );
        fail = false;
        await c.addAccount('A', const Money(0));
        final g = c.newId();
        await c.edit(
          entity: EntityKind.categoryGroup,
          id: g,
          fields: {'name': 'L', 'order': 0},
        );
        await c.edit(
          entity: EntityKind.category,
          id: c.newId(),
          fields: {
            'groupId': g,
            'name': 'Groceries',
            'order': 0,
            'archived': false,
          },
        );
        saved.clear();
        final s = ReceiptDraftSession(
          controller: c,
          extractor: FakeReceiptExtractor(),
          gate: _allow,
        );
        await s.scan(_image);
        fail = true;
        await expectLater(s.confirm(), throwsStateError);
        expect(c.view.transactions.where((t) => t.kind == 'expense'), isEmpty);
        expect(s.state, ReceiptSessionState.review);
        fail = false;
        expect((await s.confirm()).written, 2);
      },
    );
  });

  group('page', () {
    Future<Rig> mount(WidgetTester tester, ReceiptExtractor x) async {
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final r = Rig();
      await r.seed();
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (c) => Scaffold(
              body: TextButton(
                key: const ValueKey('open'),
                onPressed: () => Navigator.of(c).push(
                  MaterialPageRoute<void>(
                    builder: (_) => ReceiptDraftPage(
                      controller: r.controller,
                      extractor: x,
                      picker: FakeReceiptImagePicker(),
                      gate: _allow,
                    ),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('open')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('receipt-scan-library')));
      await tester.pumpAndSettle();
      return r;
    }

    testWidgets('cancel, then scan again and confirm', (tester) async {
      final x = FakeReceiptExtractor();
      final r = await mount(tester, x);
      final before = r.digest;
      expect(find.byKey(const ValueKey('receipt-item-0')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('receipt-cancel')));
      await tester.pumpAndSettle();
      expect(r.persists, isEmpty);
      expect(r.digest, before);

      await tester.tap(find.byKey(const ValueKey('open')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('receipt-scan-library')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('field-item-amount-0')),
        '6.00',
      );
      await tester.pump();
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('receipt-total'))).data,
        formatMinor(999, 'CAD', decimals: 2),
      );
      await tester.tap(find.byKey(const ValueKey('receipt-confirm')));
      await tester.tap(
        find.byKey(const ValueKey('receipt-confirm')),
        warnIfMissed: false,
      );
      await tester.pumpAndSettle();
      expect(r.persists, hasLength(1));
      // The double tap closed the page once: the route below is still there.
      expect(find.byKey(const ValueKey('open')), findsOneWidget);
      expect(
        r.controller.view.transactions.where((t) => t.kind == 'expense'),
        hasLength(2),
      );
    });

    testWidgets('system back writes nothing', (tester) async {
      final r = await mount(tester, FakeReceiptExtractor());
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(r.persists, isEmpty);
    });
  });
}
