// Orchestration tests for HouseholdService. AES-GCM, HKDF, envelope wrapping
// and the encrypted vault are real. P-256 agreement is a deterministic,
// commutative callback seam bound to each device's real SPKI (pure Dart P-256
// is unavailable); real native agreement is covered by the device gates.
import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/auth/auth.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/households/household_service.dart';
import 'package:symply_budget_flutter/sync/crypto.dart';
import 'package:symply_budget_flutter/sync/durable_outbox.dart';
import 'package:symply_budget_flutter/sync/relay_api.dart';
import 'package:symply_budget_flutter/vault/encrypted_vault.dart';

import '../sync_engine/relay_engine_test.dart' show id, operation;
import '../vault/encrypted_vault_test.dart' show Fixture;

// Real P-256 SPKIs (synthetic, generated for this suite).
const spkis = [
  'MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAE6stKpq-VMHybcIlkSz3K13m0pZeqBWMiEtp9N91K4uidK6jFtiLn-lO1Nt9o91E8wCC7WwuZrx8stBU34DT-0g',
  'MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEE2WW9sOpMxLKwMt2eD9n6yFi-aBg8vgCzEu93psHdaj_Yy5-NDozduXWBoFJSTMAK43Q9KH5nrZtqKOUldaGIA',
  'MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAE3nij6gZMt-ZNOmDFLN2cRG1KRzUpSu1iYdHZhuuAF8IR8ld7obN_u9rxbM6CB5NPvYSxwk51oO-QZQc6PhkD4g',
];

class Server {
  DateTime now = DateTime.utc(2026, 12, 5);
  int creates = 0, approvals = 0, joinListings = 0, serial = 100;
  bool loseCreateResponse = false, failCreate = false, leakEnvelopes = false;
  // deviceId -> (userId, agreement SPKI)
  final devices = <String, ({String user, String spki})>{};
  final households = <String, ({int epoch, Map<String, String> members})>{};
  final invites = <String, Map<String, Object?>>{};
  final requests = <String, Map<String, Object?>>{};
  final envelopes = <String, List<RelayEnvelope>>{};
  String next() => id(++serial);

  /// Fault injection by operation name ('removeMember', 'upload', 'advance',
  /// 'household', 'members'): fail the next call with [kind], after applying
  /// it when [applied] (a lost response).
  final faults = <String, ({RelayFailureKind kind, bool applied})>{};
  final log = <String>[];
  void fault(String op, {bool applied = false}) {
    final f = faults.remove(op);
    if (f != null && f.applied == applied) throw RelayFailure(f.kind);
    if (f != null) faults[op] = f;
  }

  List<RelayDevice> devicesOf(String user) => [
    for (final e in devices.entries)
      if (e.value.user == user)
        RelayDevice(e.key, 'Synthetic device', e.value.spki, e.value.spki),
  ];
}

class FakeRelay extends Fake implements AuthenticatedRelay {
  FakeRelay(this.server, this.user, this.device);
  final Server server;
  final String user, device;
  int calls = 0;

  @override
  AuthenticatedRelay forIdentity({
    required String userId,
    required String deviceId,
  }) {
    expect((userId, deviceId), (user, device));
    return this;
  }

  Map<String, String> _members(String hid) {
    calls++;
    final h = server.households[hid];
    if (h == null || !h.members.containsKey(user)) {
      throw const RelayFailure(RelayFailureKind.notFound);
    }
    return h.members;
  }

  void _owner(String hid) {
    if (_members(hid)[user] != 'OWNER') {
      throw const RelayFailure(RelayFailureKind.forbidden);
    }
  }

  RelayHousehold _view(String hid) => RelayHousehold(
    hid,
    server.households[hid]!.members[user]!,
    server.households[hid]!.epoch,
    0,
  );

  RelayJoinRequest _request(String rid) {
    final r = server.requests[rid]!;
    final dev = server.devices[r['device']]!;
    return RelayJoinRequest(
      rid,
      r['household']! as String,
      dev.user,
      'Synthetic invitee',
      RelayDevice(
        r['device']! as String,
        'Synthetic device',
        dev.spki,
        dev.spki,
      ),
      r['status']! as String,
    );
  }

  @override
  Future<List<RelayHousehold>> households() async {
    calls++;
    server.fault('households');
    return [
      for (final e in server.households.entries)
        if (e.value.members.containsKey(user)) _view(e.key),
    ];
  }

  @override
  Future<RelayHousehold> createHousehold() async {
    calls++;
    server.creates++;
    if (server.failCreate) {
      throw const RelayFailure(RelayFailureKind.unavailable);
    }
    final hid = server.next();
    server.households[hid] = (epoch: 1, members: {user: 'OWNER'});
    if (server.loseCreateResponse) {
      throw const RelayFailure(RelayFailureKind.unavailable);
    }
    return _view(hid);
  }

  @override
  Future<RelayHousehold> household(String hid) async {
    server.fault('household');
    _members(hid);
    return _view(hid);
  }

  @override
  Future<List<RelayMember>> members(String hid) async {
    server.fault('members');
    return [
      for (final e in _members(hid).entries)
        RelayMember(
          e.key,
          'Synthetic member',
          e.value,
          server.devicesOf(e.key),
        ),
    ];
  }

  /// OWNER, or self to leave; the last owner cannot leave others behind.
  @override
  Future<void> removeMember(String hid, String userId) async {
    server.log.add('removeMember:$userId');
    server.fault('removeMember');
    final members = _members(hid);
    if (userId != user && members[user] != 'OWNER') {
      throw const RelayFailure(RelayFailureKind.forbidden);
    }
    if (!members.containsKey(userId)) {
      throw const RelayFailure(RelayFailureKind.notFound);
    }
    if (members[userId] == 'OWNER' &&
        members.values.where((r) => r == 'OWNER').length == 1 &&
        members.length > 1) {
      throw const RelayFailure(RelayFailureKind.conflict);
    }
    members.remove(userId);
    server.fault('removeMember', applied: true);
  }

  /// OWNER only; requires an envelope at [epoch] for every active device.
  @override
  Future<RelayHousehold> advanceEpoch(String hid, int epoch) async {
    server.log.add('advance:$epoch');
    server.fault('advance');
    _owner(hid);
    final h = server.households[hid]!;
    if (epoch != h.epoch + 1) {
      throw const RelayFailure(RelayFailureKind.conflict);
    }
    final covered = {
      for (final e in server.envelopes[hid] ?? <RelayEnvelope>[])
        if (e.upload.keyEpoch == epoch) e.upload.recipientDeviceId,
    };
    for (final member in h.members.keys) {
      for (final d in server.devicesOf(member)) {
        if (!covered.contains(d.id)) {
          throw const RelayFailure(RelayFailureKind.conflict);
        }
      }
    }
    server.households[hid] = (epoch: epoch, members: h.members);
    server.fault('advance', applied: true);
    return _view(hid);
  }

  @override
  Future<RelayInvite> createInvite(String hid) async {
    _owner(hid);
    final inviteId = server.next();
    final n = server.serial;
    final code = 'ABCD${n.toString().padLeft(4, '0')}';
    final secret = 'secret-$n'.padRight(22, 'x');
    server.invites[inviteId] = {
      'household': hid,
      'code': code,
      'secret': secret,
      'expiresAt': server.now.add(const Duration(hours: 24)),
      'used': false,
      'revoked': false,
    };
    return RelayInvite(
      inviteId,
      'PENDING',
      server.invites[inviteId]!['expiresAt']! as DateTime,
      secret: secret,
      code: code,
    );
  }

  @override
  Future<void> revokeInvite(String hid, String inviteId) async {
    _owner(hid);
    final invite = server.invites[inviteId];
    if (invite == null || invite['household'] != hid) {
      throw const RelayFailure(RelayFailureKind.notFound);
    }
    invite['revoked'] = true;
  }

  @override
  Future<RelayJoinRequest> acceptInvite({
    String? secret,
    String? code,
    String? expectedHouseholdId,
  }) async {
    calls++;
    final match = server.invites.entries
        .where(
          (e) =>
              (code != null && e.value['code'] == code) ||
              (secret != null && e.value['secret'] == secret),
        )
        .toList();
    if (match.isEmpty) throw const RelayFailure(RelayFailureKind.notFound);
    final invite = match.single.value;
    if (invite['revoked'] == true ||
        server.now.isAfter(invite['expiresAt']! as DateTime)) {
      throw const RelayFailure(RelayFailureKind.gone);
    }
    if (invite['used'] == true) {
      throw const RelayFailure(RelayFailureKind.conflict);
    }
    invite['used'] = true;
    final rid = server.next();
    server.requests[rid] = {
      'household': invite['household'],
      'device': device,
      'status': 'PENDING',
    };
    return _request(rid);
  }

  @override
  Future<List<RelayJoinRequest>> joinRequests(String hid) async {
    _owner(hid);
    server.joinListings++;
    return [
      for (final e in server.requests.entries)
        if (e.value['household'] == hid && e.value['status'] == 'PENDING')
          _request(e.key),
    ];
  }

  @override
  Future<RelayJoinRequest> approve(
    String hid,
    String rid,
    List<KeyEnvelopeUpload> uploads,
  ) async {
    _owner(hid);
    server.approvals++;
    final r = server.requests[rid];
    if (r == null || r['status'] != 'PENDING') {
      throw const RelayFailure(RelayFailureKind.conflict);
    }
    expect(uploads.every((u) => u.recipientDeviceId == r['device']), isTrue);
    r['status'] = 'APPROVED';
    server.households[hid]!.members[server.devices[r['device']]!.user] =
        'ADULT';
    server.envelopes
        .putIfAbsent(hid, () => [])
        .addAll(uploads.map((u) => RelayEnvelope(u, device)));
    return _request(rid);
  }

  @override
  Future<void> reject(String hid, String rid) async {
    _owner(hid);
    server.requests[rid]!['status'] = 'REJECTED';
  }

  @override
  Future<List<RelayEnvelope>> envelopes(String hid) async {
    _members(hid);
    return [
      for (final e in server.envelopes[hid] ?? <RelayEnvelope>[])
        if (server.leakEnvelopes || e.upload.recipientDeviceId == device) e,
    ];
  }

  /// Idempotent per recipient + epoch, like the contract.
  @override
  Future<void> uploadEnvelopes(String hid, List<KeyEnvelopeUpload> e) async {
    server.log.add('upload:${e.length}');
    server.fault('upload');
    _members(hid);
    final stored = server.envelopes.putIfAbsent(hid, () => []);
    for (final u in e) {
      if (stored.any(
        (x) =>
            x.upload.recipientDeviceId == u.recipientDeviceId &&
            x.upload.keyEpoch == u.keyEpoch,
      )) {
        continue;
      }
      stored.add(RelayEnvelope(u, device));
    }
  }
}

/// Commutative agreement seam: both sides derive the same secret from the
/// pair of real SPKIs, and only the holder of the handle can use its key.
NativeAgree agreeFor(Server server, String ownDevice) => (handle, peer) async {
  if (handle != ownDevice) throw StateError('foreign handle');
  final pair = [server.devices[handle]!.spki, toBase64Url(peer)]..sort();
  return (await Sha256().hash(utf8.encode(pair.join('|')))).bytes;
};

class Client {
  Client(this.server, int n)
    : user = id(n * 10 + 2),
      device = id(n * 10 + 1),
      spki = spkis[n];
  final Server server;
  final String user, device, spki;
  final io = Fixture();
  late EncryptedVault vault;
  late FakeRelay relay;
  late HouseholdService service;

  static Future<Client> create(Server server, int n, {int ops = 1}) async {
    final c = Client(server, n);
    server.devices[c.device] = (user: c.user, spki: c.spki);
    c.relay = FakeRelay(server, c.user, c.device);
    c.vault = await c.io.open(userId: c.user);
    await c.vault.createDevice({
      'version': 1,
      'deviceId': c.device,
      'memberId': c.user,
      'ledger': BudgetState.fold([
        for (var i = 0; i < ops; i++)
          operation(device: n * 10 + 1, member: n * 10 + 2, n: 50 + i),
      ]).toJson(),
    });
    c._compose();
    addTearDown(() => c.vault.lock());
    return c;
  }

  void _compose() => service = HouseholdService(
    vault: vault,
    relay: relay,
    deviceId: device,
    memberId: user,
    agree: agreeFor(server, device),
  );

  Future<void> reopen() async {
    await vault.lock();
    vault = await io.open(userId: user, restart: true);
    await vault.openDevice();
    _compose();
  }

  DurableOutbox outbox(String hid) => DurableOutbox(
    vault: vault,
    householdId: hid,
    deviceId: device,
    memberId: user,
  );
  Future<Map<String, dynamic>> root() => vault.readDevice();
  Future<String> ledger() async => jsonEncode((await root())['ledger']);
}

Matcher fails(HouseholdFailureKind kind) =>
    throwsA(isA<HouseholdFailure>().having((e) => e.kind, 'kind', kind));

Future<Map<int, String>> rawRing(DurableOutbox outbox) async => {
  for (final e in (await outbox.keyring()).entries)
    e.key: toBase64Url(await exportHdkRaw(e.value)),
};

void main() {
  late Server server;
  setUp(() => server = Server());

  group('provisioning (SB-HH-1)', () {
    test('binds the current budget, keeps the key durably and uploads '
        'only the own envelope', () async {
      final owner = await Client.create(server, 0);
      final before = await owner.ledger();
      final created = await owner.service.provision();
      expect(created.role, HouseholdRole.owner);
      expect(created.isActive, isTrue);
      expect(server.creates, 1);
      final state = await owner.service.localState();
      expect(state.activeHouseholdId, created.id);
      expect(state.setupPending, isFalse);
      expect(await owner.ledger(), before);
      final ring = await owner.outbox(created.id).keyring();
      expect(ring.keys, [1]);
      final uploaded = server.envelopes[created.id]!.single;
      expect(uploaded.upload.recipientDeviceId, owner.device);
      final unwrapped = await unwrapHdk(
        envelope: uploaded.upload,
        householdId: created.id,
        recipientAgreementKeyHandle: owner.device,
        senderAgreementPublicKey: owner.spki,
        agree: agreeFor(server, owner.device),
      );
      expect(
        toBase64Url(await exportHdkRaw(unwrapped)),
        toBase64Url(await exportHdkRaw(ring[1]!)),
      );
      await expectLater(
        owner.service.provision(),
        fails(HouseholdFailureKind.alreadyBound),
      );
      expect(server.creates, 1);
    });

    test('unknown create outcome is never re-POSTed and reconciles by '
        'listing, across a vault reopen', () async {
      final owner = await Client.create(server, 0);
      final before = await owner.ledger();
      server.loseCreateResponse = true;
      await expectLater(
        owner.service.provision(),
        fails(HouseholdFailureKind.setupOutcomeUnknown),
      );
      expect(server.creates, 1);
      await owner.reopen();
      expect((await owner.service.localState()).setupPending, isTrue);
      expect((await owner.service.localState()).activeHouseholdId, isNull);
      await expectLater(
        owner.service.provision(),
        fails(HouseholdFailureKind.setupPending),
      );
      expect(server.creates, 1);
      server.loseCreateResponse = false;
      final adopted = await owner.service.resumeSetup();
      expect(server.creates, 1);
      expect(adopted!.id, server.households.keys.single);
      expect((await owner.service.localState()).activeHouseholdId, adopted.id);
      expect(await owner.ledger(), before);
      expect(server.envelopes[adopted.id], hasLength(1));
    });

    test('create that never happened clears only after listing; a new '
        'POST requires an explicit call', () async {
      final owner = await Client.create(server, 0);
      server.failCreate = true;
      await expectLater(
        owner.service.provision(),
        fails(HouseholdFailureKind.setupOutcomeUnknown),
      );
      server.failCreate = false;
      final callsBefore = owner.relay.calls;
      expect(await owner.service.resumeSetup(), isNull);
      expect(owner.relay.calls, callsBefore + 1); // one listing, no POST
      expect(server.creates, 1);
      expect((await owner.service.localState()).setupPending, isFalse);
      await expectLater(
        owner.service.resumeSetup(),
        fails(HouseholdFailureKind.noPendingSetup),
      );
      await owner.service.provision();
      expect(server.creates, 2);
    });

    test('envelope upload failure resumes with the same durable key', () async {
      final owner = await Client.create(server, 0);
      final relay = _FailingUpload(server, owner.user, owner.device);
      final failing = HouseholdService(
        vault: owner.vault,
        relay: relay,
        deviceId: owner.device,
        memberId: owner.user,
        agree: agreeFor(server, owner.device),
      );
      await expectLater(
        failing.provision(),
        fails(HouseholdFailureKind.unavailable),
      );
      final hid = server.households.keys.single;
      final key = await rawRing(owner.outbox(hid));
      expect((await owner.service.localState()).activeHouseholdId, isNull);
      await owner.service.resumeSetup();
      expect(await rawRing(owner.outbox(hid)), key);
      expect(server.creates, 1);
      expect((await owner.service.localState()).activeHouseholdId, hid);
    });
  });

  group('invites (SB-HH-2)', () {
    test(
      'expose code data; expired, used and revoked invites are typed',
      () async {
        final owner = await Client.create(server, 0);
        final peer = await Client.create(server, 1);
        final third = await Client.create(server, 2);
        final hid = (await owner.service.provision()).id;
        final ticket = await owner.service.createInvite(hid);
        expect(ticket.code, hasLength(8));
        expect(ticket.secret, hasLength(22));
        expect(ticket.householdId, hid);
        expect(ticket.toString(), isNot(contains(ticket.secret)));
        expect(ticket.toString(), isNot(contains(ticket.code)));

        server.now = server.now.add(const Duration(hours: 25));
        await expectLater(
          peer.service.acceptInvite(code: ticket.code),
          fails(HouseholdFailureKind.inviteExpired),
        );
        expect((await peer.service.localState()).pendingJoin, isNull);

        server.now = DateTime.utc(2026, 12, 5);
        final fresh = await owner.service.createInvite(hid);
        await peer.service.acceptInvite(secret: fresh.secret);
        await expectLater(
          third.service.acceptInvite(secret: fresh.secret),
          fails(HouseholdFailureKind.inviteUsed),
        );

        final revoked = await owner.service.createInvite(hid);
        await owner.service.revokeInvite(hid, revoked.id);
        await expectLater(
          third.service.acceptInvite(code: revoked.code),
          fails(HouseholdFailureKind.inviteExpired),
        );
        await expectLater(
          third.service.acceptInvite(code: 'NOPE0000'),
          fails(HouseholdFailureKind.inviteInvalid),
        );
        await expectLater(
          third.service.acceptInvite(),
          fails(HouseholdFailureKind.inviteInvalid),
        );
        expect((await third.service.localState()).pendingJoin, isNull);
      },
    );
  });

  group('join and approval (SB-HH-3, SB-SYNC-3)', () {
    test('approval delivers current and historical keys only to the '
        'approved device', () async {
      final owner = await Client.create(server, 0);
      final peer = await Client.create(server, 1, ops: 2);
      final hid = (await owner.service.provision()).id;
      // Simulated earlier rotation: owner holds epochs 1 and 2.
      final next = await generateHdk(2);
      await owner.outbox(hid).stageKey(next);
      await owner.outbox(hid).activateKey(2);
      final h = server.households[hid]!;
      server.households[hid] = (epoch: 2, members: h.members);

      final ticket = await owner.service.createInvite(hid);
      final personal = await peer.ledger();
      final pending = await peer.service.acceptInvite(code: ticket.code);
      expect(pending.householdId, hid);
      await expectLater(
        peer.service.acceptInvite(code: ticket.code),
        fails(HouseholdFailureKind.joinPending),
      );
      expect(await peer.service.joinStatus(), JoinStatus.pending);
      await expectLater(
        peer.outbox(hid).keyring(),
        throwsA(isA<OutboxFailure>()),
      );

      final listed = await owner.service.listJoinRequests(hid);
      expect(listed.single.device.id, peer.device);
      final approved = await owner.service.approveJoinRequest(
        hid,
        listed.single.id,
      );
      expect(approved.status, 'APPROVED');
      final delivered = server.envelopes[hid]!
          .where((e) => e.upload.recipientDeviceId == peer.device)
          .map((e) => e.upload.keyEpoch)
          .toList();
      expect(delivered..sort(), [1, 2]);

      expect(await peer.service.joinStatus(), JoinStatus.approved);
      expect(await rawRing(peer.outbox(hid)), await rawRing(owner.outbox(hid)));
      final state = await peer.service.localState();
      expect(state.activeHouseholdId, hid);
      expect(state.households[hid], HouseholdRole.adult);
      expect(state.pendingJoin, isNull);
      expect(state.hasPersonalBudget, isTrue);
      expect(await peer.ledger(), jsonEncode(BudgetState.fold([]).toJson()));
      final parked =
          (await peer.root())[HouseholdService.namespace]['parked'] as Map;
      expect(jsonEncode(parked['personal']), personal);
    });

    test('keys addressed to another device are never installed', () async {
      final owner = await Client.create(server, 0);
      final peer = await Client.create(server, 1);
      final third = await Client.create(server, 2);
      final hid = (await owner.service.provision()).id;
      await peer.service.acceptInvite(
        code: (await owner.service.createInvite(hid)).code,
      );
      await third.service.acceptInvite(
        code: (await owner.service.createInvite(hid)).code,
      );
      for (final r in await owner.service.listJoinRequests(hid)) {
        if (r.device.id == peer.device) {
          await owner.service.approveJoinRequest(hid, r.id);
        }
      }
      // Third is not approved: the server shows it nothing.
      expect(await third.service.joinStatus(), JoinStatus.pending);
      // A misbehaving relay hands the peer's envelopes to another member.
      final misdirected = server.envelopes[hid]!.firstWhere(
        (e) => e.upload.recipientDeviceId == peer.device,
      );
      server.households[hid]!.members[third.user] = 'ADULT';
      server.leakEnvelopes = true;
      final thirdLedger = await third.ledger();
      await expectLater(
        third.service.joinStatus(),
        fails(HouseholdFailureKind.keyDeliveryRejected),
      );
      await expectLater(
        third.outbox(hid).keyring(),
        throwsA(isA<OutboxFailure>()),
      );
      expect((await third.service.localState()).activeHouseholdId, isNull);
      expect(await third.ledger(), thirdLedger);
      // Even re-addressed, the wrap only opens with the approved device's key.
      await expectLater(
        unwrapHdk(
          envelope: KeyEnvelopeUpload(
            keyEpoch: 1,
            recipientDeviceId: peer.device,
            payload: misdirected.upload.payload,
          ),
          householdId: hid,
          recipientAgreementKeyHandle: third.device,
          senderAgreementPublicKey: owner.spki,
          agree: agreeFor(server, third.device),
        ),
        throwsA(isA<CryptoError>()),
      );
    });

    test(
      'rejected request installs nothing; cancel frees the device',
      () async {
        final owner = await Client.create(server, 0);
        final peer = await Client.create(server, 1);
        final hid = (await owner.service.provision()).id;
        final pending = await peer.service.acceptInvite(
          code: (await owner.service.createInvite(hid)).code,
        );
        await owner.service.rejectJoinRequest(hid, pending.requestId);
        expect(await owner.service.listJoinRequests(hid), isEmpty);
        expect(await peer.service.joinStatus(), JoinStatus.pending);
        expect(server.envelopes[hid]!.map((e) => e.upload.recipientDeviceId), [
          owner.device,
        ]);
        await expectLater(
          peer.outbox(hid).keyring(),
          throwsA(isA<OutboxFailure>()),
        );
        await peer.service.cancelJoin();
        expect(await peer.service.joinStatus(), JoinStatus.none);
        expect((await peer.service.localState()).activeHouseholdId, isNull);
      },
    );

    test('non-owner cannot list, approve, reject or invite', () async {
      final owner = await Client.create(server, 0);
      final peer = await Client.create(server, 1);
      final third = await Client.create(server, 2);
      final hid = (await owner.service.provision()).id;
      await peer.service.acceptInvite(
        code: (await owner.service.createInvite(hid)).code,
      );
      final request = (await owner.service.listJoinRequests(hid)).single;
      await owner.service.approveJoinRequest(hid, request.id);
      expect(await peer.service.joinStatus(), JoinStatus.approved);
      final pending = await third.service.acceptInvite(
        code: (await owner.service.createInvite(hid)).code,
      );
      final outstanding = await owner.service.createInvite(hid);
      final approvals = server.approvals, listings = server.joinListings;
      final peerCalls = peer.relay.calls;
      // AC-HH-02: revoking an invite is owner-gated on the client too.
      await expectLater(
        peer.service.revokeInvite(hid, outstanding.id),
        fails(HouseholdFailureKind.notOwner),
      );
      await expectLater(
        peer.service.listJoinRequests(hid),
        fails(HouseholdFailureKind.notOwner),
      );
      await expectLater(
        peer.service.approveJoinRequest(hid, pending.requestId),
        fails(HouseholdFailureKind.notOwner),
      );
      await expectLater(
        peer.service.rejectJoinRequest(hid, pending.requestId),
        fails(HouseholdFailureKind.notOwner),
      );
      await expectLater(
        peer.service.createInvite(hid),
        fails(HouseholdFailureKind.notOwner),
      );
      await expectLater(
        third.service.approveJoinRequest(hid, pending.requestId),
        fails(HouseholdFailureKind.notMember),
      );
      expect(server.approvals, approvals);
      expect(server.joinListings, listings);
      expect(peer.relay.calls, peerCalls);
    });

    test('stale owner keyring cannot approve with an old epoch', () async {
      final owner = await Client.create(server, 0);
      final peer = await Client.create(server, 1);
      final hid = (await owner.service.provision()).id;
      final pending = await peer.service.acceptInvite(
        code: (await owner.service.createInvite(hid)).code,
      );
      final h = server.households[hid]!;
      server.households[hid] = (epoch: 2, members: h.members);
      await expectLater(
        owner.service.approveJoinRequest(hid, pending.requestId),
        fails(HouseholdFailureKind.keysOutOfDate),
      );
      expect(server.approvals, 0);
    });
  });

  group('switching (SB-HH-1)', () {
    test(
      'switch persists across vault reopen and parks every ledger',
      () async {
        final owner = await Client.create(server, 0);
        final peer = await Client.create(server, 1, ops: 3);
        final hid = (await owner.service.provision()).id;
        final personal = await peer.ledger();
        await peer.service.acceptInvite(
          code: (await owner.service.createInvite(hid)).code,
        );
        await owner.service.approveJoinRequest(
          hid,
          (await owner.service.listJoinRequests(hid)).single.id,
        );
        expect(await peer.service.joinStatus(), JoinStatus.approved);
        final listed = await peer.service.listHouseholds();
        expect(listed.single.id, hid);
        expect(listed.single.role, HouseholdRole.adult);
        expect(listed.single.isActive, isTrue);
        expect(listed.single.hasKeysOnDevice, isTrue);

        await peer.service.switchTo(null);
        await peer.reopen();
        expect((await peer.service.localState()).activeHouseholdId, isNull);
        expect(await peer.ledger(), personal);

        await peer.service.switchTo(hid);
        await peer.reopen();
        expect((await peer.service.localState()).activeHouseholdId, hid);
        expect(await peer.ledger(), jsonEncode(BudgetState.fold([]).toJson()));
        await expectLater(
          peer.service.switchTo(id(999)),
          fails(HouseholdFailureKind.notMember),
        );
        expect((await peer.service.localState()).activeHouseholdId, hid);
      },
    );
  });

  test('locked vault fails closed before any network call', () async {
    final owner = await Client.create(server, 0);
    final hid = (await owner.service.provision()).id;
    final calls = owner.relay.calls;
    await owner.vault.lock();
    for (final action in <Future<Object?> Function()>[
      owner.service.provision,
      owner.service.resumeSetup,
      owner.service.listHouseholds,
      owner.service.localState,
      owner.service.joinStatus,
      () => owner.service.acceptInvite(code: 'ABCD0001'),
      () => owner.service.createInvite(hid),
      () => owner.service.listJoinRequests(hid),
      () => owner.service.approveJoinRequest(hid, id(500)),
      () => owner.service.switchTo(null),
    ]) {
      await expectLater(action(), fails(HouseholdFailureKind.locked));
    }
    expect(owner.relay.calls, calls);
    expect(
      const HouseholdFailure(HouseholdFailureKind.locked).toString(),
      'HouseholdFailure: locked',
    );
  });
}

class _FailingUpload extends FakeRelay {
  _FailingUpload(super.server, super.user, super.device);
  @override
  Future<void> uploadEnvelopes(String hid, List<KeyEnvelopeUpload> e) async =>
      throw const RelayFailure(RelayFailureKind.unavailable);
}
