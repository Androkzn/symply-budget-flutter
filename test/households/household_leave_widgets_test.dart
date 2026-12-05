// Widget tests: Leave household (SB-HH-1), owner member removal with key
// rotation (SB-HH-5) and the membership loss panel (RN e112797
// BudgetMembershipLossPanel). Services are recording fakes; the behaviour
// behind them is covered by household_leave_rotation_test.dart.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:symply_budget_flutter/auth/auth.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/domain/budget_controller.dart';
import 'package:symply_budget_flutter/households/household_directory_page.dart';
import 'package:symply_budget_flutter/households/household_service.dart';
import 'package:symply_budget_flutter/households/households_page.dart';
import 'package:symply_budget_flutter/sync/relay_api.dart';

import 'household_pages_test.dart' show FakeService, failure, hid, other, uuid;

class LeaveService extends FakeService {
  Object? leaveError, rotationError;
  Completer<void>? holdLeave;

  @override
  Future<void> leave(String householdId) async {
    calls.add('leave:$householdId');
    final hold = holdLeave;
    if (hold != null) await hold.future;
    if (leaveError != null) throw leaveError!;
  }

  @override
  Future<void> dismissLoss(String householdId) async {
    calls.add('dismiss:$householdId');
    local = LocalHouseholdState(
      activeHouseholdId: local.activeHouseholdId,
      households: local.households,
      setupPending: false,
      pendingJoin: null,
      hasPersonalBudget: local.hasPersonalBudget,
    );
  }

  @override
  Future<void> resumeRotation(String householdId) async {
    calls.add('resumeRotation:$householdId');
    if (rotationError != null) throw rotationError!;
  }

  @override
  Future<void> removeMember(String householdId, String userId) async {
    calls.add('remove:$userId');
    if (rotationError != null) throw rotationError!;
  }
}

class Rig {
  Rig(this.service);
  final LeaveService service;
  final events = <String>[];

  Future<void> pump(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (_) => HouseholdsPage(
                    service: service,
                    onLedgerChanged: () async => events.add('reload'),
                    stopSync: () async => events.add('stopSync'),
                    resumeSync: () => events.add('resumeSync'),
                  ),
                ),
              ),
              child: const Text('Open households'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open households'));
    await tester.pumpAndSettle();
  }
}

LocalHouseholdState bound(
  HouseholdRole role, {
  List<MembershipLoss> losses = const [],
  Set<String> rotations = const {},
}) => LocalHouseholdState(
  activeHouseholdId: hid,
  households: {hid: role},
  setupPending: false,
  pendingJoin: null,
  hasPersonalBudget: true,
  losses: losses,
  rotationsPending: rotations,
);

Future<void> tapLeave(WidgetTester tester) async {
  await tester.scrollUntilVisible(
    find.byKey(const Key('households-leave')),
    100,
  );
  await tester.tap(find.byKey(const Key('households-leave')));
  await tester.pumpAndSettle();
}

void main() {
  group('Leave household', () {
    testWidgets('confirms in plain words; cancel changes nothing', (
      tester,
    ) async {
      final service = LeaveService()..local = bound(HouseholdRole.adult);
      final rig = Rig(service);
      await rig.pump(tester);
      final semantics = tester.ensureSemantics();
      expect(find.bySemanticsLabel(RegExp('Leave household')), findsOneWidget);
      semantics.dispose();
      await tapLeave(tester);
      expect(find.text('Leave household?'), findsOneWidget);
      expect(
        find.textContaining('permanently deleted from this device'),
        findsOneWidget,
      );
      expect(find.textContaining('fresh invite'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(service.calls.where((c) => c.startsWith('leave')), isEmpty);
      expect(rig.events, isEmpty);
    });

    testWidgets('stops sync, leaves, then rebuilds the budget', (tester) async {
      final service = LeaveService()..local = bound(HouseholdRole.adult);
      final rig = Rig(service);
      await rig.pump(tester);
      await tapLeave(tester);
      await tester.tap(find.byKey(const Key('households-leave-confirm')));
      await tester.pumpAndSettle();
      expect(service.calls, contains('leave:$hid'));
      expect(rig.events, ['stopSync', 'reload']);
      expect(find.text('Open households'), findsOneWidget);
      expect(find.text('You left the household'), findsOneWidget);
    });

    testWidgets('offline leave says nothing was deleted and resumes sync', (
      tester,
    ) async {
      final service = LeaveService()
        ..local = bound(HouseholdRole.adult)
        ..leaveError = failure(HouseholdFailureKind.unavailable);
      final rig = Rig(service);
      await rig.pump(tester);
      await tapLeave(tester);
      await tester.tap(find.byKey(const Key('households-leave-confirm')));
      await tester.pumpAndSettle();
      expect(rig.events, ['stopSync', 'resumeSync']);
      expect(find.textContaining('Nothing has been deleted'), findsOneWidget);
      expect(find.text('Households'), findsOneWidget);
    });

    testWidgets('the only owner is told why it cannot leave', (tester) async {
      final service = LeaveService()
        ..local = bound(HouseholdRole.owner)
        ..leaveError = failure(HouseholdFailureKind.lastOwner);
      final rig = Rig(service);
      await rig.pump(tester);
      await tapLeave(tester);
      await tester.tap(find.byKey(const Key('households-leave-confirm')));
      await tester.pumpAndSettle();
      expect(find.textContaining('only owner'), findsOneWidget);
      expect(rig.events, ['stopSync', 'resumeSync']);
    });

    testWidgets('no Leave action for the personal budget', (tester) async {
      final service = LeaveService();
      await Rig(service).pump(tester);
      expect(find.byKey(const Key('households-leave')), findsNothing);
    });
  });

  group('membership loss panel', () {
    testWidgets('explains the erased household and can be dismissed', (
      tester,
    ) async {
      final service = LeaveService()
        ..local = LocalHouseholdState(
          activeHouseholdId: null,
          households: const {},
          setupPending: false,
          pendingJoin: null,
          hasPersonalBudget: true,
          losses: [MembershipLoss(other, DateTime.utc(2026, 12, 5))],
        );
      await Rig(service).pump(tester);
      expect(find.byKey(ValueKey('membership-loss-$other')), findsOneWidget);
      expect(
        find.text('You are no longer in "Household ${other.substring(0, 8)}"'),
        findsOneWidget,
      );
      expect(find.textContaining('cannot be recovered'), findsOneWidget);
      final semantics = tester.ensureSemantics();
      final dismiss = find.bySemanticsLabel(
        'Dismiss notice about Household ${other.substring(0, 8)}',
      );
      expect(dismiss, findsOneWidget);
      semantics.dispose();
      await tester.tap(find.text('Dismiss'));
      await tester.pumpAndSettle();
      expect(service.calls, contains('dismiss:$other'));
      expect(find.byKey(ValueKey('membership-loss-$other')), findsNothing);
    });
  });

  group('owner rotation pending', () {
    testWidgets('owner sees Finish securing and can resume', (tester) async {
      final service = LeaveService()
        ..local = bound(HouseholdRole.owner, rotations: {hid});
      await Rig(service).pump(tester);
      await tester.scrollUntilVisible(
        find.byKey(const Key('households-finish-rotation')),
        100,
      );
      await tester.tap(find.byKey(const Key('households-finish-rotation')));
      await tester.pumpAndSettle();
      expect(service.calls, contains('resumeRotation:$hid'));
      expect(find.text('The household keys have changed'), findsOneWidget);
    });

    testWidgets('an adult never sees it', (tester) async {
      final service = LeaveService()
        ..local = bound(HouseholdRole.adult, rotations: {hid});
      await Rig(service).pump(tester);
      expect(find.byKey(const Key('households-finish-rotation')), findsNothing);
    });
  });

  group('members page owner actions', () {
    final owner = RelayMember(uuid(2), 'Synthetic owner', 'OWNER', const []);
    final partner = RelayMember(
      uuid(12),
      'Synthetic partner',
      'ADULT',
      const [],
    );

    Future<LeaveService> mount(
      WidgetTester tester, {
      required String role,
      Object? error,
      List<String>? changed,
    }) async {
      final service = LeaveService()..rotationError = error;
      final controller = BudgetController(
        state: BudgetState.fold([]),
        deviceId: uuid(1),
        memberId: owner.userId,
        persist: (_) async => fail('must not write the ledger'),
      );
      addTearDown(controller.dispose);
      final relay = _Directory(RelayHousehold(hid, role, 1, 0), [
        owner,
        partner,
      ]);
      await tester.pumpWidget(
        MaterialApp(
          home: HouseholdDirectoryPage(
            controller: controller,
            relay: relay,
            onSignOut: () {},
            service: service,
            onMembersChanged: () => changed?.add('changed'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey(hid)));
      await tester.pumpAndSettle();
      return service;
    }

    testWidgets('owner removes another member after an honest confirm', (
      tester,
    ) async {
      final changed = <String>[];
      final service = await mount(tester, role: 'OWNER', changed: changed);
      expect(find.byKey(ValueKey('remove-${owner.userId}')), findsNothing);
      final semantics = tester.ensureSemantics();
      expect(find.bySemanticsLabel('Remove Synthetic partner'), findsOneWidget);
      semantics.dispose();
      await tester.tap(find.byKey(ValueKey('remove-${partner.userId}')));
      await tester.pumpAndSettle();
      expect(find.text('Remove Synthetic partner?'), findsOneWidget);
      expect(find.textContaining('household keys change'), findsOneWidget);
      expect(
        find.textContaining('never reconnects stays on it'),
        findsOneWidget,
        reason: 'SB-HH-5: say plainly that existing copies can remain',
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(service.calls, isEmpty);

      await tester.tap(find.byKey(ValueKey('remove-${partner.userId}')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('member-remove-confirm')));
      await tester.pumpAndSettle();
      expect(service.calls, ['remove:${partner.userId}']);
      expect(changed, ['changed']);
      expect(
        find.text(
          'Synthetic partner was removed and the household keys changed',
        ),
        findsOneWidget,
      );
    });

    testWidgets('pending rotation is reported, not hidden', (tester) async {
      await mount(
        tester,
        role: 'OWNER',
        error: failure(HouseholdFailureKind.rotationPending),
      );
      await tester.tap(find.byKey(ValueKey('remove-${partner.userId}')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('member-remove-confirm')));
      await tester.pumpAndSettle();
      expect(find.textContaining('have not finished changing'), findsOneWidget);
    });

    testWidgets('an adult sees no remove actions', (tester) async {
      await mount(tester, role: 'ADULT');
      expect(find.text('Synthetic partner'), findsOneWidget);
      expect(find.text('Remove'), findsNothing);
    });
  });
}

class _Directory extends Fake implements AuthenticatedRelay {
  _Directory(this.listed, this.roster);
  final RelayHousehold listed;
  final List<RelayMember> roster;
  @override
  Future<List<RelayHousehold>> households() async => [listed];
  @override
  Future<List<RelayMember>> members(String id) async => roster;
}
