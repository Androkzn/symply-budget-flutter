// Spring a6a83fb listForCallingDevice: recipient + epoch directory binding.
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:symply_budget_flutter/sync/relay_api.dart';

import 'relay_api_test.dart'
    show
        householdId,
        authorId,
        opId,
        token,
        date,
        envelope,
        jsonResponse,
        failure;

Map<String, Object?> row(
  int epoch, {
  String recipient = authorId,
  String sender = opId,
  String? payload,
}) => {
  ...envelope.toJson(),
  'keyEpoch': epoch,
  'recipientDeviceId': recipient,
  'senderDeviceId': sender,
  'payload': payload ?? envelope.payload,
  'createdAt': date,
};

void main() {
  Future<List<RelayEnvelope>> list(
    List<Map<String, Object?>> rows, {
    String? expectedRecipientDeviceId,
    void Function()? onDispatch,
  }) {
    final client = MockClient((request) async {
      onDispatch?.call();
      expect(request.method, 'GET');
      expect(request.url.path, '/v1/households/$householdId/key-envelopes');
      expect(request.url.queryParameters, isEmpty);
      expect(request.headers['authorization'], 'Bearer $token');
      return jsonResponse(rows);
    });
    addTearDown(client.close);
    return RelayApi(
      baseUri: Uri.parse('https://api.example.test/v1/'),
      client: client,
    ).envelopes(
      token,
      householdId,
      expectedRecipientDeviceId: expectedRecipientDeviceId,
    );
  }

  final invalidResponse = throwsA(failure(RelayFailureKind.invalidResponse));

  test(
    'distinct epochs bind to expected recipient without imposing order',
    () async {
      final result = await list([
        row(4),
        row(1, payload: 'Ag'),
      ], expectedRecipientDeviceId: authorId);
      expect(result.map((e) => e.upload.keyEpoch), [4, 1]);
      expect(result.map((e) => e.upload.recipientDeviceId), [
        authorId,
        authorId,
      ]);
      expect(() => result.clear(), throwsUnsupportedError);
    },
  );

  test('unexpected recipient is rejected', () async {
    await expectLater(
      list([row(1, recipient: opId)], expectedRecipientDeviceId: authorId),
      invalidResponse,
    );
  });

  test('legacy calls accept homogeneous recipient lists', () async {
    final result = await list([row(1), row(2)]);
    expect(result.map((e) => e.upload.keyEpoch), [1, 2]);
  });

  test('malformed expected recipient fails before HTTP dispatch', () async {
    var calls = 0;
    for (final id in ['', 'invalid', '$authorId\n']) {
      await expectLater(
        list(
          [row(1)],
          expectedRecipientDeviceId: id,
          onDispatch: () => calls++,
        ),
        throwsA(failure(RelayFailureKind.invalidInput)),
      );
    }
    expect(calls, 0);
  });

  test('mixed recipients fail without expected context', () async {
    await expectLater(list([row(1), row(2, recipient: opId)]), invalidResponse);
  });

  test('duplicate epoch with identical payload is rejected', () async {
    await expectLater(list([row(1), row(1)]), invalidResponse);
  });

  test(
    'duplicate epoch with different payload and sender is rejected',
    () async {
      await expectLater(
        list([
          row(1),
          row(1, payload: 'Ag', sender: householdId),
        ], expectedRecipientDeviceId: authorId),
        invalidResponse,
      );
    },
  );

  test('equal payloads across distinct epochs remain valid', () async {
    final result = await list([
      row(1),
      row(2),
    ], expectedRecipientDeviceId: authorId);
    expect(result.map((e) => e.upload.payload), [
      envelope.payload,
      envelope.payload,
    ]);
  });

  test('empty lists are valid with and without expected recipient', () async {
    expect(await list([]), isEmpty);
    expect(await list([], expectedRecipientDeviceId: authorId), isEmpty);
  });

  test('different senders across distinct epochs remain valid', () async {
    final result = await list([
      row(1),
      row(2, sender: householdId),
    ], expectedRecipientDeviceId: authorId);
    expect(result.map((e) => e.senderDeviceId), [opId, householdId]);
  });
}
