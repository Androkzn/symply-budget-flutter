/// UI-free household provisioning, invite, join, approval and switching.
///
/// Governing: SB-HH-1 (create/switch subject to roles), SB-HH-2 (invites
/// expire, single use), SB-HH-3 (owner approval; keys only to the approved
/// device), SB-SYNC-3 (the approved device receives every retained epoch).
///
/// Durable state lives in the encrypted device vault under
/// [HouseholdService.namespace]. Household keys live only in the per-household
/// [DurableOutbox] journal. Nothing here logs; failures carry a stable kind
/// only, never tokens, invite secrets, keys or financial content.
///
/// Callers that hold a [BudgetController] for the active ledger MUST lock and
/// rebuild it from the vault after [HouseholdService.switchTo] or a completed
/// join: a stale controller would persist the previous household's ledger.
library;

import 'dart:async';

import '../auth/auth.dart';
import '../domain/budget.dart';
import '../sync/crypto.dart';
import '../sync/durable_outbox.dart';
import '../sync/relay_api.dart';
import '../vault/encrypted_vault.dart';

enum HouseholdFailureKind {
  /// The vault is locked. Nothing was read, sent or written.
  locked,

  /// Local encrypted storage is unavailable, corrupted or bound elsewhere.
  storage,
  unavailable,
  unauthenticated,
  throttled,

  /// Client role check (mirrors the server's 403) or a server 403.
  notOwner,

  /// This device is not an active member of the household (or it is unknown).
  notMember,

  /// The current budget is already bound to a household.
  alreadyBound,

  /// A household creation is unresolved; call [HouseholdService.resumeSetup].
  setupPending,

  /// createHousehold may or may not have succeeded. It is never re-sent
  /// automatically; [HouseholdService.resumeSetup] reconciles by listing.
  setupOutcomeUnknown,

  /// Reconciliation found more than one candidate household; nothing adopted.
  setupAmbiguous,

  /// No unresolved household creation exists.
  noPendingSetup,
  inviteExpired,
  inviteUsed,
  inviteInvalid,

  /// This device already waits on a join request.
  joinPending,
  joinRequestNotFound,

  /// The local keyring does not match the household's current epoch.
  keysOutOfDate,

  /// A member removal or key rotation for this household has not finished.
  /// The removal itself may already be effective on the server; call
  /// [HouseholdService.resumeRotation] (it also runs before each sync round).
  rotationPending,

  /// The relay refused to let this account leave because the household would
  /// be left without an owner (HTTP 409).
  lastOwner,

  /// Delivered keys are not addressed to this device, come from an
  /// unauthorized sender, or do not authenticate. Nothing was installed.
  keyDeliveryRejected,
  conflict,
  invalidInput,
  invalidResponse,
  unexpected,
}

/// Stable diagnostics only.
class HouseholdFailure implements Exception {
  const HouseholdFailure(this.kind);
  final HouseholdFailureKind kind;
  @override
  String toString() => 'HouseholdFailure: ${kind.name}';
}

enum HouseholdRole { owner, adult }

HouseholdRole _role(String value) =>
    value == 'OWNER' ? HouseholdRole.owner : HouseholdRole.adult;
String _wireRole(HouseholdRole role) =>
    role == HouseholdRole.owner ? 'OWNER' : 'ADULT';

class HouseholdSummary {
  const HouseholdSummary({
    required this.id,
    required this.role,
    required this.isActive,
    required this.hasKeysOnDevice,
  });
  final String id;
  final HouseholdRole role;
  final bool isActive;

  /// Keys are installed here, so [HouseholdService.switchTo] can select it.
  final bool hasKeysOnDevice;
}

/// Shown once to the owner. The secret and code are never stored locally.
class InviteTicket {
  const InviteTicket({
    required this.id,
    required this.householdId,
    required this.code,
    required this.secret,
    required this.expiresAt,
  });
  final String id, householdId, code, secret;
  final DateTime expiresAt;
  @override
  String toString() => 'InviteTicket($id)';
}

class PendingJoin {
  const PendingJoin(this.householdId, this.requestId);
  final String householdId, requestId;
}

/// The wire contract offers the invitee no read of its own join request:
/// a rejected request is indistinguishable from a pending one, so a rejected
/// invitee keeps seeing [pending] until it calls [HouseholdService.cancelJoin].
enum JoinStatus { none, pending, approved }

/// "That household is gone from this device, and here is why." Persisted in
/// the vault (RN e112797 membershipWatch.ts:129-142) because the household it
/// describes is gone and nothing else can re-derive it; kept for 30 days.
class MembershipLoss {
  const MembershipLoss(this.householdId, this.at);
  final String householdId;
  final DateTime at;
}

class LocalHouseholdState {
  const LocalHouseholdState({
    required this.activeHouseholdId,
    required this.households,
    required this.setupPending,
    required this.pendingJoin,
    required this.hasPersonalBudget,
    this.losses = const [],
    this.rotationsPending = const {},
  });

  /// Households this account was removed from (or left from another device)
  /// and whose local copy was therefore erased. Newest first.
  final List<MembershipLoss> losses;

  /// Households whose member removal / key rotation has not finished.
  final Set<String> rotationsPending;

  /// Null: the current ledger is the unbound personal budget.
  final String? activeHouseholdId;
  final Map<String, HouseholdRole> households;
  final bool setupPending;
  final PendingJoin? pendingJoin;

  /// True when the personal (unbound) budget is active or parked locally.
  final bool hasPersonalBudget;
}

class HouseholdService {
  HouseholdService({
    required this.vault,
    required AuthenticatedRelay relay,
    required this.deviceId,
    required this.memberId,
    required this.agree,
    this.clock = _utcNow,
  }) : relay = relay.forIdentity(userId: memberId, deviceId: deviceId) {
    if (!isUuid(deviceId) || !isUuid(memberId)) {
      throw const HouseholdFailure(HouseholdFailureKind.invalidInput);
    }
  }

  static const namespace = 'householdBindings';
  static const _personal = 'personal';

  final EncryptedVault vault;
  final AuthenticatedRelay relay;
  final String deviceId, memberId;

  /// Native ECDH by device handle. This device's agreement handle is
  /// [deviceId], the same convention as the outbox signing handle.
  final NativeAgree agree;

  /// Timestamps loss notices and expires them after [lossNoticeTtl].
  final DateTime Function() clock;
  static DateTime _utcNow() => DateTime.now().toUtc();
  Future<void> _tail = Future<void>.value();

  // ---------------------------------------------------------------- local --

  Future<LocalHouseholdState> localState() => _guard(() async {
    final b = await _read();
    final join = b['join'] as Map<String, dynamic>?;
    return LocalHouseholdState(
      activeHouseholdId: b['active'] as String?,
      households: Map.unmodifiable({
        for (final entry in (b['households'] as Map<String, dynamic>).entries)
          entry.key: _role((entry.value as Map)['role'] as String),
      }),
      setupPending: b['setup'] != null,
      pendingJoin: join == null
          ? null
          : PendingJoin(
              join['householdId'] as String,
              join['requestId'] as String,
            ),
      hasPersonalBudget:
          b['active'] == null ||
          (b['parked'] as Map<String, dynamic>).containsKey(_personal),
      losses: List.unmodifiable(_liveLosses(b)),
      rotationsPending: Set.unmodifiable(
        ((b['rotations'] as Map<String, dynamic>?) ?? const {}).keys,
      ),
    );
  });

  static const lossNoticeTtl = Duration(days: 30);

  List<MembershipLoss> _liveLosses(Map<String, dynamic> b) {
    final now = clock();
    return [
      for (final row in (b['losses'] as List?) ?? const [])
        if (now.difference(DateTime.parse((row as Map)['at'] as String)) <
            lossNoticeTtl)
          MembershipLoss(
            row['householdId'] as String,
            DateTime.parse(row['at'] as String),
          ),
    ];
  }

  /// The member has read the loss notice.
  Future<void> dismissLoss(String householdId) => _exclusive(() async {
    await _read();
    await _update((root, b) {
      final losses = (b['losses'] as List?) ?? const [];
      b['losses'] = [
        for (final row in losses)
          if ((row as Map)['householdId'] != householdId) row,
      ];
    });
  });

  /// Households the server lists for this member, marked with local state.
  Future<List<HouseholdSummary>> listHouseholds() => _guard(() async {
    final b = await _read();
    final local = b['households'] as Map<String, dynamic>;
    final remote = await relay.households();
    return List.unmodifiable(
      remote.map(
        (h) => HouseholdSummary(
          id: h.id,
          role: _role(h.role),
          isActive: b['active'] == h.id,
          hasKeysOnDevice: local.containsKey(h.id),
        ),
      ),
    );
  });

  /// Durably select a household whose keys are on this device, or `null` for
  /// the personal budget. Local only, so it works offline. Each ledger is
  /// parked, never overwritten.
  Future<void> switchTo(String? householdId) => _exclusive(() async {
    final b = await _read();
    if (b['active'] == householdId) return;
    final parked = b['parked'] as Map<String, dynamic>;
    if (householdId == null
        ? !parked.containsKey(_personal)
        : !(b['households'] as Map).containsKey(householdId)) {
      throw const HouseholdFailure(HouseholdFailureKind.notMember);
    }
    if (!parked.containsKey(householdId ?? _personal)) {
      throw const HouseholdFailure(HouseholdFailureKind.storage);
    }
    await _update((root, b) {
      if (b['active'] == householdId) return;
      _activate(root, b, householdId, fresh: false);
    });
  });

  // ---------------------------------------------------------- provisioning --

  /// Create a household for the current unbound budget, keep its epoch-1 key
  /// durably, upload this device's own envelope and bind the budget.
  ///
  /// The POST carries no idempotency key, so a failed POST is never repeated:
  /// a durable pending-setup record is kept and [resumeSetup] reconciles it.
  Future<HouseholdSummary> provision() => _exclusive(() async {
    final b = await _read();
    if (b['active'] != null) {
      throw const HouseholdFailure(HouseholdFailureKind.alreadyBound);
    }
    if (b['setup'] != null) {
      throw const HouseholdFailure(HouseholdFailureKind.setupPending);
    }
    if (b['join'] != null) {
      throw const HouseholdFailure(HouseholdFailureKind.joinPending);
    }
    final known = await relay.households();
    await _update((root, b) {
      if (b['active'] != null || b['setup'] != null) throw _storage;
      b['setup'] = {
        'state': 'creating',
        'known': [for (final h in known) h.id],
      };
    });
    final RelayHousehold created;
    try {
      created = await relay.createHousehold();
    } catch (_) {
      throw const HouseholdFailure(HouseholdFailureKind.setupOutcomeUnknown);
    }
    return _finishSetup(created);
  });

  /// Reconcile an unresolved creation by listing households first. Returns
  /// null (and clears the record) when no household was created; the caller
  /// may then call [provision] again explicitly.
  Future<HouseholdSummary?> resumeSetup() => _exclusive(() async {
    final b = await _read();
    final setup = b['setup'] as Map<String, dynamic>?;
    if (setup == null) {
      throw const HouseholdFailure(HouseholdFailureKind.noPendingSetup);
    }
    final listed = await relay.households();
    if (setup['state'] == 'created') {
      final id = setup['householdId'] as String;
      final match = listed.where((h) => h.id == id).toList();
      if (match.isEmpty) {
        throw const HouseholdFailure(HouseholdFailureKind.notMember);
      }
      return _finishSetup(match.single);
    }
    final known = (setup['known'] as List).toSet();
    final local = b['households'] as Map<String, dynamic>;
    final candidates = listed
        .where(
          (h) =>
              h.role == 'OWNER' &&
              h.currentKeyEpoch == 1 &&
              h.lastSeq == 0 &&
              !known.contains(h.id) &&
              !local.containsKey(h.id),
        )
        .toList();
    if (candidates.length > 1) {
      throw const HouseholdFailure(HouseholdFailureKind.setupAmbiguous);
    }
    if (candidates.isEmpty) {
      await _update((root, b) {
        if ((b['setup'] as Map?)?['state'] != 'creating') throw _storage;
        b['setup'] = null;
      });
      return null;
    }
    return _finishSetup(candidates.single);
  });

  Future<HouseholdSummary> _finishSetup(RelayHousehold household) async {
    if (household.role != 'OWNER' || household.currentKeyEpoch != 1) {
      throw const HouseholdFailure(HouseholdFailureKind.invalidResponse);
    }
    await _update((root, b) {
      final setup = b['setup'] as Map<String, dynamic>?;
      if (setup == null ||
          (setup['state'] == 'created' &&
              setup['householdId'] != household.id)) {
        throw _storage;
      }
      b['setup'] = {'state': 'created', 'householdId': household.id};
    });
    final outbox = _outbox(household.id);
    HouseholdKey key;
    try {
      final ring = await outbox.keyring();
      final current = currentHdk(ring);
      if (current == null || current.epoch != 1) throw _storage;
      key = current;
    } on OutboxFailure catch (error) {
      if (error.code != 'outbox.not_initialized') rethrow;
      // First attempt for this household: nothing was uploaded yet, so a new
      // key cannot conflict with any delivered envelope.
      key = await generateHdk(1);
      await outbox.initialize(key);
    }
    final own = _ownDevice(await relay.members(household.id));
    final envelope = await wrapHdkForDevice(
      hdk: key,
      householdId: household.id,
      recipientDeviceId: deviceId,
      senderAgreementKeyHandle: deviceId,
      recipientAgreementPublicKey: own.agreementPublicKey,
      agree: agree,
    );
    // Stored idempotently per recipient + epoch; safe to repeat on resume.
    await relay.uploadEnvelopes(household.id, [envelope]);
    await _update((root, b) {
      final setup = b['setup'] as Map<String, dynamic>?;
      if (b['active'] != null ||
          setup?['state'] != 'created' ||
          setup?['householdId'] != household.id) {
        throw _storage;
      }
      (b['households'] as Map<String, dynamic>)[household.id] = {
        'role': 'OWNER',
        _seen: _snapshot(1, [deviceId]),
      };
      b['setup'] = null;
      // The current budget becomes the household's ledger, unchanged.
      b['active'] = household.id;
    });
    return HouseholdSummary(
      id: household.id,
      role: HouseholdRole.owner,
      isActive: true,
      hasKeysOnDevice: true,
    );
  }

  // --------------------------------------------------------------- invites --

  Future<InviteTicket> createInvite(String householdId) => _guard(() async {
    await _requireOwner(householdId);
    final invite = await relay.createInvite(householdId);
    return InviteTicket(
      id: invite.id,
      householdId: householdId,
      code: invite.code!,
      secret: invite.secret!,
      expiresAt: invite.expiresAt,
    );
  }, invite: true);

  Future<void> revokeInvite(String householdId, String inviteId) =>
      _guard(() async {
        await _requireOwner(householdId);
        await relay.revokeInvite(householdId, inviteId);
      }, invite: true);

  // ------------------------------------------------------------------ join --

  /// Exactly one of [code] or [secret]. Creates a pending join request for
  /// THIS device; no keys or history are available until owner approval.
  Future<PendingJoin> acceptInvite({String? code, String? secret}) =>
      _exclusive(() async {
        final b = await _read();
        if (b['join'] != null) {
          throw const HouseholdFailure(HouseholdFailureKind.joinPending);
        }
        if ((code == null) == (secret == null)) {
          throw const HouseholdFailure(HouseholdFailureKind.inviteInvalid);
        }
        final request = await relay.acceptInvite(code: code, secret: secret);
        if (request.device.id != deviceId ||
            request.userId != memberId ||
            request.status != 'PENDING') {
          throw const HouseholdFailure(HouseholdFailureKind.invalidResponse);
        }
        await _update((root, b) {
          if (b['join'] != null) throw _storage;
          b['join'] = {
            'householdId': request.householdId,
            'requestId': request.id,
          };
        });
        return PendingJoin(request.householdId, request.id);
      }, invite: true);

  /// Polls membership. On approval it fetches this device's envelopes only,
  /// verifies and installs every epoch, then binds and activates the
  /// household with a fresh ledger (the personal budget stays parked).
  Future<JoinStatus> joinStatus() => _exclusive(() async {
    final b = await _read();
    final join = b['join'] as Map<String, dynamic>?;
    if (join == null) return JoinStatus.none;
    final householdId = join['householdId'] as String;
    final listed = (await relay.households())
        .where((h) => h.id == householdId)
        .toList();
    if (listed.isEmpty) return JoinStatus.pending;
    return await _completeJoin(listed.single, join['requestId'] as String)
        ? JoinStatus.approved
        : JoinStatus.pending;
  });

  /// Local only: forget a join that will not complete (e.g. rejected).
  /// Installs nothing and leaves every ledger untouched.
  Future<void> cancelJoin() => _exclusive(() async {
    await _read();
    await _update((root, b) => b['join'] = null);
  });

  Future<bool> _completeJoin(RelayHousehold household, String requestId) async {
    final envelopes = await relay.envelopes(household.id);
    if (envelopes.isEmpty) return false;
    // Never install (or even unwrap) a key addressed to another device.
    if (envelopes.any((e) => e.upload.recipientDeviceId != deviceId)) {
      throw const HouseholdFailure(HouseholdFailureKind.keyDeliveryRejected);
    }
    final directory = await relay.members(household.id);
    final keys = await _unwrapDelivered(household, envelopes, directory);
    final current = keys[household.currentKeyEpoch];
    if (current == null) return false;
    final outbox = _outbox(household.id);
    await outbox.initialize(current);
    for (final key in keys.values) {
      if (key.epoch != current.epoch) await outbox.installHistoricalKey(key);
    }
    await _update((root, b) {
      final join = b['join'] as Map<String, dynamic>?;
      if (join?['householdId'] != household.id ||
          join?['requestId'] != requestId) {
        throw _storage;
      }
      (b['households'] as Map<String, dynamic>)[household.id] = {
        'role': household.role,
        // An owner device starts watching for revoked devices from here.
        if (household.role == 'OWNER')
          _seen: _snapshot(household.currentKeyEpoch, _deviceIds(directory)),
      };
      b['join'] = null;
      _activate(root, b, household.id, fresh: true);
    });
    return true;
  }

  /// Verify and unwrap envelopes delivered to THIS device. Each must come from
  /// an active device of an OWNER (or of this same member), be addressed to
  /// this device, and not exceed the household's current epoch. Envelopes for
  /// epochs at or below [above] are skipped (already installed).
  Future<Map<int, HouseholdKey>> _unwrapDelivered(
    RelayHousehold household,
    List<RelayEnvelope> envelopes,
    List<RelayMember> directory, {
    int above = 0,
  }) async {
    // Never install (or even unwrap) a key addressed to another device.
    if (envelopes.any((e) => e.upload.recipientDeviceId != deviceId)) {
      throw const HouseholdFailure(HouseholdFailureKind.keyDeliveryRejected);
    }
    _ownDevice(directory);
    final senders = <String, ({RelayMember member, RelayDevice device})>{
      for (final member in directory)
        for (final device in member.devices)
          device.id: (member: member, device: device),
    };
    final keys = <int, HouseholdKey>{};
    for (final envelope in envelopes) {
      if (envelope.upload.keyEpoch <= above) continue;
      final sender = senders[envelope.senderDeviceId];
      if (sender == null ||
          (sender.member.role != 'OWNER' && sender.member.userId != memberId) ||
          envelope.upload.keyEpoch > household.currentKeyEpoch ||
          keys.containsKey(envelope.upload.keyEpoch)) {
        throw const HouseholdFailure(HouseholdFailureKind.keyDeliveryRejected);
      }
      try {
        keys[envelope.upload.keyEpoch] = await unwrapHdk(
          envelope: envelope.upload,
          householdId: household.id,
          recipientAgreementKeyHandle: deviceId,
          senderAgreementPublicKey: sender.device.agreementPublicKey,
          agree: agree,
        );
      } on CryptoError {
        throw const HouseholdFailure(HouseholdFailureKind.keyDeliveryRejected);
      }
    }
    return keys;
  }

  /// A device that missed a rotation (TRD §8 Revoke: "re-fetches envelopes
  /// before pushing"): install every newer delivered epoch and activate the
  /// household's current one. Returns false when the keyring is already
  /// current. Fails with [HouseholdFailureKind.keysOutOfDate] when no envelope
  /// for the current epoch was delivered to this device (e.g. it was revoked).
  Future<bool> refreshKeys(String householdId) => _exclusive(() async {
    final b = await _read();
    if (!(b['households'] as Map).containsKey(householdId)) {
      throw const HouseholdFailure(HouseholdFailureKind.notMember);
    }
    // The owner device finishing its own rotation activates through it.
    if (_rotations(b).containsKey(householdId)) return false;
    return _installDelivered(householdId);
  });

  Future<bool> _installDelivered(String householdId) async {
    final household = await relay.household(householdId);
    final outbox = _outbox(householdId);
    final local = currentHdk(await outbox.keyring())!.epoch;
    if (household.currentKeyEpoch <= local) return false;
    final keys = await _unwrapDelivered(
      household,
      await relay.envelopes(householdId),
      await relay.members(householdId),
      above: local,
    );
    final current = keys[household.currentKeyEpoch];
    if (current == null) {
      throw const HouseholdFailure(HouseholdFailureKind.keysOutOfDate);
    }
    await outbox.stageKey(current);
    await outbox.activateKey(current.epoch);
    for (final key in keys.values) {
      if (key.epoch != current.epoch) await outbox.installHistoricalKey(key);
    }
    return true;
  }

  // ----------------------------------------------- leave, removal, rotation --

  /// SB-HH-1 leave (self). Ends this account's membership on the relay FIRST;
  /// only a confirmed end (204, or 404 = already not a member) erases this
  /// device's copy of the household: its ledger, keys, queues and signer
  /// cache, in one vault transaction. Any other outcome deletes nothing.
  /// Reference: RN e112797 BudgetHouseholdEditScreen.tsx:360-391 (server half
  /// first, 404 counts as done, 409 last owner, offline deletes nothing) and
  /// :411-426 (then the local copy is erased).
  ///
  /// Leaving the active household lands on the parked personal budget, or a
  /// fresh empty one when none is parked (RN membershipWatch.ts:460-468).
  /// Callers MUST stop sync for the household first and rebuild the budget
  /// controller afterwards.
  Future<void> leave(String householdId) => _exclusive(() async {
    final b = await _read();
    if (!(b['households'] as Map).containsKey(householdId)) {
      throw const HouseholdFailure(HouseholdFailureKind.notMember);
    }
    try {
      await relay.removeMember(householdId, memberId);
    } on RelayFailure catch (error) {
      switch (error.kind) {
        case RelayFailureKind.notFound:
          break; // Already not a member: finish the local half.
        case RelayFailureKind.conflict:
          throw const HouseholdFailure(HouseholdFailureKind.lastOwner);
        default:
          rethrow;
      }
    }
    await _update((root, b) => _forget(root, b, householdId));
  });

  /// RN e112797 membershipWatch.ts:295-401. A household bound on this device
  /// and missing from a SUCCESSFUL listing of this account's households is a
  /// membership that ended (removed by an owner, or left from another
  /// device). Only that evidence is accepted: a 403/404 on one household
  /// merely triggers this check, and a failed listing removes nothing. A
  /// revoked device whose membership stands stays listed and is untouched.
  ///
  /// Each ended household's local copy is erased exactly as [leave] does and
  /// a persisted [MembershipLoss] notice is written in the same transaction.
  /// [beforeErase] runs only when something will be erased (e.g. to lock the
  /// in-memory budget so it cannot persist a stale ledger). Returns the ids.
  Future<List<String>> reconcileMemberships({
    Future<void> Function()? beforeErase,
  }) => _exclusive(() async {
    final b = await _read();
    final local = (b['households'] as Map<String, dynamic>).keys.toList();
    if (local.isEmpty) return const <String>[];
    final listed = {for (final h in await relay.households()) h.id};
    final lost = local.where((id) => !listed.contains(id)).toList();
    if (lost.isEmpty) return const <String>[];
    await beforeErase?.call();
    final at = clock().toUtc().toIso8601String();
    await _update((root, b) {
      for (final id in lost) {
        if (!(b['households'] as Map).containsKey(id)) continue;
        _forget(root, b, id);
        b['losses'] = [
          {'householdId': id, 'at': at},
          for (final row in (b['losses'] as List?) ?? const [])
            if ((row as Map)['householdId'] != id) row,
        ];
      }
    });
    return List.unmodifiable(lost);
  });

  /// SB-HH-5 owner removal, then the mandatory key rotation (TRD §8 Revoke,
  /// TR-CRYPTO-3). A durable rotation record is written BEFORE the DELETE, so
  /// a crash or unknown outcome at any step resumes through
  /// [resumeRotation] (also run before every sync round). Throws
  /// [HouseholdFailureKind.rotationPending] when the member is gone but the
  /// rotation could not complete yet.
  Future<void> removeMember(String householdId, String userId) => _exclusive(
    () async {
      await _requireOwner(householdId);
      if (!isUuid(userId) || userId == memberId) {
        throw const HouseholdFailure(HouseholdFailureKind.invalidInput);
      }
      if (_rotations(await _read()).containsKey(householdId)) {
        throw const HouseholdFailure(HouseholdFailureKind.rotationPending);
      }
      await _update((root, b) {
        final rotations = _rotations(b);
        if (rotations.containsKey(householdId)) throw _storage;
        rotations[householdId] = {'state': 'removing', 'removed': userId};
        b['rotations'] = rotations;
      });
      try {
        await relay.removeMember(householdId, userId);
      } on RelayFailure catch (error) {
        if (error.kind == RelayFailureKind.forbidden ||
            error.kind == RelayFailureKind.conflict ||
            error.kind == RelayFailureKind.invalidInput) {
          // Refused: nothing changed on the server, so nothing to rotate.
          await _update((root, b) => _rotations(b).remove(householdId));
          rethrow;
        }
        // notFound: already gone. Anything else: unknown, resumed later.
        if (error.kind != RelayFailureKind.notFound) {
          throw const HouseholdFailure(HouseholdFailureKind.rotationPending);
        }
      }
      await _setRotation(householdId, {'state': 'rotating', 'removed': userId});
      await _rotateOrPending(householdId);
    },
  );

  /// Finish an unresolved removal/rotation. No-op without one.
  Future<void> resumeRotation(String householdId) => _exclusive(() async {
    if (!_rotations(await _read()).containsKey(householdId)) return;
    await _requireOwner(householdId);
    await _rotateOrPending(householdId);
  });

  /// SB-HH-5 device revocation: "Member/device revocation stops future
  /// delivery and rotates the household key epoch". revokeDevice is
  /// self-scoped and does not rotate (openapi :139-142), and only an OWNER may
  /// advance the epoch (:187-189), so the owner device that notices the
  /// revocation rotates (TRD §8 Revoke). Run on every sync round, after
  /// [resumeRotation].
  ///
  /// This owner device remembers the active devices it last saw at the
  /// current epoch (seeded at provision/join, widened every round). A device
  /// gone from listMembers ("Active members and their active devices",
  /// :217) starts the same durable rotation as [removeMember], wrapping only
  /// the devices still listed. When the server epoch moved past the snapshot,
  /// another owner device already rotated and took its own snapshot, so this
  /// one only re-baselines: the rotation happens once. Returns true when a
  /// rotation ran. No-op (no network) for a non-owner.
  ///
  /// Assumption (RN e112797 rotates on the revoking device,
  /// controlPlaneClient.ts revokeLocalFirstDevice; this contract lets a
  /// non-owner revoke its own device but not rotate): detection by the owner
  /// is the smallest client behaviour the contract allows.
  Future<bool> rotateAfterDeviceRevocation(String householdId) =>
      _exclusive(() async {
        final b = await _read();
        final row = (b['households'] as Map<String, dynamic>)[householdId];
        if (row == null) {
          throw const HouseholdFailure(HouseholdFailureKind.notMember);
        }
        if ((row as Map)['role'] != 'OWNER') return false;
        if (_rotations(b).containsKey(householdId)) return false;
        final directory = await relay.members(householdId);
        final active = _deviceIds(directory);
        final household = await relay.household(householdId);
        final local = currentHdk(await _outbox(householdId).keyring())!.epoch;
        final seen = row[_seen] as Map?;
        final epoch = household.currentKeyEpoch;
        if (seen == null || seen['epoch'] != epoch || local != epoch) {
          // First look, or rotated elsewhere: re-baseline once caught up.
          if (local == epoch) await _setSnapshot(householdId, epoch, active);
          return false;
        }
        final known = (seen['ids'] as List).cast<String>().toSet();
        if (known.difference(active).isEmpty) {
          if (!known.containsAll(active)) {
            await _setSnapshot(householdId, epoch, {...known, ...active});
          }
          return false;
        }
        await _update((root, b) {
          final rotations = _rotations(b);
          if (rotations.containsKey(householdId)) throw _storage;
          rotations[householdId] = {'state': 'rotating'};
        });
        await _rotateOrPending(householdId);
        return true;
      });

  Future<void> _setSnapshot(String householdId, int epoch, Set<String> ids) =>
      _update((root, b) {
        final row = (b['households'] as Map<String, dynamic>)[householdId];
        if (row is! Map) throw _storage;
        row[_seen] = _snapshot(epoch, ids);
      });

  static const _seen = 'devices';
  static Map<String, dynamic> _snapshot(int epoch, Iterable<String> ids) => {
    'epoch': epoch,
    'ids': ids.toSet().toList()..sort(),
  };
  static Set<String> _deviceIds(List<RelayMember> directory) => {
    for (final member in directory)
      for (final device in member.devices) device.id,
  };

  /// The key for [epoch] that an OWNER device delivered to THIS device, if
  /// any. Lets racing owner devices converge on one key per epoch.
  Future<HouseholdKey?> _deliveredKey(
    String householdId,
    int epoch,
    List<RelayMember> directory,
  ) async {
    final owners = <String, RelayDevice>{
      for (final member in directory)
        if (member.role == 'OWNER')
          for (final device in member.devices) device.id: device,
    };
    for (final envelope in await relay.envelopes(householdId)) {
      if (envelope.upload.keyEpoch != epoch ||
          envelope.upload.recipientDeviceId != deviceId) {
        continue;
      }
      final sender = owners[envelope.senderDeviceId];
      if (sender == null) {
        throw const HouseholdFailure(HouseholdFailureKind.keyDeliveryRejected);
      }
      try {
        return await unwrapHdk(
          envelope: envelope.upload,
          householdId: householdId,
          recipientAgreementKeyHandle: deviceId,
          senderAgreementPublicKey: sender.agreementPublicKey,
          agree: agree,
        );
      } on CryptoError {
        throw const HouseholdFailure(HouseholdFailureKind.keyDeliveryRejected);
      }
    }
    return null;
  }

  Future<bool> _sameKey(HouseholdKey a, HouseholdKey b) async =>
      toBase64Url(await exportHdkRaw(a)) == toBase64Url(await exportHdkRaw(b));

  Future<void> _rotateOrPending(String householdId) async {
    try {
      await _rotate(householdId);
    } on HouseholdFailure catch (error) {
      if (error.kind == HouseholdFailureKind.locked ||
          error.kind == HouseholdFailureKind.storage) {
        rethrow;
      }
      throw const HouseholdFailure(HouseholdFailureKind.rotationPending);
    } on VaultException {
      rethrow;
    } on OutboxFailure {
      rethrow;
    } catch (_) {
      throw const HouseholdFailure(HouseholdFailureKind.rotationPending);
    }
  }

  /// Steps, each resumable: (1) confirm the member is gone (re-sending the
  /// idempotent DELETE if still listed); (2) stage the next-epoch key durably
  /// before anything is wrapped with it; (3) upload envelopes for every
  /// remaining active device (idempotent per recipient + epoch); (4) advance
  /// the server epoch, re-reading the household when the outcome is unknown;
  /// (5) only then activate locally. Old epochs stay in the keyring.
  Future<void> _rotate(String householdId) async {
    var record = _rotations(await _read())[householdId] as Map;
    final removed = record['removed'] as String?;
    if (record['state'] == 'removing') {
      final directory = await relay.members(householdId);
      if (directory.any((m) => m.userId == removed)) {
        try {
          await relay.removeMember(householdId, removed!);
        } on RelayFailure catch (error) {
          if (error.kind != RelayFailureKind.notFound) rethrow;
        }
      }
      await _setRotation(householdId, {
        'state': 'rotating',
        'removed': ?removed,
      });
      record = _rotations(await _read())[householdId] as Map;
    }
    final outbox = _outbox(householdId);
    final local = currentHdk(await outbox.keyring())!.epoch;
    var household = await relay.household(householdId);
    var epoch = record['epoch'] as int?;
    if (epoch == null) {
      if (removed == null && household.currentKeyEpoch > local) {
        // Device revocation: another owner device rotated after this one saw
        // the revocation (the epoch matched then), so its envelopes exclude
        // the revoked device. Install that epoch instead of a second one.
        for (final staged in (await outbox.stagedKeys()).keys) {
          if (staged > local) await outbox.discardStagedKey(staged);
        }
        await _installDelivered(householdId);
        await _update((root, b) => _rotations(b).remove(householdId));
        return;
      }
      if (household.currentKeyEpoch != local) {
        throw const HouseholdFailure(HouseholdFailureKind.keysOutOfDate);
      }
      epoch = local + 1;
      // A crash after staging but before recording reuses the staged key.
      // Otherwise adopt a key another owner device already delivered for
      // this epoch, so racing owner devices converge on one key.
      if (!(await outbox.stagedKeys()).containsKey(epoch)) {
        await outbox.stageKey(
          await _deliveredKey(
                householdId,
                epoch,
                await relay.members(householdId),
              ) ??
              await generateHdk(epoch),
        );
      }
      await _setRotation(householdId, {
        'state': 'rotating',
        'removed': ?removed,
        'epoch': epoch,
      });
    }
    if (local >= epoch) {
      // Activated before a crash; only the record was left behind.
      await _update((root, b) => _rotations(b).remove(householdId));
      return;
    }
    final key = (await outbox.stagedKeys())[epoch];
    if (key == null) throw _storage;
    var directory = await relay.members(householdId);
    if (household.currentKeyEpoch == epoch - 1) {
      if (removed != null && directory.any((m) => m.userId == removed)) {
        throw const HouseholdFailure(HouseholdFailureKind.conflict);
      }
      _ownDevice(directory);
      final envelopes = <KeyEnvelopeUpload>[
        for (final member in directory)
          for (final device in member.devices)
            await wrapHdkForDevice(
              hdk: key,
              householdId: householdId,
              recipientDeviceId: device.id,
              senderAgreementKeyHandle: deviceId,
              recipientAgreementPublicKey: device.agreementPublicKey,
              agree: agree,
            ),
      ];
      for (var i = 0; i < envelopes.length; i += 64) {
        await relay.uploadEnvelopes(
          householdId,
          envelopes.sublist(i, (i + 64).clamp(0, envelopes.length)),
        );
      }
      try {
        household = await relay.advanceEpoch(householdId, epoch);
      } on RelayFailure catch (error) {
        if (error.kind != RelayFailureKind.unavailable &&
            error.kind != RelayFailureKind.invalidResponse &&
            error.kind != RelayFailureKind.conflict) {
          rethrow;
        }
        // Unknown outcome (or a refusal that may hide an applied advance):
        // the server's epoch decides. Still behind → rethrow, resume later.
        household = await relay.household(householdId);
        if (household.currentKeyEpoch != epoch) rethrow;
        directory = await relay.members(householdId);
      }
    }
    if (household.currentKeyEpoch != epoch) {
      // Another owner device rotated differently; never activate a key the
      // server did not confirm.
      throw const HouseholdFailure(HouseholdFailureKind.conflict);
    }
    // Racing owner devices: the key delivered to this device is the one the
    // server kept (envelopes are idempotent per recipient + epoch), so a
    // losing device adopts the winner's key instead of activating its own.
    final delivered = await _deliveredKey(householdId, epoch, directory);
    if (delivered != null && !await _sameKey(delivered, key)) {
      await outbox.discardStagedKey(epoch);
      await outbox.stageKey(delivered);
    }
    await outbox.activateKey(epoch);
    final wrapped = _deviceIds(directory);
    await _update((root, b) {
      _rotations(b).remove(householdId);
      final row = (b['households'] as Map<String, dynamic>)[householdId];
      if (row is Map && row['role'] == 'OWNER') {
        row[_seen] = _snapshot(epoch!, wrapped);
      }
    });
  }

  Future<void> _setRotation(String householdId, Map<String, dynamic> value) =>
      _update((root, b) {
        final rotations = _rotations(b);
        if (!rotations.containsKey(householdId)) throw _storage;
        rotations[householdId] = value;
      });

  Map<String, dynamic> _rotations(Map<String, dynamic> b) =>
      (b['rotations'] ??= <String, dynamic>{}) as Map<String, dynamic>;

  /// Erase every local trace of [householdId] within one vault transaction.
  void _forget(
    Map<String, dynamic> root,
    Map<String, dynamic> b,
    String householdId,
  ) {
    final households = b['households'] as Map<String, dynamic>;
    final parked = b['parked'] as Map<String, dynamic>;
    if (households.remove(householdId) == null) throw _storage;
    if (b['active'] == householdId) {
      root['ledger'] =
          parked.remove(_personal) ?? BudgetState.fold([]).toJson();
      b['active'] = null;
    } else {
      parked.remove(householdId);
    }
    _rotations(b).remove(householdId);
    for (final name in const [
      'relayOutbox',
      'relayInbox',
      'relaySignerCache',
    ]) {
      final journals = root[name];
      if (journals == null) continue;
      if (journals is! Map) throw _storage;
      journals.remove(householdId);
    }
  }

  // -------------------------------------------------------------- approval --

  Future<List<RelayJoinRequest>> listJoinRequests(String householdId) =>
      _guard(() async {
        await _requireOwner(householdId);
        final requests = await relay.joinRequests(householdId);
        return List.unmodifiable(
          requests.where(
            (r) => r.status == 'PENDING' && r.householdId == householdId,
          ),
        );
      });

  /// Wraps the current and every historical key for the requesting device's
  /// server-listed agreement key, resolved again here by [requestId].
  Future<RelayJoinRequest> approveJoinRequest(
    String householdId,
    String requestId,
  ) => _guard(() async {
    await _requireOwner(householdId);
    final request = (await relay.joinRequests(householdId))
        .where(
          (r) =>
              r.id == requestId &&
              r.householdId == householdId &&
              r.status == 'PENDING',
        )
        .toList();
    if (request.isEmpty) {
      throw const HouseholdFailure(HouseholdFailureKind.joinRequestNotFound);
    }
    final device = request.single.device;
    if (device.id == deviceId) {
      throw const HouseholdFailure(HouseholdFailureKind.invalidInput);
    }
    final household = await relay.household(householdId);
    final ring = await _outbox(householdId).keyring();
    final current = currentHdk(ring);
    if (current == null ||
        current.epoch != household.currentKeyEpoch ||
        ring.length > 64) {
      throw const HouseholdFailure(HouseholdFailureKind.keysOutOfDate);
    }
    final epochs = ring.keys.toList()..sort();
    final envelopes = <KeyEnvelopeUpload>[
      for (final epoch in epochs)
        await wrapHdkForDevice(
          hdk: ring[epoch]!,
          householdId: householdId,
          recipientDeviceId: device.id,
          senderAgreementKeyHandle: deviceId,
          recipientAgreementPublicKey: device.agreementPublicKey,
          agree: agree,
        ),
    ];
    return relay.approve(householdId, requestId, envelopes);
  });

  Future<void> rejectJoinRequest(String householdId, String requestId) =>
      _guard(() async {
        await _requireOwner(householdId);
        await relay.reject(householdId, requestId);
      });

  // -------------------------------------------------------------- internals --

  static const _storage = HouseholdFailure(HouseholdFailureKind.storage);

  DurableOutbox _outbox(String householdId) => DurableOutbox(
    vault: vault,
    householdId: householdId,
    deviceId: deviceId,
    memberId: memberId,
  );

  RelayDevice _ownDevice(List<RelayMember> directory) {
    final own = directory
        .where((m) => m.userId == memberId)
        .expand((m) => m.devices)
        .where((d) => d.id == deviceId)
        .toList();
    if (own.length != 1) {
      throw const HouseholdFailure(HouseholdFailureKind.notMember);
    }
    return own.single;
  }

  Future<void> _requireOwner(String householdId) async {
    final entry = (await _read())['households'][householdId];
    if (entry == null) {
      throw const HouseholdFailure(HouseholdFailureKind.notMember);
    }
    if ((entry as Map)['role'] != _wireRole(HouseholdRole.owner)) {
      throw const HouseholdFailure(HouseholdFailureKind.notOwner);
    }
  }

  /// Park the active ledger and load [target]'s. Within a vault transaction.
  void _activate(
    Map<String, dynamic> root,
    Map<String, dynamic> b,
    String? target, {
    required bool fresh,
  }) {
    final parked = b['parked'] as Map<String, dynamic>;
    final from = (b['active'] as String?) ?? _personal;
    final to = target ?? _personal;
    if (parked.containsKey(from)) throw _storage;
    final restored = parked.remove(to);
    if (restored == null && !fresh) throw _storage;
    if (restored != null && fresh) throw _storage;
    parked[from] = root['ledger'];
    root['ledger'] = restored ?? BudgetState.fold([]).toJson();
    b['active'] = target;
  }

  Future<Map<String, dynamic>> _read() async =>
      _bindings(await vault.readDevice());

  Future<void> _update(
    void Function(Map<String, dynamic> root, Map<String, dynamic> b) change,
  ) => vault.updateDevice((root) {
    final b = _bindings(root);
    change(root, b);
    return {...root, namespace: b};
  });

  Map<String, dynamic> _bindings(Map<String, dynamic> root) {
    if (root['version'] != 1 ||
        root['deviceId'] != deviceId ||
        root['memberId'] != memberId ||
        root['ledger'] is! Map) {
      throw _storage;
    }
    final value = root[namespace];
    if (value == null) {
      return {
        'v': 1,
        'active': null,
        'households': <String, dynamic>{},
        'parked': <String, dynamic>{},
        'setup': null,
        'join': null,
      };
    }
    if (value is! Map<String, dynamic> ||
        value['v'] != 1 ||
        value['households'] is! Map<String, dynamic> ||
        value['parked'] is! Map<String, dynamic>) {
      throw _storage;
    }
    final households = value['households'] as Map<String, dynamic>;
    for (final entry in households.entries) {
      final row = entry.value;
      if (!isUuid(entry.key) ||
          row is! Map ||
          !const {'OWNER', 'ADULT'}.contains(row['role'])) {
        throw _storage;
      }
      final seen = row[_seen];
      if (seen != null &&
          (seen is! Map ||
              seen['epoch'] is! int ||
              (seen['epoch'] as int) < 1 ||
              seen['ids'] is! List ||
              !(seen['ids'] as List).every(isUuid))) {
        throw _storage;
      }
    }
    final active = value['active'];
    if (active != null &&
        (active is! String || !households.containsKey(active))) {
      throw _storage;
    }
    final parked = value['parked'] as Map<String, dynamic>;
    for (final entry in parked.entries) {
      if ((entry.key != _personal && !households.containsKey(entry.key)) ||
          entry.value is! Map ||
          entry.key == (active ?? _personal)) {
        throw _storage;
      }
    }
    final setup = value['setup'];
    if (setup != null &&
        !(setup is Map &&
            ((setup['state'] == 'creating' && setup['known'] is List) ||
                (setup['state'] == 'created' &&
                    isUuid(setup['householdId']))))) {
      throw _storage;
    }
    final join = value['join'];
    if (join != null &&
        !(join is Map &&
            isUuid(join['householdId']) &&
            isUuid(join['requestId']))) {
      throw _storage;
    }
    final rotations = value['rotations'];
    if (rotations != null) {
      if (rotations is! Map<String, dynamic>) throw _storage;
      for (final entry in rotations.entries) {
        final row = entry.value;
        if (!households.containsKey(entry.key) ||
            row is! Map ||
            !const {'removing', 'rotating'}.contains(row['state']) ||
            (row['removed'] != null && !isUuid(row['removed'])) ||
            (row['state'] == 'removing' && row['removed'] == null) ||
            (row['epoch'] != null &&
                (row['epoch'] is! int || (row['epoch'] as int) < 2))) {
          throw _storage;
        }
      }
    }
    final losses = value['losses'];
    if (losses != null) {
      if (losses is! List) throw _storage;
      for (final row in losses) {
        if (row is! Map ||
            !isUuid(row['householdId']) ||
            row['at'] is! String ||
            DateTime.tryParse(row['at'] as String) == null) {
          throw _storage;
        }
      }
    }
    return value;
  }

  /// Serializes this service's local mutations; network calls never overlap
  /// with another provisioning/join step of the same service.
  Future<T> _exclusive<T>(Future<T> Function() action, {bool invite = false}) {
    final result = _tail.then((_) => _guard(action, invite: invite));
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<T> _guard<T>(
    Future<T> Function() action, {
    bool invite = false,
  }) async {
    try {
      return await action();
    } on HouseholdFailure {
      rethrow;
    } on VaultLocked {
      throw const HouseholdFailure(HouseholdFailureKind.locked);
    } on VaultException {
      throw _storage;
    } on OutboxFailure {
      throw _storage;
    } on RelayFailure catch (error) {
      throw HouseholdFailure(_relayKind(error.kind, invite: invite));
    } on CryptoError {
      throw const HouseholdFailure(HouseholdFailureKind.unexpected);
    } catch (_) {
      throw const HouseholdFailure(HouseholdFailureKind.unexpected);
    }
  }

  static HouseholdFailureKind _relayKind(
    RelayFailureKind kind, {
    required bool invite,
  }) => switch (kind) {
    RelayFailureKind.gone when invite => HouseholdFailureKind.inviteExpired,
    RelayFailureKind.conflict when invite => HouseholdFailureKind.inviteUsed,
    RelayFailureKind.notFound when invite => HouseholdFailureKind.inviteInvalid,
    RelayFailureKind.invalidInput when invite =>
      HouseholdFailureKind.inviteInvalid,
    RelayFailureKind.forbidden => HouseholdFailureKind.notOwner,
    RelayFailureKind.notFound => HouseholdFailureKind.notMember,
    RelayFailureKind.unauthenticated => HouseholdFailureKind.unauthenticated,
    RelayFailureKind.throttled => HouseholdFailureKind.throttled,
    RelayFailureKind.unavailable => HouseholdFailureKind.unavailable,
    RelayFailureKind.conflict => HouseholdFailureKind.conflict,
    RelayFailureKind.gone => HouseholdFailureKind.conflict,
    RelayFailureKind.invalidInput => HouseholdFailureKind.invalidInput,
    RelayFailureKind.invalidResponse => HouseholdFailureKind.invalidResponse,
  };
}
