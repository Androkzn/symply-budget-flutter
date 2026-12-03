/// Ionic a6a83fb crypto/{seal,envelope,hdk,encoding}, TRD §4.
///
/// Callers MUST quarantine/report any rejected mailbox op and never apply it.
/// Directory keys must be resolved by the mailbox author/sender device ID;
/// envelope recipients must be checked against the local device before unwrap.
/// Keep old epochs for history and seal only with the current household epoch.
/// Persist encryption usage before sending, restoring it on import, and serialize
/// reservations across isolates/devices. The in-memory counter is a backstop,
/// not a durable/distributed nonce budget. Never reset it by reimporting a key.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../domain/operations.dart';

const maxMessagesPerKey = 4294967296;
const maxKeyEpoch = 9007199254740991; // JavaScript Number.MAX_SAFE_INTEGER.
const sealedPayloadMaxBytes = 65536;
const sealedPayloadMaxChars = 87382;
const envelopePayloadBytes = 92;
const envelopePayloadMaxChars = 2048;
const _overhead = 12 + 16 + 64;

/// Native handle API: sign the ORIGINAL message with ECDSA-P256-SHA256.
/// Hash exactly once inside the signer; return IEEE P1363 raw r||s (64 bytes).
/// The handle addresses a non-exportable device key, never Dart private bytes.
typedef NativeSign = Future<List<int>> Function(
  String handle,
  List<int> message,
);

/// Native handle API: ECDH-P256 with canonical peer SPKI; return the 32-byte
/// shared x-coordinate (including leading zeros). Do not hash/truncate it.
typedef NativeAgree = Future<List<int>> Function(
  String handle,
  List<int> peerSpki,
);

/// Platform ECDSA-P256-SHA256 verification of the ORIGINAL message, hashing
/// exactly once. Signature is IEEE P1363 raw r||s (64 bytes); public key is
/// canonical P-256 SPKI DER (91 bytes), validated before invoking the callback.
typedef NativeVerify = Future<bool> Function(
  List<int> message,
  List<int> raw64signature,
  List<int> spki,
);

/// Only stable codes leave this boundary; never include plaintext, key material,
/// native exception details, or rejected payloads in diagnostics.
class CryptoError implements Exception {
  const CryptoError(this.code);
  final String code;
  @override
  String toString() => 'CryptoError: $code';
}

void assertEpoch(int epoch) {
  if (epoch < 1 || epoch > maxKeyEpoch) {
    throw const CryptoError('key.invalid_epoch');
  }
}

String toBase64Url(List<int> bytes) =>
    base64Url.encode(bytes).replaceAll('=', '');

Uint8List fromBase64Url(String text) {
  if (text.length % 4 == 1 || !RegExp(r'^[A-Za-z0-9_-]*$').hasMatch(text)) {
    throw const CryptoError('crypto.encoding');
  }
  try {
    final bytes = base64Url.decode(base64Url.normalize(text));
    if (toBase64Url(bytes) != text) throw const CryptoError('crypto.encoding');
    return bytes;
  } catch (_) {
    throw const CryptoError('crypto.encoding');
  }
}

/// Canonical P-256 uncompressed SPKI DER (91 bytes / 122 base64url chars).
/// ASN.1 parsing/encoding comes from cryptography, not custom crypto code.
EcPublicKey importP256Spki(String encoded) {
  try {
    if (encoded.length != 122) throw const CryptoError('key.invalid_public');
    final der = fromBase64Url(encoded);
    final key = EcPublicKey.parseDer(der, type: KeyPairType.p256);
    if (toBase64Url(key.toDer()) != encoded) {
      throw const CryptoError('key.invalid_public');
    }
    return key;
  } catch (_) {
    throw const CryptoError('key.invalid_public');
  }
}

class HouseholdKey {
  HouseholdKey._(this.epoch, this._key, this._messagesUsed);
  final int epoch;
  final SecretKey _key;
  int _messagesUsed;
  int get messagesUsed => _messagesUsed;
}

Future<HouseholdKey> generateHdk(int epoch) async {
  assertEpoch(epoch);
  return HouseholdKey._(epoch, await AesGcm.with256bits().newSecretKey(), 0);
}

Future<HouseholdKey> importHdkRaw(
  List<int> raw,
  int epoch, {
  int messagesUsed = 0,
}) async {
  assertEpoch(epoch);
  if (raw.length != 32 || raw.any((v) => v < 0 || v > 255)) {
    throw const CryptoError('key.invalid_raw');
  }
  if (messagesUsed < 0 || messagesUsed > maxMessagesPerKey) {
    throw const CryptoError('crypto.key_budget_exhausted');
  }
  return HouseholdKey._(epoch, SecretKey(List<int>.of(raw)), messagesUsed);
}

Future<Uint8List> exportHdkRaw(HouseholdKey hdk) async =>
    Uint8List.fromList(await hdk._key.extractBytes());

HouseholdKey? currentHdk(Map<int, HouseholdKey> ring) {
  HouseholdKey? best;
  for (final key in ring.values) {
    if (best == null || key.epoch > best.epoch) best = key;
  }
  return best;
}

/// Synchronous reservation before encryption: failed/abandoned seals still count.
void recordKeyUse(HouseholdKey key) {
  if (key._messagesUsed >= maxMessagesPerKey) {
    throw const CryptoError('crypto.key_budget_exhausted');
  }
  key._messagesUsed++;
}

class SealedOpUpload {
  const SealedOpUpload({
    required this.opId,
    required this.keyEpoch,
    required this.payload,
  });
  final String opId;
  final int keyEpoch;
  final String payload;
  factory SealedOpUpload.fromJson(Map<String, Object?> json) {
    try {
      final value = SealedOpUpload(
        opId: json['opId'] as String,
        keyEpoch: json['keyEpoch'] as int,
        payload: json['payload'] as String,
      );
      assertEpoch(value.keyEpoch);
      return value;
    } catch (_) {
      throw const CryptoError('seal.malformed');
    }
  }
  Map<String, Object?> toJson() => {
    'opId': opId,
    'keyEpoch': keyEpoch,
    'payload': payload,
  };
}

class KeyEnvelopeUpload {
  const KeyEnvelopeUpload({
    required this.keyEpoch,
    required this.recipientDeviceId,
    required this.payload,
  });
  final int keyEpoch;
  final String recipientDeviceId;
  final String payload;
  factory KeyEnvelopeUpload.fromJson(Map<String, Object?> json) {
    try {
      final value = KeyEnvelopeUpload(
        keyEpoch: json['keyEpoch'] as int,
        recipientDeviceId: json['recipientDeviceId'] as String,
        payload: json['payload'] as String,
      );
      assertEpoch(value.keyEpoch);
      return value;
    } catch (_) {
      throw const CryptoError('envelope.invalid');
    }
  }
  Map<String, Object?> toJson() => {
    'keyEpoch': keyEpoch,
    'recipientDeviceId': recipientDeviceId,
    'payload': payload,
  };
}

List<int> opAad(String householdId, int epoch, String opId) =>
    utf8.encode('sb:op:v1:$householdId:$epoch:$opId');

String hdkWrapInfo(String householdId, int epoch, String recipientDeviceId) =>
    'sb:hdk-wrap:v1:$householdId:$epoch:$recipientDeviceId';

Future<SealedOpUpload> sealOp({
  required BudgetOp op,
  required String householdId,
  required HouseholdKey hdk,
  required String signingKeyHandle,
  required NativeSign sign,
}) async {
  assertEpoch(hdk.epoch);
  final plaintext = utf8.encode(jsonEncode(op.toJson()));
  if (plaintext.length + _overhead > sealedPayloadMaxBytes) {
    throw const CryptoError('seal.too_large');
  }
  recordKeyUse(hdk);
  final aad = opAad(householdId, hdk.epoch, op.opId);
  final aes = AesGcm.with256bits();
  final box = await aes.encrypt(
    plaintext,
    secretKey: hdk._key,
    nonce: aes.newNonce(),
    aad: aad,
  );
  final body = box.concatenation(); // nonce12 || ciphertext || tag16
  List<int> signature;
  try {
    // No prehash: native SHA256withECDSA/P1363 (or CryptoKit equivalent).
    signature = await sign(signingKeyHandle, [...aad, ...body]);
    if (signature.length != 64 || signature.any((b) => b < 0 || b > 255)) {
      throw const CryptoError('seal.sign_failed');
    }
  } catch (_) {
    throw const CryptoError('seal.sign_failed');
  }
  return SealedOpUpload(
    opId: op.opId,
    keyEpoch: hdk.epoch,
    payload: toBase64Url([...body, ...signature]),
  );
}

/// Verify before epoch lookup/decrypt; author binding is mandatory.
///
/// [verify] takes precedence over [verificationAlgorithm]. Production Android
/// callers MUST inject native verification: cryptography 2.9's pure Dart P-256
/// is unimplemented. Inject platform verification on iOS too unless a supported
/// library backend is configured. Native verification uses CryptoKit / Java
/// SHA256withECDSA, adapting raw64 inside the platform bridge as needed.
/// [verificationAlgorithm] remains available for library-backed verification
/// (including WebCrypto browser tests). Verification is never skipped. A native
/// false result or exception fails closed as seal.bad_signature, without a
/// fallback. An unsupported library backend reports crypto.unsupported_backend.
Future<BudgetOp> openSealedOp({
  required SealedOpUpload sealed,
  required String householdId,
  required Map<int, HouseholdKey> keyring,
  required String authorSigningPublicKey,
  required String authorDeviceId,
  NativeVerify? verify,
  Ecdsa? verificationAlgorithm,
}) async {
  if (sealed.payload.length > sealedPayloadMaxChars) {
    throw const CryptoError('seal.too_large');
  }
  late Uint8List bytes;
  try {
    assertEpoch(sealed.keyEpoch);
    bytes = fromBase64Url(sealed.payload);
  } catch (_) {
    throw const CryptoError('seal.malformed');
  }
  if (bytes.length > sealedPayloadMaxBytes) {
    throw const CryptoError('seal.too_large');
  }
  if (bytes.length < _overhead) throw const CryptoError('seal.malformed');
  final aad = opAad(householdId, sealed.keyEpoch, sealed.opId);
  final sigStart = bytes.length - 64;
  final body = bytes.sublist(0, sigStart);
  var valid = false;
  try {
    final publicKey = importP256Spki(authorSigningPublicKey);
    final message = [...aad, ...body];
    final signature = bytes.sublist(sigStart);
    if (verify != null) {
      try {
        valid = await verify(message, signature, publicKey.toDer());
      } catch (_) {
        // Never retry through a different backend after a native rejection.
        valid = false;
      }
    } else {
      final algorithm = verificationAlgorithm ?? Ecdsa.p256(Sha256());
      if (algorithm.keyPairType != KeyPairType.p256 ||
          algorithm.hashAlgorithm != Sha256()) {
        throw const CryptoError('crypto.unsupported_backend');
      }
      valid = await algorithm.verify(
        message,
        signature: Signature(signature, publicKey: publicKey),
      );
    }
  } on UnimplementedError {
    throw const CryptoError('crypto.unsupported_backend');
  } on CryptoError catch (e) {
    if (e.code == 'crypto.unsupported_backend') rethrow;
  } catch (_) {
    valid = false;
  }
  if (!valid) throw const CryptoError('seal.bad_signature');
  final key = keyring[sealed.keyEpoch];
  if (key == null || key.epoch != sealed.keyEpoch) {
    throw const CryptoError('seal.unknown_epoch');
  }
  late List<int> plaintext;
  try {
    plaintext = await AesGcm.with256bits().decrypt(
      SecretBox.fromConcatenation(body, nonceLength: 12, macLength: 16),
      secretKey: key._key,
      aad: aad,
    );
  } catch (_) {
    throw const CryptoError('seal.decrypt_failed');
  }
  late BudgetOp op;
  try {
    op = BudgetOp.fromJson(
      Map<String, Object?>.from(jsonDecode(utf8.decode(plaintext)) as Map),
    );
  } catch (_) {
    throw const CryptoError('seal.invalid_op');
  } finally {
    // Native providers may return immutable plaintext. Erasure is best effort
    // and must not replace successful parsing or its sanitized error.
    try {
      plaintext.fillRange(0, plaintext.length, 0);
    } on UnsupportedError {
      // The provider owns this immutable allocation.
    }
  }
  if (op.opId != sealed.opId || op.deviceId != authorDeviceId) {
    throw const CryptoError('seal.mismatch');
  }
  return op;
}

Future<SecretKey> _deriveKek(
  String handle,
  String peer,
  List<int> salt,
  List<int> info,
  NativeAgree agree,
) async {
  final spki = importP256Spki(peer).toDer();
  final result = await agree(handle, spki);
  if (result.length != 32 || result.any((b) => b < 0 || b > 255)) {
    throw const CryptoError('envelope.invalid');
  }
  // Native agreement results are borrowed. Erase only our writable copy.
  final shared = Uint8List.fromList(result);
  try {
    return await Hkdf(
      hmac: Hmac.sha256(),
      outputLength: 32,
    ).deriveKey(secretKey: SecretKey(shared), nonce: salt, info: info);
  } finally {
    shared.fillRange(0, shared.length, 0);
  }
}

Future<KeyEnvelopeUpload> wrapHdkForDevice({
  required HouseholdKey hdk,
  required String householdId,
  required String recipientDeviceId,
  required String senderAgreementKeyHandle,
  required String recipientAgreementPublicKey,
  required NativeAgree agree,
}) async {
  assertEpoch(hdk.epoch);
  try {
    final info = utf8.encode(
      hdkWrapInfo(householdId, hdk.epoch, recipientDeviceId),
    );
    final salt = SecretKeyData.random(length: 32).bytes;
    final kek = await _deriveKek(
      senderAgreementKeyHandle,
      recipientAgreementPublicKey,
      salt,
      info,
      agree,
    );
    final raw = await exportHdkRaw(hdk);
    try {
      final aes = AesGcm.with256bits();
      // One encryption per freshly salted KEK: its use budget is always one.
      final box = await aes.encrypt(
        raw,
        secretKey: kek,
        nonce: aes.newNonce(),
        aad: info,
      );
      return KeyEnvelopeUpload(
        keyEpoch: hdk.epoch,
        recipientDeviceId: recipientDeviceId,
        payload: toBase64Url([...salt, ...box.concatenation()]),
      );
    } finally {
      raw.fillRange(0, raw.length, 0);
    }
  } catch (_) {
    throw const CryptoError('envelope.invalid');
  }
}

Future<HouseholdKey> unwrapHdk({
  required KeyEnvelopeUpload envelope,
  required String householdId,
  required String recipientAgreementKeyHandle,
  required String senderAgreementPublicKey,
  required NativeAgree agree,
  int messagesUsed = 0,
}) async {
  try {
    assertEpoch(envelope.keyEpoch);
    if (envelope.payload.length > envelopePayloadMaxChars) {
      throw const CryptoError('envelope.invalid');
    }
    final bytes = fromBase64Url(envelope.payload);
    if (bytes.length != envelopePayloadBytes) {
      throw const CryptoError('envelope.invalid');
    }
    final info = utf8.encode(
      hdkWrapInfo(householdId, envelope.keyEpoch, envelope.recipientDeviceId),
    );
    final kek = await _deriveKek(
      recipientAgreementKeyHandle,
      senderAgreementPublicKey,
      bytes.sublist(0, 32),
      info,
      agree,
    );
    final raw = await AesGcm.with256bits().decrypt(
      SecretBox.fromConcatenation(
        bytes.sublist(32),
        nonceLength: 12,
        macLength: 16,
      ),
      secretKey: kek,
      aad: info,
    );
    try {
      return await importHdkRaw(
        raw,
        envelope.keyEpoch,
        messagesUsed: messagesUsed,
      );
    } finally {
      // importHdkRaw owns its copy; native decrypted bytes may be immutable.
      try {
        raw.fillRange(0, raw.length, 0);
      } on UnsupportedError {
        // The provider owns this immutable allocation.
      }
    }
  } catch (_) {
    throw const CryptoError('envelope.invalid');
  }
}
