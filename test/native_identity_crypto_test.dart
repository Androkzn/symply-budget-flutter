import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/auth/auth_transport.dart';
import 'package:symply_budget_flutter/auth/native_device_identity.dart';

String encode(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

// Generator point, canonical prime256v1 SPKI.
const peer =
    'MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEaxfR8uEsQkf4vOblY6RA8ncDfYEt6zOg9KE5RdiYwpZP40Li_hp_m47n60p8D54WK84zV2sxXs7LtkBoN79R9Q';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('symply_budget/device_identity');
  const identity = NativeDeviceIdentity(channel);
  final backend = Uri.parse('https://example.test/v1');
  const email = 'Account@example.test';
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  Object? response;

  setUp(() {
    calls.clear();
    response = null;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return response;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  final identityFailure = isA<AuthFailure>().having(
    (e) => e.kind,
    'kind',
    AuthFailureKind.deviceIdentity,
  );

  test(
    'sign sends original bytes once with exact scoped argument names',
    () async {
      response = encode(List<int>.generate(64, (i) => i));
      expect(
        await identity.sign(backend, email, [0, 255, 128, 1]),
        List<int>.generate(64, (i) => i),
      );
      expect(calls.single.method, 'sign');
      expect(calls.single.arguments, {
        'backend': backend.toString(),
        'email': email,
        'message': 'AP-AAQ',
      });
    },
  );

  test('agreement sends canonical peer SPKI and returns shared32', () async {
    response = encode(List<int>.filled(32, 7));
    expect(await identity.agree(backend, email, peer), List<int>.filled(32, 7));
    expect(calls.single.method, 'agree');
    expect(calls.single.arguments, {
      'backend': backend.toString(),
      'email': email,
      'peerPublicKey': peer,
    });
  });

  test(
    'sign allows empty and 128 KiB messages, rejects oversized/nonbytes',
    () async {
      response = encode(List<int>.filled(64, 1));
      await identity.sign(backend, email, []);
      expect((calls.last.arguments as Map)['message'], '');
      await identity.sign(backend, email, List<int>.filled(128 * 1024, 0));
      for (final invalid in [
        List<int>.filled(128 * 1024 + 1, 0),
        [-1],
        [256],
      ]) {
        await expectLater(
          identity.sign(backend, email, invalid),
          throwsA(identityFailure),
        );
      }
      expect(calls.length, 2);
    },
  );

  test(
    'rejects invalid peer size, alphabet, padding, header and curve',
    () async {
      final bytes = base64Url.decode(base64Url.normalize(peer));
      for (final invalid in [
        '', '$peer=', '${peer.substring(0, 121)}!',
        encode(List<int>.filled(91, 0)),
        encode([...bytes]..[22] = 8),
        encode([...bytes]..[26] = 2),
        encode([...bytes, 0]),
        // Same decoded bytes but nonzero unused base64 bits.
        '${peer.substring(0, 121)}R',
      ]) {
        await expectLater(
          identity.agree(backend, email, invalid),
          throwsA(identityFailure),
        );
      }
      expect(calls, isEmpty);
    },
  );

  test('rejects empty or NUL scopes before invoking native', () async {
    await expectLater(
      identity.sign(backend, '', [1]),
      throwsA(identityFailure),
    );
    await expectLater(
      identity.sign(backend, 'a\u0000b', [1]),
      throwsA(identityFailure),
    );
    await expectLater(
      identity.agree(Uri(), email, peer),
      throwsA(identityFailure),
    );
    expect(calls, isEmpty);
  });

  test(
    'rejects malformed response types, lengths, encoding and trailing bits',
    () async {
      for (final method in ['sign', 'agree']) {
        final size = method == 'sign' ? 64 : 32;
        final canonical = encode(List<int>.filled(size, 0));
        for (final invalid in <Object?>[
          null,
          5,
          [1, 2],
          {'privateKey': 'secret'},
          '',
          encode(List<int>.filled(size - 1, 0)),
          encode(List<int>.filled(size + 1, 0)),
          '$canonical=',
          '${canonical.substring(0, canonical.length - 1)}B',
          '!' * canonical.length,
        ]) {
          response = invalid;
          await expectLater(
            method == 'sign'
                ? identity.sign(backend, email, [1])
                : identity.agree(backend, email, peer),
            throwsA(identityFailure),
          );
        }
      }
    },
  );

  test('native failures are sanitized, never trigger key creation', () async {
    for (final method in ['sign', 'agree']) {
      for (final code in [
        'storage',
        'identity_incomplete',
        'invalid_request',
        'secret',
      ]) {
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          throw PlatformException(
            code: code,
            message: 'private secret',
            details: {'key': 'secret'},
          );
        });
        try {
          await (method == 'sign'
              ? identity.sign(backend, email, [1])
              : identity.agree(backend, email, peer));
          fail('Expected sanitized failure');
        } on AuthFailure catch (failure) {
          expect(failure.kind, AuthFailureKind.deviceIdentity);
          expect(failure.toString(), isNot(contains('secret')));
        }
      }
    }
    expect(
      calls.every((call) => call.method == 'sign' || call.method == 'agree'),
      isTrue,
    );
  });

  test(
    'verify sends exactly publicKey message signature and returns bool',
    () async {
      for (final valid in [true, false]) {
        response = valid;
        expect(
          await identity.verify(
            publicKey: peer,
            message: [0, 255, 128, 1],
            signature: List<int>.filled(64, 1),
          ),
          valid,
        );
        expect(calls.last.method, 'verify');
        expect(calls.last.arguments, {
          'publicKey': peer,
          'message': 'AP-AAQ',
          'signature': encode(List<int>.filled(64, 1)),
        });
      }
      response = true;
      await identity.verify(
        publicKey: peer,
        message: [],
        signature: List<int>.filled(64, 1),
      );
      await identity.verify(
        publicKey: peer,
        message: List<int>.filled(128 * 1024, 0),
        signature: List<int>.filled(64, 1),
      );
      expect(calls.every((call) => call.method == 'verify'), isTrue);
    },
  );

  test(
    'verify rejects invalid keys messages signatures before native call',
    () async {
      for (final key in [
        '',
        '$peer=',
        encode(List<int>.filled(91, 0)),
        '${peer.substring(0, 121)}R',
      ]) {
        await expectLater(
          identity.verify(
            publicKey: key,
            message: [],
            signature: List<int>.filled(64, 1),
          ),
          throwsA(identityFailure),
        );
      }
      for (final message in [
        List<int>.filled(128 * 1024 + 1, 0),
        [-1],
        [256],
      ]) {
        await expectLater(
          identity.verify(
            publicKey: peer,
            message: message,
            signature: List<int>.filled(64, 1),
          ),
          throwsA(identityFailure),
        );
      }
      for (final signature in [
        <int>[],
        List<int>.filled(63, 0),
        List<int>.filled(65, 0),
        List<int>.filled(64, -1),
        List<int>.filled(64, 256),
      ]) {
        await expectLater(
          identity.verify(publicKey: peer, message: [], signature: signature),
          throwsA(identityFailure),
        );
      }
      expect(calls, isEmpty);
    },
  );

  test(
    'verify rejects nonboolean responses and sanitizes platform failures',
    () async {
      for (final invalid in <Object?>[
        null,
        0,
        1,
        'true',
        [],
        {'valid': true},
      ]) {
        response = invalid;
        await expectLater(
          identity.verify(
            publicKey: peer,
            message: [],
            signature: List<int>.filled(64, 1),
          ),
          throwsA(identityFailure),
        );
      }
      for (final code in ['invalid_request', 'storage', 'secret']) {
        messenger.setMockMethodCallHandler(
          channel,
          (_) async => throw PlatformException(
            code: code,
            message: 'private secret',
            details: 'secret',
          ),
        );
        try {
          await identity.verify(
            publicKey: peer,
            message: [],
            signature: List<int>.filled(64, 1),
          );
          fail('Expected sanitized failure');
        } on AuthFailure catch (failure) {
          expect(failure.kind, AuthFailureKind.deviceIdentity);
          expect(failure.toString(), isNot(contains('secret')));
        }
      }
    },
  );

  test('unsupported and missing plugins map to notConfigured', () async {
    for (final exception in [
      PlatformException(code: 'unsupported', message: 'secret'),
      MissingPluginException('secret'),
    ]) {
      messenger.setMockMethodCallHandler(channel, (_) async => throw exception);
      for (final future in [
        identity.sign(backend, email, [1]),
        identity.agree(backend, email, peer),
        identity.verify(
          publicKey: peer,
          message: [],
          signature: List<int>.filled(64, 1),
        ),
      ]) {
        await expectLater(
          future,
          throwsA(
            isA<AuthFailure>().having(
              (e) => e.kind,
              'kind',
              AuthFailureKind.notConfigured,
            ),
          ),
        );
      }
    }
  });
}
