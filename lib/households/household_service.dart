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

class LocalHouseholdState {
  const LocalHouseholdState({
    required this.activeHouseholdId,
    required this.households,
    required this.setupPending,
    required this.pendingJoin,
    required this.hasPersonalBudget,
  });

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
    );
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
    _ownDevice(directory);
    final senders = <String, ({RelayMember member, RelayDevice device})>{
      for (final member in directory)
        for (final device in member.devices)
          device.id: (member: member, device: device),
    };
    final keys = <int, HouseholdKey>{};
    for (final envelope in envelopes) {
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
      };
      b['join'] = null;
      _activate(root, b, household.id, fresh: true);
    });
    return true;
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
