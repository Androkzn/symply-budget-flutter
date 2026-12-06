// SB-HH-5 device revocation: "Member/device revocation stops future delivery
// and rotates the household key epoch". revokeDevice is self-scoped and does
// not rotate (openapi :139-142); only an OWNER advances the epoch (:187-189).
// The owner device notices the device gone from listMembers (:217) on its
// next round and rotates once, wrapping only the remaining active devices.
// Same seams as household_service_test.dart: AES-GCM, HKDF, envelope wrapping
// and the encrypted vault are real; P-256 agreement is the commutative seam.
import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/households/household_service.dart';
import 'package:symply_budget_flutter/sync/crypto.dart';
import 'package:symply_budget_flutter/sync/durable_outbox.dart';
import 'package:symply_budget_flutter/sync/relay_api.dart';
import 'package:symply_budget_flutter/vault/encrypted_vault.dart';

import '../sync_engine/relay_engine_test.dart' show id;
import '../vault/encrypted_vault_test.dart' show Fixture;
import 'household_service_test.dart';

/// A device of [user]; several may share one user (an owner's second phone).
class Dev {
  Dev(this.server, this.user, this.device, this.spki);
  final Server server;
  final String user, device, spki;
  final io = Fixture();
  late EncryptedVault vault;
  late FakeRelay relay;
  late HouseholdService service;

  static Future<Dev> create(
    Server server,
    int user,
    int device,
    int spki,
  ) async {
    final d = Dev(server, id(user), id(device), spkis[spki]);
    server.devices[d.device] = (user: d.user, spki: d.spki);
    d.relay = FakeRelay(server, d.user, d.device);
    d.vault = await d.io.open(userId: d.user);
    await d.vault.createDevice({
      'version': 1,
      'deviceId': d.device,
      'memberId': d.user,
      'ledger': BudgetState.fold([]).toJson(),
    });
    d.service = HouseholdService(
      vault: d.vault,
      relay: d.relay,
      deviceId: d.device,
      memberId: d.user,
      agree: agreeFor(server, d.device),
    );
    addTearDown(() => d.vault.lock());
    return d;
  }

  DurableOutbox outbox(String hid) => DurableOutbox(
    vault: vault,
    householdId: hid,
    deviceId: device,
    memberId: user,
  );

  Future<bool> round(String hid) => service.rotateAfterDeviceRevocation(hid);
}

/// Invite + approval (a new member, or a member's further device).
Future<void> join(Dev owner, Dev peer, String hid) async {
  await peer.service.acceptInvite(
    code: (await owner.service.createInvite(hid)).code,
  );
  final request = (await owner.service.listJoinRequests(hid))
      .firstWhere((r) => r.device.id == peer.device);
  await owner.service.approveJoinRequest(hid, request.id);
  expect(await peer.service.joinStatus(), JoinStatus.approved);
}

/// The owner's second device: the first one delivers the current key to it
/// ("Any active member device may upload envelopes for its own other
/// devices", openapi :390), and it binds from that delivery.
Future<void> ownDevice(Dev first, Dev second, String hid) async {
  final key = currentHdk(await first.outbox(hid).keyring())!;
  await first.relay.uploadEnvelopes(hid, [
    await wrapHdkForDevice(
      hdk: key,
      householdId: hid,
      recipientDeviceId: second.device,
      senderAgreementKeyHandle: first.device,
      recipientAgreementPublicKey: second.spki,
      agree: agreeFor(first.server, first.device),
    ),
  ]);
  await second.vault.updateDevice(
    (root) => {
      ...root,
      HouseholdService.namespace: {
        'v': 1,
        'active': null,
        'households': <String, dynamic>{},
        'parked': <String, dynamic>{},
        'setup': null,
        'join': {'householdId': hid, 'requestId': id(999)},
      },
    },
  );
  expect(await second.service.joinStatus(), JoinStatus.approved);
  expect(
    (await second.service.localState()).households[hid],
    HouseholdRole.owner,
  );
}

/// Revocation as the server applies it: the device leaves listMembers.
void revoke(Server server, Dev device) => server.devices.remove(device.device);

Set<String> recipients(Server server, String hid, int epoch) => {
  for (final e in server.envelopes[hid] ?? <RelayEnvelope>[])
    if (e.upload.keyEpoch == epoch) e.upload.recipientDeviceId,
};

List<String> advances(Server server) =>
    server.log.where((l) => l.startsWith('advance:')).toList();

void main() {
  late Server server;
  setUp(() => server = Server());

  group('device revocation rotates the key epoch (SB-HH-5)', () {
    test('rotates once, wrapping only the remaining active devices', () async {
      final o1 = await Dev.create(server, 2, 1, 0);
      final m1 = await Dev.create(server, 12, 11, 1);
      final m2 = await Dev.create(server, 12, 13, 2);
      final hid = (await o1.service.provision()).id;
      await join(o1, m1, hid);
      await join(o1, m2, hid);
      expect(await o1.round(hid), isFalse, reason: 'baseline round');
      final before = await rawRing(o1.outbox(hid));
      server.log.clear();

      revoke(server, m2);
      expect(await o1.round(hid), isTrue);

      expect(server.households[hid]!.epoch, 2);
      expect(advances(server), ['advance:2']);
      expect(recipients(server, hid, 2), {o1.device, m1.device});
      final ring = await rawRing(o1.outbox(hid));
      expect(ring.keys.toList()..sort(), [1, 2]);
      expect(ring[1], before[1], reason: 'history key retained');
      expect(ring[2], isNot(ring[1]));
      expect((await o1.service.localState()).rotationsPending, isEmpty);

      // The remaining device installs epoch 2; the revoked one has no
      // envelope for it, so its next-epoch key never exists there.
      expect(await m1.service.refreshKeys(hid), isTrue);
      expect(await rawRing(m1.outbox(hid)), ring);

      // Idempotent: later rounds do not rotate again.
      expect(await o1.round(hid), isFalse);
      expect(await o1.round(hid), isFalse);
      expect(advances(server), ['advance:2']);
      expect(server.households[hid]!.epoch, 2);
    });

    test('nothing happens without a revocation', () async {
      final o1 = await Dev.create(server, 2, 1, 0);
      final m1 = await Dev.create(server, 12, 11, 1);
      final a1 = await Dev.create(server, 22, 21, 2);
      final hid = (await o1.service.provision()).id;
      await join(o1, m1, hid);
      server.log.clear();
      expect(await o1.round(hid), isFalse);
      // A device joining between rounds widens the baseline, no rotation.
      await join(o1, a1, hid);
      server.log.clear();
      expect(await o1.round(hid), isFalse);
      expect(await o1.round(hid), isFalse);
      expect(server.log, isEmpty, reason: 'no upload, no advance');
      expect(server.households[hid]!.epoch, 1);
      // A non-owner never rotates and makes no relay call for it.
      final calls = m1.relay.calls;
      expect(await m1.round(hid), isFalse);
      expect(m1.relay.calls, calls);
      // The widened baseline includes A1: revoking it rotates.
      revoke(server, a1);
      expect(await o1.round(hid), isTrue);
      expect(recipients(server, hid, 2), {o1.device, m1.device});
    });

    test('a crash mid-rotation resumes to the same single epoch', () async {
      final o1 = await Dev.create(server, 2, 1, 0);
      final m1 = await Dev.create(server, 12, 11, 1);
      final m2 = await Dev.create(server, 12, 13, 2);
      final hid = (await o1.service.provision()).id;
      await join(o1, m1, hid);
      await join(o1, m2, hid);
      await o1.round(hid);
      revoke(server, m2);
      server.faults['advance'] = (
        kind: RelayFailureKind.unavailable,
        applied: false,
      );
      await expectLater(
        o1.round(hid),
        fails(HouseholdFailureKind.rotationPending),
      );
      expect(server.households[hid]!.epoch, 1);
      expect((await o1.service.localState()).rotationsPending, {hid});
      // The next round: resume, then the check finds nothing more to do.
      await o1.service.resumeRotation(hid);
      expect(await o1.round(hid), isFalse);
      expect(server.households[hid]!.epoch, 2);
      expect(recipients(server, hid, 2), {o1.device, m1.device});
      expect(await m1.service.refreshKeys(hid), isTrue);
      expect(await rawRing(m1.outbox(hid)), await rawRing(o1.outbox(hid)));
    });

    test('two owner devices one after the other rotate once', () async {
      final o1 = await Dev.create(server, 2, 1, 0);
      final o2 = await Dev.create(server, 2, 3, 0);
      final m1 = await Dev.create(server, 12, 11, 1);
      final m2 = await Dev.create(server, 12, 13, 2);
      final hid = (await o1.service.provision()).id;
      await ownDevice(o1, o2, hid);
      await join(o1, m1, hid);
      await join(o1, m2, hid);
      expect(await o1.round(hid), isFalse);
      expect(await o2.round(hid), isFalse);
      server.log.clear();

      revoke(server, m2);
      expect(await o1.round(hid), isTrue);
      expect(await o2.round(hid), isFalse, reason: 'already rotated');
      expect(await o2.service.refreshKeys(hid), isTrue);
      expect(await o2.round(hid), isFalse);
      expect(await o1.round(hid), isFalse);

      expect(advances(server), ['advance:2']);
      expect(server.households[hid]!.epoch, 2);
      expect(recipients(server, hid, 2), {o1.device, o2.device, m1.device});
      expect(await m1.service.refreshKeys(hid), isTrue);
      final ring = await rawRing(o1.outbox(hid));
      expect(await rawRing(o2.outbox(hid)), ring);
      expect(await rawRing(m1.outbox(hid)), ring);
    });

    test(
      'two owner devices racing converge on one epoch and one key',
      () async {
        final o1 = await Dev.create(server, 2, 1, 0);
        final o2 = await Dev.create(server, 2, 3, 0);
        final m1 = await Dev.create(server, 12, 11, 1);
        final m2 = await Dev.create(server, 12, 13, 2);
        final hid = (await o1.service.provision()).id;
        await ownDevice(o1, o2, hid);
        await join(o1, m1, hid);
        await join(o1, m2, hid);
        await o1.round(hid);
        await o2.round(hid);
        server.log.clear();

        revoke(server, m2);
        final ran = await Future.wait([o1.round(hid), o2.round(hid)]);
        expect(ran, contains(true));
        // Settle: whichever lost the race finishes on its next round.
        for (final d in [o1, o2]) {
          if ((await d.service.localState()).rotationsPending.contains(hid)) {
            await d.service.resumeRotation(hid);
          }
          await d.service.refreshKeys(hid);
          expect(await d.round(hid), isFalse);
        }

        expect(server.households[hid]!.epoch, 2);
        expect(advances(server).toSet(), {'advance:2'});
        expect(recipients(server, hid, 2), {o1.device, o2.device, m1.device});
        expect(await m1.service.refreshKeys(hid), isTrue);
        final ring = await rawRing(o1.outbox(hid));
        expect(ring.keys.toList()..sort(), [1, 2]);
        expect(await rawRing(o2.outbox(hid)), ring);
        expect(await rawRing(m1.outbox(hid)), ring);
      },
    );

    test(
      'a staged key that lost the race is replaced by the delivered one',
      () async {
        final o1 = await Dev.create(server, 2, 1, 0);
        final o2 = await Dev.create(server, 2, 3, 0);
        final m1 = await Dev.create(server, 12, 11, 1);
        final m2 = await Dev.create(server, 12, 13, 2);
        final hid = (await o1.service.provision()).id;
        await ownDevice(o1, o2, hid);
        await join(o1, m1, hid);
        await join(o1, m2, hid);
        await o1.round(hid);
        await o2.round(hid);
        revoke(server, m2);

        // O2 stages its own epoch-2 key but its upload is lost; O1 then
        // completes the rotation with a different key.
        server.faults['upload'] = (
          kind: RelayFailureKind.unavailable,
          applied: false,
        );
        await expectLater(
          o2.round(hid),
          fails(HouseholdFailureKind.rotationPending),
        );
        final o2Staged = (await o2.outbox(hid).stagedKeys())[2]!;
        expect(await o1.round(hid), isTrue);
        final ring = await rawRing(o1.outbox(hid));
        expect(ring[2], isNot(toBase64Url(await exportHdkRaw(o2Staged))));

        // O2 resumes: the server is already at epoch 2, so it adopts O1's key.
        await o2.service.resumeRotation(hid);
        expect((await o2.service.localState()).rotationsPending, isEmpty);
        expect(await rawRing(o2.outbox(hid)), ring);
        expect(advances(server).where((a) => a == 'advance:3'), isEmpty);
      },
    );
  });
}
