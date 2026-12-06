// AC-DATA-01 / SB-DATA-1 account deletion: openapi `deleteAccount`
// (DELETE /me -> 204; 401 Problem), then the local wipe. Every refusal leaves
// the device unchanged.
import 'dart:async';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:symply_budget_flutter/auth/auth.dart';
import 'package:symply_budget_flutter/auth/spring_auth_api.dart';
import 'package:symply_budget_flutter/data/data_controls.dart';
import 'package:symply_budget_flutter/data/local_wipe.dart';
import 'package:symply_budget_flutter/vault/vault_access.dart';

import '../auth_test.dart' show FixtureTransport, now, session;

class DeletingTransport extends FixtureTransport
    implements AccountDeletionTransport {
  final deletes = <String>[];
  final outcomes = <Object?>[];
  @override
  Future<void> deleteAccount(String accessToken) async {
    deletes.add(accessToken);
    final next = outcomes.isEmpty ? null : outcomes.removeAt(0);
    if (next is Completer<void>) return next.future;
    if (next != null) throw next;
  }
}

class Rig {
  Rig(this.dir) {
    FlutterSecureStorage.setMockInitialValues({
      'symply.vault.v1.fixture': 'dek',
      'symply.budget.biometric.v1.enrollment': '{}',
    });
    store = MemorySessionStore(StoredSession(session()));
    auth = AuthController(
      sessionStore: store,
      transport: api,
      deviceRegistration: (_) async => throw UnimplementedError(),
      now: () => now,
    );
    access = VaultAccessController();
    controls = DataControls(
      auth: auth,
      access: access,
      wiper: () async {
        wipes++;
        return LocalDataWiper(secure: const OsSecureStore(), roots: [dir]);
      },
      stopSync: () async => stops++,
    );
  }
  final Directory dir;
  final api = DeletingTransport();
  late final MemorySessionStore store;
  late final AuthController auth;
  late final VaultAccessController access;
  late final DataControls controls;
  var wipes = 0;
  var stops = 0;

  Future<Map<String, String>> secure() =>
      const FlutterSecureStorage().readAll();
}

void main() {
  late Directory dir;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('symply-delete-');
    File('${dir.path}/x.vault').writeAsStringSync('ciphertext');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  group('SpringAuthApi.deleteAccount wire (openapi deleteAccount)', () {
    Future<Object?> call(
      http.Response Function(http.Request) respond, [
      List<http.Request>? seen,
    ]) async {
      final api = SpringAuthApi(
        baseUri: Uri.parse('https://api.example.test'),
        client: MockClient((request) async {
          seen?.add(request);
          return respond(request);
        }),
      );
      try {
        await api.deleteAccount('token-1');
        return null;
      } on AuthFailure catch (failure) {
        return failure.kind;
      }
    }

    test('DELETE /v1/me with the bearer token; 204 is success', () async {
      final seen = <http.Request>[];
      expect(await call((_) => http.Response('', 204), seen), isNull);
      expect(seen.single.method, 'DELETE');
      expect(seen.single.url.toString(), 'https://api.example.test/v1/me');
      expect(seen.single.headers['authorization'], 'Bearer token-1');
      expect(seen.single.body, isEmpty);
    });

    test('401 Problem -> expired; 429 -> throttled; 5xx -> unavailable; an '
        'undocumented 200 is not taken as deletion', () async {
      expect(
        await call(
          (_) => http.Response(
            '{"code":"auth.unauthenticated"}',
            401,
            headers: {'content-type': 'application/problem+json'},
          ),
        ),
        AuthFailureKind.expired,
      );
      expect(
        await call((_) => http.Response('', 429)),
        AuthFailureKind.throttled,
      );
      expect(
        await call((_) => http.Response('', 503)),
        AuthFailureKind.unavailable,
      );
      expect(
        await call((_) => http.Response('{}', 200)),
        AuthFailureKind.invalidResponse,
      );
      expect(
        await call((_) => throw const SocketException('offline')),
        AuthFailureKind.unavailable,
      );
    });
  });

  group('DataControls.deleteAccount', () {
    test('204: server first, then the full local wipe; no logout is sent '
        'because the sessions are gone', () async {
      final rig = Rig(dir);
      final report = await rig.controls.deleteAccount();
      expect(rig.api.deletes, ['fixture-access']);
      expect(rig.api.revoked, isEmpty);
      expect(rig.auth.status, AuthStatus.signedOut);
      expect(await rig.store.read(), isNull);
      expect(rig.wipes, 1);
      expect(rig.stops, 1);
      expect(report.complete, isTrue);
      expect(report.before.secureKeys, hasLength(2));
      expect(await rig.secure(), isEmpty);
      expect(dir.listSync(), isEmpty);
      expect(rig.access.phase, VaultAccessPhase.online);
    });

    test('a stale access token (401) is refreshed once and retried', () async {
      final rig = Rig(dir);
      rig.api.outcomes.add(const AuthFailure(AuthFailureKind.expired));
      rig.api.onRefresh = (_) => session(refresh: 'fresh-refresh');
      await rig.controls.deleteAccount();
      expect(rig.api.refreshes, ['fixture-refresh']);
      expect(rig.api.deletes, hasLength(2));
      expect(rig.wipes, 1);
    });

    for (final (name, failure, refresh) in [
      ('401 twice', AuthFailureKind.expired, true),
      ('offline / 5xx', AuthFailureKind.unavailable, false),
      ('429', AuthFailureKind.throttled, false),
    ]) {
      test('$name: throws, and nothing on this device changes', () async {
        final rig = Rig(dir);
        rig.api.outcomes.addAll([AuthFailure(failure), AuthFailure(failure)]);
        if (refresh) {
          rig.api.onRefresh = (_) => session(refresh: 'fresh-refresh');
        }
        await expectLater(
          rig.controls.deleteAccount(),
          throwsA(isA<AuthFailure>().having((f) => f.kind, 'kind', failure)),
        );
        expect(rig.wipes, 0);
        expect(await rig.secure(), hasLength(2));
        expect(dir.listSync(), hasLength(1));
        expect(rig.auth.status, AuthStatus.signedIn);
        expect(await rig.store.read(), isNotNull);
        expect(
          accountDeletionError(AuthFailure(failure)),
          contains('Nothing was deleted'),
        );
      });
    }
  });

  test(
    'eraseDevice: revokes the session (openapi logout), then wipes',
    () async {
      final rig = Rig(dir);
      await rig.auth.restore();
      final report = await rig.controls.eraseDevice();
      expect(rig.api.revoked, ['fixture-access']);
      expect(rig.api.deletes, isEmpty);
      expect(rig.auth.status, AuthStatus.signedOut);
      expect(report.complete, isTrue);
      expect(await rig.secure(), isEmpty);
      expect(dir.listSync(), isEmpty);
    },
  );

  testWidgets('page: both actions need an explicit confirm; a refused '
      'deletion shows why and keeps the page', (tester) async {
    final rig = Rig(dir);
    rig.api.outcomes.add(const AuthFailure(AuthFailureKind.unavailable));
    await tester.pumpWidget(
      MaterialApp(home: DataControlsPage(controls: rig.controls)),
    );
    await tester.tap(find.byKey(const ValueKey('data-delete-account')));
    await tester.pump();
    expect(find.byKey(const ValueKey('data-delete-panel')), findsOneWidget);
    expect(rig.api.deletes, isEmpty);
    await tester.tap(find.byKey(const ValueKey('data-delete-cancel')));
    await tester.pump();
    expect(find.byKey(const ValueKey('data-delete-panel')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('data-delete-account')));
    await tester.pump();
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('data-delete-confirm')));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    expect(rig.api.deletes, ['fixture-access']);
    expect(
      find.text('Could not reach the server. Nothing was deleted. Try again.'),
      findsOneWidget,
    );
    expect(rig.wipes, 0);

    await tester.tap(find.byKey(const ValueKey('data-erase')));
    await tester.pump();
    expect(find.byKey(const ValueKey('data-erase-panel')), findsOneWidget);
    expect(rig.wipes, 0);
  });
}
