import 'dart:convert';

import 'money.dart';
import 'validation.dart';

/// Canonical JSON is also the deterministic final tie-break for field registers.
String canonicalJson(Object? value) {
  if (value is Money) return canonicalJson(value.toJson());
  if (value is Map) {
    final keys = value.keys.cast<String>().toList()..sort();
    return '{${keys.map((key) => '${jsonEncode(key)}:${canonicalJson(value[key])}').join(',')}}';
  }
  if (value is List) return '[${value.map(canonicalJson).join(',')}]';
  return jsonEncode(value);
}

class DomainException implements Exception {
  DomainException(Iterable<ValidationError> errors)
    : errors = List.unmodifiable(errors);
  final List<ValidationError> errors;
  @override
  String toString() => 'DomainException: ${errors.join(', ')}';
}

/// Caller injects physical time and UUIDs; no implicit clock, IO or randomness.
class HlcClock {
  HlcClock(this.deviceId, {this.wallMs = 0, this.counter = 0}) {
    if (!isUuid(deviceId) ||
        wallMs < 0 ||
        wallMs > 9999999999999 ||
        counter < 0 ||
        counter > 9999) {
      throw ArgumentError('invalid HLC');
    }
  }
  final String deviceId;
  final int wallMs;
  final int counter;
  String get stamp =>
      '${wallMs.toString().padLeft(13, '0')}-'
      '${counter.toString().padLeft(4, '0')}-$deviceId';

  factory HlcClock.parse(String value) {
    final match = RegExp(r'^(\d{13})-(\d{4})-(.+)$').firstMatch(value);
    if (match == null) throw FormatException('invalid HLC');
    return HlcClock(
      match[3]!,
      wallMs: int.parse(match[1]!),
      counter: int.parse(match[2]!),
    );
  }
  HlcClock _carry(int wall, int count) => HlcClock(
    deviceId,
    wallMs: count > 9999 ? wall + 1 : wall,
    counter: count > 9999 ? 0 : count,
  );
  HlcClock send(int nowMs) {
    if (nowMs < 0 || nowMs > 9999999999999) {
      throw ArgumentError('invalid wall time');
    }
    return nowMs > wallMs ? _carry(nowMs, 0) : _carry(wallMs, counter + 1);
  }

  ({HlcClock clock, bool adopted}) receive(String remoteStamp, int nowMs) {
    if (nowMs < 0 || nowMs > 9999999999999) {
      throw ArgumentError('invalid wall time');
    }
    final remote = HlcClock.parse(remoteStamp);
    if (remote.wallMs > nowMs + 300000) return (clock: this, adopted: false);
    final wall = [wallMs, remote.wallMs, nowMs].reduce((a, b) => a > b ? a : b);
    final count = wall == wallMs && wall == remote.wallMs
        ? (counter > remote.counter ? counter : remote.counter) + 1
        : wall == wallMs
        ? counter + 1
        : wall == remote.wallMs
        ? remote.counter + 1
        : 0;
    return (clock: _carry(wall, count), adopted: true);
  }
}

enum OpAction { upsert, delete }

class BudgetOp {
  factory BudgetOp({
    required String opId,
    required String hlc,
    required String deviceId,
    required String memberId,
    required EntityKind entity,
    required String entityId,
    required OpAction action,
    Map<String, Object?>? fields,
  }) {
    final errors = <ValidationError>[];
    void error(String code, String field) =>
        errors.add(ValidationError('validation.$code', field));
    if (!isUuid(opId)) error('invalid_id', 'opId');
    if (!isUuid(deviceId)) error('invalid_id', 'deviceId');
    if (!isUuid(memberId)) error('invalid_id', 'memberId');
    try {
      if (HlcClock.parse(hlc).deviceId != deviceId) {
        error('invalid_value', 'hlc');
      }
    } catch (_) {
      error('invalid_value', 'hlc');
    }
    if (!isEntityId(entity, entityId)) error('invalid_id', 'entityId');
    if (action == OpAction.delete) {
      if (fields != null) error('not_allowed', 'fields');
    } else if (fields == null || fields.isEmpty) {
      error('required', 'fields');
    } else {
      errors.addAll(validateEntityData(entity, fields, patch: true));
    }
    if (errors.isNotEmpty) throw DomainException(errors);
    // Copy and freeze nested money maps and tag lists so caller mutations
    // cannot alter history.
    final frozen = fields?.map(
      (key, value) => MapEntry(
        key,
        value is Money
            ? Map<String, Object?>.unmodifiable(value.toJson())
            : value is Map
            ? Map<String, Object?>.unmodifiable(
                Map<String, Object?>.from(value),
              )
            : value is List
            ? List<Object?>.unmodifiable(value)
            : value,
      ),
    );
    return BudgetOp._(
      opId,
      hlc,
      deviceId,
      memberId,
      entity,
      entityId,
      action,
      frozen == null ? null : Map.unmodifiable(frozen),
    );
  }
  const BudgetOp._(
    this.opId,
    this.hlc,
    this.deviceId,
    this.memberId,
    this.entity,
    this.entityId,
    this.action,
    this.fields,
  );
  final String opId, hlc, deviceId, memberId, entityId;
  final EntityKind entity;
  final OpAction action;
  final Map<String, Object?>? fields;

  Map<String, Object?> toJson() => {
    'opId': opId,
    'hlc': hlc,
    'deviceId': deviceId,
    'memberId': memberId,
    'entity': entity.name,
    'entityId': entityId,
    'action': action.name,
    if (fields != null) 'fields': fields,
  };
  factory BudgetOp.fromJson(Map<String, Object?> json) {
    const keys = {
      'opId',
      'hlc',
      'deviceId',
      'memberId',
      'entity',
      'entityId',
      'action',
      'fields',
    };
    if (json.keys.any((key) => !keys.contains(key))) {
      throw FormatException('unknown op field');
    }
    return BudgetOp(
      opId: json['opId'] as String,
      hlc: json['hlc'] as String,
      deviceId: json['deviceId'] as String,
      memberId: json['memberId'] as String,
      entity: EntityKind.values.byName(json['entity'] as String),
      entityId: json['entityId'] as String,
      action: OpAction.values.byName(json['action'] as String),
      fields: json['fields'] == null
          ? null
          : Map<String, Object?>.from(json['fields'] as Map),
    );
  }
}

/// Validate complete creates here; remote patches are validated after merge too.
({BudgetOp op, HlcClock clock}) createEntityOp({
  required HlcClock clock,
  required int nowMs,
  required String memberId,
  required String Function() newId,
  required EntityKind entity,
  required Map<String, Object?> data,
  String? currency,
}) {
  final fields = Map<String, Object?>.of(data);
  final String entityId;
  if (entity == EntityKind.settings) {
    entityId = 'settings';
  } else if (entity == EntityKind.monthBudget) {
    entityId = monthBudgetId(
      fields.remove('categoryId') as String,
      fields.remove('month') as String,
    );
  } else {
    entityId = newId();
  }
  final errors = validateEntityData(entity, fields, currency: currency);
  if (errors.isNotEmpty) throw DomainException(errors);
  final next = clock.send(nowMs);
  return (
    clock: next,
    op: BudgetOp(
      opId: newId(),
      hlc: next.stamp,
      deviceId: clock.deviceId,
      memberId: memberId,
      entity: entity,
      entityId: entityId,
      action: OpAction.upsert,
      fields: fields,
    ),
  );
}

({BudgetOp op, HlcClock clock}) updateEntityOp({
  required HlcClock clock,
  required int nowMs,
  required String memberId,
  required String opId,
  required EntityKind entity,
  required String entityId,
  required Map<String, Object?> fields,
  String? currency,
}) {
  final errors = validateEntityData(
    entity,
    fields,
    currency: currency,
    patch: true,
  );
  if (errors.isNotEmpty) throw DomainException(errors);
  final next = clock.send(nowMs);
  return (
    clock: next,
    op: BudgetOp(
      opId: opId,
      hlc: next.stamp,
      deviceId: clock.deviceId,
      memberId: memberId,
      entity: entity,
      entityId: entityId,
      action: OpAction.upsert,
      fields: fields,
    ),
  );
}

({BudgetOp op, HlcClock clock}) deleteEntityOp({
  required HlcClock clock,
  required int nowMs,
  required String memberId,
  required String opId,
  required EntityKind entity,
  required String entityId,
}) {
  final next = clock.send(nowMs);
  return (
    clock: next,
    op: BudgetOp(
      opId: opId,
      hlc: next.stamp,
      deviceId: clock.deviceId,
      memberId: memberId,
      entity: entity,
      entityId: entityId,
      action: OpAction.delete,
    ),
  );
}
