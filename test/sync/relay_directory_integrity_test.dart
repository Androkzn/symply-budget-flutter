// A2 frozen protocol: SB-AUTH-3 / SB-HH-4 directory identity integrity.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:symply_budget_flutter/sync/relay_api.dart';

import '../native_identity_crypto_test.dart' show peer;

String id(int value) =>
    '00000000-0000-4000-8000-${value.toString().padLeft(12, '0')}';
Map<String, Object?> device(
  String identifier, {
  String name = 'Synthetic phone',
}) => {
  'id': identifier,
  'name': name,
  'agreementPublicKey': peer,
  'signingPublicKey': peer,
};
Map<String, Object?> member(
  String identifier,
  List<Object?> devices, {
  String name = 'Synthetic member',
}) => {
  'userId': identifier,
  'displayName': name,
  'role': 'ADULT',
  'joinedAt': '2026-12-03T12:00:00Z',
  'devices': devices,
};
final invalidDirectory = throwsA(
  isA<RelayFailure>().having(
    (e) => e.kind,
    'kind',
    RelayFailureKind.invalidResponse,
  ),
);

void main() {
  Future<List<RelayMember>> directory(List<Object?> rows) {
    final client = MockClient((request) async {
      expect(request.url.path, '/v1/households/${id(99)}/members');
      return http.Response.bytes(utf8.encode(jsonEncode(rows)), 200);
    });
    addTearDown(client.close);
    return RelayApi(
      baseUri: Uri.parse('https://api.example.test/v1'),
      client: client,
    ).members('synthetic.token', id(99));
  }

  test(
    'unique two-member directory preserves exact user/device association',
    () async {
      final rows = await directory([
        member(id(1), [device(id(10))]),
        member(id(2), [device(id(20))]),
      ]);
      expect(rows.map((m) => m.userId), [id(1), id(2)]);
      expect(rows.map((m) => m.devices.single.id), [id(10), id(20)]);
    },
  );

  test('duplicate user identifiers are refused', () async {
    await expectLater(
      directory([
        member(id(1), [device(id(10))]),
        member(id(1), [device(id(20))]),
      ]),
      invalidDirectory,
    );
  });

  test('duplicate device within one member is refused', () async {
    await expectLater(
      directory([
        member(id(1), [device(id(10)), device(id(10))]),
      ]),
      invalidDirectory,
    );
  });

  test('same device under two members is refused instead of overwriting author lookup', () async {
    await expectLater(
      directory([
        member(id(1), [device(id(10))]),
        member(id(2), [device(id(10))]),
      ]),
      invalidDirectory,
    );
  });

  test(
    'shared public keys with distinct device identifiers are not forbidden',
    () async {
      final rows = await directory([
        member(id(1), [device(id(10)), device(id(11))]),
      ]);
      expect(rows.single.devices.length, 2);
      expect(
        rows.single.devices[0].signingPublicKey,
        rows.single.devices[1].signingPublicKey,
      );
    },
  );

  test(
    'member with no active devices remains a valid directory record',
    () async {
      final rows = await directory([member(id(1), [])]);
      expect(rows.single.devices, isEmpty);
    },
  );

  test('user and device identifier namespaces may overlap', () async {
    final rows = await directory([
      member(id(1), [device(id(1))]),
    ]);
    expect(rows.single.userId, rows.single.devices.single.id);
  });

  test('contract maximum of twelve members is enforced', () async {
    await expectLater(
      directory([for (var i = 1; i <= 13; i++) member(id(i), [])]),
      invalidDirectory,
    );
  });

  test(
    'duplicate display names remain allowed across unique identities',
    () async {
      final rows = await directory([
        member(id(1), [
          device(id(10), name: 'Same phone'),
        ], name: 'Same member'),
        member(id(2), [
          device(id(20), name: 'Same phone'),
        ], name: 'Same member'),
      ]);
      expect(rows.length, 2);
      expect(rows[0].displayName, rows[1].displayName);
    },
  );

  test(
    'one malformed nested device prevents partial directory publication',
    () async {
      var published = false;
      final result =
          directory([
            member(id(1), [device(id(10))]),
            member(id(2), [device('malformed')]),
          ]).then((rows) {
            published = true;
            return rows;
          });
      await expectLater(result, invalidDirectory);
      expect(published, isFalse);
    },
  );
}
