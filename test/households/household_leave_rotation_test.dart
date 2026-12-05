// SB-HH-1 leave, SB-HH-5 member removal + key epoch rotation, AC-HH-03
// (removed device cannot decrypt the next epoch), and RN e112797
// membershipWatch loss detection. AES-GCM, HKDF, envelope wrapping, op
// sealing and the encrypted vault are real; P-256 agreement and signatures are
// the deterministic seams documented in household_service_test.dart.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/households/household_service.dart';
import 'package:symply_budget_flutter/sync/crypto.dart';
import 'package:symply_budget_flutter/sync/durable_outbox.dart';
import 'package:symply_budget_flutter/sync/relay_api.dart';

import '../sync_engine/relay_engine_test.dart'
    show Harness, id, operation, sign, verify;
import 'household_service_test.dart';

Future<void> join(Client owner, Client peer, String hid) async {
  await peer.service.acceptInvite(
    code: (await owner.service.createInvite(hid)).code,
  );
  final request = (await owner.service.listJoinRequests(hid))
      .firstWhere((r) => r.device.id == peer.device);
  await owner.service.approveJoinRequest(hid, request.id);
  expect(await peer.service.joinStatus(), JoinStatus.approved);
}

void fault(
  Server server,
  String op,
  RelayFailureKind kind, {
  bool applied = false,
}) => server.faults[op] = (kind: kind, applied: applied);

int count(Server server, String prefix) =>
    server.log.where((e) => e.startsWith(prefix)).length;

Future<Map<String, dynamic>> bindings(Client c) async =>
    (await c.root())[HouseholdService.namespace] as Map<String, dynamic>;

/// Seeds the other per-household journals so erasure can be observed.
Future<void> seedJournals(Client c, String hid) => c.vault.updateDevice(
  (root) => {
    ...root,
    'relayInbox': {
      ...?(root['relayInbox'] as Map<String, dynamic>?),
      hid: {'v': 1},
    },
    'relaySignerCache': {
      ...?(root['relaySignerCache'] as Map<String, dynamic>?),
      hid: {'v': 1, 'devices': <String, dynamic>{}},
    },
  },
);

Future<void> expectErased(Client c, String hid) async {
  final root = await c.root();
  expect((root['relayOutbox'] as Map?)?.containsKey(hid) ?? false, isFalse);
  expect((root['relayInbox'] as Map?)?.containsKey(hid) ?? false, isFalse);
  expect(
    (root['relaySignerCache'] as Map?)?.containsKey(hid) ?? false,
    isFalse,
  );
  final b = await bindings(c);
  expect((b['households'] as Map).containsKey(hid), isFalse);
  expect((b['parked'] as Map).containsKey(hid), isFalse);
  await expectLater(
    c.outbox(hid).keyring(),
    throwsA(
      isA<OutboxFailure>().having(
        (e) => e.code,
        'code',
        'outbox.not_initialized',
      ),
    ),
  );
}

/// Every remaining active device holds an epoch-[epoch] envelope; no removed
/// device does.
void expectEnvelopes(
  Server server,
  String hid,
  int epoch,
  Set<String> devices,
) {
  expect({
    for (final e in server.envelopes[hid]!)
      if (e.upload.keyEpoch == epoch) e.upload.recipientDeviceId,
  }, devices);
}

void main() {
  late Server server;
  setUp(() => server = Server());

  group('leave (SB-HH-1)', () {
    test('adult leave ends membership first, then erases only that '
        'household and restores the parked personal budget', () async {
      final owner = await Client.create(server, 0);
      final peer = await Client.create(server, 1, ops: 2);
      final personal = await peer.ledger();
      final hid = (await owner.service.provision()).id;
      await join(owner, peer, hid);
      await seedJournals(peer, hid);
      expect(await peer.ledger(), isNot(personal));

      await peer.service.leave(hid);

      expect(server.log, contains('removeMember:${peer.user}'));
      expect(server.households[hid]!.members.containsKey(peer.user), isFalse);
      final state = await peer.service.localState();
      expect(state.activeHouseholdId, isNull);
      expect(state.households, isEmpty);
      expect(state.losses, isEmpty, reason: 'the leaver already knows');
      expect(await peer.ledger(), personal);
      await expectErased(peer, hid);
      // The owner's copy and keys are untouched.
      expect((await owner.outbox(hid).keyring()).keys, [1]);
    });

    test('an unconfirmed leave deletes nothing; a retry that finds the '
        'membership already gone finishes the local half', () async {
      final owner = await Client.create(server, 0);
      final peer = await Client.create(server, 1);
      final hid = (await owner.service.provision()).id;
      await join(owner, peer, hid);
      final ledger = await peer.ledger();
      final ring = await rawRing(peer.outbox(hid));

      fault(server, 'removeMember', RelayFailureKind.unavailable);
      await expectLater(
        peer.service.leave(hid),
        fails(HouseholdFailureKind.unavailable),
      );
      expect(server.households[hid]!.members.containsKey(peer.user), isTrue);
      expect(await peer.ledger(), ledger);
      expect(await rawRing(peer.outbox(hid)), ring);

      // Applied on the server, response lost.
      fault(
        server,
        'removeMember',
        RelayFailureKind.unavailable,
        applied: true,
      );
      await expectLater(
        peer.service.leave(hid),
        fails(HouseholdFailureKind.unavailable),
      );
      expect(server.households[hid]!.members.containsKey(peer.user), isFalse);
      expect((await peer.service.localState()).activeHouseholdId, hid);
      expect(await peer.ledger(), ledger);

      await peer.reopen();
      await peer.service.leave(hid); // 404: already not a member.
      expect((await peer.service.localState()).households, isEmpty);
      await expectErased(peer, hid);
    });

    test(
      'the only owner cannot leave others behind; nothing is deleted',
      () async {
        final owner = await Client.create(server, 0);
        final peer = await Client.create(server, 1);
        final hid = (await owner.service.provision()).id;
        await join(owner, peer, hid);
        final ledger = await owner.ledger();
        await expectLater(
          owner.service.leave(hid),
          fails(HouseholdFailureKind.lastOwner),
        );
        expect(await owner.ledger(), ledger);
        expect((await owner.service.localState()).activeHouseholdId, hid);
        expect((await owner.outbox(hid).keyring()).keys, [1]);
      },
    );

    test(
      'leaving the only budget lands on a fresh empty personal budget',
      () async {
        final owner = await Client.create(server, 0, ops: 2);
        final hid = (await owner.service.provision()).id;
        expect((await owner.service.localState()).hasPersonalBudget, isFalse);
        await owner.service.leave(hid);
        final state = await owner.service.localState();
        expect(state.activeHouseholdId, isNull);
        expect(state.hasPersonalBudget, isTrue);
        expect(await owner.ledger(), jsonEncode(BudgetState.fold([]).toJson()));
        await expectErased(owner, hid);
      },
    );

    test(
      'leaving an unknown household is refused before any request',
      () async {
        final peer = await Client.create(server, 1);
        await expectLater(
          peer.service.leave(id(999)),
          fails(HouseholdFailureKind.notMember),
        );
        expect(server.log, isEmpty);
      },
    );
  });

  group('owner removal and key rotation (SB-HH-5, AC-HH-03)', () {
    test('removal rotates to an epoch every remaining device opens and the '
        'removed device cannot', () async {
      final owner = await Client.create(server, 0);
      final peer = await Client.create(server, 1);
      final third = await Client.create(server, 2);
      final hid = (await owner.service.provision()).id;
      await join(owner, peer, hid);
      await join(owner, third, hid);
      final before = await rawRing(owner.outbox(hid));
      final peerRing = await peer.outbox(hid).keyring();
      server.log.clear();

      await owner.service.removeMember(hid, peer.user);

      expect(server.log, [
        'removeMember:${peer.user}',
        'upload:2',
        'advance:2',
      ]);
      expect(server.households[hid]!.epoch, 2);
      expectEnvelopes(server, hid, 2, {owner.device, third.device});
      final ring = await rawRing(owner.outbox(hid));
      expect(ring.keys.toList()..sort(), [1, 2]);
      expect(ring[1], before[1], reason: 'history key retained');
      expect(ring[2], isNot(ring[1]));
      expect((await owner.service.localState()).rotationsPending, isEmpty);

      // The remaining member installs the new epoch from its envelope.
      expect(await third.service.refreshKeys(hid), isTrue);
      expect(await rawRing(third.outbox(hid)), ring);
      expect(await third.service.refreshKeys(hid), isFalse);

      // The removed device gets no delivery and cannot refresh.
      await expectLater(
        peer.relay.envelopes(hid),
        throwsA(isA<RelayFailure>()),
      );
      await expectLater(
        peer.service.refreshKeys(hid),
        fails(HouseholdFailureKind.notMember),
      );
      // Even holding a captured epoch-2 envelope, its agreement key cannot
      // unwrap it (real HKDF + AES-GCM).
      final captured = server.envelopes[hid]!.firstWhere(
        (e) =>
            e.upload.keyEpoch == 2 &&
            e.upload.recipientDeviceId == third.device,
      );
      await expectLater(
        unwrapHdk(
          envelope: KeyEnvelopeUpload(
            keyEpoch: 2,
            recipientDeviceId: peer.device,
            payload: captured.upload.payload,
          ),
          householdId: hid,
          recipientAgreementKeyHandle: peer.device,
          senderAgreementPublicKey: owner.spki,
          agree: agreeFor(server, peer.device),
        ),
        throwsA(isA<CryptoError>()),
      );
      // And captured epoch-2 ciphertext does not open with its old keyring,
      // nor with its epoch-1 key relabelled as epoch 2.
      final op = operation(device: 1, member: 2, n: 50);
      final sealed = await sealOp(
        op: op,
        householdId: hid,
        hdk: (await owner.outbox(hid).keyring())[2]!,
        signingKeyHandle: owner.device,
        sign: sign,
      );
      expect(sealed.keyEpoch, 2);
      for (final keyring in [
        peerRing,
        {2: await importHdkRaw(await exportHdkRaw(peerRing[1]!), 2)},
      ]) {
        await expectLater(
          openSealedOp(
            sealed: sealed,
            householdId: hid,
            keyring: keyring,
            authorSigningPublicKey: owner.spki,
            authorDeviceId: owner.device,
            verify: verify,
          ),
          throwsA(isA<CryptoError>()),
        );
      }
      final opened = await openSealedOp(
        sealed: sealed,
        householdId: hid,
        keyring: await third.outbox(hid).keyring(),
        authorSigningPublicKey: owner.spki,
        authorDeviceId: owner.device,
        verify: verify,
      );
      expect(opened.opId, op.opId);
    });

    test('only an owner removes, never itself, and a refusal leaves no '
        'rotation behind', () async {
      final owner = await Client.create(server, 0);
      final peer = await Client.create(server, 1);
      final hid = (await owner.service.provision()).id;
      await join(owner, peer, hid);
      server.log.clear();
      await expectLater(
        peer.service.removeMember(hid, owner.user),
        fails(HouseholdFailureKind.notOwner),
      );
      await expectLater(
        owner.service.removeMember(hid, owner.user),
        fails(HouseholdFailureKind.invalidInput),
      );
      expect(server.log, isEmpty);
      fault(server, 'removeMember', RelayFailureKind.forbidden);
      await expectLater(
        owner.service.removeMember(hid, peer.user),
        fails(HouseholdFailureKind.notOwner),
      );
      expect((await owner.service.localState()).rotationsPending, isEmpty);
      expect(count(server, 'advance'), 0);
      expect(server.households[hid]!.epoch, 1);
    });

    // Each scenario interrupts one step, reopens the vault (a crash), and
    // resumes. The rotation must finish exactly once, with the staged key,
    // and the new epoch must never be active before the server confirms it.
    final scenarios =
        <
          String,
          ({
            void Function(Server) inject,
            bool loseReconcileRead,
            int removals,
            int advances,
            int serverEpochBeforeResume,
          })
        >{
          'DELETE applied, response lost': (
            inject: (s) => fault(
              s,
              'removeMember',
              RelayFailureKind.unavailable,
              applied: true,
            ),
            loseReconcileRead: false,
            removals: 1,
            advances: 1,
            serverEpochBeforeResume: 1,
          ),
          'DELETE not applied': (
            inject: (s) =>
                fault(s, 'removeMember', RelayFailureKind.unavailable),
            loseReconcileRead: false,
            removals: 2,
            advances: 1,
            serverEpochBeforeResume: 1,
          ),
          'envelope upload fails': (
            inject: (s) => fault(s, 'upload', RelayFailureKind.unavailable),
            loseReconcileRead: false,
            removals: 1,
            advances: 1,
            serverEpochBeforeResume: 1,
          ),
          'advance not applied': (
            inject: (s) => fault(s, 'advance', RelayFailureKind.unavailable),
            loseReconcileRead: false,
            removals: 1,
            advances: 2,
            serverEpochBeforeResume: 1,
          ),
          'advance applied, outcome unknown': (
            inject: (s) => fault(
              s,
              'advance',
              RelayFailureKind.unavailable,
              applied: true,
            ),
            loseReconcileRead: true,
            removals: 1,
            advances: 1,
            serverEpochBeforeResume: 2,
          ),
        };
    for (final entry in scenarios.entries) {
      test('resumes after a crash: ${entry.key}', () async {
        final owner = await Client.create(server, 0);
        final peer = await Client.create(server, 1);
        final third = await Client.create(server, 2);
        final hid = (await owner.service.provision()).id;
        await join(owner, peer, hid);
        await join(owner, third, hid);
        final history = await rawRing(owner.outbox(hid));
        server.log.clear();
        final s = entry.value;
        s.inject(server);
        if (s.loseReconcileRead) {
          // The epoch-selection read succeeds; the read that reconciles the
          // lost advance fails too, so the outcome stays unknown.
          var reads = 0;
          owner.service = HouseholdService(
            vault: owner.vault,
            relay: _Intercept(owner.relay, () {
              if (++reads == 2) {
                throw const RelayFailure(RelayFailureKind.unavailable);
              }
            }),
            deviceId: owner.device,
            memberId: owner.user,
            agree: agreeFor(server, owner.device),
          );
        }
        await expectLater(
          owner.service.removeMember(hid, peer.user),
          fails(HouseholdFailureKind.rotationPending),
        );
        expect(server.households[hid]!.epoch, s.serverEpochBeforeResume);
        expect(
          currentHdk(await owner.outbox(hid).keyring())!.epoch,
          1,
          reason: 'never active before the server confirms the epoch',
        );
        final staged = await owner.outbox(hid).stagedKeys();

        await owner.reopen();
        expect((await owner.service.localState()).rotationsPending, {hid});
        await expectLater(
          owner.service.removeMember(hid, third.user),
          fails(HouseholdFailureKind.rotationPending),
          reason: 'one rotation at a time',
        );
        await owner.service.resumeRotation(hid);

        expect(count(server, 'removeMember'), s.removals);
        expect(count(server, 'advance'), s.advances);
        expect(server.households[hid]!.epoch, 2);
        final ring = await rawRing(owner.outbox(hid));
        expect(ring.keys.toList()..sort(), [1, 2]);
        expect(ring[1], history[1]);
        if (staged.containsKey(2)) {
          expect(
            ring[2],
            toBase64Url(await exportHdkRaw(staged[2]!)),
            reason: 'a staged key is never replaced',
          );
        }
        expectEnvelopes(server, hid, 2, {owner.device, third.device});
        expect((await owner.service.localState()).rotationsPending, isEmpty);
        expect(await third.service.refreshKeys(hid), isTrue);
        expect(await rawRing(third.outbox(hid)), ring);
        // Resuming again is a no-op.
        await owner.service.resumeRotation(hid);
        expect(count(server, 'advance'), s.advances);
      });
    }

    test('a crash after activation only clears the leftover record', () async {
      final owner = await Client.create(server, 0);
      final peer = await Client.create(server, 1);
      final hid = (await owner.service.provision()).id;
      await join(owner, peer, hid);
      // A lost advance response reconciled in the same call by re-reading.
      fault(server, 'advance', RelayFailureKind.unavailable, applied: true);
      await owner.service.removeMember(hid, peer.user);
      expect(count(server, 'advance'), 1);
      expect(server.households[hid]!.epoch, 2);
      // Simulate the record surviving an activation (crash before clearing).
      await owner.vault.updateDevice((root) {
        final b = root[HouseholdService.namespace] as Map<String, dynamic>;
        b['rotations'] = {
          hid: {'state': 'rotating', 'removed': peer.user, 'epoch': 2},
        };
        return root;
      });
      server.log.clear();
      await owner.reopen();
      await owner.service.resumeRotation(hid);
      expect(server.log.where((e) => !e.startsWith('upload')), isEmpty);
      expect((await owner.service.localState()).rotationsPending, isEmpty);
    });

    test(
      'a device approved mid-rotation is covered before the advance',
      () async {
        final owner = await Client.create(server, 0);
        final peer = await Client.create(server, 1);
        final third = await Client.create(server, 2);
        final hid = (await owner.service.provision()).id;
        await join(owner, peer, hid);
        fault(server, 'upload', RelayFailureKind.unavailable);
        await expectLater(
          owner.service.removeMember(hid, peer.user),
          fails(HouseholdFailureKind.rotationPending),
        );
        await join(owner, third, hid); // approved at epoch 1
        await owner.service.resumeRotation(hid);
        expectEnvelopes(server, hid, 2, {owner.device, third.device});
        expect(await third.service.refreshKeys(hid), isTrue);
        expect(
          await rawRing(third.outbox(hid)),
          await rawRing(owner.outbox(hid)),
        );
      },
    );
  });

  group('reseal of old-epoch pending operations', () {
    test('re-encrypts once under the new epoch with the same opId', () async {
      final owner = await Client.create(server, 0);
      final peer = await Client.create(server, 1);
      final hid = (await owner.service.provision()).id;
      final op = operation(device: 1, member: 2, n: 50);
      var outbox = owner.outbox(hid);
      final old = (await outbox.enqueue(op, sign: sign))!;
      expect(old.keyEpoch, 1);
      await join(owner, peer, hid);
      await owner.service.removeMember(hid, peer.user);

      await expectLater(
        outbox.enqueue(op, sign: sign),
        throwsA(
          isA<OutboxFailure>().having(
            (e) => e.code,
            'code',
            'outbox.reseal_required',
          ),
        ),
      );
      // The vault fails closed on any refused transaction; reopen it.
      await owner.reopen();
      outbox = owner.outbox(hid);
      expect(await outbox.staleOpIds(), {op.opId});
      final used = await outbox.usage();
      var signatures = 0;
      Future<List<int>> counting(String h, List<int> m) {
        signatures++;
        return sign(h, m);
      }

      final resealed = (await outbox.reseal(op, sign: counting))!;
      expect(resealed.opId, op.opId);
      expect(resealed.keyEpoch, 2);
      expect(resealed.payload, isNot(old.payload));
      expect(await outbox.usage(), used + 1);
      final again = (await outbox.reseal(op, sign: counting))!;
      expect(again.payload, resealed.payload);
      expect(await outbox.enqueue(op, sign: counting), isNotNull);
      expect(signatures, 1, reason: 'exactly once');
      expect(await outbox.usage(), used + 1);
      expect(await outbox.staleOpIds(), isEmpty);
      expect((await outbox.pending()).single.payload, resealed.payload);
      final opened = await openSealedOp(
        sealed: resealed,
        householdId: hid,
        keyring: await outbox.keyring(),
        authorSigningPublicKey: owner.spki,
        authorDeviceId: owner.device,
        verify: verify,
      );
      expect(jsonEncode(opened.toJson()), jsonEncode(op.toJson()));
      // A different operation under the same id is refused.
      await expectLater(
        outbox.reseal(
          operation(device: 1, member: 2, n: 50, partial: true),
          sign: sign,
        ),
        throwsA(
          isA<OutboxFailure>().having(
            (e) => e.code,
            'code',
            'outbox.op_conflict',
          ),
        ),
      );
    });

    test('the relay engine reseals during recover and pushes the new '
        'epoch under the original opId', () async {
      final h = await Harness.create();
      final op = operation(device: 1, member: 2, n: 60);
      await h.vault.updateDevice(
        (root) => {
          ...root,
          'ledger': BudgetState.fold([op]).toJson(),
        },
      );
      expect(await h.engine.recover(), 1);
      expect((await h.outbox.pending()).single.keyEpoch, 1);
      await h.outbox.stageKey(await generateHdk(2));
      await h.outbox.activateKey(2);
      expect(await h.engine.recover(), 0);
      final first = (await h.outbox.pending()).single;
      expect((first.opId, first.keyEpoch), (op.opId, 2));
      await h.engine.recover();
      expect((await h.outbox.pending()).single.payload, first.payload);
      final pushed = <SealedOpUpload>[];
      h.relay.send = (ops) async {
        pushed.addAll(ops);
        return {for (final o in ops) o.opId: 7};
      };
      await h.engine.synchronize();
      expect(pushed.single.opId, op.opId);
      expect(pushed.single.keyEpoch, 2);
      expect(await h.outbox.pending(), isEmpty);
    });
  });

  group('membership loss (RN membershipWatch)', () {
    test('only a successful listing ends a membership; the copy is erased '
        'and a persisted notice explains it', () async {
      final owner = await Client.create(server, 0);
      final peer = await Client.create(server, 1, ops: 2);
      final personal = await peer.ledger();
      final hid = (await owner.service.provision()).id;
      await join(owner, peer, hid);
      await seedJournals(peer, hid);
      // Still a member: nothing happens.
      expect(await peer.service.reconcileMemberships(), isEmpty);

      await owner.service.removeMember(hid, peer.user);
      fault(server, 'households', RelayFailureKind.unavailable);
      var erasing = 0;
      await expectLater(
        peer.service.reconcileMemberships(beforeErase: () async => erasing++),
        fails(HouseholdFailureKind.unavailable),
      );
      expect(erasing, 0);
      expect((await peer.service.localState()).activeHouseholdId, hid);

      expect(
        await peer.service.reconcileMemberships(
          beforeErase: () async => erasing++,
        ),
        [hid],
      );
      expect(erasing, 1);
      expect(await peer.ledger(), personal);
      await expectErased(peer, hid);
      await peer.reopen();
      final state = await peer.service.localState();
      expect(state.activeHouseholdId, isNull);
      expect(state.losses.single.householdId, hid);

      // Notices expire after 30 days and can be dismissed.
      final later = HouseholdService(
        vault: peer.vault,
        relay: peer.relay,
        deviceId: peer.device,
        memberId: peer.user,
        agree: agreeFor(server, peer.device),
        clock: () => DateTime.now().toUtc().add(const Duration(days: 31)),
      );
      expect((await later.localState()).losses, isEmpty);
      await peer.service.dismissLoss(hid);
      expect((await peer.service.localState()).losses, isEmpty);
    });
  });
}

/// Wraps a relay to run [onHousehold] before each household() read.
class _Intercept extends FakeRelay {
  _Intercept(FakeRelay inner, this.onHousehold)
    : super(inner.server, inner.user, inner.device);
  final void Function() onHousehold;
  @override
  Future<RelayHousehold> household(String hid) {
    onHousehold();
    return super.household(hid);
  }
}
