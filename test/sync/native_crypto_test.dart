import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/auth/auth_transport.dart';
import 'package:symply_budget_flutter/sync/crypto.dart';
import 'package:symply_budget_flutter/sync/native_crypto.dart';

import '../native_identity_crypto_test.dart' show peer;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('symply_budget/device_identity');
  const deviceId = '00000000-0000-4000-8000-000000000002';
  final backend = Uri.parse('https://api.example.test/gateway/v1');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  Object? result;
  final signature = List<int>.generate(64, (index) => index);
  final spki = base64Url.decode(base64Url.normalize(peer));
  late NativeSyncCrypto adapter;
  setUp(() {
    calls.clear();
    result = null;
    adapter = NativeSyncCrypto(
      backend: backend,
      email: ' synthetic@example.test ',
      deviceId: deviceId,
    );
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return result;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('NativeSign binds existing backend/account/device and preserves original message', () async {
    result = toBase64Url(signature);
    final NativeSign sign = adapter.sign;
    expect(await sign(adapter.keyHandle, [1, 255, 0]), signature);
    expect(calls.single.method, 'sign');
    expect(calls.single.arguments, {
      'backend': backend.toString(),
      'email': 'synthetic@example.test',
      'message': 'Af8A',
    });
  });

  test(
    'NativeAgree adapts canonical SPKI bytes to scoped native key lookup',
    () async {
      result = toBase64Url(List<int>.filled(32, 7));
      final NativeAgree agree = adapter.agree;
      expect(await agree(adapter.keyHandle, spki), List<int>.filled(32, 7));
      expect(calls.single.method, 'agree');
      expect(calls.single.arguments, {
        'backend': backend.toString(),
        'email': 'synthetic@example.test',
        'peerPublicKey': peer,
      });
    },
  );

  test('NativeVerify adapts positional ordering without prehashing and preserves rejection', () async {
    final NativeVerify verify = adapter.verify;
    result = true;
    expect(await verify([1, 255, 0], signature, spki), isTrue);
    expect(calls.single.method, 'verify');
    expect(calls.single.arguments, {
      'publicKey': peer,
      'message': 'Af8A',
      'signature': toBase64Url(signature),
    });
    result = false;
    expect(await verify([1, 255, 0], signature, spki), isFalse);
  });

  test(
    'native errors propagate without attempting another provider or enrollment',
    () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        throw PlatformException(
          code: 'storage',
          message: 'private upstream detail',
        );
      });
      await expectLater(
        adapter.verify([1], signature, spki),
        throwsA(isA<AuthFailure>()),
      );
      expect(calls.map((call) => call.method), ['verify']);
    },
  );

  test('another handle is rejected before native calls', () {
    for (final action in [
      () => adapter.sign('another-device', [1]),
      () => adapter.agree('another-device', spki),
    ]) {
      expect(
        action,
        throwsA(
          isA<CryptoError>().having(
            (error) => error.code,
            'code',
            'key.invalid_handle',
          ),
        ),
      );
    }
    expect(calls, isEmpty);
  });

  test('invalid scope fails before native key operations', () {
    for (final uri in [
      'https://person:secret@api.example.test/v1',
      'https://api.example.test/v1?token=value',
      'http://remote.example.test/v1',
      '/v1',
    ]) {
      expect(
        () => NativeSyncCrypto(
          backend: Uri.parse(uri),
          email: 'synthetic@example.test',
          deviceId: deviceId,
        ),
        throwsA(isA<CryptoError>()),
      );
    }
    expect(
      () => NativeSyncCrypto(backend: backend, email: '', deviceId: deviceId),
      throwsA(isA<CryptoError>()),
    );
    expect(
      () => NativeSyncCrypto(
        backend: backend,
        email: 'synthetic@example.test',
        deviceId: 'invalid',
      ),
      throwsA(isA<CryptoError>()),
    );
    expect(calls, isEmpty);
  });
}
