// Widget tests for the household screens (SB-HH-1 create/switch, SB-HH-2
// invite/join, SB-HH-3 approval/waiting). The service is a recording fake;
// HouseholdService itself is covered by household_service_test.dart.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:symply_budget_flutter/households/household_messages.dart';
import 'package:symply_budget_flutter/households/household_service.dart';
import 'package:symply_budget_flutter/households/households_page.dart';
import 'package:symply_budget_flutter/households/invite_page.dart';
import 'package:symply_budget_flutter/households/join_page.dart';
import 'package:symply_budget_flutter/sync/relay_api.dart';

String uuid(int n) =>
    '00000000-0000-4000-8000-${n.toString().padLeft(12, '0')}';
final hid = uuid(5), other = uuid(6);

HouseholdFailure failure(HouseholdFailureKind kind) => HouseholdFailure(kind);

class FakeService extends Fake implements HouseholdService {
  LocalHouseholdState local = const LocalHouseholdState(
    activeHouseholdId: null,
    households: {},
    setupPending: false,
    pendingJoin: null,
    hasPersonalBudget: true,
  );
  final calls = <String>[];
  Object? localError, switchError, provisionError, acceptError, inviteError;
  Object? requestsError, approveError;
  Completer<void>? holdLocal;
  JoinStatus joinResult = JoinStatus.pending;
  bool? resumeResult = true;
  List<RelayJoinRequest> requests = [];
  int inviteSerial = 0;

  @override
  Future<LocalHouseholdState> localState() async {
    calls.add('localState');
    final hold = holdLocal;
    if (hold != null) await hold.future;
    final error = localError;
    if (error != null) throw error;
    return local;
  }

  @override
  Future<void> switchTo(String? householdId) async {
    calls.add('switchTo:$householdId');
    if (switchError != null) throw switchError!;
  }

  @override
  Future<HouseholdSummary> provision() async {
    calls.add('provision');
    if (provisionError != null) throw provisionError!;
    return HouseholdSummary(
      id: hid,
      role: HouseholdRole.owner,
      isActive: true,
      hasKeysOnDevice: true,
    );
  }

  @override
  Future<HouseholdSummary?> resumeSetup() async {
    calls.add('resumeSetup');
    return resumeResult == true
        ? HouseholdSummary(
            id: hid,
            role: HouseholdRole.owner,
            isActive: true,
            hasKeysOnDevice: true,
          )
        : null;
  }

  Completer<JoinStatus>? joinGate;

  @override
  Future<JoinStatus> joinStatus() async {
    calls.add('joinStatus');
    if (joinGate != null) return joinGate!.future;
    return joinResult;
  }

  @override
  Future<void> cancelJoin() async {
    calls.add('cancelJoin');
    local = LocalHouseholdState(
      activeHouseholdId: local.activeHouseholdId,
      households: local.households,
      setupPending: false,
      pendingJoin: null,
      hasPersonalBudget: local.hasPersonalBudget,
    );
  }

  @override
  Future<PendingJoin> acceptInvite({String? code, String? secret}) async {
    calls.add('accept:${code ?? ''}:${secret ?? ''}');
    if (acceptError != null) throw acceptError!;
    return PendingJoin(hid, uuid(40));
  }

  @override
  Future<InviteTicket> createInvite(String householdId) async {
    calls.add('createInvite:$householdId');
    if (inviteError != null) throw inviteError!;
    inviteSerial++;
    return InviteTicket(
      id: uuid(30 + inviteSerial),
      householdId: householdId,
      code: 'ABCD234$inviteSerial',
      secret: 'S3cretS3cretS3cretS3c$inviteSerial',
      expiresAt: DateTime.utc(2026, 12, 6, 12),
    );
  }

  @override
  Future<void> revokeInvite(String householdId, String inviteId) async {
    calls.add('revoke:$inviteId');
  }

  @override
  Future<List<RelayJoinRequest>> listJoinRequests(String householdId) async {
    calls.add('requests:$householdId');
    if (requestsError != null) throw requestsError!;
    return requests;
  }

  @override
  Future<RelayJoinRequest> approveJoinRequest(
    String householdId,
    String requestId,
  ) async {
    calls.add('approve:$requestId');
    if (approveError != null) throw approveError!;
    final approved = requests.firstWhere((r) => r.id == requestId);
    requests = [];
    return approved;
  }

  @override
  Future<void> rejectJoinRequest(String householdId, String requestId) async {
    calls.add('reject:$requestId');
    requests = [];
  }
}

const spki = 'AAAA';
RelayJoinRequest request(int n, String name) => RelayJoinRequest(
  uuid(n),
  uuid(5),
  uuid(n + 100),
  name,
  RelayDevice(uuid(n + 200), 'Synthetic phone', spki, spki),
  'PENDING',
);

LocalHouseholdState state({
  String? active,
  Map<String, HouseholdRole> households = const {},
  bool setupPending = false,
  PendingJoin? join,
  bool personal = true,
}) => LocalHouseholdState(
  activeHouseholdId: active,
  households: households,
  setupPending: setupPending,
  pendingJoin: join,
  hasPersonalBudget: personal,
);

class Hub {
  Hub(this.service);
  final FakeService service;
  int reloads = 0;
  final shared = <String>[];

  Future<void> pump(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).push<void>(
                  MaterialPageRoute(
                    builder: (_) => HouseholdsPage(
                      service: service,
                      onLedgerChanged: () async => reloads++,
                      share: (text, _) async => shared.add(text),
                      membersBuilder: (_) =>
                          const Scaffold(body: Text('Members page')),
                    ),
                  ),
                ),
                child: const Text('Open households'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open households'));
    await tester.pumpAndSettle();
  }
}

Future<void> confirm(WidgetTester tester, String label) async {
  await tester.tap(find.widgetWithText(FilledButton, label).last);
  await tester.pumpAndSettle();
}

void main() {
  group('parseInviteEntry (openapi /invites/accept patterns)', () {
    test('normalises codes and recognises invite keys', () {
      expect(parseInviteEntry(' abcd-2345 ')?.code, 'ABCD2345');
      expect(parseInviteEntry('ABCD 234O')?.code, 'ABCD2340');
      expect(parseInviteEntry('abcdl234')?.code, 'ABCD1234');
      final secret = 'A' * 21 + '_';
      expect(parseInviteEntry(secret)?.secret, secret);
      expect(parseInviteEntry('ABCU2345'), isNull, reason: 'U not Crockford');
      expect(parseInviteEntry('ABC'), isNull);
      expect(parseInviteEntry(''), isNull);
      expect(formatInviteCode('ABCD2345'), 'ABCD-2345');
    });

    test('every failure kind maps to friendly text without the kind name', () {
      for (final kind in HouseholdFailureKind.values) {
        final text = householdFailureMessage(failure(kind));
        expect(text, isNotEmpty);
        expect(text, isNot(contains('HouseholdFailure')));
        if (kind.name.contains(RegExp('[A-Z]'))) {
          expect(text, isNot(contains(kind.name)));
        }
      }
      expect(
        householdFailureMessage(
          failure(HouseholdFailureKind.unavailable),
          action: HouseholdAction.join,
        ),
        contains('could not confirm the invite'),
      );
    });
  });

  group('households hub', () {
    testWidgets('loading, then empty state with personal budget and share', (
      tester,
    ) async {
      final service = FakeService()..holdLocal = Completer<void>();
      final hub = Hub(service);
      await tester.pumpWidget(
        MaterialApp(
          home: HouseholdsPage(service: service, onLedgerChanged: () async {}),
        ),
      );
      expect(find.bySemanticsLabel('Loading households'), findsOneWidget);
      service.holdLocal!.complete();
      service.holdLocal = null;
      await tester.pumpAndSettle();
      expect(find.text('Personal budget'), findsOneWidget);
      expect(find.text('Only on this device · Current'), findsOneWidget);
      expect(
        find.text('No shared households on this device yet.'),
        findsOneWidget,
      );
      expect(find.text('Share this budget'), findsOneWidget);
      expect(find.text('Invite someone'), findsNothing);
      expect(find.text('Waiting to join'), findsNothing);
      expect(hub.reloads, 0);
    });

    testWidgets('typed load error is friendly and retryable', (tester) async {
      final service = FakeService()
        ..localError = failure(HouseholdFailureKind.storage);
      await Hub(service).pump(tester);
      expect(
        find.textContaining('Local storage is unavailable'),
        findsOneWidget,
      );
      service.localError = null;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.text('Personal budget'), findsOneWidget);
    });

    testWidgets('switcher lists households with roles and switches, then '
        'rebuilds the budget and returns home', (tester) async {
      final service = FakeService()
        ..local = state(
          active: hid,
          households: {hid: HouseholdRole.adult, other: HouseholdRole.owner},
        );
      final hub = Hub(service);
      await hub.pump(tester);
      expect(find.text('Adult · Current'), findsOneWidget);
      expect(find.text('Owner'), findsOneWidget);
      expect(find.text('Personal budget'), findsOneWidget);
      expect(find.text('Share this budget'), findsNothing);
      await tester.tap(find.byKey(ValueKey('switch-$other')));
      await tester.pumpAndSettle();
      expect(service.calls, contains('switchTo:$other'));
      expect(hub.reloads, 1);
      expect(find.text('Open households'), findsOneWidget);
      expect(find.text('Switched to the household budget'), findsOneWidget);
    });

    testWidgets('typed switch error keeps the page and does not rebuild', (
      tester,
    ) async {
      final service = FakeService()
        ..local = state(active: hid, households: {hid: HouseholdRole.adult})
        ..switchError = failure(HouseholdFailureKind.notMember);
      final hub = Hub(service);
      await hub.pump(tester);
      await tester.tap(find.byKey(const Key('switch-personal')));
      await tester.pumpAndSettle();
      expect(
        find.text('This device is not a member of that household.'),
        findsOneWidget,
      );
      expect(hub.reloads, 0);
    });

    testWidgets('share this budget confirms, provisions and rebuilds', (
      tester,
    ) async {
      final service = FakeService();
      final hub = Hub(service);
      await hub.pump(tester);
      await tester.tap(find.text('Share this budget'));
      await tester.pumpAndSettle();
      expect(find.text('Share this budget?'), findsOneWidget);
      await confirm(tester, 'Share budget');
      expect(service.calls, contains('provision'));
      expect(hub.reloads, 1);
      expect(
        find.text('Your budget is now a household budget'),
        findsOneWidget,
      );
    });

    testWidgets('unknown create outcome offers Finish setup (no re-POST)', (
      tester,
    ) async {
      final service = FakeService()
        ..provisionError = failure(HouseholdFailureKind.setupOutcomeUnknown);
      final hub = Hub(service);
      await hub.pump(tester);
      await tester.tap(find.text('Share this budget'));
      await tester.pumpAndSettle();
      service.local = state(setupPending: true);
      await confirm(tester, 'Share budget');
      expect(
        find.textContaining('could not confirm the household was created'),
        findsOneWidget,
      );
      expect(hub.reloads, 0);
      expect(find.text('Share this budget'), findsNothing);
      await tester.tap(find.text('Finish setup'));
      await tester.pumpAndSettle();
      expect(service.calls.where((c) => c == 'provision'), hasLength(1));
      expect(service.calls, contains('resumeSetup'));
      expect(hub.reloads, 1);
    });

    testWidgets('waiting panel: never claims rejected; check and cancel', (
      tester,
    ) async {
      final service = FakeService()
        ..local = state(join: PendingJoin(hid, uuid(40)));
      final hub = Hub(service);
      await hub.pump(tester);
      expect(service.calls, contains('joinStatus'), reason: 'checked on open');
      expect(find.text('Waiting for approval'), findsOneWidget);
      expect(
        find.textContaining(RegExp('reject|declin', caseSensitive: false)),
        findsNothing,
      );
      final join = tester.widget<ListTile>(
        find.byKey(const Key('households-join')),
      );
      expect(join.enabled, isFalse);

      await tester.tap(find.text('Check again'));
      await tester.pumpAndSettle();
      expect(
        find.text('Still waiting for the owner to approve'),
        findsOneWidget,
      );

      await tester.tap(find.text('Cancel request'));
      await tester.pumpAndSettle();
      await confirm(tester, 'Stop waiting');
      expect(service.calls, contains('cancelJoin'));
      expect(find.text('Waiting for approval'), findsNothing);
      expect(hub.reloads, 0);
    });

    testWidgets('approved join rebuilds the budget and returns home', (
      tester,
    ) async {
      final service = FakeService()
        ..local = state(join: PendingJoin(hid, uuid(40)))
        ..joinResult = JoinStatus.approved;
      final hub = Hub(service);
      await hub.pump(tester);
      expect(hub.reloads, 1);
      expect(find.text('You joined the household'), findsOneWidget);
    });

    testWidgets(
      'approval landing after the hub closed still rebuilds the budget',
      (tester) async {
        final gate = Completer<JoinStatus>();
        final service = FakeService()
          ..local = state(join: PendingJoin(hid, uuid(40)))
          ..joinGate = gate;
        final hub = Hub(service);
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) => HouseholdsPage(
                        service: service,
                        onLedgerChanged: () async => hub.reloads++,
                        share: (text, _) async {},
                        membersBuilder: (_) => const SizedBox(),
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
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(service.calls, contains('joinStatus'));
        Navigator.of(tester.element(find.byType(HouseholdsPage))).pop();
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(seconds: 1));
        expect(find.byType(HouseholdsPage), findsNothing);
        gate.complete(JoinStatus.approved);
        await tester.pump();
        await tester.pump();
        expect(hub.reloads, 1);
      },
    );

    testWidgets('owner sees join requests and approves one', (tester) async {
      final service = FakeService()
        ..local = state(active: hid, households: {hid: HouseholdRole.owner})
        ..requests = [request(41, 'Synthetic invitee')];
      final hub = Hub(service);
      await hub.pump(tester);
      expect(find.text('Waiting to join'), findsOneWidget);
      expect(find.text('Synthetic invitee'), findsOneWidget);
      expect(find.text('Synthetic phone'), findsOneWidget);
      expect(
        find.bySemanticsLabel('Approve Synthetic invitee'),
        findsOneWidget,
      );
      await tester.tap(find.text('Approve'));
      await tester.pumpAndSettle();
      expect(service.calls, contains('approve:${uuid(41)}'));
      expect(find.text('Synthetic invitee can now join'), findsOneWidget);
      expect(find.text('No one is waiting to join.'), findsOneWidget);
      expect(find.text('Invite someone'), findsOneWidget);
    });

    testWidgets('owner declines; typed approval error is shown', (
      tester,
    ) async {
      final service = FakeService()
        ..local = state(active: hid, households: {hid: HouseholdRole.owner})
        ..requests = [request(41, 'First'), request(42, 'Second')]
        ..approveError = failure(HouseholdFailureKind.keysOutOfDate);
      await Hub(service).pump(tester);
      expect(find.textContaining('2 devices are waiting'), findsOneWidget);
      await tester.tap(find.text('Approve').first);
      await tester.pumpAndSettle();
      expect(find.textContaining('out-of-date household keys'), findsOneWidget);
      await tester.tap(find.text('Decline').first);
      await tester.pumpAndSettle();
      expect(service.calls, contains('reject:${uuid(41)}'));
      expect(find.text('Request declined'), findsOneWidget);
    });

    testWidgets('join request list error is typed and retryable', (
      tester,
    ) async {
      final service = FakeService()
        ..local = state(active: hid, households: {hid: HouseholdRole.owner})
        ..requestsError = failure(HouseholdFailureKind.unavailable);
      await Hub(service).pump(tester);
      expect(
        find.byKey(const Key('households-requests-error')),
        findsOneWidget,
      );
      service.requestsError = null;
      await tester.tap(find.widgetWithText(TextButton, 'Try again'));
      await tester.pumpAndSettle();
      expect(find.text('No one is waiting to join.'), findsOneWidget);
    });

    // AC-HH-02 / SB-HH-4: even with requests waiting on the server and an
    // unfinished rotation recorded, an adult is offered no owner action
    // (approve, decline, invite, finish securing). RN e112797 hides member
    // management from non-owners (BudgetHouseholdMembersCard.tsx:139,299,363)
    // and leaves invite/approve to the server's 403
    // (BudgetInviteCreateScreen.tsx:139-146); Flutter hides both.
    testWidgets('adult is offered no owner action', (tester) async {
      final service = FakeService()
        ..local = LocalHouseholdState(
          activeHouseholdId: hid,
          households: {hid: HouseholdRole.adult},
          setupPending: false,
          pendingJoin: null,
          hasPersonalBudget: true,
          rotationsPending: {hid},
        )
        ..requests = [request(41, 'Synthetic invitee')];
      await Hub(service).pump(tester);
      expect(find.text('Adult · Current'), findsOneWidget);
      expect(find.byKey(const Key('households-requests')), findsNothing);
      expect(find.text('Synthetic invitee'), findsNothing);
      expect(find.text('Approve'), findsNothing);
      expect(find.text('Decline'), findsNothing);
      expect(find.byKey(const Key('households-invite')), findsNothing);
      expect(find.byKey(const Key('households-finish-rotation')), findsNothing);
      // Member actions stay available.
      expect(find.byKey(const Key('households-leave')), findsOneWidget);
      expect(find.byKey(const Key('households-join')), findsOneWidget);
      expect(
        service.calls.where(
          (c) =>
              c.startsWith('requests') ||
              c.startsWith('approve') ||
              c.startsWith('reject') ||
              c.startsWith('createInvite'),
        ),
        isEmpty,
      );
    });

    testWidgets('adult member sees no invite or requests', (tester) async {
      final service = FakeService()
        ..local = state(active: hid, households: {hid: HouseholdRole.adult});
      await Hub(service).pump(tester);
      expect(find.text('Invite someone'), findsNothing);
      expect(find.text('Waiting to join'), findsNothing);
      expect(service.calls.where((c) => c.startsWith('requests')), isEmpty);
      await tester.tap(find.text('Members'));
      await tester.pumpAndSettle();
      expect(find.text('Members page'), findsOneWidget);
    });
  });

  group('invite page', () {
    testWidgets('creates a single-use code with expiry; share and cancel', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      final service = FakeService()
        ..local = state(active: hid, households: {hid: HouseholdRole.owner});
      final hub = Hub(service);
      await hub.pump(tester);
      await tester.tap(find.text('Invite someone'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('invite-ticket')), findsNothing);
      await tester.tap(find.byKey(const Key('invite-create')));
      await tester.pumpAndSettle();
      expect(service.calls, contains('createInvite:$hid'));
      expect(find.text('ABCD-2341'), findsOneWidget);
      expect(
        find.bySemanticsLabel('Invite code A B C D 2 3 4 1'),
        findsOneWidget,
      );
      expect(find.textContaining('Expires'), findsOneWidget);
      expect(find.textContaining('Works once'), findsOneWidget);

      await tester.tap(find.text('Share invite'));
      await tester.pumpAndSettle();
      expect(hub.shared.single, contains('ABCD-2341'));
      expect(hub.shared.single, contains('S3cretS3cretS3cretS3c1'));

      await tester.tap(find.text('Cancel invite'));
      await tester.pumpAndSettle();
      expect(service.calls, contains('revoke:${uuid(31)}'));
      expect(find.byKey(const Key('invite-revoked')), findsOneWidget);
      expect(find.text('ABCD-2341'), findsNothing);
      expect(find.text('Create a new invite'), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('typed invite error', (tester) async {
      final service = FakeService()
        ..inviteError = failure(HouseholdFailureKind.notOwner);
      await tester.pumpWidget(
        MaterialApp(
          home: InvitePage(service: service, householdId: hid),
        ),
      );
      await tester.tap(find.byKey(const Key('invite-create')));
      await tester.pumpAndSettle();
      expect(
        find.text('Only the household owner can do this.'),
        findsOneWidget,
      );
      expect(find.byKey(const Key('invite-ticket')), findsNothing);
    });
  });

  group('join page', () {
    Future<FakeService> openJoin(WidgetTester tester, Hub hub) async {
      await hub.pump(tester);
      await tester.tap(find.text('Join a household'));
      await tester.pumpAndSettle();
      return hub.service;
    }

    testWidgets('invalid entry is rejected locally without a request', (
      tester,
    ) async {
      final service = await openJoin(tester, Hub(FakeService()));
      await tester.enterText(find.byKey(const Key('join-code')), 'nope');
      await tester.tap(find.byKey(const Key('join-submit')));
      await tester.pumpAndSettle();
      expect(find.textContaining('8-character code'), findsWidgets);
      expect(service.calls.where((c) => c.startsWith('accept')), isEmpty);
    });

    testWidgets('confirm then accept; hub shows the waiting panel', (
      tester,
    ) async {
      final service = await openJoin(tester, Hub(FakeService()));
      await tester.enterText(find.byKey(const Key('join-code')), 'abcd-2345');
      await tester.tap(find.byKey(const Key('join-submit')));
      await tester.pumpAndSettle();
      expect(find.text('Join this household?'), findsOneWidget);
      expect(
        find.textContaining('Nothing already here is removed'),
        findsOneWidget,
      );
      service.local = state(join: PendingJoin(hid, uuid(40)));
      await confirm(tester, 'Join');
      expect(service.calls, contains('accept:ABCD2345:'));
      expect(find.text('Waiting for approval'), findsOneWidget);
    });

    testWidgets('cancelling the confirm sends nothing', (tester) async {
      final service = await openJoin(tester, Hub(FakeService()));
      await tester.enterText(find.byKey(const Key('join-code')), 'ABCD2345');
      await tester.tap(find.byKey(const Key('join-submit')));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();
      expect(service.calls.where((c) => c.startsWith('accept')), isEmpty);
      expect(find.byType(JoinHouseholdPage), findsOneWidget);
    });

    testWidgets('typed expired invite error stays on the page', (tester) async {
      final service = FakeService()
        ..acceptError = failure(HouseholdFailureKind.inviteExpired);
      await openJoin(tester, Hub(service));
      await tester.enterText(find.byKey(const Key('join-code')), 'ABCD2345');
      await tester.tap(find.byKey(const Key('join-submit')));
      await tester.pumpAndSettle();
      await confirm(tester, 'Join');
      expect(find.textContaining('expired or was cancelled'), findsOneWidget);
      expect(find.byType(JoinHouseholdPage), findsOneWidget);
    });

    testWidgets('lost accept response is surfaced and never retried', (
      tester,
    ) async {
      final service = FakeService()
        ..acceptError = failure(HouseholdFailureKind.unavailable);
      await openJoin(tester, Hub(service));
      final secret = 'A' * 22;
      await tester.enterText(find.byKey(const Key('join-code')), secret);
      await tester.tap(find.byKey(const Key('join-submit')));
      await tester.pumpAndSettle();
      await confirm(tester, 'Join');
      await tester.pump(const Duration(seconds: 30));
      expect(
        find.textContaining('could not confirm the invite was accepted'),
        findsOneWidget,
      );
      expect(service.calls.where((c) => c.startsWith('accept')), [
        'accept::$secret',
      ]);
    });
  });

  testWidgets('tap targets meet guidelines on the hub', (tester) async {
    final handle = tester.ensureSemantics();
    final service = FakeService()
      ..local = state(active: hid, households: {hid: HouseholdRole.owner});
    await Hub(service).pump(tester);
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    handle.dispose();
  });
}
