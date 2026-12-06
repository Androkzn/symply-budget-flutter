// AC-UI-01 critical flow: planning tools and the Wishes, Savings and Pension
// tabs, reached through the budget home like a member would.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:symply_budget_flutter/budget_ui/budget_home.dart';
import 'package:symply_budget_flutter/planning/planning_page.dart';

import '../budget_ui/spending_list_page_test.dart' show Harness;
import 'quality_harness.dart';

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<Harness> _home(WidgetTester tester, {bool seed = true}) async {
  final h = Harness();
  if (seed) await h.seed();
  addTearDown(h.controller.dispose);
  await tester.pumpWidget(
    qualityApp(BudgetHome(controller: h.controller, onLock: () {})),
  );
  await tester.pumpAndSettle();
  return h;
}

Future<void> _destination(WidgetTester tester, String label) =>
    goTo(tester, label);

Future<void> _planning(WidgetTester tester, String tab) async {
  await _home(tester);
  await openSettingsRow(tester, 'budget-settings-monthly-caps-link');
  await _tap(
    tester,
    find.descendant(of: find.byType(TabBar), matching: find.text(tab)),
  );
}

void main() {
  for (final tab in [
    'Overview',
    'Year',
    'Sub-budgets',
    'Timeline',
    'All planned',
  ]) {
    testWidgets('planning tools $tab: phone/tablet, light/dark', (
      tester,
    ) async {
      await auditScreen(tester, 'planning-$tab', (t) => _planning(t, tab));
    });
  }

  testWidgets('planning tab of the home: phone/tablet, light/dark', (
    tester,
  ) async {
    await auditScreen(tester, 'home-planning', (t) async {
      await _home(t);
      await _destination(t, 'Planning');
    });
  });

  for (final segment in ['overview', 'income', 'projection', 'goals']) {
    testWidgets('savings $segment: phone/tablet, light/dark', (tester) async {
      await auditScreen(tester, 'savings-$segment', (t) async {
        await _home(t);
        await _destination(t, 'Savings');
        await _tap(t, find.byKey(ValueKey('savings-tab-$segment')));
      });
    });
  }

  testWidgets('savings with no data says so', (tester) async {
    await auditScreen(tester, 'savings-empty', (t) async {
      await _home(t, seed: false);
      await _destination(t, 'Savings');
      await _tap(t, find.byKey(const ValueKey('savings-tab-goals')));
      await expectMessage(t, 'No savings goals yet.');
    });
  });

  for (final tab in ['room', 'goals', 'contributions']) {
    testWidgets('pension $tab: phone/tablet, light/dark', (tester) async {
      await auditScreen(tester, 'pension-$tab', (t) async {
        await _home(t);
        await _destination(t, 'Pension');
        await _tap(t, find.byKey(ValueKey('pension-tab-$tab')));
      });
    });
  }

  testWidgets('wishes: an empty board explains itself, light/dark', (
    tester,
  ) async {
    await auditScreen(tester, 'wishes', (t) async {
      await _home(t);
      await _destination(t, 'Wishes');
      await expectMessage(t, 'Dream a little');
    });
  });

  testWidgets('new wish form: phone/tablet, light/dark', (tester) async {
    await auditScreen(tester, 'wish-form', (t) async {
      await _home(t);
      await _destination(t, 'Wishes');
      await _tap(t, find.text('New wish'));
    });
  });

  testWidgets('keyboard: Enter on the settings gear, then on Monthly Budget, '
      'opens the planner', (tester) async {
    applySurface(tester, phoneLight);
    await _home(tester);
    await expectKeyboardActivation(
      tester,
      find.byKey(const ValueKey('budget-settings-button')),
      key: LogicalKeyboardKey.enter,
      activated: () => find
          .byKey(const ValueKey('budget-settings-monthly-caps-link'))
          .evaluate()
          .isNotEmpty,
    );
    await tester.pumpAndSettle();
    await expectKeyboardActivation(
      tester,
      find.byKey(const ValueKey('budget-settings-monthly-caps-link')),
      key: LogicalKeyboardKey.enter,
      activated: () => find.byType(PlanningPage).evaluate().isNotEmpty,
    );
  });

  testWidgets('keyboard: Space picks the Savings Income segment', (
    tester,
  ) async {
    applySurface(tester, tabletDark);
    await _home(tester);
    await _destination(tester, 'Savings');
    await expectKeyboardActivation(
      tester,
      find.ancestor(
        of: find.byKey(const ValueKey('savings-tab-income')),
        matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
      ),
      key: LogicalKeyboardKey.space,
      activated: () =>
          find.byTooltip('Add recurring income').evaluate().isNotEmpty,
    );
  });

  testWidgets('keyboard: Enter on New wish opens the form', (tester) async {
    applySurface(tester, phoneDark);
    await _home(tester);
    await _destination(tester, 'Wishes');
    await expectKeyboardActivation(
      tester,
      find.byType(FloatingActionButton),
      key: LogicalKeyboardKey.enter,
      activated: () =>
          find.text('New wish').evaluate().length > 1 ||
          find.widgetWithText(AppBar, 'New wish').evaluate().isNotEmpty,
    );
  });

  testWidgets('keyboard: Enter on Add room opens the pension form', (
    tester,
  ) async {
    applySurface(tester, tabletLight);
    await _home(tester);
    await _destination(tester, 'Pension');
    await expectKeyboardActivation(
      tester,
      find.byKey(const ValueKey('pension-room-add')),
      key: LogicalKeyboardKey.enter,
      activated: () =>
          find.byKey(const ValueKey('pension-save')).evaluate().isNotEmpty,
    );
  });
}
