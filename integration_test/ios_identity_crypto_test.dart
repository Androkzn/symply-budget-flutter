// SB-SYNC-1 / SB-NATIVE-1: native-key and crypto-buffer interoperability.
// Ionic codec sources are implementation references, not product policy.
// Run on physical iOS with the automatically registered FlutterCryptography
// P-256 provider. Device private keys are never exported by this gate.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography_flutter/cryptography_flutter.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:symply_budget_flutter/auth/auth_transport.dart';
import 'package:symply_budget_flutter/auth/native_device_identity.dart';
import 'package:symply_budget_flutter/domain/operations.dart';
import 'package:symply_budget_flutter/domain/validation.dart';
import 'package:symply_budget_flutter/sync/crypto.dart';
import 'package:symply_budget_flutter/sync/native_crypto.dart';

const _runId = String.fromEnvironment('SYMPLY_IOS_GATE_ID');
final _validRunId = RegExp(r'^[a-z0-9-]{6,24}$').hasMatch(_runId);
String _stage = 'startup';
final _bufferChecks = <String, bool>{
  'nativeAesWithoutFallback': false,
  'largeLegalOperation': false,
  'repeatedNativeOpen': false,
};

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  unawaited(
    binding.allTestsPassed.future.then(
      (passed) => _report(passed ? 'PASS' : 'FAIL'),
    ),
  );
  testWidgets('native committed keys sign once and agree with Dart peer', (
    tester,
  ) async {
    expect(_validRunId, isTrue, reason: 'Set a synthetic SYMPLY_IOS_GATE_ID.');
    expect(Platform.isIOS, isTrue);
    const identity = NativeDeviceIdentity();
    expect(await identity.isSupported(), isTrue);
    final backend = Uri.parse(
      'https://$_runId.identity-crypto.example.test/v1',
    );
    final email = 'identity-crypto-$_runId@example.test';

    _reach('dart-p256-provider');
    expect(
      Cryptography.instance is FlutterCryptography,
      isTrue,
      reason: 'Flutter must automatically register its cryptography provider.',
    );
    final ecdsa = Ecdsa.p256(Sha256());
    final ecdh = Ecdh.p256(length: 32);
    late EcKeyPair peer;
    try {
      peer = await ecdh.newKeyPair();
      final probe = await ecdsa.newKeyPair();
      final signature = await ecdsa.sign([1], keyPair: probe);
      expect(await ecdsa.verify([1], signature: signature), isTrue);
      expect(
        await identity.verify(
          publicKey: _encode((signature.publicKey as EcPublicKey).toDer()),
          message: [1],
          signature: signature.bytes,
        ),
        isTrue,
      );
    } on UnimplementedError {
      _reach('dart-p256-provider-unavailable');
      fail('A cryptography P-256 provider is required for this native gate.');
    }
    final peerPublic = await peer.extractPublicKey();
    final peerSpki = _encode(peerPublic.toDer());

    _reach('require-existing-pair');
    // Fresh synthetic scope: neither method may implicitly enroll keys.
    final missing = 'missing-$email';
    final failure = isA<AuthFailure>().having(
      (e) => e.kind,
      'kind',
      AuthFailureKind.deviceIdentity,
    );
    await expectLater(identity.sign(backend, missing, [1]), throwsA(failure));
    await expectLater(
      identity.agree(backend, missing, peerSpki),
      throwsA(failure),
    );

    _reach('load-committed-pair');
    final registration = await identity.forAccount(backend, email);
    final signingPublic = EcPublicKey.parseDer(
      base64Url.decode(base64Url.normalize(registration.signingPublicKey)),
      type: KeyPairType.p256,
    );
    final agreementPublic = EcPublicKey.parseDer(
      base64Url.decode(base64Url.normalize(registration.agreementPublicKey)),
      type: KeyPairType.p256,
    );
    // Assert only booleans around crypto values so a failing gate never logs them.
    _reach('signature-interoperability');
    final messages = <List<int>>[
      [],
      utf8.encode('sb:op:v1:fixture:1:fixture-op'),
      List<int>.generate(65536 + 256, (i) => i & 255),
      List<int>.filled(128 * 1024, 0),
    ];
    for (final message in messages) {
      final raw = await identity.sign(backend, email.toUpperCase(), message);
      expect(raw.length, 64);
      final signature = Signature(raw, publicKey: signingPublic);
      expect(await ecdsa.verify(message, signature: signature), isTrue);
      expect(
        await identity.verify(
          publicKey: registration.signingPublicKey,
          message: message,
          signature: raw,
        ),
        isTrue,
      );
      final changedMessage = message.isEmpty
          ? <int>[1]
          : ([...message]..[0] ^= 1);
      expect(
        await identity.verify(
          publicKey: registration.signingPublicKey,
          message: changedMessage,
          signature: raw,
        ),
        isFalse,
      );
      expect(await ecdsa.verify(changedMessage, signature: signature), isFalse);
      final digest = await Sha256().hash(message);
      expect(
        await ecdsa.verify(digest.bytes, signature: signature),
        isFalse,
        reason: 'Signing must hash exactly once.',
      );
      expect(
        await identity.verify(
          publicKey: registration.signingPublicKey,
          message: digest.bytes,
          signature: raw,
        ),
        isFalse,
      );
      final tampered = [...raw]..[0] ^= 1;
      expect(
        await identity.verify(
          publicKey: registration.signingPublicKey,
          message: message,
          signature: tampered,
        ),
        isFalse,
      );
      expect(
        await ecdsa.verify(
          message,
          signature: Signature(tampered, publicKey: signingPublic),
        ),
        isFalse,
      );
    }

    _reach('agreement-interoperability');
    final nativeSecret = await identity.agree(backend, email, peerSpki);
    final dartSecret = await (await ecdh.sharedSecretKey(
      keyPair: peer,
      remotePublicKey: agreementPublic,
    )).extractBytes();
    expect(nativeSecret.length, 32);
    expect(_same(nativeSecret, dartSecret), isTrue);
    final repeated = await identity.agree(
      backend,
      email.toUpperCase(),
      peerSpki,
    );
    expect(_same(nativeSecret, repeated), isTrue);

    _reach('native-input-rejection');
    // Call the channel directly to exercise native bounds/point validation too.
    const channel = MethodChannel('symply_budget/device_identity');
    final offCurve = base64Url.decode(base64Url.normalize(peerSpki));
    offCurve.fillRange(27, 91, 0);
    for (final invalid in <(String, String, String)>[
      ('sign', 'message', _encode(List<int>.filled(128 * 1024 + 1, 0))),
      ('sign', 'message', 'AA='),
      ('agree', 'peerPublicKey', _encode(offCurve)),
      ('agree', 'peerPublicKey', '$peerSpki='),
    ]) {
      var rejected = false;
      try {
        await channel.invokeMethod<Object?>(invalid.$1, {
          'backend': backend.toString(),
          'email': email,
          invalid.$2: invalid.$3,
        });
      } on PlatformException catch (error) {
        rejected = error.code == 'invalid_request' && error.details == null;
      }
      expect(rejected, isTrue);
    }

    for (final invalid in <Map<String, String>>[
      {
        'publicKey': _encode(offCurve),
        'message': '',
        'signature': _encode(List<int>.filled(64, 0)),
      },
      {
        'publicKey': registration.signingPublicKey,
        'message': 'AA=',
        'signature': _encode(List<int>.filled(64, 0)),
      },
      {
        'publicKey': registration.signingPublicKey,
        'message': '',
        'signature': _encode(List<int>.filled(63, 0)),
      },
      {
        'publicKey': registration.signingPublicKey,
        'message': _encode(List<int>.filled(128 * 1024 + 1, 0)),
        'signature': _encode(List<int>.filled(64, 0)),
      },
    ]) {
      var rejected = false;
      try {
        await channel.invokeMethod<Object?>('verify', invalid);
      } on PlatformException catch (error) {
        rejected = error.code == 'invalid_request' && error.details == null;
      }
      expect(rejected, isTrue);
    }
    expect(
      await identity.verify(
        publicKey: registration.signingPublicKey,
        message: [],
        signature: List<int>.filled(64, 0),
      ),
      isFalse,
    );

    _reach('scoped-native-sync-roundtrip');
    // Force the actual platform AES channel even for a small HDK. A rejecting
    // fallback makes a native-provider failure observable instead of passing
    // through Dart. Production channel thresholds are not changed.
    final originalProvider = Cryptography.instance;
    Cryptography.instance = _NativeAesRequired();
    addTearDown(() => Cryptography.instance = originalProvider);
    _bufferChecks['nativeAesWithoutFallback'] = true;
    const deviceId = '22222222-2222-4222-8222-222222222222';
    const memberId = '33333333-3333-4333-8333-333333333333';
    const householdId = '11111111-1111-4111-8111-111111111111';
    final scoped = NativeSyncCrypto(
      backend: backend,
      email: email,
      deviceId: deviceId,
    );
    final hdk = await generateHdk(1);
    final operation = BudgetOp(
      opId: '44444444-4444-4444-8444-444444444444',
      hlc: HlcClock(deviceId).send(1).stamp,
      deviceId: deviceId,
      memberId: memberId,
      entity: EntityKind.settings,
      entityId: 'settings',
      action: OpAction.upsert,
      fields: {'name': 'Synthetic crypto gate'},
    );
    final sealed = await sealOp(
      op: operation,
      householdId: householdId,
      hdk: hdk,
      signingKeyHandle: scoped.keyHandle,
      sign: scoped.sign,
    );
    final opened = await openSealedOp(
      sealed: sealed,
      householdId: householdId,
      keyring: {1: hdk},
      authorSigningPublicKey: registration.signingPublicKey,
      authorDeviceId: deviceId,
      verify: scoped.verify,
    );
    expect(
      canonicalJson(opened.toJson()) == canonicalJson(operation.toJson()),
      isTrue,
    );
    final corrupted = fromBase64Url(sealed.payload);
    corrupted[corrupted.length - 1] ^= 1;
    await expectLater(
      openSealedOp(
        sealed: SealedOpUpload(
          opId: sealed.opId,
          keyEpoch: sealed.keyEpoch,
          payload: toBase64Url(corrupted),
        ),
        householdId: householdId,
        keyring: {1: hdk},
        authorSigningPublicKey: registration.signingPublicKey,
        authorDeviceId: deviceId,
        verify: scoped.verify,
      ),
      throwsA(
        isA<CryptoError>().having((e) => e.code, 'code', 'seal.bad_signature'),
      ),
    );
    _reach('large-native-aes-buffer');
    final largeOperation = BudgetOp(
      opId: '55555555-5555-4555-8555-555555555555',
      hlc: HlcClock(deviceId).send(2).stamp,
      deviceId: deviceId,
      memberId: memberId,
      entity: EntityKind.transaction,
      entityId: '66666666-6666-4666-8666-666666666666',
      action: OpAction.upsert,
      fields: {'note': '界' * 500, 'payee': '界' * 100},
    );
    final large = await sealOp(
      op: largeOperation,
      householdId: householdId,
      hdk: hdk,
      signingKeyHandle: scoped.keyHandle,
      sign: scoped.sign,
    );
    expect(fromBase64Url(large.payload).length > 2000, isTrue);
    expect(fromBase64Url(large.payload).length < sealedPayloadMaxBytes, isTrue);
    _bufferChecks['largeLegalOperation'] = true;
    for (var attempt = 0; attempt < 3; attempt++) {
      final decoded = await openSealedOp(
        sealed: large,
        householdId: householdId,
        keyring: {1: hdk},
        authorSigningPublicKey: registration.signingPublicKey,
        authorDeviceId: deviceId,
        verify: scoped.verify,
      );
      expect(
        canonicalJson(decoded.toJson()) ==
            canonicalJson(largeOperation.toJson()),
        isTrue,
      );
    }
    _bufferChecks['repeatedNativeOpen'] = true;
    _reach('native-hdk-buffer');
    final envelope = await wrapHdkForDevice(
      hdk: hdk,
      householdId: householdId,
      recipientDeviceId: deviceId,
      senderAgreementKeyHandle: scoped.keyHandle,
      recipientAgreementPublicKey: registration.agreementPublicKey,
      agree: scoped.agree,
    );
    final recovered = await unwrapHdk(
      envelope: envelope,
      householdId: householdId,
      recipientAgreementKeyHandle: scoped.keyHandle,
      senderAgreementPublicKey: registration.agreementPublicKey,
      agree: scoped.agree,
    );
    final rawOriginal = await exportHdkRaw(hdk);
    final rawRecovered = await exportHdkRaw(recovered);
    try {
      expect(_same(rawOriginal, rawRecovered), isTrue);
    } finally {
      rawOriginal.fillRange(0, rawOriginal.length, 0);
      rawRecovered.fillRange(0, rawRecovered.length, 0);
    }

    _reach('public-pair-stable');
    final after = await identity.forAccount(backend, email);
    expect(after.signingPublicKey == registration.signingPublicKey, isTrue);
    expect(after.agreementPublicKey == registration.agreementPublicKey, isTrue);
    expect(_bufferChecks.values.every((value) => value), isTrue);
    _reach('assertions-complete');
  });
}

String _encode(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');
bool _same(List<int> a, List<int> b) =>
    a.length == b.length &&
    List.generate(a.length, (i) => a[i] == b[i]).every((v) => v);

void _reach(String stage) {
  _stage = stage;
  _report('RUNNING');
}

void _report(String status) {
  debugPrintSynchronously('SYMPLY_IDENTITY_CRYPTO_GATE: $status $_stage');
  if (!_validRunId || !(Platform.isIOS || Platform.isAndroid)) return;
  try {
    final directory = Platform.isIOS
        ? Directory('${Directory.systemTemp.parent.path}/Documents')
        : Directory.systemTemp;
    directory.createSync(recursive: true);
    final path = '${directory.path}/symply-identity-crypto-$_runId.json';
    File('$path.tmp')
      ..writeAsStringSync(
        jsonEncode({
          'runId': _runId,
          'pid': pid,
          'status': status,
          'stage': _stage,
          'bufferChecks': _bufferChecks,
        }),
        flush: true,
      )
      ..renameSync(path);
  } on FileSystemException {
    debugPrintSynchronously('SYMPLY_IDENTITY_CRYPTO_GATE: report-unavailable');
  }
}

/// Test-only routing policy, with real native cryptography and no fallback.
class _NativeAesRequired extends FlutterCryptography {
  @override
  AesGcm aesGcm({int secretKeyLength = 32, int nonceLength = 12}) {
    if (nonceLength != 12) throw StateError('Native AES nonce unsupported.');
    return FlutterAesGcm(
      secretKeyLength: secretKeyLength,
      channelPolicy: const CryptographyChannelPolicy(
        minLength: 0,
        maxLength: null,
      ),
      fallback: _RejectAesFallback(secretKeyLength),
    );
  }
}

class _RejectAesFallback extends AesGcm {
  _RejectAesFallback(this.secretKeyLength) : super.constructor();
  @override
  final int secretKeyLength;
  @override
  int get nonceLength => 12;
  @override
  Future<SecretBox> encrypt(
    List<int> clearText, {
    required SecretKey secretKey,
    List<int>? nonce,
    List<int> aad = const [],
    Uint8List? possibleBuffer,
  }) async => throw StateError('Native AES required; fallback refused.');
  @override
  Future<List<int>> decrypt(
    SecretBox secretBox, {
    required SecretKey secretKey,
    List<int> aad = const [],
    Uint8List? possibleBuffer,
  }) async => throw StateError('Native AES required; fallback refused.');
}
