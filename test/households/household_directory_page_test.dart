import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:symply_budget_flutter/auth/auth.dart';
import 'package:symply_budget_flutter/budget_ui/budget_home.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/domain/budget_controller.dart';
import 'package:symply_budget_flutter/households/household_directory_page.dart';
import 'package:symply_budget_flutter/sync/relay_api.dart';

const household = RelayHousehold(
  '00000000-0000-4000-8000-000000000005',
  'OWNER',
  1,
  0,
);
const owner = RelayMember(
  '00000000-0000-4000-8000-000000000002',
  'Synthetic owner',
  'OWNER',
  [],
);

class Directory extends Fake implements AuthenticatedRelay {
  int lists = 0;
  final directoryIds = <String>[];
  Future<List<RelayHousehold>> Function() list = () async => [household];
  Future<List<RelayMember>> Function() directory = () async => [owner];
  @override
  Future<List<RelayHousehold>> households() {
    lists++;
    return list();
  }

  @override
  Future<List<RelayMember>> members(String id) {
    directoryIds.add(id);
    return directory();
  }
}

BudgetController budget() => BudgetController(
  state: BudgetState.fold([]),
  deviceId: '00000000-0000-4000-8000-000000000001',
  memberId: owner.userId,
  persist: (_) async =>
      fail('Viewing directory must not write the local ledger'),
);

Future<void> mount(
  WidgetTester tester,
  BudgetController controller,
  Directory relay, {
  VoidCallback? signOut,
}) => tester.pumpWidget(
  MaterialApp(
    home: HouseholdDirectoryPage(
      controller: controller,
      relay: relay,
      onSignOut: signOut ?? () {},
    ),
  ),
);

void main() {
  testWidgets('membership and member preview never replace the local ledger', (
    tester,
  ) async {
    final controller = budget();
    addTearDown(controller.dispose);
    final relay = Directory();
    await mount(tester, controller, relay);
    await tester.pumpAndSettle();
    expect(find.text('Households'), findsOneWidget);
    expect(find.byKey(ValueKey(household.id)), findsOneWidget);
    await tester.tap(find.byKey(ValueKey(household.id)));
    await tester.pumpAndSettle();
    expect(relay.directoryIds, [household.id]);
    expect(find.text('Synthetic owner'), findsOneWidget);
    expect(controller.operations, isEmpty);
    expect(controller.locked, isFalse);
    await tester.tap(find.byTooltip('Back to households'));
    await tester.pumpAndSettle();
    expect(find.byKey(ValueKey(household.id)), findsOneWidget);
  });

  testWidgets('network failure is sanitized and explicit retry can recover', (
    tester,
  ) async {
    final controller = budget();
    addTearDown(controller.dispose);
    final relay = Directory()
      ..list = () async => throw StateError('SECRET-SYNTHETIC-DETAIL');
    await mount(tester, controller, relay);
    await tester.pumpAndSettle();
    expect(find.textContaining('Could not load'), findsOneWidget);
    expect(find.textContaining('SECRET'), findsNothing);
    expect(controller.locked, isFalse);
    relay.list = () async => [];
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(relay.lists, 2);
    expect(find.text('No shared households yet'), findsOneWidget);
  });

  testWidgets('loading blocks duplicate refresh without disabling sign out', (
    tester,
  ) async {
    final controller = budget();
    addTearDown(controller.dispose);
    final pending = Completer<List<RelayHousehold>>();
    final relay = Directory()..list = () => pending.future;
    int signouts = 0;
    await mount(tester, controller, relay, signOut: () => signouts++);
    await tester.tap(find.byTooltip('Refresh households'));
    await tester.tap(find.byTooltip('Sign out'));
    expect(relay.lists, 1);
    expect(signouts, 1);
    pending.complete([]);
    await tester.pumpAndSettle();
  });

  testWidgets('budget closure clears directory and discards late request', (
    tester,
  ) async {
    final controller = budget();
    addTearDown(controller.dispose);
    final pending = Completer<List<RelayMember>>();
    final relay = Directory()..directory = () => pending.future;
    await mount(tester, controller, relay);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey(household.id)));
    await tester.pump();
    controller.lock();
    await tester.pump();
    pending.complete([owner]);
    await tester.pumpAndSettle();
    expect(find.text('Budget closed'), findsOneWidget);
    expect(find.text('Synthetic owner'), findsNothing);
    expect(find.byTooltip('Refresh households'), findsNothing);
  });

  testWidgets('back from pending directory ignores late private result', (
    tester,
  ) async {
    final controller = budget();
    addTearDown(controller.dispose);
    final pending = Completer<List<RelayMember>>();
    final relay = Directory()..directory = () => pending.future;
    await mount(tester, controller, relay);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey(household.id)));
    await tester.pump();
    await tester.tap(find.byTooltip('Back to households'));
    await tester.pumpAndSettle();
    pending.complete([owner]);
    await tester.pumpAndSettle();
    expect(find.text('Synthetic owner'), findsNothing);
    expect(find.byKey(ValueKey(household.id)), findsOneWidget);
  });

  testWidgets('changed budget and relay cannot publish old response', (
    tester,
  ) async {
    final oldBudget = budget();
    final newBudget = budget();
    addTearDown(oldBudget.dispose);
    addTearDown(newBudget.dispose);
    final pending = Completer<List<RelayHousehold>>();
    final oldRelay = Directory()..list = () => pending.future;
    await mount(tester, oldBudget, oldRelay);
    final newRelay = Directory()..list = () async => [];
    await mount(tester, newBudget, newRelay);
    await tester.pumpAndSettle();
    pending.complete([household]);
    await tester.pumpAndSettle();
    expect(find.text('No shared households yet'), findsOneWidget);
    expect(find.byKey(ValueKey(household.id)), findsNothing);
  });

  testWidgets('expired online session leaves local budget open', (
    tester,
  ) async {
    final controller = budget();
    addTearDown(controller.dispose);
    final relay = Directory()
      ..list = () async =>
          throw const RelayFailure(RelayFailureKind.unauthenticated);
    await mount(tester, controller, relay);
    await tester.pumpAndSettle();
    expect(find.textContaining('Sign in again'), findsOneWidget);
    expect(controller.locked, isFalse);
    expect(controller.operations, isEmpty);
  });

  testWidgets(
    'normal budget drawer opens directory on narrow dark large-text screen',
    (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = budget();
      addTearDown(controller.dispose);
      final relay = Directory();
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: BudgetHome(
            controller: controller,
            onLock: () {},
            householdsBuilder: (_) => HouseholdDirectoryPage(
              controller: controller,
              relay: relay,
              onSignOut: () {},
            ),
          ),
        ),
      );
      await tester.tap(find.byTooltip('Open navigation menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Households'));
      await tester.pumpAndSettle();
      expect(find.byKey(ValueKey(household.id)), findsOneWidget);
    },
  );
}
