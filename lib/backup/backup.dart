import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart' show DartSha256;

import '../domain/budget.dart';
import 'recovery_phrase.dart';

export 'recovery_phrase.dart';

const backupFormat = 'symply-local-first-backup';

/// RN keys.ts: memory is in 1024-byte blocks, Argon2 version 0x13.
class BackupKdf {
  const BackupKdf._(this.t, this.m);
  static const mobile = BackupKdf._(2, 19456);
  static const legacy = BackupKdf._(3, 65536);
  final int t, m;
  Map<String, Object> toJson() => {'t': t, 'm': m, 'p': 1, 'dkLen': 32};

  static BackupKdf fromMetadata(Object? value) {
    if (value == null) return legacy;
    if (value is! Map) throw const FormatException('corrupt_kdf');
    for (final profile in [mobile, legacy]) {
      if (value['t'] == profile.t &&
          value['m'] == profile.m &&
          value['p'] == 1 &&
          value['dkLen'] == 32) {
        return profile;
      }
    }
    // Do not honor arbitrary attacker-supplied CPU/memory costs. These are the
    // two production profiles in the canonical RN contract, not weaker fallbacks.
    throw const FormatException('unsupported_kdf');
  }
}

class BackupPayload {
  const BackupPayload({
    required this.snapshotJson,
    required this.householdId,
    required this.deviceId,
    required this.keyEpoch,
    required this.createdAt,
    this.householdName,
    this.attachmentsJson,
  });
  final String snapshotJson, householdId, deviceId, createdAt;
  final int keyEpoch;
  final String? householdName, attachmentsJson;

  factory BackupPayload.forState({
    required BudgetState state,
    required String householdId,
    required String deviceId,
    required int keyEpoch,
    required String createdAt,
    String? householdName,
    String? attachmentsJson,
  }) => BackupPayload(
    snapshotJson: jsonEncode(state.toJson()),
    householdId: householdId,
    deviceId: deviceId,
    keyEpoch: keyEpoch,
    createdAt: createdAt,
    householdName: householdName,
    attachmentsJson: attachmentsJson,
  );

  Map<String, Object?> toJson({required bool bundle}) {
    if (householdId.isEmpty ||
        deviceId.isEmpty ||
        keyEpoch < 1 ||
        keyEpoch > Money.maxMinor ||
        DateTime.tryParse(createdAt) == null ||
        (bundle && householdName == null)) {
      throw const FormatException('invalid_backup_payload');
    }
    return {
      'snapshotJson': snapshotJson,
      'householdId': householdId,
      if (bundle) 'householdName': householdName,
      'deviceId': deviceId,
      'keyEpoch': keyEpoch,
      'createdAt': createdAt,
      if (bundle && attachmentsJson != null) 'attachmentsJson': attachmentsJson,
    };
  }

  factory BackupPayload.fromJson(
    Map<String, Object?> json, {
    required bool bundle,
  }) {
    final payload = BackupPayload(
      snapshotJson: json['snapshotJson'] as String,
      householdId: json['householdId'] as String,
      deviceId: json['deviceId'] as String,
      keyEpoch: json['keyEpoch'] as int,
      createdAt: json['createdAt'] as String,
      householdName: json['householdName'] as String?,
      attachmentsJson: json['attachmentsJson'] as String?,
    );
    payload.toJson(bundle: bundle);
    return payload;
  }
}

enum BackupStatus { ok, partial, invalidPhrase, decryptFailed, corrupt }

class BackupSectionResult {
  const BackupSectionResult(this.householdId, this.status, {this.payload});
  final String householdId;
  final BackupStatus status;
  final BackupPayload? payload;
}

class BackupVerification {
  BackupVerification(
    this.status, {
    this.payload,
    Iterable<BackupSectionResult> sections = const [],
    this.errorCode,
    this.version,
  }) : sections = List.unmodifiable(sections);
  final BackupStatus status;
  final BackupPayload? payload;
  final List<BackupSectionResult> sections;
  final String? errorCode;
  final int? version;
}

class CreatedBackup {
  const CreatedBackup({required this.phrase, required this.json});
  final String phrase, json;
}

/// Self-contained RN-compatible archive v2 and bundle v3 codec. Verification is
/// a dry-run; no live state, filesystem or persistence is touched.
class BackupCodec {
  final _aes = AesGcm.with256bits();

  List<int> _randomBytes(int count) {
    final random = Random.secure();
    return List.generate(count, (_) => random.nextInt(256));
  }

  Future<SecretKeyData> _derive(
    String phrase,
    List<int> salt,
    BackupKdf kdf,
  ) async {
    final entropy = await RecoveryPhrase.toEntropy(phrase);
    // Critical interoperability detail: hex entropy as UTF-8, NOT mnemonic text,
    // raw entropy bytes, or the PBKDF2-based BIP39 seed.
    final passwordBytes = Uint8List.fromList(
      utf8.encode(
        entropy.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join(),
      ),
    );
    final password = SecretKeyData(passwordBytes, overwriteWhenDestroyed: true);
    try {
      final derived = await Argon2id(
        parallelism: 1,
        memory: kdf.m,
        iterations: kdf.t,
        hashLength: 32,
      ).deriveKey(secretKey: password, nonce: salt);
      try {
        return SecretKeyData(
          Uint8List.fromList(await derived.extractBytes()),
          overwriteWhenDestroyed: true,
        );
      } finally {
        derived.destroy();
      }
    } finally {
      password.destroy();
      passwordBytes.fillRange(0, passwordBytes.length, 0);
      entropy.fillRange(0, entropy.length, 0);
    }
  }

  Future<String> _seal(
    SecretKey key,
    Map<String, Object?> payload,
    String aad,
  ) async {
    final plain = Uint8List.fromList(utf8.encode(jsonEncode(payload)));
    try {
      final sealed = await _aes.encrypt(
        plain,
        secretKey: key,
        nonce: _randomBytes(12),
        aad: utf8.encode(aad),
      );
      return base64Encode([
        ...sealed.nonce,
        ...sealed.cipherText,
        ...sealed.mac.bytes,
      ]);
    } finally {
      plain.fillRange(0, plain.length, 0);
    }
  }

  Future<BackupPayload> _open(
    SecretKey key,
    String ciphertext,
    String aad, {
    required bool bundle,
  }) async {
    final bytes = _decodeBase64(ciphertext);
    if (bytes.length < 28) throw const FormatException('corrupt_ciphertext');
    final plain = await _aes.decrypt(
      SecretBox(
        bytes.sublist(12, bytes.length - 16),
        nonce: bytes.sublist(0, 12),
        mac: Mac(bytes.sublist(bytes.length - 16)),
      ),
      secretKey: key,
      aad: utf8.encode(aad),
    );
    try {
      return BackupPayload.fromJson(
        _object(jsonDecode(utf8.decode(plain))),
        bundle: bundle,
      );
    } catch (_) {
      throw const _CorruptPayload();
    } finally {
      plain.fillRange(0, plain.length, 0);
    }
  }

  Future<CreatedBackup> createArchive(
    BackupPayload payload, {
    String? phrase,
    BackupKdf kdf = BackupKdf.mobile,
  }) async {
    // Validate before spending Argon2 time.
    final data = payload.toJson(bundle: false);
    if (payload.attachmentsJson != null || payload.householdName != null) {
      throw const FormatException('use_bundle_to_preserve_section_metadata');
    }
    final normalized = RecoveryPhrase.normalize(
      phrase ?? await RecoveryPhrase.generate(),
    );
    final salt = _randomBytes(16);
    final key = await _derive(normalized, salt, kdf);
    try {
      return CreatedBackup(
        phrase: normalized,
        json: jsonEncode({
          'format': backupFormat,
          'version': 2,
          'saltB64': base64Encode(salt),
          'ciphertextB64': await _seal(key, data, 'local-first-backup-v2'),
          'meta': {
            'householdId': payload.householdId,
            'createdAt': payload.createdAt,
            'keyEpoch': payload.keyEpoch,
            'kdf': kdf.toJson(),
          },
        }),
      );
    } finally {
      key.destroy();
    }
  }

  Future<CreatedBackup> createBundle(
    List<BackupPayload> payloads, {
    String? phrase,
    BackupKdf kdf = BackupKdf.mobile,
    required String createdAt,
    required String deviceId,
  }) async {
    if (payloads.isEmpty ||
        deviceId.isEmpty ||
        DateTime.tryParse(createdAt) == null) {
      throw const FormatException('invalid_bundle_metadata');
    }
    final ids = payloads.map((payload) => payload.householdId).toList();
    if (ids.toSet().length != ids.length) {
      throw const FormatException('duplicate_household');
    }
    final data = payloads
        .map((payload) => payload.toJson(bundle: true))
        .toList();
    final normalized = RecoveryPhrase.normalize(
      phrase ?? await RecoveryPhrase.generate(),
    );
    final salt = _randomBytes(16);
    final key = await _derive(normalized, salt, kdf);
    try {
      final households = <Map<String, Object?>>[];
      for (var i = 0; i < payloads.length; i++) {
        households.add({
          'householdId': ids[i],
          'ciphertextB64': await _seal(
            key,
            data[i],
            'local-first-backup-v3|${ids[i]}',
          ),
        });
      }
      return CreatedBackup(
        phrase: normalized,
        json: jsonEncode({
          'format': backupFormat,
          'version': 3,
          'saltB64': base64Encode(salt),
          'meta': {
            'createdAt': createdAt,
            'deviceId': deviceId,
            'kdf': kdf.toJson(),
            'householdIds': ids,
          },
          'households': households,
        }),
      );
    } finally {
      key.destroy();
    }
  }

  Future<BackupVerification> verify(String archiveJson, String phrase) async {
    final normalized = RecoveryPhrase.normalize(phrase);
    if (!await RecoveryPhrase.isValid(normalized)) {
      return BackupVerification(
        BackupStatus.invalidPhrase,
        errorCode: 'invalid_phrase',
      );
    }
    late Map<String, Object?> doc;
    late List<int> salt;
    late BackupKdf kdf;
    late int version;
    try {
      doc = _object(jsonDecode(archiveJson));
      if (doc['format'] != backupFormat) {
        throw const FormatException('unsupported_format');
      }
      if (doc['version'] != 2 && doc['version'] != 3) {
        throw const FormatException('unsupported_version');
      }
      version = doc['version'] as int;
      salt = _decodeBase64(doc['saltB64'] as String);
      if (salt.length != 16) throw const FormatException('corrupt_salt');
      final meta = doc['meta'] == null
          ? <String, Object?>{}
          : _object(doc['meta']);
      kdf = BackupKdf.fromMetadata(meta['kdf']);
      if (version == 2 && doc['ciphertextB64'] is! String) {
        throw const FormatException('missing_ciphertext');
      }
      if (version == 3) {
        if (doc['households'] is! List || (doc['households'] as List).isEmpty) {
          throw const FormatException('missing_households');
        }
        // Duplicate outer IDs make selective restore ambiguous. RN's writer
        // also refuses them; reject before presenting an apparently valid file.
        final ids = <String>{};
        for (final section in doc['households'] as List) {
          if (section is Map &&
              section['householdId'] is String &&
              !ids.add(section['householdId'] as String)) {
            throw const FormatException('duplicate_household');
          }
        }
      }
    } catch (error) {
      return BackupVerification(
        BackupStatus.corrupt,
        errorCode: error is FormatException
            ? error.message.toString()
            : 'corrupt_header',
      );
    }
    final key = await _derive(normalized, salt, kdf);
    try {
      if (version == 2) {
        try {
          final payload = await _open(
            key,
            doc['ciphertextB64'] as String,
            'local-first-backup-v2',
            bundle: false,
          );
          return BackupVerification(
            BackupStatus.ok,
            payload: payload,
            version: version,
          );
        } catch (error) {
          return BackupVerification(
            error is _CorruptPayload
                ? BackupStatus.corrupt
                : BackupStatus.decryptFailed,
            errorCode: error is _CorruptPayload
                ? 'corrupt_payload'
                : 'decrypt_failed',
            version: version,
          );
        }
      }
      final results = <BackupSectionResult>[];
      for (final raw in doc['households'] as List) {
        if (raw is! Map ||
            raw['householdId'] is! String ||
            (raw['householdId'] as String).isEmpty ||
            raw['ciphertextB64'] is! String) {
          results.add(
            BackupSectionResult(
              raw is Map && raw['householdId'] is String
                  ? raw['householdId'] as String
                  : '',
              BackupStatus.corrupt,
            ),
          );
          continue;
        }
        final id = raw['householdId'] as String;
        try {
          final payload = await _open(
            key,
            raw['ciphertextB64'] as String,
            'local-first-backup-v3|$id',
            bundle: true,
          );
          results.add(
            payload.householdId == id
                ? BackupSectionResult(id, BackupStatus.ok, payload: payload)
                : BackupSectionResult(id, BackupStatus.corrupt),
          );
        } catch (error) {
          results.add(
            BackupSectionResult(
              id,
              error is _CorruptPayload
                  ? BackupStatus.corrupt
                  : BackupStatus.decryptFailed,
            ),
          );
        }
      }
      final opened = results
          .where((result) => result.status == BackupStatus.ok)
          .length;
      final status = opened == results.length
          ? BackupStatus.ok
          : opened == 0
          ? BackupStatus.decryptFailed
          : BackupStatus.partial;
      return BackupVerification(status, sections: results, version: version);
    } finally {
      key.destroy();
    }
  }
}

class _CorruptPayload implements Exception {
  const _CorruptPayload();
}

Map<String, Object?> _object(Object? value) {
  if (value is! Map) throw const FormatException('expected_object');
  return Map<String, Object?>.from(value);
}

List<int> _decodeBase64(String value) {
  if (value.length % 4 != 0 ||
      !RegExp(
        r'^(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$',
      ).hasMatch(value)) {
    throw const FormatException('invalid_base64');
  }
  return base64Decode(value);
}

/// Apply only an explicitly selected, verified household payload. Existing live
/// field registers (including null clears) and tombstones always win (RN D-20).
/// Missing records/fields retain their source HLCs to preserve Dart audit metadata;
/// unlike RN's row schema, Dart derives audit dates directly from those stamps.
/// RN snapshot bodies are opaque to the codec: this helper only accepts Flutter's
/// versioned BudgetState schema and fails rather than dropping unknown RN rows.
BudgetState mergeRecoveredState({
  required BudgetState live,
  required BackupPayload payload,
  required String expectedHouseholdId,
}) {
  if (payload.householdId != expectedHouseholdId) {
    throw const FormatException('household_mismatch');
  }
  final restored = BudgetState.fromJson(
    _object(jsonDecode(payload.snapshotJson)),
  );
  final liveFields = <String, Set<String>>{};
  final liveRecords = <String>{};
  final liveTombstones = <String>{};
  String key(BudgetOp op) => '${op.entity.name}\u0000${op.entityId}';
  for (final op in live.operations) {
    final record = key(op);
    liveRecords.add(record);
    if (op.action == OpAction.delete) {
      liveTombstones.add(record);
    } else {
      liveFields.putIfAbsent(record, () => <String>{}).addAll(op.fields!.keys);
    }
  }
  final recovered = <BudgetOp>[];
  for (final op in restored.operations) {
    final record = key(op);
    if (liveTombstones.contains(record)) continue;
    if (op.action == OpAction.delete) {
      if (!liveRecords.contains(record)) recovered.add(op);
      continue;
    }
    final fields = <String, Object?>{
      for (final entry in op.fields!.entries)
        if (!(liveFields[record]?.contains(entry.key) ?? false))
          entry.key: entry.value,
    };
    if (fields.isEmpty) continue;
    if (fields.length == op.fields!.length) {
      recovered.add(op);
      continue;
    }
    // A filtered import is a distinct event; never reuse an original opId with
    // altered contents. Stable IDs make retries deterministic without randomness.
    final digest = const DartSha256()
        .hashSync(
          utf8.encode(
            canonicalJson({
              'purpose': 'symply-backup-live-wins-v1',
              'source': op.toJson(),
              'fields': fields,
            }),
          ),
        )
        .bytes;
    final bytes = Uint8List.fromList(digest.take(16).toList());
    bytes[6] = (bytes[6] & 15) | 64;
    bytes[8] = (bytes[8] & 63) | 128;
    final hex = bytes
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
    final id =
        '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
    recovered.add(
      BudgetOp(
        opId: id,
        hlc: op.hlc,
        deviceId: op.deviceId,
        memberId: op.memberId,
        entity: op.entity,
        entityId: op.entityId,
        action: OpAction.upsert,
        fields: fields,
      ),
    );
  }
  return BudgetState.fold(recovered, base: live);
}
