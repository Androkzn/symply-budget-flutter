import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/domain/operations.dart';
import 'package:symply_budget_flutter/sync/crypto.dart';

import 'crypto_test.dart'
    show golden, sampleOp, household, author, recipient, opId, errorCode;

// Exercise real AES-GCM authentication with the native provider's immutable
// output shape. Signature callbacks here isolate ownership; crypto_test.dart's
// browser suite separately verifies real P256 signatures and agreement.
class _ReadOnlyAes extends AesGcm {
  _ReadOnlyAes(this.delegate, this.provider) : super.constructor();
  final AesGcm delegate;
  final _ReadOnlyCryptography provider;
  @override
  int get secretKeyLength => delegate.secretKeyLength;
  @override
  int get nonceLength => delegate.nonceLength;
  @override
  Future<SecretBox> encrypt(
    List<int> clearText, {
    required SecretKey secretKey,
    List<int>? nonce,
    List<int> aad = const [],
    Uint8List? possibleBuffer,
  }) => delegate.encrypt(
    clearText,
    secretKey: secretKey,
    nonce: nonce,
    aad: aad,
    possibleBuffer: possibleBuffer,
  );
  @override
  Future<List<int>> decrypt(
    SecretBox secretBox, {
    required SecretKey secretKey,
    List<int> aad = const [],
    Uint8List? possibleBuffer,
  }) async {
    provider.decryptCalls++;
    final plaintext = List<int>.unmodifiable(
      await delegate.decrypt(
        secretBox,
        secretKey: secretKey,
        aad: aad,
        possibleBuffer: possibleBuffer,
      ),
    );
    provider.outputs.add(plaintext);
    return plaintext;
  }
}

class _ReadOnlyCryptography extends DartCryptography {
  int decryptCalls = 0;
  final outputs = <List<int>>[];
  @override
  AesGcm aesGcm({int secretKeyLength = 32, int nonceLength = 12}) =>
      _ReadOnlyAes(
        DartAesGcm(secretKeyLength: secretKeyLength, nonceLength: nonceLength),
        this,
      );
}

void main() {
  late Cryptography previous;
  late _ReadOnlyCryptography provider;
  late HouseholdKey hdk;
  setUp(() async {
    previous = Cryptography.instance;
    provider = _ReadOnlyCryptography();
    Cryptography.instance = provider;
    hdk = await importHdkRaw(List.generate(32, (i) => i), 7);
  });
  tearDown(() => Cryptography.instance = previous);

  Future<SealedOpUpload> seal(BudgetOp op) => sealOp(
    op: op,
    householdId: household,
    hdk: hdk,
    signingKeyHandle: 'test-only',
    sign: (_, _) async => List.filled(64, 0),
  );

  Future<BudgetOp> open(
    SealedOpUpload sealed, {
    bool signatureValid = true,
    String device = author,
  }) => openSealedOp(
    sealed: sealed,
    householdId: household,
    keyring: {7: hdk},
    authorSigningPublicKey: golden['signingSpki'] as String,
    authorDeviceId: device,
    verify: (_, _, _) async => signatureValid,
  );

  Future<SealedOpUpload> rawSeal(List<int> plaintext) async {
    final box = await AesGcm.with256bits().encrypt(
      plaintext,
      secretKey: SecretKey(await exportHdkRaw(hdk)),
      aad: opAad(household, 7, opId),
    );
    return SealedOpUpload(
      opId: opId,
      keyEpoch: 7,
      payload: toBase64Url([...box.concatenation(), ...List.filled(64, 0)]),
    );
  }

  group('sealed operation immutable provider buffers', () {
    test(
      'real AES-GCM roundtrip preserves operation and provider bytes',
      () async {
        final op = sampleOp();
        expect((await open(await seal(op))).toJson(), op.toJson());
        expect(provider.outputs.single, utf8.encode(jsonEncode(op.toJson())));
      },
    );

    test('large valid operation with maximum note and payee opens', () async {
      final op = BudgetOp.fromJson({
        ...sampleOp().toJson(),
        'entity': 'transaction',
        'entityId': recipient,
        'fields': {'note': '界' * 500, 'payee': '界' * 100},
      });
      final sealed = await seal(op);
      expect(fromBase64Url(sealed.payload).length, greaterThan(2000));
      expect(
        fromBase64Url(sealed.payload).length,
        lessThan(sealedPayloadMaxBytes),
      );
      expect((await open(sealed)).toJson(), op.toJson());
    });

    test('invalid signature fails before AES decryption', () async {
      final sealed = await seal(sampleOp());
      await expectLater(
        open(sealed, signatureValid: false),
        throwsA(errorCode('seal.bad_signature')),
      );
      expect(provider.decryptCalls, 0);
      expect(provider.outputs, isEmpty);
    });

    test('accepted signature cannot hide ciphertext tampering', () async {
      final sealed = await seal(sampleOp());
      final bytes = fromBase64Url(sealed.payload)..[12] ^= 1;
      await expectLater(
        open(
          SealedOpUpload(opId: opId, keyEpoch: 7, payload: toBase64Url(bytes)),
        ),
        throwsA(errorCode('seal.decrypt_failed')),
      );
      expect(provider.decryptCalls, 1);
      expect(provider.outputs, isEmpty);
    });

    test(
      'authenticated operation ID and author mismatches remain rejected',
      () async {
        final changedId = {...sampleOp().toJson(), 'opId': recipient};
        await expectLater(
          open(await rawSeal(utf8.encode(jsonEncode(changedId)))),
          throwsA(errorCode('seal.mismatch')),
        );
        await expectLater(
          open(await seal(sampleOp()), device: recipient),
          throwsA(errorCode('seal.mismatch')),
        );
      },
    );

    test('cleanup never masks authenticated invalid_op errors', () async {
      for (final plaintext in [
        <int>[255],
        utf8.encode('{'),
        utf8.encode('[]'),
        utf8.encode('{}'),
      ]) {
        await expectLater(
          open(await rawSeal(plaintext)),
          throwsA(errorCode('seal.invalid_op')),
        );
        expect(provider.outputs.last, plaintext);
      }
    });
  });

  group('envelope and borrowed buffer ownership', () {
    final expectedShared = List.generate(32, (i) => 255 - i);

    Future<KeyEnvelopeUpload> wrap(NativeAgree agree) => wrapHdkForDevice(
      hdk: hdk,
      householdId: household,
      recipientDeviceId: recipient,
      senderAgreementKeyHandle: 'sender-test-only',
      recipientAgreementPublicKey: golden['senderSpki'] as String,
      agree: agree,
    );

    Future<HouseholdKey> unwrap(
      KeyEnvelopeUpload envelope,
      NativeAgree agree, {
      String context = household,
    }) => unwrapHdk(
      envelope: envelope,
      householdId: context,
      recipientAgreementKeyHandle: 'recipient-test-only',
      senderAgreementPublicKey: golden['senderSpki'] as String,
      agree: agree,
      messagesUsed: 23,
    );

    test('real AES-GCM HDK unwrap preserves bytes, epoch and usage', () async {
      final immutable = List<int>.unmodifiable(expectedShared);
      Future<List<int>> agree(String handle, List<int> peer) async => immutable;
      final envelope = await wrap(agree);
      final restored = await unwrap(envelope, agree);
      expect(restored.epoch, 7);
      expect(restored.messagesUsed, 23);
      expect(await exportHdkRaw(restored), await exportHdkRaw(hdk));
      expect(provider.outputs.single, await exportHdkRaw(hdk));
      expect(immutable, expectedShared);
    });

    test('tampered envelope fails real AES-GCM authentication', () async {
      Future<List<int>> agree(String handle, List<int> peer) async =>
          List<int>.unmodifiable(expectedShared);
      final envelope = await wrap(agree);
      final bytes = fromBase64Url(envelope.payload)..[44] ^= 1;
      await expectLater(
        unwrap(
          KeyEnvelopeUpload(
            keyEpoch: 7,
            recipientDeviceId: recipient,
            payload: toBase64Url(bytes),
          ),
          agree,
        ),
        throwsA(errorCode('envelope.invalid')),
      );
      expect(provider.decryptCalls, 1);
      expect(provider.outputs, isEmpty);
    });

    test('foreign household context fails authenticated unwrap', () async {
      Future<List<int>> agree(String handle, List<int> peer) async =>
          List<int>.unmodifiable(expectedShared);
      final envelope = await wrap(agree);
      await expectLater(
        unwrap(envelope, agree, context: author),
        throwsA(errorCode('envelope.invalid')),
      );
      expect(provider.decryptCalls, 1);
      expect(provider.outputs, isEmpty);
    });

    test('foreign recipient context fails authenticated unwrap', () async {
      Future<List<int>> agree(String handle, List<int> peer) async =>
          List<int>.unmodifiable(expectedShared);
      final envelope = await wrap(agree);
      await expectLater(
        unwrap(
          KeyEnvelopeUpload(
            keyEpoch: 7,
            recipientDeviceId: author,
            payload: envelope.payload,
          ),
          agree,
        ),
        throwsA(errorCode('envelope.invalid')),
      );
      expect(provider.decryptCalls, 1);
      expect(provider.outputs, isEmpty);
    });

    test(
      'immutable native agreement result is accepted without mutation',
      () async {
        final immutable = Uint8List.fromList(expectedShared)
            .asUnmodifiableView();
        Future<List<int>> agree(String handle, List<int> peer) async =>
            immutable;
        final envelope = await wrap(agree);
        expect(fromBase64Url(envelope.payload).length, envelopePayloadBytes);
        expect(immutable, expectedShared);
        expect(
          await exportHdkRaw(await unwrap(envelope, agree)),
          await exportHdkRaw(hdk),
        );
        expect(immutable, expectedShared);
      },
    );

    test(
      'mutable borrowed agreement result and returned key are isolated',
      () async {
        final borrowed = Uint8List.fromList(expectedShared);
        Future<List<int>> agree(String handle, List<int> peer) async =>
            borrowed;
        final envelope = await wrap(agree);
        expect(borrowed, expectedShared);
        final restored = await unwrap(envelope, agree);
        expect(borrowed, expectedShared);
        final expectedKey = await exportHdkRaw(hdk);
        final exported = await exportHdkRaw(restored);
        expect(exported, expectedKey);
        exported.fillRange(0, exported.length, 0);
        borrowed.fillRange(0, borrowed.length, 0);
        expect(await exportHdkRaw(restored), expectedKey);
        expect(provider.outputs.single, expectedKey);
      },
    );
  });
}
