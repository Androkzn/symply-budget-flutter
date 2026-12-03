// MailboxService.pull at Spring a6a83fb: returned-row cursor binding.
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:symply_budget_flutter/sync/relay_api.dart';

import 'relay_api_test.dart'
    show householdId, token, record, jsonResponse, failure;

void main() {
  Future<RelayPage> pull(
    List<int> sequences, {
    required int lastSeq,
    bool hasMore = false,
    int after = 7,
    int limit = 3,
  }) {
    final rows = [
      for (var i = 0; i < sequences.length; i++)
        {
          ...record(seq: sequences[i]),
          'opId':
              '44444444-4444-4444-8444-${(i + 1).toString().padLeft(12, '0')}',
        },
    ];
    final client = MockClient((request) async {
      expect(request.method, 'GET');
      expect(request.url.path, '/v1/households/$householdId/ops');
      expect(request.url.queryParameters, {
        'after': '$after',
        'limit': '$limit',
      });
      return jsonResponse({
        'ops': rows,
        'hasMore': hasMore,
        'lastSeq': lastSeq,
      });
    });
    addTearDown(client.close);
    return RelayApi(
      baseUri: Uri.parse('https://api.example.test/v1/'),
      client: client,
    ).pull(token, householdId, after: after, limit: limit);
  }

  void expectPage(
    RelayPage page,
    List<int> sequences, {
    required int lastSeq,
    bool hasMore = false,
  }) {
    expect(page.ops.map((op) => op.seq), sequences);
    expect(page.lastSeq, lastSeq);
    expect(page.hasMore, hasMore);
  }

  final invalidResponse = throwsA(failure(RelayFailureKind.invalidResponse));

  test('nonempty final page binds cursor to its final row', () async {
    expectPage(await pull([8, 9], lastSeq: 9), [8, 9], lastSeq: 9);
  });

  test('full nonfinal page binds cursor to its final row', () async {
    expectPage(
      await pull([8, 9, 10], lastSeq: 10, hasMore: true),
      [8, 9, 10],
      lastSeq: 10,
      hasMore: true,
    );
  });

  test('empty final page retains the requested cursor', () async {
    expectPage(await pull([], lastSeq: 7), [], lastSeq: 7);
  });

  test('strictly ascending sequence gaps remain valid', () async {
    expectPage(await pull([9, 14], lastSeq: 14), [9, 14], lastSeq: 14);
  });

  test('nonempty page cannot advertise a cursor beyond its rows', () async {
    await expectLater(pull([8, 9], lastSeq: 10), invalidResponse);
  });

  test('empty page cannot advance the requested cursor', () async {
    await expectLater(pull([], lastSeq: 8), invalidResponse);
  });

  test('page cannot advertise a cursor below its final row', () async {
    await expectLater(pull([8, 9], lastSeq: 8), invalidResponse);
  });

  test('hasMore requires a full page including when empty', () async {
    for (final sequences in <List<int>>[
      [],
      [8],
      [8, 9],
    ]) {
      await expectLater(
        pull(
          sequences,
          lastSeq: sequences.isEmpty ? 7 : sequences.last,
          hasMore: true,
        ),
        invalidResponse,
      );
    }
  });

  test('a full final page remains valid', () async {
    expectPage(await pull([8, 9, 10], lastSeq: 10), [8, 9, 10], lastSeq: 10);
  });

  test('rows at or below after cannot publish a page', () async {
    for (final seq in [6, 7]) {
      await expectLater(pull([seq, 8], lastSeq: 8), invalidResponse);
    }
  });
}
