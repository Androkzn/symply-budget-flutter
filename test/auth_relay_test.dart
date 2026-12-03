import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:symply_budget_flutter/auth/auth.dart';
import 'package:symply_budget_flutter/sync/relay_api.dart';

final base = DateTime.utc(2026, 12, 3, 18);
const user = AuthUser(
  id: '00000000-0000-4000-8000-000000000001',
  email: 'fixture@example.test',
  displayName: 'Fixture',
);
const deviceId = '00000000-0000-4000-8000-000000000002';
const device = DeviceRegistration(
  name: 'fixture',
  agreementPublicKey: 'test-agreement',
  signingPublicKey: 'test-signing',
);
Session grant({
  String access = 'access-old',
  String refresh = 'refresh-old',
  int minutes = 10,
  AuthUser account = user,
  String id = deviceId,
}) => Session(
  user: account,
  accessToken: access,
  refreshToken: refresh,
  expiresAt: base.add(Duration(minutes: minutes)),
  deviceId: id,
);
Session fresh() =>
    grant(access: 'access-new', refresh: 'refresh-new', minutes: 60);
Matcher relayError(RelayFailureKind kind) =>
    isA<RelayFailure>().having((e) => e.kind, 'kind', kind);

class ScriptAuth
    implements
        AuthTransport,
        RegistrationTransport,
        BackendScopedAuthTransport {
  @override
  Uri get baseUri => Uri.parse('https://api.example.test/v1');
  final refreshes = <String>[];
  final revoked = <String>[];
  int signIns = 0, registers = 0;
  Future<Session> Function()? login;
  Future<Session> Function(String)? renew;
  Future<AuthUser> Function()? registration;
  @override
  Future<Session> signIn({
    required String email,
    required String password,
    required DeviceRegistration device,
  }) async {
    signIns++;
    return login == null ? grant() : await login!();
  }

  @override
  Future<Session> refresh(String token) async {
    refreshes.add(token);
    return renew == null ? fresh() : await renew!(token);
  }

  @override
  Future<void> signOut(String token) async {
    revoked.add(token);
  }

  @override
  Future<AuthUser> register({
    required String email,
    required String password,
    required String displayName,
  }) async {
    registers++;
    return registration == null ? user : await registration!();
  }
}

class Harness {
  Harness({
    SessionStore? store,
    Session? initial,
    Future<http.Response> Function(http.Request)? handler,
  }) {
    storage = store ?? MemorySessionStore(StoredSession(initial ?? grant()));
    auth = AuthController(
      sessionStore: storage,
      transport: api,
      deviceRegistration: (_) async => device,
      now: () => clock,
    );
    client = MockClient((request) async {
      requests.add(request);
      return handler == null
          ? http.Response('[]', 200)
          : await handler(request);
    });
    relay = AuthenticatedRelay(
      controller: auth,
      api: RelayApi(
        baseUri: Uri.parse('https://api.example.test/v1'),
        client: client,
      ),
    );
    addTearDown(close);
  }
  var clock = base;
  final api = ScriptAuth();
  late final SessionStore storage;
  late final AuthController auth;
  late final MockClient client;
  late final AuthenticatedRelay relay;
  final requests = <http.Request>[];
  bool disposed = false;
  void close() {
    if (!disposed) {
      disposed = true;
      auth.dispose();
      client.close();
    }
  }
}

class SlowWrite extends MemorySessionStore {
  SlowWrite(super.session);
  final entered = Completer<void>(), release = Completer<void>();
  @override
  Future<void> write(StoredSession value) async {
    entered.complete();
    await release.future;
    await super.write(value);
  }
}

class SlowRead extends MemorySessionStore {
  SlowRead(super.session);
  final entered = Completer<void>(), release = Completer<void>();
  bool first = true;
  @override
  Future<StoredSession?> read() async {
    final saved = session;
    if (first) {
      first = false;
      entered.complete();
      await release.future;
    }
    return saved;
  }
}

class PartialWriteFailure extends MemorySessionStore {
  PartialWriteFailure(super.session);
  @override
  Future<void> write(StoredSession value) async {
    await super.write(value);
    throw Exception('synthetic secure-write details');
  }
}

class ScopedMemory extends MemorySessionStore
    implements BackendScopedSessionStore {
  ScopedMemory(super.session, this.apiBaseUri);
  @override
  final Uri apiBaseUri;
}

String authorization(http.Request r) =>
    r.headers['Authorization'] ?? r.headers['authorization'] ?? '';

void main() {
  test('cold fresh session supplies credentials internally through typed relay only', () async {
    final h = Harness();
    expect(await h.relay.households(), isEmpty);
    expect(authorization(h.requests.single), 'Bearer access-old');
    expect(h.api.refreshes, isEmpty);
    expect(h.auth.deviceId, deviceId);
  });
  test('concurrent cold callers share one expired refresh and await secure persistence', () async {
    final h = Harness(initial: grant(minutes: -1));
    final response = Completer<Session>(), entered = Completer<void>();
    h.api.renew = (_) {
      entered.complete();
      return response.future;
    };
    final other = AuthenticatedRelay(
      controller: h.auth,
      api: RelayApi(
        baseUri: Uri.parse('https://api.example.test/v1'),
        client: h.client,
      ),
    );
    final pending = Future.wait([h.relay.households(), other.households()]);
    await entered.future;
    expect(h.api.refreshes, ['refresh-old']);
    expect(h.requests, isEmpty);
    response.complete(fresh());
    await pending;
    expect(h.requests, hasLength(2));
    expect(
      h.requests.every((r) => authorization(r) == 'Bearer access-new'),
      isTrue,
    );
    expect((await h.storage.read())!.session.refreshToken, 'refresh-new');
  });
  test('live expiry rotates once before online request without involving local budget', () async {
    final h = Harness(initial: grant(minutes: 1));
    await h.auth.restore();
    h.clock = base.add(const Duration(minutes: 2));
    await h.relay.households();
    expect(h.api.refreshes, ['refresh-old']);
    expect(authorization(h.requests.single), 'Bearer access-new');
  });
  test('explicit401 refreshes then retries only once', () async {
    final h = Harness(
      handler: (r) async => authorization(r) == 'Bearer access-old'
          ? http.Response('', 401)
          : http.Response('[]', 200),
    );
    expect(await h.relay.households(), isEmpty);
    expect(h.requests, hasLength(2));
    expect(h.api.refreshes, ['refresh-old']);
  });
  test(
    'concurrent401 callers never replay a single-use refresh token',
    () async {
      final response = Completer<Session>(), entered = Completer<void>();
      final h = Harness(
        handler: (r) async => authorization(r) == 'Bearer access-old'
            ? http.Response('', 401)
            : http.Response('[]', 200),
      );
      h.api.renew = (_) {
        entered.complete();
        return response.future;
      };
      final pending = Future.wait([h.relay.households(), h.relay.households()]);
      await entered.future;
      await Future<void>.delayed(Duration.zero);
      response.complete(fresh());
      await pending;
      expect(h.api.refreshes, ['refresh-old']);
      expect(h.requests, hasLength(4));
    },
  );
  test('second401 clears credentials and performs no third request', () async {
    final h = Harness(handler: (_) async => http.Response('', 401));
    await expectLater(
      h.relay.households(),
      throwsA(relayError(RelayFailureKind.unauthenticated)),
    );
    expect(h.requests, hasLength(2));
    expect(h.api.refreshes, hasLength(1));
    expect(await h.storage.read(), isNull);
    expect(h.auth.status, AuthStatus.signedOut);
    await expectLater(
      h.relay.households(),
      throwsA(relayError(RelayFailureKind.unauthenticated)),
    );
    expect(h.requests, hasLength(2));
    expect(h.api.refreshes, hasLength(1));
  });
  test(
    'unknown mutation response is never automatically replayed or refreshed',
    () async {
      final h = Harness(handler: (_) async => http.Response('', 503));
      await expectLater(
        h.relay.createHousehold(),
        throwsA(relayError(RelayFailureKind.unavailable)),
      );
      expect(h.requests, hasLength(1));
      expect(h.api.refreshes, isEmpty);
      expect(await h.storage.read(), isNotNull);
      expect(h.auth.status, AuthStatus.signedIn);
    },
  );
  test(
    'role forbidden response retains online session and does not refresh',
    () async {
      final h = Harness(handler: (_) async => http.Response('', 403));
      await expectLater(
        h.relay.households(),
        throwsA(relayError(RelayFailureKind.forbidden)),
      );
      expect(h.api.refreshes, isEmpty);
      expect(await h.storage.read(), isNotNull);
    },
  );
  test(
    'unknown refresh result clears consumed credential and never replays it',
    () async {
      final h = Harness(initial: grant(minutes: -1));
      h.api.renew = (_) async =>
          throw const AuthFailure(AuthFailureKind.unavailable);
      await expectLater(
        h.relay.households(),
        throwsA(relayError(RelayFailureKind.unavailable)),
      );
      await expectLater(
        h.relay.households(),
        throwsA(relayError(RelayFailureKind.unavailable)),
      );
      expect(h.api.refreshes, ['refresh-old']);
      expect(h.requests, isEmpty);
      expect(await h.storage.read(), isNull);
    },
  );
  test('refresh context and rotation invariants reject invalid replies before dispatch', () async {
    for (final invalid in [
      grant(
        account: const AuthUser(
          id: 'other',
          email: 'other@example.test',
          displayName: 'Other',
        ),
        refresh: 'refresh-new',
      ),
      grant(id: 'other', refresh: 'refresh-new'),
      grant(),
      grant(refresh: 'refresh-new', minutes: -1),
    ]) {
      final h = Harness(initial: grant(minutes: -1));
      h.api.renew = (_) async => invalid;
      await expectLater(
        h.relay.households(),
        throwsA(relayError(RelayFailureKind.unauthenticated)),
      );
      expect(h.requests, isEmpty);
      expect(await h.storage.read(), isNull);
    }
  });
  test('signout wins a refresh blocked in secure write and erases late credentials', () async {
    final store = SlowWrite(StoredSession(grant(minutes: -1)));
    final h = Harness(store: store);
    final pending = expectLater(
      h.relay.households(),
      throwsA(relayError(RelayFailureKind.unauthenticated)),
    );
    await store.entered.future;
    final logout = h.auth.signOut();
    await Future<void>.delayed(Duration.zero);
    store.release.complete();
    await Future.wait([pending, logout]);
    expect(store.session, isNull);
    expect(h.auth.status, AuthStatus.signedOut);
    expect(h.requests, isEmpty);
    expect(h.api.revoked.toSet(), {'access-old', 'access-new'});
  });
  test(
    'late relay data after signout is rejected without restoring account',
    () async {
      final entered = Completer<void>(), response = Completer<http.Response>();
      final h = Harness(
        handler: (_) {
          entered.complete();
          return response.future;
        },
      );
      final pending = expectLater(
        h.relay.households(),
        throwsA(relayError(RelayFailureKind.unauthenticated)),
      );
      await entered.future;
      await h.auth.signOut();
      response.complete(http.Response('[]', 200));
      await pending;
      expect(h.auth.user, isNull);
      expect(await h.storage.read(), isNull);
    },
  );
  test(
    'late successful login after explicit signout is revoked and never saved',
    () async {
      final h = Harness(store: MemorySessionStore());
      await h.auth.restore();
      final entered = Completer<void>(), response = Completer<Session>();
      h.api.login = () {
        entered.complete();
        return response.future;
      };
      final login = h.auth.signIn(
        email: user.email,
        password: 'Synthetic-login88!',
      );
      await entered.future;
      await h.auth.signOut();
      response.complete(grant());
      await login;
      expect(h.auth.status, AuthStatus.signedOut);
      expect(await h.storage.read(), isNull);
      expect(h.api.revoked, ['access-old']);
    },
  );
  test(
    'cold read returning after logout cannot resurrect a cached account',
    () async {
      final store = SlowRead(StoredSession(grant()));
      final h = Harness(store: store);
      final restoring = h.auth.restore();
      await store.entered.future;
      await h.auth.signOut();
      store.release.complete();
      await restoring;
      expect(h.auth.status, AuthStatus.signedOut);
      expect(h.auth.user, isNull);
      expect(store.session, isNull);
    },
  );
  test('disposed UI never dispatches relay or notifies; known rotated session stays durable', () async {
    final h = Harness(initial: grant(minutes: -1));
    final response = Completer<Session>(), entered = Completer<void>();
    h.api.renew = (_) {
      entered.complete();
      return response.future;
    };
    final pending = expectLater(
      h.relay.households(),
      throwsA(relayError(RelayFailureKind.unauthenticated)),
    );
    await entered.future;
    h.disposed = true;
    h.auth.dispose();
    response.complete(fresh());
    await pending;
    expect(h.requests, isEmpty);
    expect((await h.storage.read())!.session.refreshToken, 'refresh-new');
    h.client.close();
  });
  test('partial refresh secure write failure revokes issued session and clears old grant', () async {
    final store = PartialWriteFailure(StoredSession(grant(minutes: -1)));
    final h = Harness(store: store);
    await expectLater(
      h.relay.households(),
      throwsA(relayError(RelayFailureKind.unavailable)),
    );
    expect(store.session, isNull);
    expect(h.api.revoked, ['access-new']);
    expect(h.auth.failure, AuthFailureKind.storage);
    expect(h.requests, isEmpty);
  });
  test('cancelled created registration returns signin recovery without auto login or duplicate register', () async {
    final h = Harness(store: MemorySessionStore());
    await h.auth.restore();
    final entered = Completer<void>(), response = Completer<AuthUser>();
    h.api.registration = () {
      entered.complete();
      return response.future;
    };
    final registering = h.auth.register(
      displayName: 'Fixture',
      email: user.email,
      password: 'Synthetic-register88!',
      confirmation: 'Synthetic-register88!',
    );
    await entered.future;
    await h.auth.signOut();
    response.complete(user);
    await registering;
    expect(h.api.signIns, 0);
    expect(h.auth.status, AuthStatus.signedOut);
    expect(h.auth.registrationNotice, contains('Account created'));
    await h.auth.register(
      displayName: 'Fixture',
      email: user.email,
      password: 'Synthetic-register88!',
      confirmation: 'Synthetic-register88!',
    );
    expect(h.api.registers, 1);
  });
  test('cancelled unknown registration result never permits automatic registration replay', () async {
    final h = Harness(store: MemorySessionStore());
    await h.auth.restore();
    final entered = Completer<void>(), response = Completer<AuthUser>();
    h.api.registration = () {
      entered.complete();
      return response.future;
    };
    final registering = h.auth.register(
      displayName: 'Fixture',
      email: user.email,
      password: 'Synthetic-register88!',
      confirmation: 'Synthetic-register88!',
    );
    await entered.future;
    await h.auth.signOut();
    response.completeError(
      const RegistrationFailure(RegistrationFailureKind.unknown),
    );
    await registering;
    await h.auth.register(
      displayName: 'Fixture',
      email: user.email,
      password: 'Synthetic-register88!',
      confirmation: 'Synthetic-register88!',
    );
    expect(h.api.registers, 1);
    expect(h.api.signIns, 0);
  });
  test(
    'definite refresh throttle preserves credential for a later explicit retry',
    () async {
      final h = Harness(initial: grant(minutes: -1));
      h.api.renew = (_) async =>
          throw const AuthFailure(AuthFailureKind.throttled);
      await expectLater(
        h.relay.households(),
        throwsA(relayError(RelayFailureKind.throttled)),
      );
      expect((await h.storage.read())!.session.refreshToken, 'refresh-old');
      h.api.renew = (_) async => fresh();
      await h.relay.households();
      expect(h.api.refreshes, ['refresh-old', 'refresh-old']);
    },
  );
  test(
    'partial login secure write failure clears the partially stored grant',
    () async {
      final store = PartialWriteFailure(null);
      final h = Harness(store: store);
      await h.auth.restore();
      await h.auth.signIn(email: user.email, password: 'Synthetic-login88!');
      expect(store.session, isNull);
      expect(h.auth.status, AuthStatus.signedOut);
      expect(h.auth.failure, AuthFailureKind.storage);
      expect(h.api.revoked, ['access-old']);
    },
  );
  test('reentrant logout during live refresh returns stable denial, never a null lease', () async {
    final h = Harness(initial: grant(minutes: 1));
    await h.auth.restore();
    h.clock = base.add(const Duration(minutes: 2));
    Future<void>? logout;
    h.auth.addListener(() {
      if (h.auth.status == AuthStatus.signedIn) logout ??= h.auth.signOut();
    });
    await expectLater(
      h.relay.households(),
      throwsA(relayError(RelayFailureKind.unauthenticated)),
    );
    await logout;
    expect(h.requests, isEmpty);
    expect(await h.storage.read(), isNull);
  });
  test(
    'cross-backend relay is rejected before reading or sending credentials',
    () async {
      final h = Harness();
      expect(
        () => AuthenticatedRelay(
          controller: h.auth,
          api: RelayApi(
            baseUri: Uri.parse('https://foreign.example.test/v1'),
            client: h.client,
          ),
        ),
        throwsA(relayError(RelayFailureKind.invalidInput)),
      );
      expect(h.requests, isEmpty);
      expect(h.auth.status, AuthStatus.booting);
    },
  );
  test(
    'native session-store backend mismatch is rejected without clearing it',
    () async {
      final store = ScopedMemory(
        StoredSession(grant()),
        Uri.parse('https://foreign.example.test/v1'),
      );
      final auth = AuthController(sessionStore: store, transport: ScriptAuth());
      final client = MockClient(
        (_) async => throw StateError('Must not dispatch'),
      );
      addTearDown(auth.dispose);
      addTearDown(client.close);
      expect(
        () => AuthenticatedRelay(
          controller: auth,
          api: RelayApi(
            baseUri: Uri.parse('https://api.example.test/v1'),
            client: client,
          ),
        ),
        throwsA(relayError(RelayFailureKind.invalidInput)),
      );
      expect(store.session, isNotNull);
    },
  );
  test('budget-bound relay rejects a different user before dispatch', () async {
    final h = Harness();
    final bound = h.relay.forIdentity(
      userId: 'different-account',
      deviceId: deviceId,
    );
    await expectLater(
      bound.households(),
      throwsA(relayError(RelayFailureKind.unauthenticated)),
    );
    expect(h.requests, isEmpty);
    expect(h.auth.user!.id, user.id);
  });
  test(
    'budget-bound relay rejects another enrolled device before dispatch',
    () async {
      final h = Harness();
      final bound = h.relay.forIdentity(
        userId: user.id,
        deviceId: 'another-device',
      );
      await expectLater(
        bound.households(),
        throwsA(relayError(RelayFailureKind.unauthenticated)),
      );
      expect(h.requests, isEmpty);
      expect(h.auth.deviceId, deviceId);
    },
  );
}
