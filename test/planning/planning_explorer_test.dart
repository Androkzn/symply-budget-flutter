// "All planned" explorer: the RN budgetAllPlanningUtils.test.ts vectors, in
// exact minor units, over entries folded from the operation log.
import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/domain/budget_controller.dart';
import 'package:symply_budget_flutter/planning/planning_actions.dart';

String _id(int v) =>
    '00000000-0000-4000-8000-${v.toRadixString(16).padLeft(12, '0')}';

BudgetController _controller() {
  var n = 100;
  return BudgetController(
    state: BudgetState.fold([]),
    deviceId: _id(1),
    memberId: _id(2),
    persist: (_) async {},
    // Creation date 2026-07-01 is the fallback date of undated items.
    now: () => DateTime.utc(2026, 7, 1, 12),
    nextId: () => _id(n++),
  );
}

Money cad(int minor) => Money(minor);

Future<Map<String, PlannedEntry>> _entries(
  BudgetController c,
  List<({String title, int? min, int? max, String? date, String? description})>
  specs,
) async {
  final ids = <String, String>{};
  for (final s in specs) {
    ids[s.title] = await c.addPlannedItem(
      title: s.title,
      description: s.description,
      estimatedMin: s.min == null ? null : cad(s.min!),
      estimatedMax: s.max == null ? null : cad(s.max!),
      targetDate: s.date,
      today: '2026-07-01',
    );
  }
  return {for (final e in toPlannedEntries(c.view)) e.item.title: e};
}

void main() {
  test('midpoint of the estimated range (plannedAmountCents)', () {
    expect(plannedAmount(cad(60000), cad(80000), 'CAD'), cad(70000));
    expect(plannedAmount(cad(5000), null, 'CAD'), cad(5000));
    expect(plannedAmount(null, cad(5000), 'CAD'), cad(2500));
    expect(plannedAmount(null, null, 'CAD'), cad(0));
    expect(plannedAmount(cad(1), cad(2), 'CAD'), cad(2)); // Math.round(1.5)
    expect(plannedAmount(null, cad(1), 'CAD'), cad(1));
    expect(
      plannedAmount(cad(Money.maxMinor), cad(Money.maxMinor), 'CAD'),
      cad(Money.maxMinor),
    );
  });

  test('open statuses only; target date or creation date', () async {
    final c = _controller();
    final e = await _entries(c, [
      (
        title: 'a',
        min: 60000,
        max: 80000,
        date: '2026-09-15',
        description: null,
      ),
      (title: 'b', min: 100, max: null, date: null, description: null),
      (title: 'c', min: 1, max: null, date: null, description: null),
      (title: 'd', min: 1, max: null, date: null, description: null),
      (title: 'e', min: 1, max: null, date: null, description: null),
    ]);
    expect(e['a']!.date, '2026-09-15');
    expect(e['a']!.scheduled, isTrue);
    expect(e['a']!.amount, cad(70000));
    expect(e['b']!.date, '2026-07-01');
    expect(e['b']!.scheduled, isFalse);
    expect(e['b']!.categoryKey, uncategorizedId);
    final items = {for (final i in plannedItems(c.view)) i.title: i.id};
    await c.setPlannedItemStatus(items['c']!, 'completed');
    await c.setPlannedItemStatus(items['d']!, 'cancelled');
    await c.setPlannedItemStatus(items['e']!, 'deferred');
    await c.setPlannedItemStatus(items['b']!, 'in_progress');
    expect(toPlannedEntries(c.view).map((x) => x.item.title).toSet(), {
      'a',
      'b',
      'e',
    });
  });

  test('range windows: exclusive end, trailing months, year wrap', () {
    expect(planningDateRange(2026, 7, PlanningRange.month), (
      start: '2026-07-01',
      end: '2026-08-01',
    ));
    expect(planningDateRange(2026, 7, PlanningRange.threeMonths), (
      start: '2026-05-01',
      end: '2026-08-01',
    ));
    expect(planningDateRange(2026, 7, PlanningRange.sixMonths), (
      start: '2026-02-01',
      end: '2026-08-01',
    ));
    expect(planningDateRange(2026, 7, PlanningRange.year), (
      start: '2026-01-01',
      end: '2027-01-01',
    ));
    expect(planningDateRange(2026, 7, PlanningRange.all), (
      start: null,
      end: null,
    ));
    expect(planningDateRange(2026, 2, PlanningRange.sixMonths), (
      start: '2025-09-01',
      end: '2026-03-01',
    ));
    expect(planningDateRange(2026, 12, PlanningRange.month), (
      start: '2026-12-01',
      end: '2027-01-01',
    ));
  });

  test('range, category and query filters; sort; buckets; summary', () async {
    final c = _controller();
    final e = await _entries(c, [
      (
        title: 'may',
        min: 1000,
        max: null,
        date: '2026-05-15',
        description: null,
      ),
      (
        title: 'jul',
        min: 3000,
        max: null,
        date: '2026-07-02',
        description: 'Living room SOFA',
      ),
      (
        title: 'aug',
        min: 2000,
        max: null,
        date: '2026-08-01',
        description: null,
      ),
      (
        title: 'jul2',
        min: 2000,
        max: null,
        date: '2026-07-20',
        description: null,
      ),
    ]);
    final all = toPlannedEntries(c.view);
    expect(
      filterPlannedByRange(
        all,
        2026,
        7,
        PlanningRange.month,
      ).map((x) => x.item.title),
      ['jul', 'jul2'],
    );
    expect(
      filterPlannedByRange(
        all,
        2026,
        7,
        PlanningRange.threeMonths,
      ).map((x) => x.item.title),
      ['may', 'jul', 'jul2'],
    );
    expect(filterPlannedByRange(all, 2026, 7, PlanningRange.all), hasLength(4));
    expect(filterPlanned(all, query: 'sofa').map((x) => x.item.title), ['jul']);
    expect(filterPlanned(all, query: 'LIVING').map((x) => x.item.title), [
      'jul',
    ]);
    expect(filterPlanned(all, query: 'none'), isEmpty);
    expect(filterPlanned(all, categoryId: uncategorizedId), hasLength(4));
    expect(filterPlanned(all, categoryId: _id(5)), isEmpty);
    expect(filterPlanned(all, categoryId: 'all'), hasLength(4));

    final input = [e['may']!, e['aug']!, e['jul']!, e['jul2']!];
    expect(sortPlanned(input, PlanningSort.recent).map((x) => x.item.title), [
      'aug',
      'jul2',
      'jul',
      'may',
    ]);
    // Equal amounts keep input order (Array.prototype.sort is stable).
    expect(sortPlanned(input, PlanningSort.amount).map((x) => x.item.title), [
      'jul',
      'aug',
      'jul2',
      'may',
    ]);
    expect(input.map((x) => x.item.title), ['may', 'aug', 'jul', 'jul2']);

    final three = buildPlanBuckets(
      filterPlannedByRange(all, 2026, 7, PlanningRange.threeMonths),
      PlanningRange.threeMonths,
      2026,
      7,
      'CAD',
    );
    expect([for (final b in three) b.label], ['May', 'Jun', 'Jul']);
    expect([for (final b in three) b.value.minor], [1000, 0, 5000]);
    final year = buildPlanBuckets(all, PlanningRange.year, 2026, 7, 'CAD');
    expect(year, hasLength(12));
    expect(year[7].value, cad(2000));
    final allBuckets = buildPlanBuckets(all, PlanningRange.all, 2026, 7, 'CAD');
    expect([for (final b in allBuckets) b.label], ['May', 'Jul', 'Aug']);
  });

  test('weekly buckets put day 29-31 in W5', () async {
    final c = _controller();
    await _entries(c, [
      (
        title: 'w1',
        min: 1000,
        max: null,
        date: '2026-07-03',
        description: null,
      ),
      (
        title: 'w2',
        min: 2000,
        max: null,
        date: '2026-07-09',
        description: null,
      ),
      (title: 'w5', min: 500, max: null, date: '2026-07-30', description: null),
      (title: 'w5b', min: 1, max: null, date: '2026-07-31', description: null),
    ]);
    final buckets = buildPlanBuckets(
      toPlannedEntries(c.view),
      PlanningRange.month,
      2026,
      7,
      'CAD',
    );
    expect([for (final b in buckets) b.label], ['W1', 'W2', 'W3', 'W4', 'W5']);
    expect([for (final b in buckets) b.value.minor], [1000, 2000, 0, 0, 501]);
  });

  test('summary: total, count, rounded average, scheduled', () async {
    final c = _controller();
    await _entries(c, [
      (title: 'a', min: 1000, max: null, date: '2026-07-03', description: null),
      (title: 'b', min: 2001, max: null, date: null, description: null),
      (title: 'c', min: 500, max: null, date: '2026-07-05', description: null),
    ]);
    final s = summarizePlanned(toPlannedEntries(c.view), 'CAD');
    expect(s.total, cad(3501));
    expect(s.count, 3);
    expect(s.average, cad(1167));
    expect(s.scheduled, 2);
    final empty = summarizePlanned(const [], 'CAD');
    expect([empty.total, empty.average], [cad(0), cad(0)]);
    expect([empty.count, empty.scheduled], [0, 0]);
  });
}
