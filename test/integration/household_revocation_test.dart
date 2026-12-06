// AC-HH-03: a revoked device stops receiving changes and cannot decrypt the
// next key epoch (SB-HH-5, SB-SYNC-3).
//
// Opt-in, REAL isolated Spring stand (never the Ionic stand on 8090):
//   SYMPLY_GATE_API_BASE=http://127.0.0.1:18080/v1 \
//   SYMPLY_GATE_RUN_ID=<fresh-id> SYMPLY_GATE_EVIDENCE_DIR=<dir> \
//   flutter test --no-pub test/integration/household_revocation_test.dart
// (each value may also be passed as --dart-define).
//
// Actors: owner O (device O1), member M (devices M1, M2), member A (A1, a
// remaining non-author device that must keep decrypting).
//  Phase A, device revocation (openapi revokeDevice, self-scoped): M1
//   revokes M2; O1's next round (HouseholdService
//   .rotateAfterDeviceRevocation) sees M2 gone from listMembers and rotates
//   1 -> 2 with envelopes for O1, M1, A1 only.
//  Phase B, member removal: O1's HouseholdService.removeMember(M) removes M
//   and rotates 2 -> 3 (W6), wrapping only O1 and A1.
// O1, M1 and A1 are composed like HouseholdRuntime composes a device:
// EncryptedVault + HouseholdService + DurableInbox/Outbox + RelayEngine,
// talking to the stand through a token-bound relay. M2 is a raw device that
// holds only what it was delivered. Native crypto is the Node/OpenSSL
// reference provider (test/sync/node_crypto.cjs).
//
// Every expected status cites specification/openapi.yaml. A status the
// contract does not state is recorded as `observed` (a gap), never invented.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:symply_budget_flutter/auth/auth.dart';
import 'package:symply_budget_flutter/auth/spring_auth_api.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/domain/budget_controller.dart';
import 'package:symply_budget_flutter/households/household_service.dart';
import 'package:symply_budget_flutter/sync/crypto.dart';
import 'package:symply_budget_flutter/sync/durable_inbox.dart';
import 'package:symply_budget_flutter/sync/durable_outbox.dart';
import 'package:symply_budget_flutter/sync/relay_api.dart';
import 'package:symply_budget_flutter/sync/relay_engine.dart';
import 'package:symply_budget_flutter/sync/sync_scheduler.dart';
import 'package:symply_budget_flutter/vault/encrypted_vault.dart';

import '../vault/encrypted_vault_test.dart' show Fixture;
import 'household_authz_matrix_test.dart' show Actor, RealCrypto;

String _setting(String name, String defined) {
  final value = Platform.environment[name];
  return value != null && value.isNotEmpty ? value : defined;
}

final _endpoint = _setting(
  'SYMPLY_GATE_API_BASE',
  const String.fromEnvironment('SYMPLY_GATE_API_BASE'),
);
final _runIdSetting = _setting(
  'SYMPLY_GATE_RUN_ID',
  const String.fromEnvironment('SYMPLY_GATE_RUN_ID'),
);
final _evidenceDir = _setting(
  'SYMPLY_GATE_EVIDENCE_DIR',
  const String.fromEnvironment('SYMPLY_GATE_EVIDENCE_DIR'),
);

/// The stand behind a fixed access token: the same surface HouseholdService
/// and RelayEngine use in the app ([AuthenticatedRelay]), without the
/// refresh/session machinery, so a revoked or removed caller sees the
/// server's real answer.
class StandRelay extends Fake implements AuthenticatedRelay {
  StandRelay(this.api, this.actor);
  final RelayApi api;
  final Actor actor;
  String get _t => actor.token;

  @override
  AuthenticatedRelay forIdentity({
    required String userId,
    required String deviceId,
  }) {
    if (userId != actor.userId || deviceId != actor.deviceId) {
      throw const RelayFailure(RelayFailureKind.invalidInput);
    }
    return this;
  }

  @override
  Future<List<RelayHousehold>> households() => api.households(_t);
  @override
  Future<RelayHousehold> createHousehold() => api.createHousehold(_t);
  @override
  Future<RelayHousehold> household(String id) => api.household(_t, id);
  @override
  Future<List<RelayMember>> members(String id) => api.members(_t, id);
  @override
  Future<List<RelayInvite>> invites(String id) => api.invites(_t, id);
  @override
  Future<RelayInvite> createInvite(String id) => api.createInvite(_t, id);
  @override
  Future<void> revokeInvite(String householdId, String inviteId) =>
      api.revokeInvite(_t, householdId, inviteId);
  @override
  Future<RelayJoinRequest> acceptInvite({
    String? secret,
    String? code,
    String? expectedHouseholdId,
  }) => api.acceptInvite(
    _t,
    secret: secret,
    code: code,
    expectedHouseholdId: expectedHouseholdId,
  );
  @override
  Future<List<RelayJoinRequest>> joinRequests(String householdId) =>
      api.joinRequests(_t, householdId);
  @override
  Future<RelayJoinRequest> approve(
    String householdId,
    String requestId,
    List<KeyEnvelopeUpload> envelopes,
  ) => api.approve(_t, householdId, requestId, envelopes);
  @override
  Future<void> reject(String householdId, String requestId) =>
      api.reject(_t, householdId, requestId);
  @override
  Future<void> removeMember(String householdId, String userId) =>
      api.removeMember(_t, householdId, userId);
  @override
  Future<RelayHousehold> advanceEpoch(String householdId, int epoch) =>
      api.advanceEpoch(_t, householdId, epoch);
  @override
  Future<List<RelayEnvelope>> envelopes(String householdId) =>
      api.envelopes(_t, householdId, expectedRecipientDeviceId: actor.deviceId);
  @override
  Future<void> uploadEnvelopes(
    String householdId,
    List<KeyEnvelopeUpload> envelopes,
  ) => api.uploadEnvelopes(_t, householdId, envelopes);
  @override
  Future<Map<String, int>> push(
    String householdId,
    List<SealedOpUpload> operations,
  ) => api.push(_t, householdId, operations);
  @override
  Future<RelayPage> pull(
    String householdId, {
    required int after,
    int limit = 500,
  }) => api.pull(_t, householdId, after: after, limit: limit);
}

/// One app device: vault, household service and relay engine, wired as
/// HouseholdRuntime wires them (agreement/signing handle = deviceId).
class AppDevice {
  AppDevice(this.actor, this.api, this.crypto);
  final Actor actor;
  final RelayApi api;
  final RealCrypto crypto;
  final io = Fixture();
  late EncryptedVault vault;
  late HouseholdService service;
  late BudgetController budget;

  String get deviceId => actor.deviceId;
  String get userId => actor.userId;

  Future<List<int>> _agree(String handle, List<int> peer) {
    if (handle != deviceId) throw StateError('foreign handle');
    return crypto.agree(actor.handle, peer);
  }

  Future<List<int>> _sign(String handle, List<int> message) {
    if (handle != deviceId) throw StateError('foreign handle');
    return crypto.sign(actor.handle, message);
  }

  Future<bool> _verify(
    List<int> message,
    List<int> signature,
    List<int> spki,
  ) async => await crypto.request('verify', {
    'message': toBase64Url(message),
    'signature': toBase64Url(signature),
    'publicKey': toBase64Url(spki),
  }) as bool;

  static Future<AppDevice> create(
    Actor actor,
    RelayApi api,
    RealCrypto crypto,
  ) async {
    final d = AppDevice(actor, api, crypto);
    d.vault = await d.io.open(userId: actor.userId);
    await d.vault.createDevice({
      'version': 1,
      'deviceId': actor.deviceId,
      'memberId': actor.userId,
      'ledger': BudgetState.fold([]).toJson(),
    });
    d.service = HouseholdService(
      vault: d.vault,
      relay: StandRelay(api, actor),
      deviceId: actor.deviceId,
      memberId: actor.userId,
      agree: d._agree,
    );
    addTearDown(() => d.vault.lock());
    return d;
  }

  /// Rebuild the in-memory budget from the vault (after provision/join).
  Future<void> loadBudget() async {
    final root = await vault.readDevice();
    budget = BudgetController(
      state: BudgetState.fromJson(
        Map<String, Object?>.from(root['ledger'] as Map),
      ),
      deviceId: deviceId,
      memberId: userId,
      persist: (value) => vault.updateDevice((root) => {...root, ...value}),
    );
  }

  Future<String> activeHousehold() async =>
      (await service.localState()).activeHouseholdId!;

  DurableOutbox outbox(String hid) => DurableOutbox(
    vault: vault,
    householdId: hid,
    deviceId: deviceId,
    memberId: userId,
  );

  Future<RelayEngine> engine() async {
    final hid = await activeHousehold();
    final out = outbox(hid);
    return RelayEngine(
      budget: budget,
      vault: vault,
      inbox: DurableInbox(
        vault: vault,
        householdId: hid,
        deviceId: deviceId,
        memberId: userId,
      ),
      outbox: out,
      relay: StandRelay(api, actor),
      keyring: out.keyring,
      sign: _sign,
      verify: _verify,
      onStorageUnavailable: () async {},
    );
  }

  /// HouseholdRuntime._prepare before every sync round: finish a pending
  /// rotation, then (owner devices) the SB-HH-5 device-revocation check.
  /// Returns true when that check rotated the key epoch.
  Future<bool> prepare() async {
    final state = await service.localState();
    final hid = state.activeHouseholdId;
    if (hid == null) return false;
    if (state.rotationsPending.contains(hid)) {
      await service.resumeRotation(hid);
    }
    if (state.households[hid] != HouseholdRole.owner) return false;
    return service.rotateAfterDeviceRevocation(hid);
  }

  /// A durable local edit, then the app's recover + synchronize: sealed and
  /// pushed under the current epoch.
  Future<BudgetOp> write(String label) async {
    await prepare();
    final entityId = newEntityId();
    await budget.edit(
      entity: EntityKind.categoryGroup,
      id: entityId,
      fields: {'name': 'Revocation $label', 'order': 0},
    );
    final op = budget.operations.lastWhere((o) => o.entityId == entityId);
    final e = await engine();
    if (await e.recover() != 1) throw StateError('write $label not queued');
    final result = await e.synchronize();
    if (result.sent != 1) throw StateError('write $label not pushed');
    return op;
  }

  Future<Set<String>> sync() async {
    await prepare();
    await (await engine()).synchronize();
    return {for (final op in budget.operations) op.opId};
  }
}

class Assertion {
  Assertion(
    this.id,
    this.description,
    this.expected,
    this.observed,
    this.basis, {
    this.pass,
  });
  final String id, description, basis;
  final Object? expected, observed;

  /// Null: recorded only (contract gap).
  final bool? pass;
  String get verdict => pass == null ? 'observed' : (pass! ? 'pass' : 'fail');
  Map<String, Object?> toJson() => {
    'id': id,
    'description': description,
    'expected': expected,
    'observed': observed,
    'basis': basis,
    'verdict': verdict,
  };
}

Future<String> _git(List<String> args) async =>
    ((await Process.run('git', args)).stdout as String).trim();

void main() {
  final enabled = _endpoint.isNotEmpty;
  test(
    'AC-HH-03 revoked device and removed member: no delivery, no next epoch',
    () async {
      final uri = Uri.parse(_endpoint);
      if (!const {'127.0.0.1', 'localhost', '::1'}.contains(uri.host) ||
          uri.port == 8090) {
        fail('Refusing a non-isolated stand: only loopback, never port 8090.');
      }
      final runId = _runIdSetting.isNotEmpty
          ? _runIdSetting
          : 'rv${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}';
      expect(RegExp(r'^[a-z0-9-]{6,32}$').hasMatch(runId), isTrue);
      final client = http.Client();
      addTearDown(client.close);
      final auth = SpringAuthApi(baseUri: uri, client: client);
      final api = RelayApi(baseUri: uri, client: client);
      final crypto = await RealCrypto.start();
      addTearDown(crypto.close);
      final results = <Assertion>[];
      final throttleWaits = <String>[];
      final started = DateTime.now().toUtc();
      var stage = 'enroll';

      void record(
        String id,
        String description,
        Object? expected,
        Object? observed,
        String basis, {
        bool? pass,
      }) => results.add(
        Assertion(
          id,
          description,
          expected,
          observed,
          basis,
          pass: pass ?? (expected == null ? null : expected == observed),
        ),
      );

      Future<({int status, String? code, Object? json})> probe(
        String method,
        String path, {
        String? token,
        Object? body,
        Map<String, String>? query,
      }) async {
        final request = http.Request(
          method,
          uri.replace(path: '${uri.path}$path', queryParameters: query),
        )..followRedirects = false;
        request.headers['accept'] =
            'application/json, application/problem+json';
        if (token != null) request.headers['authorization'] = 'Bearer $token';
        if (body != null) {
          request.headers['content-type'] = 'application/json';
          request.body = jsonEncode(body);
        }
        final response = await http.Response.fromStream(
          await client.send(request),
        ).timeout(const Duration(seconds: 15));
        Object? json;
        try {
          json = jsonDecode(response.body);
        } catch (_) {}
        final code = response.statusCode >= 400 && json is Map
            ? json['code'] as String?
            : null;
        return (status: response.statusCode, code: code, json: json);
      }

      // Registration 3/min, login 5/min per IP: setup waits out a 429.
      Future<T> patiently<T>(String what, Future<T> Function() action) async {
        for (var attempt = 1; ; attempt++) {
          try {
            return await action();
          } catch (error) {
            final throttled = switch (error) {
              RegistrationFailure(:final kind) =>
                kind == RegistrationFailureKind.throttled,
              AuthFailure(:final kind) => kind == AuthFailureKind.throttled,
              RelayFailure(:final kind) => kind == RelayFailureKind.throttled,
              HouseholdFailure(:final kind) =>
                kind == HouseholdFailureKind.throttled,
              _ => false,
            };
            if (!throttled || attempt >= 12) rethrow;
            throttleWaits.add(what);
            await Future<void>.delayed(
              Duration(seconds: what == 'accept' ? 60 : 21),
            );
          }
        }
      }

      final keys = <String, Map<String, Object?>>{};
      String email(String user) => 'revoke-$runId-$user@example.test';
      String password() => 'Gate-Only88!$runId-7nLpQ';
      Future<Actor> enroll(String handle, {String? asUser}) async {
        final k = Map<String, Object?>.from(
          await crypto.request('create', {'account': handle}) as Map,
        );
        keys[handle] = k;
        final user = asUser ?? handle;
        if (asUser == null) {
          await patiently(
            'register',
            () => auth.register(
              email: email(user),
              password: password(),
              displayName: 'Revoke $user',
            ),
          );
        }
        final session = await patiently(
          'login',
          () => auth.signIn(
            email: email(user),
            password: password(),
            device: DeviceRegistration(
              name: 'Synthetic revoke $handle',
              agreementPublicKey: k['agreement'] as String,
              signingPublicKey: k['signing'] as String,
            ),
          ),
        );
        return Actor(handle, session, k['agreement'] as String);
      }

      Future<void> writeEvidence(String verdict, [Object? error]) async {
        if (_evidenceDir.isEmpty) return;
        final dir = Directory(_evidenceDir)..createSync(recursive: true);
        File('${dir.path}/summary.json').writeAsStringSync(
          const JsonEncoder.withIndent('  ').convert({
            'runId': runId,
            'case': 'AC-HH-03',
            'requirements': ['SB-HH-5', 'SB-SYNC-3'],
            'git': await _git(['rev-parse', 'HEAD']),
            'gitDirty': (await _git(['status', '--porcelain'])).isNotEmpty,
            'api': _endpoint,
            'contract': 'specification/openapi.yaml',
            'startedAt': started.toIso8601String(),
            'finishedAt': DateTime.now().toUtc().toIso8601String(),
            'stage': stage,
            'verdict': verdict,
            'error': ?error?.toString(),
            'counts': {
              'assertions': results.length,
              'pass': results.where((r) => r.verdict == 'pass').length,
              'fail': results.where((r) => r.verdict == 'fail').length,
              'observed': results.where((r) => r.verdict == 'observed').length,
            },
            'throttleWaits': throttleWaits,
            'results': [for (final r in results) r.toJson()],
          }),
        );
      }

      Future<void> joinThroughApp(AppDevice owner, AppDevice joiner) async {
        final hid = await owner.activeHousehold();
        final ticket = await owner.service.createInvite(hid);
        final pending = await patiently(
          'accept',
          () => joiner.service.acceptInvite(code: ticket.code),
        );
        final request = (await owner.service.listJoinRequests(hid))
            .singleWhere((r) => r.id == pending.requestId);
        await owner.service.approveJoinRequest(hid, request.id);
        expect(await joiner.service.joinStatus(), JoinStatus.approved);
        await joiner.loadBudget();
      }

      SealedOpUpload asUpload(RelayOp row) => row.sealed;

      // Opening [sealed] with [ring]: the CryptoError code, or 'opened'.
      Future<String> openWith(
        SealedOpUpload sealed,
        String hid,
        Map<int, HouseholdKey> ring,
        String authorDeviceId,
        String authorSigningKey,
      ) async {
        try {
          await openSealedOp(
            sealed: sealed,
            householdId: hid,
            keyring: ring,
            authorSigningPublicKey: authorSigningKey,
            authorDeviceId: authorDeviceId,
            verify: (m, s, k) async => await crypto.request('verify', {
              'message': toBase64Url(m),
              'signature': toBase64Url(s),
              'publicKey': toBase64Url(k),
            }) as bool,
          );
          return 'opened';
        } on CryptoError catch (e) {
          return e.code;
        }
      }

      const sessionsEnd =
          'openapi.yaml:142 revokeDevice "Its sessions end and it stops '
          'receiving envelopes and ops"; global security: bearer :13-14';
      const notMember =
          'openapi.yaml:180 "404 when the caller is not an active member"; '
          ':230 removeMember "Ends membership and stops delivery"';

      try {
        // -------------------------------------------------------------
        final o = await enroll('o1');
        final m = await enroll('m1');
        final a = await enroll('a1');
        final o1 = await AppDevice.create(o, api, crypto);
        final m1 = await AppDevice.create(m, api, crypto);
        final a1 = await AppDevice.create(a, api, crypto);

        stage = 'household';
        final hid = (await o1.service.provision()).id;
        await o1.loadBudget();
        await joinThroughApp(o1, m1);
        await joinThroughApp(o1, a1);
        // M's second device: logs in as M, receives the epoch-1 key from M1
        // ("Any active member device may upload envelopes for its own other
        // devices", openapi.yaml:390).
        final m2 = await enroll('m2', asUser: 'm1');
        expect(m2.userId, m.userId);
        final hdk1 = (await m1.outbox(hid).keyring())[1]!;
        final m2Envelope = await wrapHdkForDevice(
          hdk: hdk1,
          householdId: hid,
          recipientDeviceId: m2.deviceId,
          senderAgreementKeyHandle: m.handle,
          recipientAgreementPublicKey: m2.agreementKey,
          agree: crypto.agree,
        );
        final up = await probe(
          'POST',
          '/households/$hid/key-envelopes',
          token: m.token,
          body: {
            'envelopes': [m2Envelope.toJson()],
          },
        );
        record(
          'setup.m1-uploads-m2-epoch1',
          'M1 uploads the epoch-1 envelope for its own device M2',
          204,
          up.status,
          'openapi.yaml:390, :407',
        );
        final signing = <String, String>{
          for (final member in await api.members(o.token, hid))
            for (final device in member.devices)
              device.id: device.signingPublicKey,
        };
        record(
          'setup.directory',
          'listMembers lists O1, M1, M2 and A1 as active devices',
          true,
          {
            o.deviceId,
            m.deviceId,
            m2.deviceId,
            a.deviceId,
          }.every(signing.containsKey),
          'openapi.yaml:217',
        );

        // -------------------------------------------------------------
        stage = 'epoch1-history';
        final e1a = await o1.write('e1-a');
        final e1b = await o1.write('e1-b');
        final m1Seen = await m1.sync();
        final a1Seen = await a1.sync();
        record(
          'history.m1',
          'M1 applies the epoch-1 history',
          true,
          m1Seen.containsAll([e1a.opId, e1b.opId]),
          'SB-SYNC-3',
        );
        record(
          'history.a1',
          'A1 applies the epoch-1 history',
          true,
          a1Seen.containsAll([e1a.opId, e1b.opId]),
          'SB-SYNC-3',
        );
        record(
          'rotate.none-without-revocation',
          'O1 rounds with every device still active leave the epoch at 1',
          'rotated=false epoch=1',
          'rotated=${await o1.prepare()} '
              'epoch=${(await api.household(o.token, hid)).currentKeyEpoch}',
          'SB-HH-5 (rotation is caused by a revocation only)',
        );
        final m2Delivered = await api.envelopes(
          m2.token,
          hid,
          expectedRecipientDeviceId: m2.deviceId,
        );
        final m2Ring = <int, HouseholdKey>{
          for (final env in m2Delivered)
            env.upload.keyEpoch: await unwrapHdk(
              envelope: env.upload,
              householdId: hid,
              recipientAgreementKeyHandle: m2.handle,
              senderAgreementPublicKey: m.agreementKey,
              agree: crypto.agree,
            ),
        };
        final m2Page = await api.pull(m2.token, hid, after: 0);
        final m2Opened = <String>[
          for (final row in m2Page.ops)
            await openWith(
              asUpload(row),
              hid,
              m2Ring,
              row.authorDeviceId,
              signing[row.authorDeviceId]!,
            ),
        ];
        record(
          'history.m2',
          'M2 opens every epoch-1 op with the key M1 delivered',
          true,
          m2Ring.keys.toList().join(',') == '1' &&
              m2Page.ops.length >= 2 &&
              m2Opened.every((r) => r == 'opened'),
          'SB-SYNC-3',
        );

        // -------------------------------------------------------------
        stage = 'revoke-device';
        final revoke = await probe(
          'POST',
          '/devices/${m2.deviceId}/revoke',
          token: m.token,
        );
        record(
          'revoke.m2',
          'M1 revokes its own device M2',
          204,
          revoke.status,
          'openapi.yaml:139-142',
        );
        final afterRevoke = {
          for (final member in await api.members(o.token, hid))
            for (final device in member.devices) device.id,
        };
        record(
          'revoke.directory',
          'M2 is no longer listed as an active device',
          false,
          afterRevoke.contains(m2.deviceId),
          'openapi.yaml:217 "Active members and their active devices"',
        );
        // Envelope for the revoked device: the rule is stated, the status is
        // not (400/403/404 listed) -> assert refusal, record the code.
        final hdk2 = await generateHdk(2);
        final toRevoked = await probe(
          'POST',
          '/households/$hid/key-envelopes',
          token: o.token,
          body: {
            'envelopes': [
              (await wrapHdkForDevice(
                hdk: hdk2,
                householdId: hid,
                recipientDeviceId: m2.deviceId,
                senderAgreementKeyHandle: o.handle,
                recipientAgreementPublicKey: m2.agreementKey,
                agree: crypto.agree,
              )).toJson(),
            ],
          },
        );
        record(
          'revoke.envelope-to-revoked-refused',
          'An epoch-2 envelope addressed to revoked M2 is refused '
              '(status ${toRevoked.status} ${toRevoked.code})',
          'non-2xx',
          toRevoked.status,
          'openapi.yaml:390 "Recipients must be active devices of active '
              'members"; status unstated among :408-410 (GAP)',
          pass: toRevoked.status >= 400,
        );
        // O1's next sync round notices M2 gone from listMembers and rotates
        // 1 -> 2 for the remaining devices only (SB-HH-5). Client behaviour:
        // HouseholdService.rotateAfterDeviceRevocation via the round's
        // prepare step; the server wraps nothing itself (openapi :139-142).
        record(
          'rotate2.client',
          'O1 round detects the revoked device and rotates '
              '(HouseholdService.rotateAfterDeviceRevocation)',
          true,
          await o1.prepare(),
          'SB-HH-5; TRD §8 Revoke; openapi.yaml:217',
        );
        record(
          'rotate2.advance',
          'The household is at epoch 2 (advanceKeyEpoch by O1, OWNER only)',
          2,
          (await api.household(o.token, hid)).currentKeyEpoch,
          'openapi.yaml:187-201',
        );
        record(
          'rotate2.o1-active',
          'O1 activated epoch 2 with no rotation left pending',
          'epoch=2 pending=false',
          'epoch=${currentHdk(await o1.outbox(hid).keyring())!.epoch} '
              'pending=${(await o1.service.localState()).rotationsPending.isNotEmpty}',
          'SB-HH-5',
        );
        record(
          'rotate2.once',
          'A further O1 round does not rotate again (epoch stays 2)',
          'rotated=false epoch=2',
          'rotated=${await o1.prepare()} '
              'epoch=${(await api.household(o.token, hid)).currentKeyEpoch}',
          'SB-HH-5 (one rotation per revocation)',
        );
        for (final d in [m1, a1]) {
          record(
            'rotate2.refresh.${d.actor.handle}',
            '${d.actor.handle} installs the delivered epoch 2 '
                '(HouseholdService.refreshKeys)',
            true,
            await d.service.refreshKeys(hid) &&
                currentHdk(await d.outbox(hid).keyring())!.epoch == 2,
            'TRD §8 Revoke; W6 refreshKeys',
          );
        }

        stage = 'epoch2-writes';
        final e2 = await o1.write('e2');
        final e2Row = (await api.pull(
          o.token,
          hid,
          after: 0,
        )).ops.singleWhere((r) => r.sealed.opId == e2.opId);
        record(
          'e2.sealed-under-2',
          'O1 writes a new op sealed under epoch 2',
          2,
          e2Row.sealed.keyEpoch,
          'SB-HH-5',
        );

        stage = 'revoked-device-assertions';
        final m2Pull = await probe(
          'GET',
          '/households/$hid/ops',
          token: m2.token,
          query: {'after': '0'},
        );
        record(
          'revoked.pull-denied',
          'Revoked M2 pull is denied (code ${m2Pull.code})',
          401,
          m2Pull.status,
          '$sessionsEnd. GAP: pullOps lists no 401 (:420-426)',
        );
        final m2Env = await probe(
          'GET',
          '/households/$hid/key-envelopes',
          token: m2.token,
        );
        record(
          'revoked.envelopes-denied',
          'Revoked M2 listMyKeyEnvelopes is denied, so no epoch-2 envelope',
          401,
          m2Env.status,
          '$sessionsEnd. GAP: listMyKeyEnvelopes lists no 401 (:377-386)',
        );
        final m2Push = await probe(
          'POST',
          '/households/$hid/ops',
          token: m2.token,
          body: {
            'ops': [
              (await sealOp(
                op: BudgetOp(
                  opId: newEntityId(),
                  hlc: HlcClock(m2.deviceId)
                      .send(DateTime.now().millisecondsSinceEpoch)
                      .stamp,
                  deviceId: m2.deviceId,
                  memberId: m2.userId,
                  entity: EntityKind.categoryGroup,
                  entityId: newEntityId(),
                  action: OpAction.upsert,
                  fields: {'name': 'From revoked', 'order': 0},
                ),
                householdId: hid,
                hdk: m2Ring[1]!,
                signingKeyHandle: m2.handle,
                sign: crypto.sign,
              )).toJson(),
            ],
          },
        );
        record(
          'revoked.push-refused',
          'Revoked M2 push is refused (code ${m2Push.code})',
          401,
          m2Push.status,
          '$sessionsEnd. GAP: pushOps lists no 401 (:445-465)',
        );
        final m2Refresh = await probe(
          'POST',
          '/auth/refresh',
          body: {'refreshToken': m2.session.refreshToken},
        );
        record(
          'revoked.refresh-denied',
          'Revoked M2 cannot refresh its session',
          401,
          m2Refresh.status,
          '$sessionsEnd; refresh :68-91',
        );
        record(
          'revoked.crypto.unknown-epoch',
          'M2 keyring {1} cannot open the epoch-2 ciphertext',
          'seal.unknown_epoch',
          await openWith(
            e2Row.sealed,
            hid,
            m2Ring,
            o.deviceId,
            signing[o.deviceId]!,
          ),
          'SB-SYNC-3; lib/sync/crypto.dart openSealedOp',
        );
        record(
          'revoked.crypto.old-key-as-2',
          'M2 epoch-1 key presented as epoch 2 fails AES-GCM',
          'seal.decrypt_failed',
          await openWith(
            e2Row.sealed,
            hid,
            {2: await importHdkRaw(await exportHdkRaw(m2Ring[1]!), 2)},
            o.deviceId,
            signing[o.deviceId]!,
          ),
          'SB-SYNC-3',
        );
        // Re-login with M2's registered keys. The contract is silent on
        // whether a revoked device can re-register (:50): observe the status,
        // and if a session is issued it must still receive nothing new.
        final relogin = await probe(
          'POST',
          '/auth/login',
          body: {
            'email': email('m1'),
            'password': password(),
            'device': {
              'name': 'Synthetic revoke m2',
              'agreementPublicKey': keys['m2']!['agreement'],
              'signingPublicKey': keys['m2']!['signing'],
            },
          },
        );
        final reloginJson = relogin.json is Map ? relogin.json as Map : null;
        record(
          'revoked.relogin',
          'Login again with the revoked M2 keys '
              '(deviceId ${reloginJson?['deviceId'] == m2.deviceId ? 'same' : 'other/none'})',
          null,
          '${relogin.status} ${relogin.code}',
          'GAP: openapi.yaml:50 login "registers (or re-identifies)" is '
              'silent on revoked devices',
        );
        if (relogin.status == 200 && reloginJson != null) {
          final token = reloginJson['accessToken'] as String;
          final pull = await probe(
            'GET',
            '/households/$hid/ops',
            token: token,
            query: {'after': '0'},
          );
          final envs = await probe(
            'GET',
            '/households/$hid/key-envelopes',
            token: token,
          );
          final epoch2Ops =
              pull.status == 200 &&
              ((pull.json as Map)['ops'] as List).any(
                (op) => (op as Map)['keyEpoch'] as int >= 2,
              );
          final epoch2Envs =
              envs.status == 200 &&
              (envs.json as List).any(
                (e) => (e as Map)['keyEpoch'] as int >= 2,
              );
          record(
            'revoked.relogin.no-epoch2-ops',
            'After re-login the M2 keys receive no epoch-2 op '
                '(pull ${pull.status})',
            false,
            epoch2Ops,
            sessionsEnd,
          );
          record(
            'revoked.relogin.no-epoch2-envelope',
            'After re-login the M2 keys get no epoch-2 envelope '
                '(envelopes ${envs.status})',
            false,
            epoch2Envs,
            sessionsEnd,
          );
        }
        record(
          'remaining.m1-decrypts-2',
          'M1 (same member, not revoked) applies the epoch-2 op',
          true,
          (await m1.sync()).contains(e2.opId),
          'SB-SYNC-3',
        );
        record(
          'remaining.a1-decrypts-2',
          'A1 applies the epoch-2 op',
          true,
          (await a1.sync()).contains(e2.opId),
          'SB-SYNC-3',
        );

        // -------------------------------------------------------------
        stage = 'remove-member';
        // W6: removal + mandatory rotation through the app service.
        await o1.service.removeMember(hid, m.userId);
        final household = await api.household(o.token, hid);
        record(
          'remove.rotated',
          'HouseholdService.removeMember removed M and rotated 2 -> 3',
          3,
          household.currentKeyEpoch,
          'openapi.yaml:230 "The owner device must then rotate"; :188',
        );
        record(
          'remove.directory',
          'M is no longer an active member',
          false,
          (await api.members(
            o.token,
            hid,
          )).any((member) => member.userId == m.userId),
          'openapi.yaml:217, :230',
        );
        record(
          'remove.o1-local-epoch',
          'O1 activated epoch 3 locally and has no pending rotation',
          true,
          currentHdk(await o1.outbox(hid).keyring())!.epoch == 3 &&
              (await o1.service.localState()).rotationsPending.isEmpty,
          'W6 _rotate step 5',
        );
        final hdk3Probe = await probe(
          'POST',
          '/households/$hid/key-envelopes',
          token: o.token,
          body: {
            'envelopes': [
              (await wrapHdkForDevice(
                hdk: await generateHdk(3),
                householdId: hid,
                recipientDeviceId: m.deviceId,
                senderAgreementKeyHandle: o.handle,
                recipientAgreementPublicKey: m.agreementKey,
                agree: crypto.agree,
              )).toJson(),
            ],
          },
        );
        record(
          'remove.envelope-to-removed-refused',
          'An epoch-3 envelope addressed to removed M1 is refused '
              '(status ${hdk3Probe.status} ${hdk3Probe.code})',
          'non-2xx',
          hdk3Probe.status,
          'openapi.yaml:390; status unstated among :408-410 (GAP)',
          pass: hdk3Probe.status >= 400,
        );
        final e3 = await o1.write('e3');
        final e3Row = (await api.pull(
          o.token,
          hid,
          after: 0,
        )).ops.singleWhere((r) => r.sealed.opId == e3.opId);
        record(
          'e3.sealed-under-3',
          'O1 writes a new op sealed under epoch 3',
          3,
          e3Row.sealed.keyEpoch,
          'SB-HH-5',
        );

        stage = 'removed-member-assertions';
        final m1Pull = await probe(
          'GET',
          '/households/$hid/ops',
          token: m.token,
          query: {'after': '0'},
        );
        record(
          'removed.pull-denied',
          'Removed M1 pull is denied (code ${m1Pull.code})',
          404,
          m1Pull.status,
          'openapi.yaml:426; $notMember',
        );
        final m1Env = await probe(
          'GET',
          '/households/$hid/key-envelopes',
          token: m.token,
        );
        record(
          'removed.envelopes-denied',
          'Removed M1 listMyKeyEnvelopes is denied, so no epoch-3 envelope',
          404,
          m1Env.status,
          'openapi.yaml:386; $notMember',
        );
        final m1Ring = await m1.outbox(hid).keyring();
        final m1Push = await probe(
          'POST',
          '/households/$hid/ops',
          token: m.token,
          body: {
            'ops': [
              (await sealOp(
                op: BudgetOp(
                  opId: newEntityId(),
                  hlc: HlcClock(m.deviceId)
                      .send(DateTime.now().millisecondsSinceEpoch)
                      .stamp,
                  deviceId: m.deviceId,
                  memberId: m.userId,
                  entity: EntityKind.categoryGroup,
                  entityId: newEntityId(),
                  action: OpAction.upsert,
                  fields: {'name': 'From removed', 'order': 0},
                ),
                householdId: hid,
                hdk: m1Ring[2]!,
                signingKeyHandle: m.handle,
                sign: crypto.sign,
              )).toJson(),
            ],
          },
        );
        record(
          'removed.push-refused',
          'Removed M1 push is refused (code ${m1Push.code})',
          404,
          m1Push.status,
          'openapi.yaml:463; $notMember',
        );
        record(
          'removed.crypto.unknown-epoch',
          'M1 keyring {1,2} cannot open the epoch-3 ciphertext',
          'seal.unknown_epoch',
          await openWith(
            e3Row.sealed,
            hid,
            m1Ring,
            o.deviceId,
            signing[o.deviceId]!,
          ),
          'SB-SYNC-3',
        );
        record(
          'removed.crypto.old-key-as-3',
          'M1 epoch-2 key presented as epoch 3 fails AES-GCM',
          'seal.decrypt_failed',
          await openWith(
            e3Row.sealed,
            hid,
            {3: await importHdkRaw(await exportHdkRaw(m1Ring[2]!), 3)},
            o.deviceId,
            signing[o.deviceId]!,
          ),
          'SB-SYNC-3',
        );
        record(
          'remaining.a1-refresh-3',
          'A1 installs the delivered epoch 3',
          true,
          await a1.service.refreshKeys(hid),
          'W6 refreshKeys',
        );
        record(
          'remaining.a1-decrypts-3',
          'A1 applies the epoch-3 op',
          true,
          (await a1.sync()).contains(e3.opId),
          'SB-SYNC-3',
        );

        // -------------------------------------------------------------
        // Client side: the scheduler's failure owner reacts exactly as
        // HouseholdRuntime._recoverFrom (household_runtime.dart:119-152)
        // does for 403/404; the runtime itself needs native crypto and an
        // AuthController, so its documented branch is composed here.
        stage = 'client-membership-loss';
        var engines = 0;
        var relayFailure = '';
        String? decision;
        final scheduler = SyncScheduler(
          engineFor: (budget) async {
            final state = await m1.service.localState();
            if (state.activeHouseholdId == null) return null;
            engines++;
            return m1.engine();
          },
          onFailure: (budget, error) async {
            if (error is! RelayFailure) return SyncRecovery.none;
            relayFailure = error.kind.name;
            if (error.kind != RelayFailureKind.forbidden &&
                error.kind != RelayFailureKind.notFound) {
              return SyncRecovery.none;
            }
            final lost = await m1.service.reconcileMemberships(
              beforeErase: () async {
                if (!budget.locked) budget.lock();
              },
            );
            decision = lost.contains(hid) ? 'stop' : 'none';
            return lost.contains(hid) ? SyncRecovery.stop : SyncRecovery.none;
          },
        );
        addTearDown(scheduler.dispose);
        scheduler.attach(m1.budget);
        final deadline = DateTime.now().add(const Duration(seconds: 30));
        while (decision == null && DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        record(
          'client.relay-failure',
          'M1 RelayEngine round fails with the not-member failure',
          RelayFailureKind.notFound.name,
          relayFailure,
          'openapi.yaml:224/:426 404 -> RelayFailureKind.notFound',
        );
        await Future<void>.delayed(const Duration(milliseconds: 300));
        // Locking the budget before the erase (as the runtime does) detaches
        // it from the scheduler, which then drops the stale round's outcome:
        // the scheduler ends idle with no budget, not in `stopped`.
        record(
          'client.scheduler-stopped',
          'The failure owner decides stop and the scheduler ends detached '
              '(phase ${scheduler.phase.name})',
          true,
          decision == 'stop' &&
              scheduler.budget == null &&
              (scheduler.phase == SyncPhase.stopped ||
                  scheduler.phase == SyncPhase.idle),
          'lib/sync/sync_scheduler.dart SyncRecovery.stop and _budgetChanged '
              '(locked -> _detach)',
        );
        final m1State = await m1.service.localState();
        final m1Root = await m1.vault.readDevice();
        record(
          'client.loss-detected',
          'M1 erased the household binding and journals and kept a '
              'MembershipLoss notice',
          true,
          m1State.activeHouseholdId == null &&
              !m1State.households.containsKey(hid) &&
              m1State.losses.any((l) => l.householdId == hid) &&
              m1.budget.locked &&
              [
                'relayOutbox',
                'relayInbox',
                'relaySignerCache',
              ].every((n) => !((m1Root[n] as Map?)?.containsKey(hid) ?? false)),
          'W6 reconcileMemberships (RN membershipWatch.ts:295-401)',
        );
        final before = engines;
        scheduler.resumed();
        await scheduler.trigger();
        await Future<void>.delayed(const Duration(milliseconds: 300));
        record(
          'client.no-further-rounds',
          'No sync round is scheduled after the stop',
          before,
          engines,
          'lib/sync/sync_scheduler.dart trigger() returns when stopped',
        );
        stage = 'done';
      } catch (error) {
        await writeEvidence('error', error);
        rethrow;
      }
      final failed = results.where((r) => r.verdict == 'fail').toList();
      await writeEvidence(failed.isEmpty ? 'pass' : 'fail');
      expect([
        for (final r in failed) '${r.id}: ${r.expected} != ${r.observed}',
      ], isEmpty);
    },
    skip: enabled ? false : 'Set SYMPLY_GATE_API_BASE to the isolated stand.',
    timeout: const Timeout(Duration(minutes: 12)),
  );
}
