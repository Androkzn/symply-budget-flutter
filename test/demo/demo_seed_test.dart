import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/demo/demo_app.dart';
import 'package:symply_budget_flutter/demo/demo_seed.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/budget_ui/budget_home.dart';
import 'package:symply_budget_flutter/domain/budget_controller.dart';
import 'package:symply_budget_flutter/ui_kit/appearance.dart';

/// AC-DEMO-01. The expected rows are what RN e112797 demoSeed.ts itself writes
/// for the same "today" (tool/rn_demo_seed/ regenerates the fixtures).
Map<String, dynamic> _fixture(String today) => jsonDecode(
  File('test/demo/fixtures/rn_demo_seed_$today.json').readAsStringSync(),
);

int _cents(Object? money) => (money as Map)['minor'] as int;

void main() {
  test('the demo flag is off unless the build defines it', () {
    expect(budgetDemoLedgerEnabled, isFalse);
  });

  _demoAppSmoke();

  for (final (today, clock) in [
    ('2026-12-06', DateTime(2026, 12, 6, 12)),
    ('2026-01-03', DateTime(2026, 1, 3, 12)),
  ]) {
    group('seeded for $today', () {
      late BudgetController c;
      late Map<String, dynamic> rn;
      late Map<String, String> categoryName;
      setUp(() async {
        c = await openBudgetDemoLedger(now: () => clock);
        rn = _fixture(today);
        categoryName = {
          for (final cat in c.view.categories)
            cat.id: cat.fields['name'] as String,
        };
      });
      tearDown(() => c.dispose());

      List<String> sorted(Iterable<Object?> rows) =>
          rows.map(jsonEncode).toList()..sort();

      test('household, categories and account', () {
        expect(c.view.settings!.fields['name'], 'Ocean Park Household');
        expect(c.view.currency, 'CAD');
        expect(
          ([...c.view.categories]..sort(
                (a, b) =>
                    (a.fields['order'] as int) - (b.fields['order'] as int),
              ))
              .map((e) => e.fields['name']),
          budgetDemoCategories,
        );
        expect(c.view.categories, hasLength(55));
        expect(c.view.accounts, hasLength(1));
      });

      test('spending rows and totals match RN', () {
        final rows = [
          for (final t in c.view.transactions)
            [
              t.fields['date'],
              _cents(t.fields['amount']),
              categoryName[t.fields['categoryId']],
              t.fields['payee'],
              t.fields['note'],
            ],
        ];
        expect(sorted(rows), sorted(rn['expenses'] as List));
        int total(Iterable<List<Object?>> r) =>
            r.fold(0, (s, e) => s + (e[1] as int));
        final expected = (rn['expenses'] as List).cast<List<Object?>>();
        expect(total(rows), total(expected));
        expect(total(rows), today == '2026-12-06' ? 2616779 : 286414);
        // Per month, as the dashboard and trend read them.
        for (final month in {
          for (final e in expected) '${e[0]}'.substring(0, 7),
        }) {
          expect(
            c.summary(month).totals.spent.minor,
            total(expected.where((e) => '${e[0]}'.startsWith(month))),
            reason: month,
          );
        }
      });

      test('income, month plans and category caps match RN', () {
        final income = [
          for (final e in c.view.of(EntityKind.savingsIncome))
            [
              e.fields['date'],
              _cents(e.fields['amount']),
              e.fields['sourceType'],
              e.fields['label'],
            ],
        ];
        expect(sorted(income), sorted(rn['incomes'] as List));
        expect(
          income.fold<int>(0, (s, e) => s + (e[1] as int)),
          today == '2026-12-06' ? 9676900 : 1498000,
        );
        final goals = [
          for (final g in rn['monthGoals'] as List)
            {
              'id': monthGoalId('${g[0]}-${'${g[1]}'.padLeft(2, '0')}'),
              'cents': g[2],
            },
        ];
        expect(
          sorted([
            for (final e in c.view.of(EntityKind.monthGoal))
              {'id': e.id, 'cents': _cents(e.fields['plannedBudget'])},
          ]),
          sorted(goals),
        );
        final caps = c.view.of(EntityKind.subBudget);
        expect(caps, hasLength((rn['caps'] as List).length));
        expect(caps.map((e) => _cents(e.fields['amount'])).toSet(), {
          for (final cap in rn['caps'] as List) cap[2],
        });
      });

      test('planned items, monthly payments and their applied months', () {
        expect(
          sorted([
            for (final e in c.view.of(EntityKind.plannedItem))
              [
                e.fields['title'],
                categoryName[e.fields['categoryId']],
                e.fields['targetDate'],
                _cents(e.fields['estimatedMin']),
                _cents(e.fields['estimatedMax']),
                e.fields['priority'],
              ],
          ]),
          sorted(rn['planned'] as List),
        );
        final recurring = c.view.of(EntityKind.savingsRecurring);
        expect(
          sorted([
            for (final e in recurring)
              [
                e.fields['label'],
                e.fields['groupLabel'],
                categoryName[e.fields['categoryId']],
                _cents(e.fields['amount']),
                e.fields['dayOfMonth'],
                e.fields['isEssential'],
                e.fields['activeMonths'],
              ],
          ]),
          sorted(rn['recurring'] as List),
        );
        // One applied row per payment due in each finished month.
        final applied = c.view.of(EntityKind.savingsSpending);
        var due = 0;
        for (final m in rn['appliedMonths'] as List) {
          for (final r in rn['recurring'] as List) {
            final months = r[6] as List?;
            // RN recurringScope.ts:31-39: custom months bind only their
            // scope year (no next-year months are seeded).
            if (months == null || m[0] != clock.year || months.contains(m[1])) {
              due++;
            }
          }
        }
        expect(applied, hasLength(due));
      });

      test('RRSP/TFSA lines and contributions, and wishes', () {
        final accounts = {
          for (final a in c.view.of(EntityKind.pensionAccount))
            a.id: a.fields['accountType'],
        };
        expect(accounts.values.toSet(), {'rrsp', 'tfsa'});
        for (final type in ['rrsp', 'tfsa']) {
          final expected = (rn['contributions'] as List)
              .where((x) => x[1] == type)
              .fold<int>(0, (s, x) => s + (x[2] as int) + (x[3] as int));
          final actual = c.view
              .of(EntityKind.pensionTransaction)
              .where((t) => accounts[t.fields['accountId']] == type)
              .fold<int>(0, (s, t) => s + _cents(t.fields['amount']));
          expect(actual, expected, reason: type);
        }
        final wishes = c.view.of(EntityKind.wish);
        expect(
          sorted([
            for (final w in wishes)
              [
                w.fields['title'],
                w.fields['notes'],
                _cents(w.fields['estimate']),
                w.fields['targetDate'],
              ],
          ]),
          sorted(rn['wishes'] as List),
        );
        expect(
          wishes
              .where((w) => w.fields['status'] == 'achieved')
              .map((w) => w.fields['title']),
          [
            for (final i in rn['achievedWishes'] as List)
              (rn['wishes'] as List)[i as int][0],
          ],
        );
        expect(
          c.view.of(EntityKind.wishEntry).map((e) => e.fields['body']).toSet(),
          {for (final e in rn['wishEntries'] as List) e[1]},
        );
      });

      test(
        'a ledger that already has spending is never seeded again',
        () async {
          final before = c.operations.length;
          expect(await seedBudgetDemoLedger(c), isFalse);
          expect(c.operations.length, before);
        },
      );
    });
  }
}

void _demoAppSmoke() {
  testWidgets('the demo app opens on the seeded Budget home', (tester) async {
    final c = await tester.runAsync(
      () => openBudgetDemoLedger(now: () => DateTime(2026, 12, 6, 12)),
    );
    final appearance = AppearanceController();
    addTearDown(appearance.dispose);
    await tester.pumpWidget(
      BudgetDemoApp(controller: c!, appearance: appearance),
    );
    await tester.pump();
    expect(find.byType(BudgetHome), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
