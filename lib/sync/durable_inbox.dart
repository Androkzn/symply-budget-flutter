import '../domain/budget.dart';
import '../vault/encrypted_vault.dart';
import 'crypto.dart';
import 'relay_api.dart';

class InboxFailure implements Exception {
  const InboxFailure(this.code);
  final String code;
  @override
  String toString() => 'InboxFailure: $code';
}

enum InboxRejection { invalidSignature, invalidOperation, contextMismatch }

class QuarantinedRelayOp {
  const QuarantinedRelayOp(this.row, this.reason);
  final RelayOp row;
  final InboxRejection reason;
}

/// Retains fetched ciphertext before advancing its mailbox cursor. Unknown
/// authors/epochs remain pending; the sync boundary authenticates/decrypts them.
/// Acknowledgement follows a durable ledger merge, so a crash between those
/// writes replays an idempotent operation rather than losing an unapplied row.
class DurableInbox {
  DurableInbox({
    required this.vault,
    required this.householdId,
    required this.deviceId,
    required this.memberId,
  }) {
    if (![householdId, deviceId, memberId].every(isUuid)) {
      throw const InboxFailure('inbox.context');
    }
  }
  final EncryptedVault vault;
  final String householdId, deviceId, memberId;
  static const _namespace = 'relayInbox';

  Future<int> cursor() async =>
      _state(await vault.readDevice())['after'] as int;

  Future<List<RelayOp>> pending() async {
    final state = _state(await vault.readDevice());
    final rows =
        (state['pending'] as Map<String, dynamic>).values.map(_row).toList()
          ..sort((a, b) => a.seq.compareTo(b.seq));
    return List.unmodifiable(rows);
  }

  Future<List<QuarantinedRelayOp>> quarantined() async {
    final state = _state(await vault.readDevice());
    return List.unmodifiable(
      (state['quarantined'] as Map<String, dynamic>).values.map((value) {
        final row = value as Map;
        return QuarantinedRelayOp(
          _row(row['row']),
          InboxRejection.values.byName(row['reason'] as String),
        );
      }),
    );
  }

  /// [after] must be the cursor used for this request. Mailbox gaps are valid;
  /// lastSeq is the final returned row, or after for an empty page.
  Future<void> stage(RelayPage page, {required int after}) async {
    if (after < 0 || after > maxKeyEpoch || page.ops.length > 500) {
      throw const InboxFailure('inbox.page');
    }
    var previous = after;
    final ids = <String>{};
    final incoming = <Map<String, Object?>>[];
    for (final row in page.ops) {
      final encoded = _encode(row);
      _row(encoded);
      if (row.seq <= previous || !ids.add(row.sealed.opId)) {
        throw const InboxFailure('inbox.page');
      }
      previous = row.seq;
      incoming.add(encoded);
    }
    if (page.lastSeq != previous || (page.hasMore && page.ops.isEmpty)) {
      throw const InboxFailure('inbox.page');
    }
    await vault.updateDevice((root) {
      final state = _state(root);
      if (state['after'] != after) {
        throw const InboxFailure('inbox.cursor_changed');
      }
      final pending = state['pending'] as Map<String, dynamic>;
      for (final row in incoming) {
        pending['${row['seq']}'] = row;
      }
      state['after'] = page.lastSeq;
      final journals = _journals(root);
      journals[householdId] = state;
      return {...root, _namespace: journals};
    });
  }

  /// The caller must authenticate the row and author first. Merely receiving or
  /// decrypting a row is insufficient: the exact operation must already exist
  /// in the encrypted ledger committed by BudgetController.mergeRemote.
  Future<void> acknowledge(RelayOp row, BudgetOp operation) async {
    if (operation.opId != row.sealed.opId ||
        operation.deviceId != row.authorDeviceId) {
      throw const InboxFailure('inbox.operation');
    }
    await vault.updateDevice((root) {
      final state = _state(root);
      _requirePending(state, row);
      final ledger = BudgetState.fromJson(
        Map<String, Object?>.from(root['ledger'] as Map),
      );
      if (!ledger.operations.any(
        (stored) =>
            canonicalJson(stored.toJson()) == canonicalJson(operation.toJson()),
      )) {
        throw const InboxFailure('inbox.operation_not_durable');
      }
      (state['pending'] as Map).remove('${row.seq}');
      return root;
    });
  }

  /// Invalid authenticated input retains its opaque bytes for diagnosis. No
  /// arbitrary exception text or decrypted content is accepted as a reason.
  Future<void> quarantine(RelayOp row, InboxRejection reason) =>
      vault.updateDevice((root) {
        final state = _state(root);
        _requirePending(state, row);
        (state['pending'] as Map).remove('${row.seq}');
        (state['quarantined'] as Map)['${row.seq}'] = {
          'row': _encode(row),
          'reason': reason.name,
        };
        return root;
      });

  void _requirePending(Map<String, dynamic> state, RelayOp row) {
    final stored = (state['pending'] as Map)['${row.seq}'];
    if (stored == null ||
        canonicalJson(stored) != canonicalJson(_encode(row))) {
      throw const InboxFailure('inbox.row_changed');
    }
  }

  Map<String, dynamic> _journals(Map<String, dynamic> root) {
    final value = root[_namespace];
    if (value == null) return <String, dynamic>{};
    if (value is! Map<String, dynamic> || value.keys.any((id) => !isUuid(id))) {
      throw const InboxFailure('inbox.corrupted');
    }
    return value;
  }

  Map<String, dynamic> _state(Map<String, dynamic> root) {
    if (root['version'] != 1 ||
        root['deviceId'] != deviceId ||
        root['memberId'] != memberId ||
        root['ledger'] is! Map) {
      throw const InboxFailure('inbox.context');
    }
    final value = _journals(root)[householdId];
    if (value == null) {
      return {
        'v': 1,
        'deviceId': deviceId,
        'memberId': memberId,
        'after': 0,
        'pending': <String, dynamic>{},
        'quarantined': <String, dynamic>{},
      };
    }
    if (value is! Map<String, dynamic> ||
        value['v'] != 1 ||
        value['deviceId'] != deviceId ||
        value['memberId'] != memberId ||
        value['after'] is! int ||
        (value['after'] as int) < 0 ||
        (value['after'] as int) > maxKeyEpoch) {
      throw const InboxFailure('inbox.corrupted');
    }
    final seen = <int>{};
    for (final name in ['pending', 'quarantined']) {
      final rows = value[name];
      if (rows is! Map<String, dynamic>) {
        throw const InboxFailure('inbox.corrupted');
      }
      for (final entry in rows.entries) {
        final item = entry.value;
        final row = _row(
          name == 'pending'
              ? item
              : item is Map
              ? item['row']
              : null,
        );
        if (entry.key != '${row.seq}' ||
            row.seq > (value['after'] as int) ||
            !seen.add(row.seq)) {
          throw const InboxFailure('inbox.corrupted');
        }
        if (name == 'quarantined' &&
            (item is! Map ||
                !InboxRejection.values.any((r) => r.name == item['reason']))) {
          throw const InboxFailure('inbox.corrupted');
        }
      }
    }
    return value;
  }

  Map<String, Object?> _encode(RelayOp row) => {
    'seq': row.seq,
    'authorDeviceId': row.authorDeviceId,
    'sealed': row.sealed.toJson(),
  };

  RelayOp _row(Object? value) {
    try {
      final map = value as Map;
      final seq = map['seq'];
      final author = map['authorDeviceId'];
      final sealed = SealedOpUpload.fromJson(
        Map<String, Object?>.from(map['sealed'] as Map),
      );
      if (seq is! int ||
          seq < 1 ||
          seq > maxKeyEpoch ||
          author is! String ||
          !isUuid(author) ||
          !isUuid(sealed.opId) ||
          sealed.payload.length > sealedPayloadMaxChars) {
        throw const InboxFailure('inbox.corrupted');
      }
      final bytes = fromBase64Url(sealed.payload);
      if (bytes.length < 92 || bytes.length > sealedPayloadMaxBytes) {
        throw const InboxFailure('inbox.corrupted');
      }
      return RelayOp(sealed, seq, author);
    } catch (_) {
      throw const InboxFailure('inbox.corrupted');
    }
  }
}
