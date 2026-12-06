import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/domain/operations.dart';
import 'package:symply_budget_flutter/sync/crypto.dart';

const household = '11111111-1111-4111-8111-111111111111';
const author = '22222222-2222-4222-8222-222222222222';
const recipient = '33333333-3333-4333-8333-333333333333';
const opId = '44444444-4444-4444-8444-444444444444';

Matcher errorCode(String code) => isA<CryptoError>()
    .having((error) => error.code, 'code', code)
    .having((error) => error.toString(), 'sanitized', 'CryptoError: $code');

Map<String, Object?> jsonMap(Object? value) =>
    Map<String, Object?>.from(value as Map);

final golden = jsonMap(jsonDecode(_nodeVector));
BudgetOp sampleOp() => BudgetOp.fromJson(jsonMap(golden['op']));

void main() {
  test(
    'strict base64url: canonical encoding including unused trailing bits',
    () {
      for (var length = 0; length < 100; length++) {
        final bytes = List.generate(length, (i) => i % 256);
        expect(fromBase64Url(toBase64Url(bytes)), bytes);
      }
      for (final bad in [
        'AA=',
        'AA==',
        'A A',
        'AA\n',
        '+A',
        '/A',
        'A',
        'AB',
        'AAB',
        'éA',
        'AA%3D',
      ]) {
        expect(
          () => fromBase64Url(bad),
          throwsA(errorCode('crypto.encoding')),
          reason: bad,
        );
      }
    },
  );

  test(
    'HDK size, canonical exports, copy isolation, epoch bounds and current key',
    () async {
      final raw = List<int>.filled(32, 17);
      final hdk = await importHdkRaw(raw, 1);
      raw[0] = 0;
      expect((await exportHdkRaw(hdk))[0], 17);
      final exported = await exportHdkRaw(hdk);
      exported[0] = 99;
      expect((await exportHdkRaw(hdk))[0], 17);
      final fresh = await generateHdk(maxKeyEpoch);
      expect((await exportHdkRaw(fresh)).length, 32);
      expect(currentHdk({1: hdk, maxKeyEpoch: fresh}), same(fresh));
      expect(currentHdk({}), isNull);
      for (final epoch in [0, -1, maxKeyEpoch + 1]) {
        await expectLater(
          generateHdk(epoch),
          throwsA(errorCode('key.invalid_epoch')),
        );
      }
      for (final raw in [
        <int>[],
        List<int>.filled(31, 0),
        List<int>.filled(33, 0),
        List<int>.filled(32, 256),
      ]) {
        await expectLater(
          importHdkRaw(raw, 1),
          throwsA(errorCode('key.invalid_raw')),
        );
      }
    },
  );

  test('restored nonce budget permits exactly 2^32 reservations', () async {
    final hdk = await importHdkRaw(
      List<int>.filled(32, 0),
      1,
      messagesUsed: maxMessagesPerKey - 1,
    );
    recordKeyUse(hdk);
    expect(hdk.messagesUsed, maxMessagesPerKey);
    expect(
      () => recordKeyUse(hdk),
      throwsA(errorCode('crypto.key_budget_exhausted')),
    );
    for (final used in [-1, maxMessagesPerKey + 1]) {
      await expectLater(
        importHdkRaw(List<int>.filled(32, 0), 1, messagesUsed: used),
        throwsA(errorCode('crypto.key_budget_exhausted')),
      );
    }
  });

  test('public P256 SPKI is canonical; reject raw points, DER suffixes and other OIDs', () {
    final encoded = golden['signingSpki'] as String;
    expect(toBase64Url(importP256Spki(encoded).toDer()), encoded);
    final der = fromBase64Url(encoded);
    final wrongOid = der.toList()..[22] ^= 1;
    for (final invalid in [
      '$encoded=',
      toBase64Url(der.sublist(26)),
      toBase64Url([...der, 0]),
      toBase64Url(wrongOid),
    ]) {
      expect(
        () => importP256Spki(invalid),
        throwsA(errorCode('key.invalid_public')),
      );
    }
  });

  test(
    'typed wire JSON round trips; fractional and unsafe epochs are rejected',
    () {
      final sealed = SealedOpUpload.fromJson(jsonMap(golden['sealed']));
      final envelope = KeyEnvelopeUpload.fromJson(jsonMap(golden['envelope']));
      expect(sealed.toJson(), golden['sealed']);
      expect(envelope.toJson(), golden['envelope']);
      for (final badEpoch in [null, 0, -1, 1.5, maxKeyEpoch + 1, '7']) {
        expect(
          () => SealedOpUpload.fromJson({
            ...sealed.toJson(),
            'keyEpoch': badEpoch,
          }),
          throwsA(errorCode('seal.malformed')),
        );
        expect(
          () => KeyEnvelopeUpload.fromJson({
            ...envelope.toJson(),
            'keyEpoch': badEpoch,
          }),
          throwsA(errorCode('envelope.invalid')),
        );
      }
    },
  );

  test(
    'size and epoch rejection occurs before verification or key lookup',
    () async {
      Future<BudgetOp> open(String payload, {int epoch = 1}) => openSealedOp(
        sealed: SealedOpUpload(opId: opId, keyEpoch: epoch, payload: payload),
        householdId: household,
        keyring: {},
        authorSigningPublicKey: '',
        authorDeviceId: author,
      );
      await expectLater(
        open('A' * (sealedPayloadMaxChars + 1)),
        throwsA(errorCode('seal.too_large')),
      );
      await expectLater(
        open(toBase64Url(List<int>.filled(sealedPayloadMaxBytes + 1, 0))),
        throwsA(errorCode('seal.too_large')),
      );
      for (final value in ['', 'AA=', toBase64Url(List<int>.filled(91, 0))]) {
        await expectLater(open(value), throwsA(errorCode('seal.malformed')));
      }
      for (final epoch in [0, -1, maxKeyEpoch + 1]) {
        await expectLater(
          open(toBase64Url(List<int>.filled(92, 0)), epoch: epoch),
          throwsA(errorCode('seal.malformed')),
        );
      }
    },
  );

  test('VM reports missing P256 backend distinctly and fails closed', () async {
    await expectLater(
      openSealedOp(
        sealed: SealedOpUpload.fromJson(jsonMap(golden['sealed'])),
        householdId: household,
        keyring: {},
        authorSigningPublicKey: golden['signingSpki'] as String,
        authorDeviceId: author,
      ),
      throwsA(errorCode('crypto.unsupported_backend')),
    );
  }, skip: kIsWeb ? 'VM backend check' : false);

  test('native verification false or any exception rejects without fallback', () async {
    for (final NativeVerify verify in [
      (_, _, _) async => false,
      (_, _, _) async => throw StateError('sensitive native details'),
      (_, _, _) async => throw UnimplementedError('native unavailable'),
      (_, _, _) async => throw const CryptoError('crypto.unsupported_backend'),
    ]) {
      var calls = 0;
      await expectLater(
        openSealedOp(
          sealed: SealedOpUpload.fromJson(jsonMap(golden['sealed'])),
          householdId: household,
          // A rejecting callback must run before missing-key lookup. In Chrome
          // the default verifier would accept this golden if retried.
          keyring: {},
          authorSigningPublicKey: golden['signingSpki'] as String,
          authorDeviceId: author,
          verificationAlgorithm: Ecdsa.p256(Sha256()),
          verify: (message, signature, spki) async {
            calls++;
            return verify(message, signature, spki);
          },
        ),
        throwsA(errorCode('seal.bad_signature')),
      );
      expect(calls, 1);
    }
  });

  test('invalid SPKI is rejected before native verification', () async {
    var called = false;
    await expectLater(
      openSealedOp(
        sealed: SealedOpUpload.fromJson(jsonMap(golden['sealed'])),
        householdId: household,
        keyring: {},
        authorSigningPublicKey: '${golden['signingSpki']}=',
        authorDeviceId: author,
        verify: (_, _, _) async {
          called = true;
          return true;
        },
      ),
      throwsA(errorCode('seal.bad_signature')),
    );
    expect(called, isFalse);
  });

  group(
    'real P256 library keys (cryptography WebCrypto backend)',
    () {
      late Ecdsa ecdsa;
      late Ecdh ecdh;
      late EcKeyPair signing;
      late EcKeyPair sender;
      late EcKeyPair receiver;
      late HouseholdKey hdk;
      late String signingSpki;
      late String senderSpki;
      late String receiverSpki;
      late NativeSign sign;
      late NativeAgree agree;

      setUp(() async {
        ecdsa = Ecdsa.p256(Sha256());
        ecdh = Ecdh.p256(length: 32);
        // Ephemeral test keys only. Production module never generates device keys.
        signing = await ecdsa.newKeyPair();
        sender = await ecdh.newKeyPair();
        receiver = await ecdh.newKeyPair();
        signingSpki = toBase64Url((await signing.extractPublicKey()).toDer());
        senderSpki = toBase64Url((await sender.extractPublicKey()).toDer());
        receiverSpki = toBase64Url((await receiver.extractPublicKey()).toDer());
        hdk = await generateHdk(7);
        sign = (handle, message) async {
          expect(handle, 'signing-handle');
          return (await ecdsa.sign(message, keyPair: signing)).bytes;
        };
        agree = (handle, peer) async {
          expect(handle, anyOf('sender-handle', 'receiver-handle'));
          final shared = await ecdh.sharedSecretKey(
            keyPair: handle == 'sender-handle' ? sender : receiver,
            remotePublicKey: EcPublicKey.parseDer(peer, type: KeyPairType.p256),
          );
          return shared.extractBytes();
        };
      });

      Future<SealedOpUpload> seal() => sealOp(
        op: sampleOp(),
        householdId: household,
        hdk: hdk,
        signingKeyHandle: 'signing-handle',
        sign: sign,
      );

      Future<BudgetOp> open(
        SealedOpUpload sealed, {
        String hh = household,
        String device = author,
        Map<int, HouseholdKey>? ring,
        String? publicKey,
      }) => openSealedOp(
        sealed: sealed,
        householdId: hh,
        keyring: ring ?? {7: hdk},
        authorSigningPublicKey: publicKey ?? signingSpki,
        authorDeviceId: device,
      );

      Future<KeyEnvelopeUpload> wrap() => wrapHdkForDevice(
        hdk: hdk,
        householdId: household,
        recipientDeviceId: recipient,
        senderAgreementKeyHandle: 'sender-handle',
        recipientAgreementPublicKey: receiverSpki,
        agree: agree,
      );

      Future<HouseholdKey> unwrap(
        KeyEnvelopeUpload envelope, {
        String hh = household,
        String? peer,
      }) => unwrapHdk(
        envelope: envelope,
        householdId: hh,
        recipientAgreementKeyHandle: 'receiver-handle',
        senderAgreementPublicKey: peer ?? senderSpki,
        agree: agree,
      );

      Future<SealedOpUpload> rawSeal(
        List<int> plaintext, {
        List<int>? aad,
        String wireOpId = opId,
      }) async {
        final actualAad = aad ?? opAad(household, 7, wireOpId);
        final box = await AesGcm.with256bits().encrypt(
          plaintext,
          secretKey: SecretKey(await exportHdkRaw(hdk)),
          aad: actualAad,
        );
        final body = box.concatenation();
        // Sign the expected wire AAD, so a changed encryption AAD exercises GCM.
        final sig = await sign('signing-handle', [
          ...opAad(household, 7, wireOpId),
          ...body,
        ]);
        return SealedOpUpload(
          opId: wireOpId,
          keyEpoch: 7,
          payload: toBase64Url([...body, ...sig]),
        );
      }

      test(
        'op roundtrip and raw64 single-hash signature; random nonces',
        () async {
          final sealed = await seal();
          expect((await open(sealed)).toJson(), sampleOp().toJson());
          final bytes = fromBase64Url(sealed.payload);
          final body = bytes.sublist(0, bytes.length - 64);
          final signature = Signature(
            bytes.sublist(bytes.length - 64),
            publicKey: await signing.extractPublicKey(),
          );
          final message = [...opAad(household, 7, opId), ...body];
          expect(await ecdsa.verify(message, signature: signature), isTrue);
          expect(
            await ecdsa.verify(
              (await Sha256().hash(message)).bytes,
              signature: signature,
            ),
            isFalse,
          );
          expect(
            fromBase64Url((await seal()).payload).sublist(0, 12),
            isNot(bytes.sublist(0, 12)),
          );
          expect(hdk.messagesUsed, 2);
        },
      );

      test('every byte of nonce, ciphertext, tag and signature rejects before key lookup', () async {
        final sealed = await seal();
        final original = fromBase64Url(sealed.payload);
        for (var i = 0; i < original.length; i++) {
          final tampered = original.toList()..[i] ^= 1;
          await expectLater(
            open(
              SealedOpUpload(
                opId: opId,
                keyEpoch: 7,
                payload: toBase64Url(tampered),
              ),
              ring: {},
            ),
            throwsA(errorCode('seal.bad_signature')),
            reason: 'payload byte $i',
          );
        }
      });

      test('every byte of AAD authenticates independently through signature and GCM', () async {
        final sealed = await seal();
        final bytes = fromBase64Url(sealed.payload);
        final body = bytes.sublist(0, bytes.length - 64);
        final aad = opAad(household, 7, opId);
        final plaintext = utf8.encode(jsonEncode(sampleOp().toJson()));
        for (var i = 0; i < aad.length; i++) {
          final changed = aad.toList()..[i] ^= 1;
          final sig = await sign('signing-handle', [...changed, ...body]);
          await expectLater(
            open(
              SealedOpUpload(
                opId: opId,
                keyEpoch: 7,
                payload: toBase64Url([...body, ...sig]),
              ),
            ),
            throwsA(errorCode('seal.bad_signature')),
            reason: 'signature AAD byte $i',
          );
          await expectLater(
            open(await rawSeal(plaintext, aad: changed)),
            throwsA(errorCode('seal.decrypt_failed')),
            reason: 'GCM AAD byte $i',
          );
        }
      });

      test(
        'valid signature cannot hide tampered nonce/ciphertext/tag',
        () async {
          final sealed = await seal();
          final bytes = fromBase64Url(sealed.payload);
          final body = bytes.sublist(0, bytes.length - 64);
          for (var i = 0; i < body.length; i++) {
            final changed = body.toList()..[i] ^= 1;
            final signature = await sign('signing-handle', [
              ...opAad(household, 7, opId),
              ...changed,
            ]);
            await expectLater(
              open(
                SealedOpUpload(
                  opId: opId,
                  keyEpoch: 7,
                  payload: toBase64Url([...changed, ...signature]),
                ),
              ),
              throwsA(errorCode('seal.decrypt_failed')),
              reason: 'GCM body byte $i',
            );
          }
        },
      );

      test(
        'wrong epoch, household, author, directory key and HDK fail closed',
        () async {
          final sealed = await seal();
          await expectLater(
            open(sealed, ring: {}),
            throwsA(errorCode('seal.unknown_epoch')),
          );
          await expectLater(
            open(
              SealedOpUpload(opId: opId, keyEpoch: 8, payload: sealed.payload),
            ),
            throwsA(errorCode('seal.bad_signature')),
          );
          await expectLater(
            open(sealed, hh: recipient),
            throwsA(errorCode('seal.bad_signature')),
          );
          await expectLater(
            open(
              SealedOpUpload(
                opId: recipient,
                keyEpoch: 7,
                payload: sealed.payload,
              ),
            ),
            throwsA(errorCode('seal.bad_signature')),
          );
          await expectLater(
            open(sealed, device: recipient),
            throwsA(errorCode('seal.mismatch')),
          );
          final other = await ecdsa.newKeyPair();
          await expectLater(
            open(
              sealed,
              publicKey: toBase64Url((await other.extractPublicKey()).toDer()),
            ),
            throwsA(errorCode('seal.bad_signature')),
          );
          await expectLater(
            open(sealed, publicKey: 'invalid'),
            throwsA(errorCode('seal.bad_signature')),
          );
          await expectLater(
            open(sealed, ring: {7: await generateHdk(7)}),
            throwsA(errorCode('seal.decrypt_failed')),
          );
          await expectLater(
            open(sealed, ring: {7: await generateHdk(8)}),
            throwsA(errorCode('seal.unknown_epoch')),
          );
        },
      );

      test(
        'authenticated invalid plaintext and opId/author binding are rejected',
        () async {
          for (final plaintext in [
            <int>[255],
            utf8.encode('{'),
            utf8.encode('[]'),
            utf8.encode('{}'),
            utf8.encode(
              jsonEncode({...sampleOp().toJson(), 'action': 'unsupported'}),
            ),
            utf8.encode(
              jsonEncode({
                ...sampleOp().toJson(),
                'fields': {'currency': 'invalid'},
              }),
            ),
            // Mixed builds: an op from a newer build carries an envelope key
            // or an entity field this build does not know. It is rejected
            // whole (never applied with the field dropped), so the caller
            // quarantines the exact bytes (PRODUCT_BASELINE: unknown
            // version rejects; RN UnsupportedBatchVersionError).
            utf8.encode(
              jsonEncode({...sampleOp().toJson(), 'schemaVersion': 2}),
            ),
            utf8.encode(
              jsonEncode({
                ...sampleOp().toJson(),
                'fields': {
                  ...(sampleOp().toJson()['fields'] as Map),
                  'futureField': 'x',
                },
              }),
            ),
          ]) {
            await expectLater(
              open(await rawSeal(plaintext)),
              throwsA(errorCode('seal.invalid_op')),
            );
          }
          final changedId = {...sampleOp().toJson(), 'opId': recipient};
          await expectLater(
            open(await rawSeal(utf8.encode(jsonEncode(changedId)))),
            throwsA(errorCode('seal.mismatch')),
          );
          final changedAuthor = {
            ...sampleOp().toJson(),
            'deviceId': recipient,
            'hlc': '0000000000001-0000-$recipient',
          };
          await expectLater(
            open(await rawSeal(utf8.encode(jsonEncode(changedAuthor)))),
            throwsA(errorCode('seal.mismatch')),
          );
        },
      );

      test(
        'native signing exceptions and non-raw64 signatures are sanitized',
        () async {
          for (final NativeSign badSign in [
            (_, _) async => throw StateError('secret details'),
            (_, _) async => List.filled(63, 0),
            (_, _) async => List.filled(64, 256),
          ]) {
            await expectLater(
              sealOp(
                op: sampleOp(),
                householdId: household,
                hdk: hdk,
                signingKeyHandle: 'signing-handle',
                sign: badSign,
              ),
              throwsA(errorCode('seal.sign_failed')),
            );
          }
          expect(
            hdk.messagesUsed,
            3,
          ); // failed seals consume their reservation too
        },
      );

      test(
        'real ECDH envelope roundtrip, fixed wire size, salt/nonce randomness',
        () async {
          final envelope = await wrap();
          expect(envelope.payload.length, 123);
          expect(fromBase64Url(envelope.payload).length, 92);
          final key = await unwrap(envelope);
          expect(key.epoch, 7);
          expect(await exportHdkRaw(key), await exportHdkRaw(hdk));
          expect((await wrap()).payload, isNot(envelope.payload));
        },
      );

      test(
        'every envelope salt/nonce/ciphertext/tag byte is authenticated',
        () async {
          final envelope = await wrap();
          final bytes = fromBase64Url(envelope.payload);
          for (var i = 0; i < bytes.length; i++) {
            final changed = bytes.toList()..[i] ^= 1;
            await expectLater(
              unwrap(
                KeyEnvelopeUpload(
                  keyEpoch: 7,
                  recipientDeviceId: recipient,
                  payload: toBase64Url(changed),
                ),
              ),
              throwsA(errorCode('envelope.invalid')),
              reason: 'envelope byte $i',
            );
          }
        },
      );

      test('envelope AAD relabeling, wrong peer, malformed input and native errors', () async {
        final envelope = await wrap();
        for (final changed in [
          KeyEnvelopeUpload(
            keyEpoch: 8,
            recipientDeviceId: recipient,
            payload: envelope.payload,
          ),
          KeyEnvelopeUpload(
            keyEpoch: 7,
            recipientDeviceId: author,
            payload: envelope.payload,
          ),
        ]) {
          await expectLater(
            unwrap(changed),
            throwsA(errorCode('envelope.invalid')),
          );
        }
        await expectLater(
          unwrap(envelope, hh: recipient),
          throwsA(errorCode('envelope.invalid')),
        );
        await expectLater(
          unwrap(envelope, peer: receiverSpki),
          throwsA(errorCode('envelope.invalid')),
        );
        for (final malformed in [
          '',
          '${envelope.payload}=',
          'A' * 2049,
          toBase64Url(List.filled(91, 0)),
          toBase64Url(List.filled(93, 0)),
        ]) {
          await expectLater(
            unwrap(
              KeyEnvelopeUpload(
                keyEpoch: 7,
                recipientDeviceId: recipient,
                payload: malformed,
              ),
            ),
            throwsA(errorCode('envelope.invalid')),
          );
        }
        for (final NativeAgree bad in [
          (_, _) async => throw StateError('private failure'),
          (_, _) async => [0],
          (_, _) async => List<int>.filled(32, 256),
          (_, _) async => List<int>.filled(32, -1),
        ]) {
          await expectLater(
            unwrapHdk(
              envelope: envelope,
              householdId: household,
              recipientAgreementKeyHandle: 'receiver-handle',
              senderAgreementPublicKey: senderSpki,
              agree: bad,
            ),
            throwsA(errorCode('envelope.invalid')),
          );
        }
      });

      test(
        'native verification callback uses exact golden message/raw64/SPKI',
        () async {
          final sealed = SealedOpUpload.fromJson(jsonMap(golden['sealed']));
          final payload = fromBase64Url(sealed.payload);
          final signatureStart = payload.length - 64;
          final key = await importHdkRaw(
            fromBase64Url(golden['hdk'] as String),
            7,
          );
          var calls = 0;
          final op = await openSealedOp(
            sealed: sealed,
            householdId: household,
            keyring: {7: key},
            authorSigningPublicKey: golden['signingSpki'] as String,
            authorDeviceId: author,
            // Deliberately incompatible: the provided callback must take
            // precedence, even over a configured library implementation.
            verificationAlgorithm: Ecdsa.p384(Sha384()),
            verify: (message, signature, spki) async {
              calls++;
              expect(message, [
                ...opAad(household, 7, opId),
                ...payload.sublist(0, signatureStart),
              ]);
              expect(signature, payload.sublist(signatureStart));
              expect(signature.length, 64);
              expect(spki, fromBase64Url(golden['signingSpki'] as String));
              return ecdsa.verify(
                message,
                signature: Signature(
                  signature,
                  publicKey: EcPublicKey.parseDer(spki, type: KeyPairType.p256),
                ),
              );
            },
          );
          expect(calls, 1);
          expect(op.toJson(), sampleOp().toJson());
        },
      );

      test(
        'Node WebCrypto reference golden: op and ECDH+HKDF envelope',
        () async {
          final goldenKey = await importHdkRaw(
            fromBase64Url(golden['hdk'] as String),
            7,
          );
          final op = await openSealedOp(
            sealed: SealedOpUpload.fromJson(jsonMap(golden['sealed'])),
            householdId: household,
            keyring: {7: goldenKey},
            authorSigningPublicKey: golden['signingSpki'] as String,
            authorDeviceId: author,
          );
          expect(op.toJson(), sampleOp().toJson());
          final jwk = jsonMap(golden['recipientPrivate']);
          final receiver = EcKeyPairData(
            d: fromBase64Url(jwk['d'] as String),
            x: fromBase64Url(jwk['x'] as String),
            y: fromBase64Url(jwk['y'] as String),
            type: KeyPairType.p256,
          );
          final unwrapped = await unwrapHdk(
            envelope: KeyEnvelopeUpload.fromJson(jsonMap(golden['envelope'])),
            householdId: household,
            recipientAgreementKeyHandle: 'golden-test-key',
            senderAgreementPublicKey: golden['senderSpki'] as String,
            agree: (handle, peer) async => (await ecdh.sharedSecretKey(
              keyPair: receiver,
              remotePublicKey: EcPublicKey.parseDer(
                peer,
                type: KeyPairType.p256,
              ),
            )).extractBytes(),
          );
          expect(await exportHdkRaw(unwrapped), await exportHdkRaw(goldenKey));
        },
      );
    },
    skip: kIsWeb ? false : 'cryptography 2.9 P256 requires WebCrypto; run flutter test --platform chrome --no-pub test/sync/crypto_test.dart',
  );
}

// Offline Node WebCrypto golden generated with the exact algorithms/layouts in
// symply-budget-ionic a6a83fb app/src/app/crypto/{seal,envelope}. Deterministic
// HDK=00..1f, op nonce=20..2b, salt=40..5f, envelope nonce=60..6b. P256 keys and
// signature were generated once in Node; the private JWK is TEST ONLY.
// Node: shared=deriveBits(ECDH,256); HKDF(SHA-256,salt,UTF8(info),256);
// encrypt(AES-GCM,nonce,AAD,HDK); sign(ECDSA/SHA-256,AAD||nonce||ct).
const _nodeVector = r'''{
  "household": "11111111-1111-4111-8111-111111111111",
  "author": "22222222-2222-4222-8222-222222222222",
  "recipient": "33333333-3333-4333-8333-333333333333",
  "op": {
    "opId": "44444444-4444-4444-8444-444444444444",
    "hlc": "0000000000001-0000-22222222-2222-4222-8222-222222222222",
    "deviceId": "22222222-2222-4222-8222-222222222222",
    "memberId": "55555555-5555-4555-8555-555555555555",
    "entity": "settings",
    "entityId": "settings",
    "action": "upsert",
    "fields": {
      "currency": "CAD"
    }
  },
  "hdk": "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8",
  "signingSpki": "MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEDH7UQA0aNcFEuEHxzxB30wffJrAFa9EoldaWiRAgLYatAGjvymi9uGIZRo2ndJvdCOt-U6IG34MVOveuIzRhnQ",
  "senderSpki": "MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAE5bsbf1UFTD264Cohb8U3wSgNxAPLSZZ-j_gSFqDRDNHwI_zJzXnNHTGlAj6Ci9yBGhlG2q34qrbM68K0n_9uZQ",
  "recipientPrivate": {
    "key_ops": [
      "deriveBits"
    ],
    "ext": true,
    "kty": "EC",
    "x": "9MG6H9ncYvex8XIXOWT6BgishnBN12Es27V-WnHJZY8",
    "y": "QIvAkt6xpV3t78Vvw0jjPocTQHgga0n-sw0r31jih0o",
    "crv": "P-256",
    "d": "YP2LZkE2lixk-gsQKAJovAM_rtdAz8vPDjhd7qNhBRk"
  },
  "sealed": {
    "opId": "44444444-4444-4444-8444-444444444444",
    "keyEpoch": 7,
    "payload": "ICEiIyQlJicoKSorqRjJACX8ODQ4SHb69SzAzeRk2KiztE7aWMJYP3G-aj1YutEwuhEB7iDJWqZsKzPqikaPrKAeHVH-Uk8tfII67egW_Camp9WmpljbFYlvC1PnugE2hcmrKv198AciLqzuL2YcZPp2rMH7rpY1kdThMRT0-Svyu-ZpcsglPce1sBoO1k-zCdwxg0i7kFg8EiSU5fgGB-Gq6LgCOo8duOHj7_XXUUqxkRL-qNPrhoQfLp6ehomxfO76CF71w5DTD-aH25ZDI1mz8WpgKICL2uae-fgH2TyjsWf2dcYrZmUnLnlIfQDs7k1T3jYKr_idj9l16EWQ-lZ-cVrQWHJXJ1YZla7jJE-oPE9hhjFwC8rQtuOcqKd1RCely1EJUF082yPb4VLZA724lQBcrcNKBXXxXRXASfKcuTaCFAwBVPSWhKvxRT8r3Hwc27-Nz2AxSGZfhbu8RpvokcGoUepzoqCOFa_4ZArCv2ohzzQ3z2-FrshR1rySeOISciMaLQ"
  },
  "envelope": {
    "keyEpoch": 7,
    "recipientDeviceId": "33333333-3333-4333-8333-333333333333",
    "payload": "QEFCQ0RFRkdISUpLTE1OT1BRUlNUVVZXWFlaW1xdXl9gYWJjZGVmZ2hpamuEqKvhGjoREfZBWO5QRETKjgaXHhJGM8ugnBfv7ehJfSD0anyf_EnljDOpGsccCDA"
  }
}''';
