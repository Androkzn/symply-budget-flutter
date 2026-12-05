import 'money.dart';
import 'operations.dart';
import 'validation.dart';

int _compare(BudgetOp a, BudgetOp b) {
  final hlc = a.hlc.compareTo(b.hlc);
  return hlc != 0 ? hlc : a.opId.compareTo(b.opId);
}

class _Record {
  _Record(this.kind, this.id);
  final EntityKind kind;
  final String id;
  final fields = <String, ({Object? value, BudgetOp op})>{};
  BudgetOp? first, last, tombstone;

  /// The tombstone is absorbing: once any delete for this record is known, the
  /// record stays deleted whatever upserts arrive, earlier or later by HLC. RN
  /// e112797 packages/local-first/src/projection/projection.ts:28-32 ("delete
  /// wins ... a resurrect-on-later-edit rule cannot converge") and :1070-1084
  /// (an upsert, create included, on a tombstoned row is discarded). A row that
  /// must exist again is written under a new id, as RN does.
  bool get deleted => tombstone != null;
  void apply(BudgetOp op) {
    if (op.action == OpAction.delete) {
      if (tombstone == null || _compare(op, tombstone!) > 0) tombstone = op;
      return;
    }
    if (first == null || _compare(op, first!) < 0) first = op;
    if (last == null || _compare(op, last!) > 0) last = op;
    for (final field in op.fields!.entries) {
      final current = fields[field.key];
      final order = current == null ? 1 : _compare(op, current.op);
      if (current == null ||
          order > 0 ||
          (order == 0 &&
              canonicalJson(field.value)
                      .compareTo(canonicalJson(current.value)) >
                  0)) {
        fields[field.key] = (value: field.value, op: op);
      }
    }
  }
}

/// Immutable validated entity. Field names and money shapes follow Ionic TRD §3.2.
/// Month-budget categoryId/month are derived from id, never stored in op fields.
class BudgetEntity {
  BudgetEntity._(_Record record, this.deleted)
    : id = record.id,
      entity = record.kind,
      fields = Map.unmodifiable({
        for (final field in record.fields.entries)
          if (field.value.value != null) field.key: field.value.value,
        if (record.kind == EntityKind.monthBudget)
          'categoryId': record.id.split(':')[0],
        if (record.kind == EntityKind.monthBudget)
          'month': record.id.split(':')[1],
      }),
      createdBy = record.first!.memberId,
      createdAt = HlcClock.parse(record.first!.hlc).wallMs,
      updatedBy = _latest(record).memberId,
      updatedAt = HlcClock.parse(_latest(record).hlc).wallMs;
  static BudgetOp _latest(_Record record) => record.tombstone ?? record.last!;
  final String id;
  final EntityKind entity;
  final Map<String, Object?> fields;
  final String createdBy, updatedBy;

  /// UTC milliseconds from the authoring HLC; never generated on read.
  final int createdAt, updatedAt;
  final bool deleted;
  String get name => fields['name'] as String;
  String get type => fields['type'] as String;
  Money get openingBalance => Money.fromJson(fields['openingBalance']);
  int get openingMinor => openingBalance.minor;
  bool get archived => fields['archived'] == true;
  int get order => fields['order'] as int;
  String get groupId => fields['groupId'] as String;
  Money get amount => Money.fromJson(fields['amount']);
  String get kind => fields['kind'] as String;
  String get accountId => fields['accountId'] as String;
  String? get toAccountId => fields['toAccountId'] as String?;
  String? get categoryId => fields['categoryId'] as String?;
  String get date => fields['date'] as String;
  String get month => fields['month'] as String;
  Map<String, Object?> toJson() => {
    'id': id,
    ...fields,
    'createdAt': createdAt,
    'createdBy': createdBy,
    'updatedAt': updatedAt,
    'updatedBy': updatedBy,
    'deleted': deleted,
  };
}

class InvalidRecord {
  InvalidRecord(this.entity, this.id, this.errors);
  final EntityKind entity;
  final String id;
  final List<ValidationError> errors;
}

class BudgetView {
  BudgetView._(
    Iterable<BudgetEntity> entities,
    Iterable<InvalidRecord> invalid,
    Set<String> tombstones,
  ) : entities = List.unmodifiable(entities),
      invalid = List.unmodifiable(invalid),
      _tombstones = Set.unmodifiable(tombstones);
  final List<BudgetEntity> entities;
  final List<InvalidRecord> invalid;
  final Set<String> _tombstones;

  /// True when any delete is known for this record. Tombstones are absorbing,
  /// so an upsert under this id can never make the record live again.
  bool isTombstoned(EntityKind kind, String id) =>
      _tombstones.contains('${kind.name}\u0000$id');
  List<BudgetEntity> of(EntityKind kind) =>
      List.unmodifiable(entities.where((e) => e.entity == kind));
  List<BudgetEntity> get accounts => of(EntityKind.account);
  List<BudgetEntity> get categoryGroups => of(EntityKind.categoryGroup);
  List<BudgetEntity> get categories => of(EntityKind.category);
  List<BudgetEntity> get monthBudgets => of(EntityKind.monthBudget);
  List<BudgetEntity> get transactions => of(EntityKind.transaction);
  BudgetEntity? get settings {
    final entries = of(EntityKind.settings);
    return entries.isEmpty ? null : entries.first;
  }

  String get currency => settings != null && !settings!.deleted
      ? settings!.fields['currency'] as String
      : 'CAD';
}

/// Serializable offline state. Store this JSON inside the parent's encrypted vault.
/// History includes tombstones and stamps; storing only the view loses merge data.
class BudgetState {
  BudgetState._(this.operations, this._records);
  factory BudgetState.fold(Iterable<BudgetOp> operations, {BudgetState? base}) {
    final unique = <String, BudgetOp>{};
    for (final op in [...?base?.operations, ...operations]) {
      unique[canonicalJson(op.toJson())] = op;
    }
    final keys = unique.keys.toList()..sort();
    final ops = [for (final key in keys) unique[key]!];
    final records = <String, _Record>{};
    for (final op in ops) {
      final key = '${op.entity.name}\u0000${op.entityId}';
      records.putIfAbsent(key, () => _Record(op.entity, op.entityId)).apply(op);
    }
    return BudgetState._(List.unmodifiable(ops), records);
  }
  final List<BudgetOp> operations;
  final Map<String, _Record> _records;
  BudgetState apply(BudgetOp op) => BudgetState.fold([op], base: this);
  BudgetView get view => materialize();
  BudgetView materialize({bool includeDeleted = false}) {
    final records = _records.values.toList()
      ..sort((a, b) {
        final id = a.id.compareTo(b.id);
        return id != 0 ? id : a.kind.name.compareTo(b.kind.name);
      });
    final valid = <BudgetEntity>[];
    final invalid = <InvalidRecord>[];
    BudgetEntity? build(_Record record, String? currency) {
      if (record.first == null || (record.deleted && !includeDeleted)) {
        return null;
      }
      final fields = <String, Object?>{
        for (final entry in record.fields.entries)
          if (entry.value.value != null) entry.key: entry.value.value,
      };
      final errors = validateEntityData(
        record.kind,
        fields,
        currency: currency,
      );
      if (errors.isNotEmpty) {
        if (!record.deleted) {
          invalid.add(InvalidRecord(record.kind, record.id, errors));
        }
        return null;
      }
      return BudgetEntity._(record, record.deleted);
    }

    String? currency;
    for (final record in records.where((r) => r.kind == EntityKind.settings)) {
      final settings = build(record, null);
      if (settings != null) {
        valid.add(settings);
        if (!settings.deleted) currency = settings.fields['currency'] as String;
      }
    }
    for (final record in records.where((r) => r.kind != EntityKind.settings)) {
      final entity = build(record, currency);
      if (entity != null) valid.add(entity);
    }
    return BudgetView._(valid, invalid, {
      for (final r in records)
        if (r.deleted) '${r.kind.name}\u0000${r.id}',
    });
  }

  Map<String, Object?> toJson() => {
    'schemaVersion': 1,
    'ops': operations.map((op) => op.toJson()).toList(),
  };
  factory BudgetState.fromJson(Map<String, Object?> json) {
    if (json.length != 2 ||
        json['schemaVersion'] != 1 ||
        json['ops'] is! List) {
      throw FormatException('unsupported or malformed domain state');
    }
    return BudgetState.fold(
      (json['ops'] as List).map(
        (op) => BudgetOp.fromJson(Map<String, Object?>.from(op as Map)),
      ),
    );
  }
  String get fingerprint => canonicalJson(toJson());
}
