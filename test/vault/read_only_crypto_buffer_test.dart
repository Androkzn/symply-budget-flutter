import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:flutter_test/flutter_test.dart';

import 'encrypted_vault_test.dart' show Fixture;

// Real AES-GCM with the immutable result shape returned by the native channel.
class _ReadOnlyAes extends AesGcm {
  _ReadOnlyAes(this.delegate) : super.constructor();
  final AesGcm delegate;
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
  }) async => List<int>.unmodifiable(
    await delegate.decrypt(
      secretBox,
      secretKey: secretKey,
      aad: aad,
      possibleBuffer: possibleBuffer,
    ),
  );
}

class _ReadOnlyCryptography extends DartCryptography {
  @override
  AesGcm aesGcm({int secretKeyLength = 32, int nonceLength = 12}) =>
      _ReadOnlyAes(
        DartAesGcm(secretKeyLength: secretKeyLength, nonceLength: nonceLength),
      );
}

void main() {
  final previous = Cryptography.instance;
  setUpAll(() => Cryptography.instance = _ReadOnlyCryptography());
  tearDownAll(() => Cryptography.instance = previous);
  test(
    'device snapshot opens repeatedly with immutable native plaintext buffers',
    () async {
      final f = Fixture();
      final vault = await f.open();
      await vault.createDevice({'private': 'fixture'});
      for (var i = 0; i < 3; i++) {
        await vault.lock();
        expect(await vault.openDevice(), {'private': 'fixture'});
      }
    },
  );
  test('legacy fixture migration tolerates immutable decrypted key and snapshot buffers', () async {
    final f = Fixture();
    final vault = await f.open();
    await vault.create('1234', {'private': 'retained fixture'});
    final cipher = Map<String, String>.from(f.snapshots.data);
    expect(await vault.migrateLegacyFixture('1234'), {
      'private': 'retained fixture',
    });
    await vault.lock();
    expect(await vault.openDevice(), {'private': 'retained fixture'});
    expect(f.snapshots.data, cipher);
  });
}
