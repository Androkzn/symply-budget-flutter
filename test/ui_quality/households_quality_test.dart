// AC-UI-01 critical flow: households (share, invite, join, approve).
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:symply_budget_flutter/households/household_service.dart';
import 'package:symply_budget_flutter/households/households_page.dart';
import 'package:symply_budget_flutter/households/invite_page.dart';
import 'package:symply_budget_flutter/households/join_page.dart';

import '../households/household_pages_test.dart'
    show FakeService, failure, hid, request, state, uuid;
import 'quality_harness.dart';

Future<FakeService> _page(
  WidgetTester tester,
  void Function(FakeService service) setUp,
) async {
  final service = FakeService();
  setUp(service);
  await tester.pumpWidget(
    qualityApp(
      HouseholdsPage(
        service: service,
        onLedgerChanged: () async {},
        share: (_, _) async {},
        membersBuilder: (_) => const Scaffold(body: Text('Members page')),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return service;
}

void _owner(FakeService s) => s
  ..local = state(active: hid, households: {hid: HouseholdRole.owner})
  ..requests = [request(41, 'Synthetic invitee')];

void main() {
  testWidgets('personal budget, not shared yet: phone/tablet, light/dark', (
    tester,
  ) async {
    await auditScreen(tester, 'households-personal', (t) => _page(t, (_) {}));
  });

  testWidgets('owner with a join request: phone/tablet, light/dark', (
    tester,
  ) async {
    await auditScreen(tester, 'households-approve', (t) => _page(t, _owner));
  });

  testWidgets('waiting for approval: phone/tablet, light/dark', (tester) async {
    await auditScreen(
      tester,
      'households-waiting',
      (t) => _page(t, (s) => s.local = state(join: PendingJoin(hid, uuid(40)))),
    );
  });

  testWidgets('offline: households explain the failure and offer a retry', (
    tester,
  ) async {
    await auditScreen(tester, 'households-offline', (t) async {
      await _page(
        t,
        (s) => s.localError = failure(HouseholdFailureKind.unavailable),
      );
      expect(find.text('Try again'), findsOneWidget);
      await expectMessage(t, 'could not be reached');
    });
  });

  testWidgets('offline join requests: a message, not an empty list', (
    tester,
  ) async {
    await auditScreen(tester, 'households-requests-offline', (t) async {
      await _page(t, (s) {
        _owner(s);
        s.requestsError = failure(HouseholdFailureKind.unavailable);
      });
      expect(find.text('Try again'), findsOneWidget);
      await expectMessage(t, 'could not be reached');
    });
  });

  testWidgets('invite: phone/tablet, light/dark', (tester) async {
    await auditScreen(tester, 'invite', (t) async {
      await t.pumpWidget(
        qualityApp(
          InvitePage(
            service: FakeService(),
            householdId: hid,
            share: (_, _) async {},
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('invite-create')));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('invite-ticket')), findsOneWidget);
    });
  });

  testWidgets('invite offline: the failure is shown', (tester) async {
    await auditScreen(tester, 'invite-offline', (t) async {
      await t.pumpWidget(
        qualityApp(
          InvitePage(
            service: FakeService()
              ..inviteError = failure(HouseholdFailureKind.unavailable),
            householdId: hid,
            share: (_, _) async {},
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('invite-create')));
      await t.pumpAndSettle();
      expect(find.text('Invite code'), findsNothing);
      await expectMessage(t, 'could not be reached');
    });
  });

  testWidgets('join: phone/tablet, light/dark', (tester) async {
    await auditScreen(tester, 'join', (t) async {
      await t.pumpWidget(qualityApp(JoinHouseholdPage(service: FakeService())));
      await t.pumpAndSettle();
    });
  });

  testWidgets('keyboard: Tab reaches Approve and Enter approves', (
    tester,
  ) async {
    applySurface(tester, phoneLight);
    final service = await _page(tester, _owner);
    await expectKeyboardActivation(
      tester,
      find.widgetWithText(FilledButton, 'Approve'),
      key: LogicalKeyboardKey.enter,
      activated: () => service.calls.any((c) => c.startsWith('approve:')),
    );
  });

  testWidgets('keyboard: Space on Join a household opens the join form', (
    tester,
  ) async {
    applySurface(tester, tabletDark);
    await _page(tester, (_) {});
    await expectKeyboardActivation(
      tester,
      find.ancestor(
        of: find.text('Join a household'),
        matching: find.byType(ListTile),
      ),
      key: LogicalKeyboardKey.space,
      activated: () => find.byType(JoinHouseholdPage).evaluate().isNotEmpty,
    );
  });
}
