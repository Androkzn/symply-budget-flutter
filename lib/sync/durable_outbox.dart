import 'dart:convert';

import 'package:cryptography/cryptography.dart';

import '../domain/budget.dart';
import '../vault/encrypted_vault.dart';
import 'crypto.dart';

class OutboxFailure implements Exception {
  const OutboxFailure(this.code);
  final String code;
  @override
  String toString() => 'OutboxFailure: $code';
}

/// Encrypted local queue, bound explicitly to one household/device/member.
/// No HTTP, membership inference or UI token access. Callers must authenticate
/// delivered keys and establish membership before binding a household.
///
/// Key use is durable before encryption; a crash or failed signature consumes
/// its reservation. This is a local counter, not a distributed household quota.
/// Local operations must already be in the durable ledger, so an interrupted
/// queue operation can be rediscovered after restart without losing the edit.
class DurableOutbox {
  DurableOutbox({
    required this.vault,
    required this.householdId,
    required this.deviceId,
    required this.memberId,
  }) {
    if (![householdId, deviceId, memberId].every(isUuid)) {
      throw const OutboxFailure('outbox.context');
    }
  }
  final EncryptedVault vault;
  final String householdId, deviceId, memberId;
  static const _namespace = 'relayOutbox';

  /// First-epoch provisioning only. Same-key retries preserve all usage and
  /// receipts; a different key/epoch requires the explicit keyring APIs.
  Future<void> initialize(HouseholdKey key) async {
    final raw = await exportHdkRaw(key);
    try {
      final encoded = toBase64Url(raw);
      await vault.updateDevice((root) {
        _context(root);
        final journals = _journals(root);
        if (journals.containsKey(householdId)) {
          final state = _state(root);
          if (state['epoch'] != key.epoch || state['key'] != encoded) {
            throw const OutboxFailure('outbox.key_conflict');
          }
          // Never reset the persisted encryption counter by reimporting a key.
          return root;
        }
        journals[householdId] = {
          'v': 1,
          'deviceId': deviceId,
          'memberId': memberId,
          'epoch': key.epoch,
          'key': encoded,
          'used': key.messagesUsed,
          'pending': <String, dynamic>{},
          'reservations': <String, dynamic>{},
          'receipts': <String, dynamic>{},
        };
        return {...root, _namespace: journals};
      });
    } finally {
      raw.fillRange(0, raw.length, 0);
    }
  }

  /// Persist a future key without activating it or exposing it to normal
  /// historical decryption. Same-key retries never reset consumed usage.
  Future<void> stageKey(HouseholdKey key) => _storeKey(key, historical: false);

  /// Install an authenticated late historical key without changing the current
  /// epoch. Callers establish key provenance and household membership first.
  Future<void> installHistoricalKey(HouseholdKey key) =>
      _storeKey(key, historical: true);

  Future<void> _storeKey(HouseholdKey key, {required bool historical}) async {
    final raw = await exportHdkRaw(key);
    try {
      final encoded = toBase64Url(raw);
      await vault.updateDevice((root) {
        final state = _state(root);
        final current = state['epoch'] as int;
        final keys = _keys(state);
        final previous = keys['${key.epoch}'];
        if (previous != null && (previous as Map)['key'] != encoded) {
          throw const OutboxFailure('outbox.key_conflict');
        }
        if ((historical && key.epoch > current) ||
            (!historical && key.epoch < current)) {
          throw const OutboxFailure('outbox.key_epoch');
        }
        if (previous == null) {
          keys['${key.epoch}'] = {
            'key': encoded,
            'used': key.messagesUsed,
            'confirmed': historical,
          };
        } else if (historical) {
          (previous as Map)['confirmed'] = true;
        }
        _retainKeys(state, keys);
        return root;
      });
    } finally {
      raw.fillRange(0, raw.length, 0);
    }
  }

  /// Drop a staged, never-activated key for a future [epoch] (a key rotation
  /// lost to another owner device). Nothing was sealed with it.
  Future<void> discardStagedKey(int epoch) => vault.updateDevice((root) {
    final state = _state(root);
    final keys = _keys(state);
    final staged = keys['$epoch'];
    if (epoch <= (state['epoch'] as int) ||
        staged is! Map ||
        staged['confirmed'] != false) {
      throw const OutboxFailure('outbox.activation');
    }
    keys.remove('$epoch');
    _retainKeys(state, keys);
    return root;
  });

  /// Activate an already-stored newer epoch ONLY after the caller confirms
  /// membership and server rekey authority. This local helper cannot prove it.
  /// Old keys, consumed usage, pending ciphertext and receipts are retained.
  Future<void> activateKey(int epoch) => vault.updateDevice((root) {
    final state = _state(root);
    final keys = _keys(state);
    final next = keys['$epoch'];
    if (epoch <= (state['epoch'] as int) || next is! Map) {
      throw const OutboxFailure('outbox.activation');
    }
    _retainKeys(state, keys);
    next['confirmed'] = true;
    state['epoch'] = epoch;
    state['key'] = next['key'];
    state['used'] = next['used'];
    return root;
  });

  /// Independent current/historical copies; excludes unconfirmed staged keys.
  Future<Map<int, HouseholdKey>> keyring() => _readKeys(staged: false);

  /// Explicit access to staged keys, including staged epochs skipped by a later
  /// activation. They remain unconfirmed until explicitly installed/activated.
  Future<Map<int, HouseholdKey>> stagedKeys() => _readKeys(staged: true);

  Future<Map<int, HouseholdKey>> _readKeys({required bool staged}) async {
    final state = _state(await vault.readDevice());
    final result = <int, HouseholdKey>{};
    for (final entry in _keys(state).entries) {
      final value = entry.value as Map;
      if (value['confirmed'] == staged) continue;
      final raw = fromBase64Url(value['key'] as String);
      try {
        result[int.parse(entry.key)] = await importHdkRaw(
          raw,
          int.parse(entry.key),
          messagesUsed: value['used'] as int,
        );
      } finally {
        raw.fillRange(0, raw.length, 0);
      }
    }
    return Map.unmodifiable(result);
  }

  /// Read-only startup discovery. Abandoned seals remain rediscoverable from
  /// the ledger: reservations alone are deliberately excluded. Never unlocks.
  Future<Set<String>> queuedOrAcknowledgedIds() async {
    final state = _state(await vault.readDevice());
    return Set.unmodifiable({
      ...(state['pending'] as Map<String, dynamic>).keys,
      ...(state['receipts'] as Map<String, dynamic>).keys,
    });
  }

  // Legacy v1 journals have only the mirrored current key. Materialize history
  // only on writes; reads of both representations leave ciphertext unchanged.
  Map<String, dynamic> _keys(Map<String, dynamic> state) =>
      state['keys'] as Map<String, dynamic>? ??
      {
        '${state['epoch']}': {
          'key': state['key'],
          'used': state['used'],
          'confirmed': true,
        },
      };

  void _retainKeys(Map<String, dynamic> state, Map<String, dynamic> keys) {
    for (final value in (state['reservations'] as Map).values) {
      final row = value as Map;
      row.putIfAbsent('epoch', () => state['epoch']);
    }
    state['keys'] = keys;
  }

  /// Returns null for an already acknowledged operation. Pending retries return
  /// the exact original payload; they do not sign again or charge another use.
  Future<SealedOpUpload?> enqueue(
    BudgetOp operation, {
    required NativeSign sign,
  }) async {
    if (operation.deviceId != deviceId || operation.memberId != memberId) {
      throw const OutboxFailure('outbox.author');
    }
    final digest = (await Sha256().hash(
      utf8.encode(canonicalJson(operation.toJson())),
    )).bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    SealedOpUpload? existing;
    var acknowledged = false;
    int? epoch, beforeUse, reservation;
    String? rawKey;
    await vault.updateDevice((root) {
      final state = _state(root);
      final ledger = BudgetState.fromJson(
        Map<String, Object?>.from(root['ledger'] as Map),
      );
      final stored = ledger.operations
          .where((op) => op.opId == operation.opId)
          .firstOrNull;
      if (stored == null ||
          canonicalJson(stored.toJson()) != canonicalJson(operation.toJson())) {
        throw const OutboxFailure('outbox.operation_not_durable');
      }
      final receipts = state['receipts'] as Map<String, dynamic>;
      final receipt = receipts[operation.opId];
      if (receipt != null) {
        if ((receipt as Map)['hash'] != digest) {
          throw const OutboxFailure('outbox.op_conflict');
        }
        acknowledged = true;
        return root;
      }
      final pending = state['pending'] as Map<String, dynamic>;
      final old = pending[operation.opId];
      if (old != null) {
        if ((old as Map)['hash'] != digest) {
          throw const OutboxFailure('outbox.op_conflict');
        }
        existing = _sealed(old['sealed']);
        if (existing!.keyEpoch != state['epoch']) {
          throw const OutboxFailure('outbox.reseal_required');
        }
        return root;
      }
      final reservations = state['reservations'] as Map<String, dynamic>;
      final abandoned = reservations[operation.opId];
      if (abandoned != null && (abandoned as Map)['hash'] != digest) {
        throw const OutboxFailure('outbox.op_conflict');
      }
      final used = state['used'] as int;
      if (used >= maxMessagesPerKey) {
        throw const OutboxFailure('outbox.key_budget_exhausted');
      }
      epoch = state['epoch'] as int;
      rawKey = state['key'] as String;
      beforeUse = used;
      reservation = used + 1;
      state['used'] = used + 1;
      if (state['keys'] != null) {
        (_keys(state)['$epoch'] as Map)['used'] = used + 1;
      }
      reservations[operation.opId] = {
        'hash': digest,
        'use': reservation,
        'epoch': epoch,
      };
      return root;
    });
    if (acknowledged) return null;
    if (existing != null) return existing;
    final raw = fromBase64Url(rawKey!);
    late HouseholdKey key;
    try {
      key = await importHdkRaw(raw, epoch!, messagesUsed: beforeUse!);
    } finally {
      raw.fillRange(0, raw.length, 0);
    }
    final sealed = await sealOp(
      op: operation,
      householdId: householdId,
      hdk: key,
      signingKeyHandle: deviceId,
      sign: sign,
    );
    await vault.updateDevice((root) {
      final state = _state(root);
      final reservations = state['reservations'] as Map<String, dynamic>;
      final current = reservations[operation.opId];
      if (state['epoch'] != epoch ||
          current is! Map ||
          current['hash'] != digest ||
          current['use'] != reservation) {
        throw const OutboxFailure('outbox.reservation_changed');
      }
      (state['pending'] as Map<String, dynamic>)[operation.opId] = {
        'hash': digest,
        'sealed': sealed.toJson(),
      };
      reservations.remove(operation.opId);
      return root;
    });
    return sealed;
  }

  /// Pending operations still sealed under an epoch older than the current
  /// one. After a key rotation the relay refuses them (stale epoch); each must
  /// be [reseal]ed exactly once before the next push.
  Future<Set<String>> staleOpIds() async {
    final state = _state(await vault.readDevice());
    final epoch = state['epoch'] as int;
    return Set.unmodifiable({
      for (final entry in (state['pending'] as Map<String, dynamic>).entries)
        if (_sealed((entry.value as Map)['sealed']).keyEpoch < epoch) entry.key,
    });
  }

  /// Re-encrypt and re-sign one pending old-epoch operation under the current
  /// epoch, keeping its opId (relay idempotency) and its content hash. The
  /// replacement is atomic: until it commits the old ciphertext stays queued.
  /// A pending row already on the current epoch is returned unchanged without
  /// signing again or charging another use, so a repeated call is a no-op.
  /// Returns null when the operation was acknowledged meanwhile.
  Future<SealedOpUpload?> reseal(
    BudgetOp operation, {
    required NativeSign sign,
  }) async {
    if (operation.deviceId != deviceId || operation.memberId != memberId) {
      throw const OutboxFailure('outbox.author');
    }
    final digest = await _digest(operation);
    SealedOpUpload? current;
    var acknowledged = false;
    int? epoch, beforeUse, reservation;
    String? rawKey;
    await vault.updateDevice((root) {
      final state = _state(root);
      final receipts = state['receipts'] as Map<String, dynamic>;
      if (receipts.containsKey(operation.opId)) {
        acknowledged = true;
        return root;
      }
      final pending = state['pending'] as Map<String, dynamic>;
      final old = pending[operation.opId];
      if (old == null) throw const OutboxFailure('outbox.not_pending');
      if ((old as Map)['hash'] != digest) {
        throw const OutboxFailure('outbox.op_conflict');
      }
      final sealed = _sealed(old['sealed']);
      if (sealed.keyEpoch == state['epoch']) {
        current = sealed;
        return root;
      }
      final used = state['used'] as int;
      if (used >= maxMessagesPerKey) {
        throw const OutboxFailure('outbox.key_budget_exhausted');
      }
      epoch = state['epoch'] as int;
      rawKey = state['key'] as String;
      beforeUse = used;
      reservation = used + 1;
      state['used'] = used + 1;
      final keys = _keys(state);
      (keys['$epoch'] as Map)['used'] = used + 1;
      _retainKeys(state, keys);
      (state['reservations'] as Map<String, dynamic>)[operation.opId] = {
        'hash': digest,
        'use': reservation,
        'epoch': epoch,
      };
      return root;
    });
    if (acknowledged) return null;
    if (current != null) return current;
    final raw = fromBase64Url(rawKey!);
    late HouseholdKey key;
    try {
      key = await importHdkRaw(raw, epoch!, messagesUsed: beforeUse!);
    } finally {
      raw.fillRange(0, raw.length, 0);
    }
    final sealed = await sealOp(
      op: operation,
      householdId: householdId,
      hdk: key,
      signingKeyHandle: deviceId,
      sign: sign,
    );
    await vault.updateDevice((root) {
      final state = _state(root);
      final reservations = state['reservations'] as Map<String, dynamic>;
      final held = reservations[operation.opId];
      final pending = state['pending'] as Map<String, dynamic>;
      final old = pending[operation.opId];
      if (state['epoch'] != epoch ||
          held is! Map ||
          held['hash'] != digest ||
          held['use'] != reservation ||
          old is! Map ||
          old['hash'] != digest ||
          _sealed(old['sealed']).keyEpoch >= epoch!) {
        throw const OutboxFailure('outbox.reservation_changed');
      }
      pending[operation.opId] = {'hash': digest, 'sealed': sealed.toJson()};
      reservations.remove(operation.opId);
      return root;
    });
    return sealed;
  }

  Future<String> _digest(BudgetOp operation) async =>
      (await Sha256().hash(utf8.encode(canonicalJson(operation.toJson()))))
          .bytes
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join();

  Future<int> usage() async => _state(await vault.readDevice())['used'] as int;

  Future<List<SealedOpUpload>> pending() async {
    final state = _state(await vault.readDevice());
    return List.unmodifiable(
      (state['pending'] as Map<String, dynamic>).values.map(
        (value) => _sealed((value as Map)['sealed']),
      ),
    );
  }

  /// Only exact attempted payloads with a complete, valid server receipt may be
  /// removed. Timeout/unknown response callers retain the original queue.
  Future<void> acknowledge(
    List<SealedOpUpload> attempted,
    Map<String, int> accepted,
  ) async {
    final ids = attempted.map((op) => op.opId).toSet();
    if (attempted.isEmpty ||
        ids.length != attempted.length ||
        accepted.length != ids.length ||
        !ids.every(accepted.containsKey) ||
        accepted.values.any((seq) => seq < 1) ||
        accepted.values.toSet().length != accepted.length) {
      throw const OutboxFailure('outbox.receipt');
    }
    await vault.updateDevice((root) {
      final state = _state(root);
      final pending = state['pending'] as Map<String, dynamic>;
      final receipts = state['receipts'] as Map<String, dynamic>;
      for (final sent in attempted) {
        final value = pending[sent.opId];
        if (value == null) {
          final previous = receipts[sent.opId];
          if (previous is! Map || previous['seq'] != accepted[sent.opId]) {
            throw const OutboxFailure('outbox.receipt');
          }
          continue;
        }
        final stored = _sealed((value as Map)['sealed']);
        if (stored.keyEpoch != sent.keyEpoch ||
            stored.payload != sent.payload) {
          throw const OutboxFailure('outbox.receipt');
        }
      }
      for (final sent in attempted) {
        final value = pending.remove(sent.opId);
        if (value != null) {
          receipts[sent.opId] = {
            'hash': (value as Map)['hash'],
            'seq': accepted[sent.opId],
          };
        }
      }
      return root;
    });
  }

  void _context(Map<String, dynamic> root) {
    if (root['version'] != 1 ||
        root['deviceId'] != deviceId ||
        root['memberId'] != memberId ||
        root['ledger'] is! Map) {
      throw const OutboxFailure('outbox.context');
    }
  }

  Map<String, dynamic> _journals(Map<String, dynamic> root) {
    final value = root[_namespace];
    if (value == null) return <String, dynamic>{};
    if (value is! Map<String, dynamic> || value.keys.any((id) => !isUuid(id))) {
      throw const OutboxFailure('outbox.corrupted');
    }
    return value;
  }

  Map<String, dynamic> _state(Map<String, dynamic> root) {
    _context(root);
    final value = _journals(root)[householdId];
    if (value == null) throw const OutboxFailure('outbox.not_initialized');
    if (value is! Map<String, dynamic> ||
        value['v'] != 1 ||
        value['deviceId'] != deviceId ||
        value['memberId'] != memberId) {
      throw const OutboxFailure('outbox.corrupted');
    }
    final epoch = value['epoch'], used = value['used'];
    if (epoch is! int ||
        epoch < 1 ||
        epoch > maxKeyEpoch ||
        used is! int ||
        used < 0 ||
        used > maxMessagesPerKey ||
        value['key'] is! String) {
      throw const OutboxFailure('outbox.corrupted');
    }
    try {
      final raw = fromBase64Url(value['key'] as String);
      try {
        if (raw.length != 32) throw const OutboxFailure('outbox.corrupted');
      } finally {
        raw.fillRange(0, raw.length, 0);
      }
    } catch (_) {
      throw const OutboxFailure('outbox.corrupted');
    }
    final storedKeys = value['keys'];
    if (value.containsKey('keys')) {
      if (storedKeys is! Map<String, dynamic>) {
        throw const OutboxFailure('outbox.corrupted');
      }
      for (final entry in storedKeys.entries) {
        final keyEpoch = int.tryParse(entry.key);
        final row = entry.value;
        if (keyEpoch == null ||
            keyEpoch < 1 ||
            keyEpoch > maxKeyEpoch ||
            '$keyEpoch' != entry.key ||
            row is! Map ||
            row['key'] is! String ||
            row['used'] is! int ||
            (row['used'] as int) < 0 ||
            (row['used'] as int) > maxMessagesPerKey ||
            row['confirmed'] is! bool ||
            (row['confirmed'] == true && keyEpoch > epoch)) {
          throw const OutboxFailure('outbox.corrupted');
        }
        try {
          final raw = fromBase64Url(row['key'] as String);
          try {
            if (raw.length != 32) throw const OutboxFailure('outbox.corrupted');
          } finally {
            raw.fillRange(0, raw.length, 0);
          }
        } catch (_) {
          throw const OutboxFailure('outbox.corrupted');
        }
      }
      final current = storedKeys['$epoch'];
      if (current is! Map ||
          current['key'] != value['key'] ||
          current['used'] != used ||
          current['confirmed'] != true) {
        throw const OutboxFailure('outbox.corrupted');
      }
    }
    final keys = _keys(value);
    for (final name in ['pending', 'reservations', 'receipts']) {
      final rows = value[name];
      if (rows is! Map<String, dynamic>) {
        throw const OutboxFailure('outbox.corrupted');
      }
      for (final entry in rows.entries) {
        final row = entry.value;
        if (!isUuid(entry.key) ||
            row is! Map ||
            row['hash'] is! String ||
            !RegExp(r'^[a-f0-9]{64}$').hasMatch(row['hash'] as String)) {
          throw const OutboxFailure('outbox.corrupted');
        }
        if (name == 'pending') {
          final sealed = _sealed(row['sealed']);
          final key = keys['${sealed.keyEpoch}'];
          if (sealed.opId != entry.key ||
              key is! Map ||
              key['confirmed'] != true) {
            throw const OutboxFailure('outbox.corrupted');
          }
        }
        if (name == 'reservations') {
          final reservedEpoch = row['epoch'] ?? epoch;
          final key = keys['$reservedEpoch'];
          if (reservedEpoch is! int ||
              key is! Map ||
              key['confirmed'] != true ||
              row['use'] is! int ||
              (row['use'] as int) < 1 ||
              (row['use'] as int) > (key['used'] as int)) {
            throw const OutboxFailure('outbox.corrupted');
          }
        }
        if (name == 'receipts' &&
            (row['seq'] is! int || (row['seq'] as int) < 1)) {
          throw const OutboxFailure('outbox.corrupted');
        }
      }
    }
    return value;
  }

  SealedOpUpload _sealed(Object? value) {
    try {
      final op = SealedOpUpload.fromJson(
        Map<String, Object?>.from(value as Map),
      );
      if (!isUuid(op.opId) || op.payload.length > sealedPayloadMaxChars) {
        throw const OutboxFailure('outbox.corrupted');
      }
      final bytes = fromBase64Url(op.payload);
      if (bytes.length < 92 || bytes.length > sealedPayloadMaxBytes) {
        throw const OutboxFailure('outbox.corrupted');
      }
      return op;
    } catch (_) {
      throw const OutboxFailure('outbox.corrupted');
    }
  }
}
