import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'money.dart';
import 'operations.dart';
import 'projections.dart';
import 'state.dart';
import 'validation.dart';

export 'spending.dart';

/// One entity change inside an atomic [BudgetController.editBatch].
typedef BudgetEdit = ({
  EntityKind entity,
  String id,
  Map<String, Object?>? fields,
  bool delete,
});

/// Publishes edits only after their operation log has been durably encrypted.
class BudgetController extends ChangeNotifier {
  BudgetController({
    required BudgetState state,
    required this.deviceId,
    required this.memberId,
    required this.persist,
    DateTime Function()? now,
    String Function()? nextId,
  }) : _state = state,
       _now = now ?? DateTime.now,
       _nextId = nextId ?? newEntityId {
    _clock = HlcClock(deviceId);
    for (final op in state.operations) {
      _clock = _clock.receive(op.hlc, _now().millisecondsSinceEpoch).clock;
    }
  }

  final String deviceId;
  final String memberId;
  final Future<void> Function(Map<String, Object?>) persist;
  final DateTime Function() _now;
  final String Function() _nextId;
  BudgetState? _state;
  late HlcClock _clock;
  bool _saving = false;
  Completer<void>? _writeFinished;
  bool _disposed = false;
  bool get saving => _saving;
  bool get locked => _state == null;
  BudgetView get view => _requireState().view;
  List<BudgetOp> get operations => _requireState().operations;
  BudgetState _requireState() =>
      _state ?? (throw StateError('Budget is locked'));

  String get currentMonth => _now().toIso8601String().substring(0, 7);

  /// `YYYY-MM-DD` from the injected clock, for feature extensions.
  String get today => _now().toIso8601String().substring(0, 10);
  MonthSummary summary(String month) => monthSummary(view, month);

  Map<String, Object?> _snapshot(BudgetState state) => {
    'version': 1,
    'deviceId': deviceId,
    'memberId': memberId,
    'ledger': state.toJson(),
  };

  /// Next entity id from the injected generator, for feature extensions.
  String newId() => _nextId();

  Future<void> edit({
    required EntityKind entity,
    required String id,
    Map<String, Object?>? fields,
    bool delete = false,
  }) => editBatch([(entity: entity, id: id, fields: fields, delete: delete)]);

  /// Applies [edits] as consecutive operations committed in ONE durable write:
  /// all of them become visible together or none do (bulk actions, SB-BUD-2).
  Future<void> editBatch(List<BudgetEdit> edits) async {
    if (_saving) throw StateError('An edit is already being saved');
    final previous = _requireState();
    if (edits.isEmpty) return;
    var clock = _clock;
    final ops = <BudgetOp>[];
    for (final change in edits) {
      clock = clock.send(_now().millisecondsSinceEpoch);
      ops.add(
        BudgetOp(
          opId: _nextId(),
          hlc: clock.stamp,
          deviceId: deviceId,
          memberId: memberId,
          entity: change.entity,
          entityId: change.id,
          action: change.delete ? OpAction.delete : OpAction.upsert,
          fields: change.delete ? null : change.fields,
        ),
      );
    }
    final candidate = BudgetState.fold(ops, base: previous);
    if (candidate.view.invalid.isNotEmpty) {
      throw DomainException(candidate.view.invalid.expand((e) => e.errors));
    }
    _checkSpendingWrites(previous, candidate, edits);
    await _commit(candidate, clock);
  }

  /// Applies several upserts/deletes as one validated, durably saved write, so
  /// a multi-record change (e.g. "apply to the rest of the year") is all or
  /// nothing. Each record still gets its own operation and HLC stamp.
  Future<void> editMany(
    Iterable<
      ({
        EntityKind entity,
        String id,
        Map<String, Object?>? fields,
        bool delete,
      })
    >
    edits,
  ) => editBatch([
    for (final e in edits)
      (entity: e.entity, id: e.id, fields: e.fields, delete: e.delete),
  ]);

  /// Local writes must not introduce a relational spending violation. A
  /// violation already present (from a concurrent remote merge) does not block
  /// unrelated edits to the same row.
  void _checkSpendingWrites(
    BudgetState previous,
    BudgetState candidate,
    List<BudgetEdit> edits,
  ) {
    final ids = {
      for (final change in edits)
        if (change.entity == EntityKind.transaction && !change.delete)
          change.id,
    };
    if (ids.isEmpty) return;
    final before = {
      for (final t in previous.view.transactions)
        if (ids.contains(t.id)) t.id: t,
    };
    final errors = <ValidationError>[];
    for (final t in candidate.view.transactions) {
      if (!ids.contains(t.id) || t.deleted) continue;
      final known = {
        for (final e in validateSpendingWrite(before[t.id]?.fields ?? const {}))
          '$e',
      };
      errors.addAll(
        validateSpendingWrite(t.fields).where((e) => !known.contains('$e')),
      );
    }
    if (errors.isNotEmpty) throw DomainException(errors);
  }

  /// Merges authenticated operations supplied by the sync boundary. This method
  /// does not establish their author or signature authenticity.
  ///
  /// A relay checkpoint can be committed with the ledger in the same encrypted
  /// snapshot. Pending local edits finish first, so neither writer replaces a
  /// newer ledger with its earlier view. Failed writes leave both view and clock
  /// unchanged; the caller must retain its encrypted inbox for a later retry.
  Future<void> mergeRemote(
    Iterable<BudgetOp> remote, {
    Map<String, Object?> extraSnapshot = const {},
  }) async {
    const protected = {'version', 'deviceId', 'memberId', 'ledger'};
    if (extraSnapshot.keys.any(protected.contains)) {
      throw ArgumentError('Cannot replace budget snapshot identity or ledger');
    }
    final incoming = List<BudgetOp>.unmodifiable(remote);
    // Own checkpoint values across the asynchronous wait for a local write.
    final metadata = Map<String, Object?>.from(
      jsonDecode(jsonEncode(extraSnapshot)) as Map,
    );
    while (_saving) {
      await _writeFinished!.future;
    }
    final previous = _requireState();
    final candidate = BudgetState.fold(incoming, base: previous);
    if (candidate.view.invalid.isNotEmpty) {
      throw DomainException(candidate.view.invalid.expand((e) => e.errors));
    }
    final known = {
      for (final op in previous.operations) canonicalJson(op.toJson()),
    };
    var clock = _clock;
    for (final op in incoming) {
      if (known.add(canonicalJson(op.toJson()))) {
        clock = clock.receive(op.hlc, _now().millisecondsSinceEpoch).clock;
      }
    }
    // Claim the write synchronously after the wait, before another merger can
    // inspect the state. Local duplicate submissions retain their existing guard.
    await _commit(candidate, clock, extraSnapshot: metadata);
  }

  Future<void> _commit(
    BudgetState candidate,
    HlcClock clock, {
    Map<String, Object?> extraSnapshot = const {},
  }) async {
    _saving = true;
    final finished = _writeFinished = Completer<void>();
    try {
      notifyListeners();
      await persist({...extraSnapshot, ..._snapshot(candidate)});
      // A lock/disposal can occur while the encrypted write is pending.
      if (_state != null && !_disposed) {
        _state = candidate;
        _clock = clock;
      }
    } finally {
      _saving = false;
      _writeFinished = null;
      finished.complete();
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> addAccount(
    String name,
    Money opening, {
    String type = 'chequing',
  }) => edit(
    entity: EntityKind.account,
    id: _nextId(),
    fields: {
      'name': name.trim(),
      'type': type,
      'openingBalance': opening.toJson(),
      'archived': false,
    },
  );

  Future<void> addTransaction({
    required String kind,
    required Money amount,
    required String accountId,
    required String date,
    String? categoryId,
    String? toAccountId,
    String? payee,
    String? note,

    /// Expense detail ([expenseDetailFields]); null entries are omitted.
    Map<String, Object?> detail = const {},
  }) async {
    final accounts = view.accounts
        .where((a) => !a.archived)
        .map((a) => a.id)
        .toSet();
    if (!accounts.contains(accountId) ||
        (kind == 'transfer' && !accounts.contains(toAccountId))) {
      throw ArgumentError('Choose an active account');
    }
    if (kind != 'transfer' &&
        !view.categories.any((c) => c.id == categoryId && !c.archived)) {
      throw ArgumentError('Choose an active category');
    }
    await edit(
      entity: EntityKind.transaction,
      id: _nextId(),
      fields: {
        'kind': kind,
        'amount': amount.toJson(),
        'date': date,
        'accountId': accountId,
        'categoryId': ?categoryId,
        'toAccountId': ?toAccountId,
        if (payee != null && payee.isNotEmpty) 'payee': payee.trim(),
        if (note != null && note.isNotEmpty) 'note': note.trim(),
        for (final entry in detail.entries)
          if (entry.value != null) entry.key: entry.value,
      },
    );
  }

  void lock() {
    _state = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _state = null;
    _disposed = true;
    super.dispose();
  }
}

String newEntityId() {
  final random = Random.secure();
  final bytes = List.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}
