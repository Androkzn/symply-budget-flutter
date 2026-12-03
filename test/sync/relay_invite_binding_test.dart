// A1 frozen protocol: SB-HH-2/3, AC-HH-01 HTTP response/context subset.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:symply_budget_flutter/sync/crypto.dart';
import 'package:symply_budget_flutter/sync/relay_api.dart';

import '../native_identity_crypto_test.dart' show peer;

const home = '11111111-1111-4111-8111-111111111111';
const otherHome = '22222222-2222-4222-8222-222222222222';
const device = '33333333-3333-4333-8333-333333333333';
const otherDevice = '44444444-4444-4444-8444-444444444444';
const requestId = '55555555-5555-4555-8555-555555555555';
const userId = '66666666-6666-4666-8666-666666666666';
const fixtureToken = 'synthetic.token';
const date = '2026-12-03T12:00:00Z';
const code = '0123ABCD';
Map<String, Object?> invite(String status) => {
  'id': requestId,
  'status': status,
  'createdAt': date,
  'expiresAt': '2026-12-04T12:00:00Z',
  'secret': '0123456789abcdefghijkl',
  'code': code,
};
Map<String, Object?> join(
  String status, {
  String household = home,
  String recipient = device,
}) => {
  'id': requestId,
  'status': status,
  'householdId': household,
  'userId': userId,
  'displayName': 'Synthetic member',
  'createdAt': date,
  'device': {
    'id': recipient,
    'name': 'Synthetic phone',
    'agreementPublicKey': peer,
    'signingPublicKey': peer,
  },
};
KeyEnvelopeUpload envelope(String recipient, [int epoch = 1]) =>
    KeyEnvelopeUpload(
      keyEpoch: epoch,
      recipientDeviceId: recipient,
      payload: toBase64Url(List<int>.filled(92, 1)),
    );
Matcher rejected(RelayFailureKind kind) =>
    isA<RelayFailure>().having((error) => error.kind, 'kind', kind);

void main() {
  RelayApi api(
    Object? payload,
    int status, {
    void Function(http.Request)? inspect,
  }) {
    final client = MockClient((request) async {
      inspect?.call(request);
      return http.Response.bytes(utf8.encode(jsonEncode(payload)), status);
    });
    addTearDown(client.close);
    return RelayApi(
      baseUri: Uri.parse('https://api.example.test/v1'),
      client: client,
    );
  }

  test('PENDING create is accepted with exact empty-body POST', () async {
    final relay = api(
      invite('PENDING'),
      201,
      inspect: (request) {
        expect(request.method, 'POST');
        expect(request.url.path, '/v1/households/$home/invites');
        expect(request.bodyBytes, isEmpty);
      },
    );
    expect((await relay.createInvite(fixtureToken, home)).status, 'PENDING');
  });

  for (final status in ['ACCEPTED', 'EXPIRED']) {
    test(
      '$status create is refused instead of presenting an unusable invite',
      () async {
        await expectLater(
          api(invite(status), 201).createInvite(fixtureToken, home),
          throwsA(rejected(RelayFailureKind.invalidResponse)),
        );
      },
    );
  }

  test('PENDING accept binds known household without sending context as extra wire field', () async {
    final relay = api(
      join('PENDING'),
      201,
      inspect: (request) {
        expect(request.url.path, '/v1/invites/accept');
        expect(jsonDecode(request.body), {'code': code});
      },
    );
    final result = await relay.acceptInvite(
      fixtureToken,
      code: code,
      expectedHouseholdId: home,
    );
    expect(result.householdId, home);
    expect(result.status, 'PENDING');
  });

  for (final status in ['APPROVED', 'REJECTED']) {
    test(
      '$status accept is refused as an unexpected lifecycle transition',
      () async {
        await expectLater(
          api(join(status), 201).acceptInvite(fixtureToken, code: code),
          throwsA(rejected(RelayFailureKind.invalidResponse)),
        );
      },
    );
  }

  test(
    'accept refuses a different household from the known invite context',
    () async {
      await expectLater(
        api(
          join('PENDING', household: otherHome),
          201,
        ).acceptInvite(fixtureToken, code: code, expectedHouseholdId: home),
        throwsA(rejected(RelayFailureKind.invalidResponse)),
      );
    },
  );

  test('approve refuses device substitution despite matching request, household and status', () async {
    await expectLater(
      api(
        join('APPROVED', recipient: otherDevice),
        200,
      ).approve(fixtureToken, home, requestId, [envelope(device)]),
      throwsA(rejected(RelayFailureKind.invalidResponse)),
    );
  });

  test(
    'approve accepts exact recipient across multiple epoch envelopes',
    () async {
      final uploads = [envelope(device), envelope(device, 2)];
      final relay = api(
        join('APPROVED'),
        200,
        inspect: (request) {
          expect(
            request.url.path,
            '/v1/households/$home/join-requests/$requestId/approve',
          );
          expect(jsonDecode(request.body), {
            'envelopes': uploads.map((e) => e.toJson()).toList(),
          });
        },
      );
      expect(
        (await relay.approve(fixtureToken, home, requestId, uploads)).device.id,
        device,
      );
    },
  );

  test('mixed approval recipients fail before any HTTP request', () async {
    var calls = 0;
    final relay = api(join('APPROVED'), 200, inspect: (_) => calls++);
    await expectLater(
      relay.approve(fixtureToken, home, requestId, [
        envelope(device),
        envelope(otherDevice, 2),
      ]),
      throwsA(rejected(RelayFailureKind.invalidInput)),
    );
    expect(calls, 0);
  });
}
