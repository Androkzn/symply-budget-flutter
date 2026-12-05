import '../auth/auth.dart';
import '../domain/budget.dart';
import '../domain/budget_controller.dart';
import '../vault/encrypted_vault.dart';
import 'crypto.dart';
import 'durable_inbox.dart';
import 'durable_outbox.dart';
import 'relay_api.dart';

class RelaySyncResult {
  const RelaySyncResult({
    required this.received,
    required this.applied,
    required this.quarantined,
    required this.deferred,
    required this.sent,
    required this.moreWork,
  });
  final int received, applied, quarantined, deferred, sent;
  final bool moreWork;
}

/// One explicitly bound household round. Provisioning/approval and key rotation
/// precede this service. Native callbacks are mandatory in the production
/// composition; the service never chooses a weaker verification backend.
///
/// Newly durable local operations are queued explicitly; [recover] rediscovers
/// durable unqueued ones after a restart. UI scheduling belongs to the owner;
/// an unavailable relay never rolls back
/// a local edit or automatically repeats an uncertain POST.
class RelayEngine {
  RelayEngine({
    required this.budget,
    required this.vault,
    required this.inbox,
    required this.outbox,
    required AuthenticatedRelay relay,
    required this.keyring,
    required this.sign,
    required this.verify,
    required this.onStorageUnavailable,
  }) : relay = relay.forIdentity(
         userId: budget.memberId,
         deviceId: budget.deviceId,
       ) {
    if (inbox.householdId != outbox.householdId ||
        inbox.deviceId != budget.deviceId ||
        outbox.deviceId != budget.deviceId ||
        inbox.memberId != budget.memberId ||
        outbox.memberId != budget.memberId ||
        !identical(inbox.vault, vault) ||
        !identical(outbox.vault, vault)) {
      throw const RelayFailure(RelayFailureKind.invalidInput);
    }
  }
  final BudgetController budget;
  final EncryptedVault vault;
  final DurableInbox inbox;
  final DurableOutbox outbox;
  final AuthenticatedRelay relay;
  final Future<Map<int, HouseholdKey>> Function() keyring;
  final NativeSign sign;
  final NativeVerify verify;
  final Future<void> Function() onStorageUnavailable;
  Future<RelaySyncResult>? _flight;
  Future<int>? _recovery;
  Future<void> _writes = Future<void>.value();
  String get householdId => inbox.householdId;

  /// Queue writers run one at a time so a startup recovery and a new local edit
  /// never race to reserve or seal the same operation.
  Future<T> _serialized<T>(Future<T> Function() action) {
    final result = _writes.then((_) => action());
    _writes = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<void> queue(Iterable<BudgetOp> operations) {
    final copy = List<BudgetOp>.of(operations);
    return _serialized(() => _queue(copy));
  }

  /// Startup/resume entry point. Re-reads the durable ledger (never the
  /// in-memory view) and queues own operations that have neither pending
  /// ciphertext nor a server receipt. Concurrent callers share one recovery;
  /// it never pulls, pushes, or repeats an uncertain POST. Returns the number of
  /// operations newly queued.
  Future<int> recover() {
    final existing = _recovery;
    if (existing != null) return existing;
    late Future<int> flight;
    flight = _serialized(_recover).whenComplete(() {
      if (identical(_recovery, flight)) _recovery = null;
    });
    return _recovery = flight;
  }

  Future<int> _recover() async {
    final List<BudgetOp> missing;
    final List<BudgetOp> stale;
    try {
      _open();
      final root = await vault.readDevice();
      _open();
      final ledger = root['ledger'];
      if (root['deviceId'] != budget.deviceId ||
          root['memberId'] != budget.memberId ||
          ledger is! Map) {
        throw const VaultCorrupted();
      }
      final persisted = BudgetState.fromJson(Map<String, Object?>.from(ledger));
      final known = await outbox.queuedOrAcknowledgedIds();
      _open();
      missing = persisted.operations
          .where(
            (op) =>
                op.deviceId == budget.deviceId &&
                op.memberId == budget.memberId &&
                !known.contains(op.opId),
          )
          .toList(growable: false);
      final staleIds = await outbox.staleOpIds();
      _open();
      stale = persisted.operations
          .where((op) => staleIds.contains(op.opId))
          .toList(growable: false);
    } catch (_) {
      await _storageFailure();
      rethrow;
    }
    if (missing.isNotEmpty) await _queue(missing);
    if (stale.isNotEmpty) await _queue(stale, reseal: true);
    return missing.length;
  }

  /// With [reseal], pending ciphertext from an epoch that a key rotation
  /// retired is re-encrypted under the current epoch (same opId, once).
  Future<void> _queue(List<BudgetOp> operations, {bool reseal = false}) async {
    try {
      for (final operation in operations) {
        _open();
        Future<List<int>> signer(String handle, List<int> message) async {
          _open();
          final signature = await sign(handle, message);
          _open();
          return signature;
        }

        if (reseal) {
          await outbox.reseal(operation, sign: signer);
        } else {
          await outbox.enqueue(operation, sign: signer);
        }
      }
    } catch (_) {
      // sealOp sanitizes callback failures. Preserve the owner's cancellation
      // outcome without exposing the native signer exception or retrying it.
      final closed = budget.locked;
      await _storageFailure();
      if (closed) throw const VaultLocked();
      rethrow;
    }
  }

  Future<RelaySyncResult> synchronize() {
    final existing = _flight;
    if (existing != null) return existing;
    late Future<RelaySyncResult> flight;
    flight = _run().whenComplete(() {
      if (identical(_flight, flight)) _flight = null;
    });
    return _flight = flight;
  }

  void _open() {
    if (budget.locked) throw const VaultLocked();
  }

  Future<RelaySyncResult> _run() async {
    try {
      _open();
      final directory = await _refreshDirectory();
      var received = 0;
      var more = false;
      // A bounded round yields to the app. The returned flag schedules another
      // round; it never changes the server cursor or truncates retained rows.
      for (var pageNumber = 0; pageNumber < 8; pageNumber++) {
        _open();
        final after = await inbox.cursor();
        _open();
        final page = await relay.pull(householdId, after: after);
        _open();
        await inbox.stage(page, after: after);
        received += page.ops.length;
        more = page.hasMore;
        if (!more) break;
      }
      final keys = await keyring();
      _open();
      final opened = <({RelayOp row, BudgetOp op})>[];
      var quarantined = 0;
      for (final row in await inbox.pending()) {
        _open();
        final author = directory[row.authorDeviceId];
        if (author == null || !keys.containsKey(row.sealed.keyEpoch)) continue;
        try {
          final operation = await openSealedOp(
            sealed: row.sealed,
            householdId: householdId,
            keyring: keys,
            authorSigningPublicKey: author.signingPublicKey,
            authorDeviceId: row.authorDeviceId,
            verify: verify,
          );
          _open();
          if (operation.memberId != author.memberId) {
            await inbox.quarantine(row, InboxRejection.contextMismatch);
            quarantined++;
          } else {
            opened.add((row: row, op: operation));
          }
        } on CryptoError catch (error) {
          if (error.code == 'crypto.unsupported_backend') rethrow;
          _open();
          await inbox.quarantine(
            row,
            error.code == 'seal.bad_signature'
                ? InboxRejection.invalidSignature
                : InboxRejection.invalidOperation,
          );
          quarantined++;
        }
      }
      var applied = 0;
      if (opened.isNotEmpty) {
        _open();
        var committed = false;
        try {
          await budget.mergeRemote(opened.map((entry) => entry.op));
          committed = true;
        } on DomainException {
          // A patch may precede its complete entity. Keep its ciphertext and
          // retry with later pages instead of manufacturing or discarding data.
        }
        if (committed) {
          for (final entry in opened) {
            _open();
            await inbox.acknowledge(entry.row, entry.op);
            applied++;
          }
        }
      }
      _open();
      final pending = await outbox.pending();
      final attempted = pending.take(500).toList(growable: false);
      var sent = 0;
      if (attempted.isNotEmpty) {
        _open();
        final receipt = await relay.push(householdId, attempted);
        _open();
        await outbox.acknowledge(attempted, receipt);
        sent = attempted.length;
      }
      return RelaySyncResult(
        received: received,
        applied: applied,
        quarantined: quarantined,
        deferred: (await inbox.pending()).length,
        sent: sent,
        moreWork: more || pending.length > attempted.length,
      );
    } catch (_) {
      await _storageFailure();
      rethrow;
    }
  }

  Future<void> _storageFailure() async {
    var storageAvailable = false;
    try {
      storageAvailable = await vault.status() == VaultStatus.unlocked;
    } catch (_) {
      // Fail closed on unavailable local storage.
    }
    if (!storageAvailable) {
      if (!budget.locked) budget.lock();
      await onStorageUnavailable();
    }
  }

  Future<Map<String, _Signer>> _refreshDirectory() async {
    final members = await relay.members(householdId);
    _open();
    final active = <String, _Signer>{};
    for (final member in members) {
      for (final device in member.devices) {
        if (active.containsKey(device.id)) {
          throw const RelayFailure(RelayFailureKind.invalidResponse);
        }
        importP256Spki(device.signingPublicKey);
        active[device.id] = _Signer(member.userId, device.signingPublicKey);
      }
    }
    if (active[budget.deviceId]?.memberId != budget.memberId) {
      throw const RelayFailure(RelayFailureKind.forbidden);
    }
    late Map<String, _Signer> retained;
    await vault.updateDevice((root) {
      if (root['version'] != 1 ||
          root['deviceId'] != budget.deviceId ||
          root['memberId'] != budget.memberId) {
        throw const VaultCorrupted();
      }
      final caches = root['relaySignerCache'];
      if (caches != null && caches is! Map<String, dynamic>) {
        throw const VaultCorrupted();
      }
      final journals = caches == null
          ? <String, dynamic>{}
          : caches as Map<String, dynamic>;
      final previous = journals[householdId];
      retained = <String, _Signer>{};
      if (previous != null) {
        if (previous is! Map ||
            previous['v'] != 1 ||
            previous['devices'] is! Map) {
          throw const VaultCorrupted();
        }
        for (final entry in (previous['devices'] as Map).entries) {
          final value = entry.value;
          if (entry.key is! String ||
              !isUuid(entry.key as String) ||
              value is! Map ||
              value['memberId'] is! String ||
              !isUuid(value['memberId'] as String) ||
              value['signingPublicKey'] is! String) {
            throw const VaultCorrupted();
          }
          importP256Spki(value['signingPublicKey'] as String);
          retained[entry.key as String] = _Signer(
            value['memberId'] as String,
            value['signingPublicKey'] as String,
          );
        }
      }
      for (final entry in active.entries) {
        final previous = retained[entry.key];
        if (previous != null &&
            (previous.memberId != entry.value.memberId ||
                previous.signingPublicKey != entry.value.signingPublicKey)) {
          throw const VaultCorrupted();
        }
        retained[entry.key] = entry.value;
      }
      journals[householdId] = {
        'v': 1,
        'devices': {
          for (final entry in retained.entries)
            entry.key: {
              'memberId': entry.value.memberId,
              'signingPublicKey': entry.value.signingPublicKey,
            },
        },
      };
      return {...root, 'relaySignerCache': journals};
    });
    return retained;
  }
}

class _Signer {
  const _Signer(this.memberId, this.signingPublicKey);
  final String memberId, signingPublicKey;
}
