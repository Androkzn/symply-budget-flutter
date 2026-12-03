// Spring a6a83fb / AC-HH-02, AC-SYNC-01 transport subset. No live gate claimed.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:symply_budget_flutter/sync/crypto.dart';
import 'package:symply_budget_flutter/sync/relay_api.dart';

import '../native_identity_crypto_test.dart' show peer;

const householdId = '11111111-1111-4111-8111-111111111111';
const authorId = '22222222-2222-4222-8222-222222222222';
const opId = '44444444-4444-4444-8444-444444444444';
const token = 'synthetic.access.token';
const date = '2026-12-03T12:00:00Z';
const householdJson = {
  'id': householdId,
  'role': 'OWNER',
  'currentKeyEpoch': 1,
  'lastSeq': 0,
  'createdAt': date,
};
const deviceJson = {
  'id': authorId,
  'name': 'Synthetic phone',
  'agreementPublicKey': peer,
  'signingPublicKey': peer,
};
final op = SealedOpUpload(
  opId: opId,
  keyEpoch: 1,
  payload: toBase64Url(List<int>.filled(128, 1)),
);
final envelope = KeyEnvelopeUpload(
  keyEpoch: 1,
  recipientDeviceId: authorId,
  payload: toBase64Url(List<int>.filled(92, 1)),
);
Map<String, Object?> record({int seq = 1}) => {
  ...op.toJson(),
  'seq': seq,
  'authorDeviceId': authorId,
  'createdAt': date,
};
http.Response jsonResponse(Object? value, [int status = 200]) =>
    http.Response.bytes(utf8.encode(jsonEncode(value)), status);
Matcher failure(RelayFailureKind kind) => isA<RelayFailure>()
    .having((e) => e.kind, 'kind', kind)
    .having((e) => e.toString(), 'safe exception', isNot(contains(token)));

void main() {
  RelayApi api(MockClientHandler handler) {
    final client = MockClient(handler);
    addTearDown(client.close);
    return RelayApi(
      baseUri: Uri.parse('https://api.example.test/gateway/team%20one/v1/'),
      client: client,
    );
  }

  void wire(http.Request request, String method, String suffix) {
    expect(request.method, method);
    expect(
      request.url.toString(),
      'https://api.example.test/gateway/team%20one/v1/$suffix',
    );
    expect(request.headers['authorization'], 'Bearer $token');
    expect(request.followRedirects, isFalse);
  }

  test('household list/create/get use exact routes, with no plaintext server fields', () async {
    var calls = 0;
    final client = api((request) async {
      calls++;
      if (calls == 1) {
        wire(request, 'GET', 'households');
        return jsonResponse([householdJson]);
      }
      if (calls == 2) {
        wire(request, 'POST', 'households');
        expect(request.bodyBytes, isEmpty);
        expect(request.headers['content-type'], isNull);
        return jsonResponse(householdJson, 201);
      }
      wire(request, 'GET', 'households/$householdId');
      return jsonResponse(householdJson);
    });
    expect((await client.households(token)).single.id, householdId);
    expect((await client.createHousehold(token)).role, 'OWNER');
    expect((await client.household(token, householdId)).currentKeyEpoch, 1);
    expect(calls, 3);
  });

  test(
    'member directory retains author key association and immutable device list',
    () async {
      final client = api((request) async {
        wire(request, 'GET', 'households/$householdId/members');
        return jsonResponse([
          {
            'userId': authorId,
            'displayName': 'Synthetic member',
            'role': 'ADULT',
            'joinedAt': date,
            'devices': [deviceJson],
          },
        ]);
      });
      final members = await client.members(token, householdId);
      expect(members.single.devices.single.id, authorId);
      expect(members.single.devices.single.signingPublicKey, peer);
      expect(() => members.single.devices.clear(), throwsUnsupportedError);
    },
  );

  test('envelopes upload only wire fields and decode sender binding', () async {
    var calls = 0;
    final client = api((request) async {
      calls++;
      if (request.method == 'POST') {
        wire(request, 'POST', 'households/$householdId/key-envelopes');
        expect(jsonDecode(request.body), {
          'envelopes': [envelope.toJson()],
        });
        return http.Response('', 204);
      }
      wire(request, 'GET', 'households/$householdId/key-envelopes');
      return jsonResponse([
        {...envelope.toJson(), 'senderDeviceId': authorId, 'createdAt': date},
      ]);
    });
    await client.uploadEnvelopes(token, householdId, [envelope]);
    final envelopes = await client.envelopes(token, householdId);
    expect(envelopes.single.senderDeviceId, authorId);
    expect(envelopes.single.upload.recipientDeviceId, authorId);
    expect(calls, 2);
  });

  test(
    'push exact opaque ops, validate acknowledgements, pull cursor/order',
    () async {
      final client = api((request) async {
        if (request.method == 'POST') {
          wire(request, 'POST', 'households/$householdId/ops');
          expect(jsonDecode(request.body), {
            'ops': [op.toJson()],
          });
          return jsonResponse({
            'accepted': [
              {'opId': opId, 'seq': 7},
            ],
          });
        }
        wire(request, 'GET', 'households/$householdId/ops?after=6&limit=20');
        return jsonResponse({
          'ops': [record(seq: 7)],
          'hasMore': false,
          'lastSeq': 7,
        });
      });
      expect(await client.push(token, householdId, [op]), {opId: 7});
      final page = await client.pull(token, householdId, after: 6, limit: 20);
      expect(page.ops.single.authorDeviceId, authorId);
      expect(page.lastSeq, 7);
    },
  );

  for (final (status, kind) in [
    (400, RelayFailureKind.invalidInput),
    (401, RelayFailureKind.unauthenticated),
    (403, RelayFailureKind.forbidden),
    (404, RelayFailureKind.notFound),
    (409, RelayFailureKind.conflict),
    (410, RelayFailureKind.gone),
    (413, RelayFailureKind.invalidInput),
    (429, RelayFailureKind.throttled),
    (503, RelayFailureKind.unavailable),
    (307, RelayFailureKind.invalidResponse),
    (201, RelayFailureKind.invalidResponse),
  ]) {
    test(
      'HTTP $status yields safe kind without retrying a mutating request',
      () async {
        var calls = 0;
        final client = api((_) async {
          calls++;
          return http.Response(token, status);
        });
        await expectLater(
          client.push(token, householdId, [op]),
          throwsA(failure(kind)),
        );
        expect(calls, 1);
      },
    );
  }

  test(
    'invalid token, ids, batch sizes and cursor fail before dispatch',
    () async {
      final client = api((_) async => fail('invalid input dispatched'));
      final rejected = throwsA(failure(RelayFailureKind.invalidInput));
      for (final invalidToken in ['', '$token\r\nInjected:value']) {
        await expectLater(client.households(invalidToken), rejected);
      }
      await expectLater(client.members(token, '../collect'), rejected);
      await expectLater(client.push(token, householdId, []), rejected);
      await expectLater(client.push(token, householdId, [op, op]), rejected);
      await expectLater(
        client.uploadEnvelopes(token, householdId, []),
        rejected,
      );
      await expectLater(client.pull(token, householdId, after: -1), rejected);
      await expectLater(
        client.pull(token, householdId, after: 0, limit: 501),
        rejected,
      );
      await expectLater(
        client.push(token, householdId, [
          SealedOpUpload(opId: opId, keyEpoch: 1, payload: 'AA='),
        ]),
        rejected,
      );
    },
  );

  for (final body in [
    '{',
    '[]',
    '{}',
    jsonEncode({'accepted': []}),
    jsonEncode({
      'accepted': [
        {'opId': authorId, 'seq': 1},
      ],
    }),
    jsonEncode({
      'accepted': [
        {'opId': opId, 'seq': 0},
      ],
    }),
  ]) {
    test(
      'malformed or uncorrelated push success fails safely: $body',
      () async {
        final client = api((_) async => http.Response(body, 200));
        await expectLater(
          client.push(token, householdId, [op]),
          throwsA(failure(RelayFailureKind.invalidResponse)),
        );
      },
    );
  }

  for (final page in [
    {'ops': [], 'hasMore': true, 'lastSeq': 0},
    {
      'ops': [record(seq: 1)],
      'hasMore': false,
      'lastSeq': 0,
    },
    {
      'ops': [record(seq: 2), record(seq: 1)],
      'hasMore': false,
      'lastSeq': 2,
    },
    {
      'ops': [
        {...record(), 'authorDeviceId': 'bad'},
      ],
      'hasMore': false,
      'lastSeq': 1,
    },
    {
      'ops': [
        {...record(), 'payload': 'AA='},
      ],
      'hasMore': false,
      'lastSeq': 1,
    },
    {
      'ops': [
        {...record(), 'createdAt': null},
      ],
      'hasMore': false,
      'lastSeq': 1,
    },
  ]) {
    test(
      'malformed pull page cannot move cursor or apply ops: ${page.keys}',
      () async {
        final client = api((_) async => jsonResponse(page));
        await expectLater(
          client.pull(token, householdId, after: 0),
          throwsA(failure(RelayFailureKind.invalidResponse)),
        );
      },
    );
  }

  test('valid empty page retains cursor and server max', () async {
    final client = api(
      (_) async => jsonResponse({'ops': [], 'hasMore': false, 'lastSeq': 7}),
    );
    final page = await client.pull(token, householdId, after: 7);
    expect(page.ops, isEmpty);
    expect(page.lastSeq, 7);
  });

  test('client failures are sanitized and never replayed', () async {
    final client = api((_) async => throw http.ClientException(token));
    await expectLater(
      client.createHousehold(token),
      throwsA(failure(RelayFailureKind.unavailable)),
    );
  });

  testWidgets('stalled response body aborts at timeout without replay', (
    tester,
  ) async {
    final body = StreamController<List<int>>();
    addTearDown(body.close);
    var aborted = false;
    var calls = 0;
    final client = MockClient.streaming((request, _) async {
      calls++;
      unawaited(
        (request as http.AbortableRequest).abortTrigger!.then(
          (_) => aborted = true,
        ),
      );
      return http.StreamedResponse(body.stream, 200);
    });
    addTearDown(client.close);
    final relay = RelayApi(
      baseUri: Uri.parse('https://api.example.test'),
      client: client,
    );
    final pending = expectLater(
      relay.households(token),
      throwsA(failure(RelayFailureKind.unavailable)),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 10));
    await pending;
    expect(aborted, isTrue);
    expect(calls, 1);
  });
}
