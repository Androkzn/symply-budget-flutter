import 'dart:async';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/auth/auth.dart';

final now = DateTime.utc(2026, 12, 3, 18);
const user = AuthUser(
  id: 'fixture-user',
  email: 'user@example.test',
  displayName: 'Fixture',
);
const device = DeviceRegistration(
  name: 'fixture',
  agreementPublicKey: 'test-agreement',
  signingPublicKey: 'test-signing',
);

Session session({
  bool expired = false,
  String refresh = 'fixture-refresh',
  AuthUser account = user,
}) => Session(
  user: account,
  accessToken: 'fixture-access',
  refreshToken: refresh,
  expiresAt: now.add(Duration(minutes: expired ? -1 : 10)),
  deviceId: 'fixture-device',
);

class FixtureTransport implements AuthTransport {
  int attempts = 0;
  final submitted = Completer<void>();
  final login = Completer<Session>();
  final refreshes = <String>[];
  final revoked = <String>[];
  FutureOr<Session> Function(String)? onRefresh;
  FutureOr<void> Function()? onSignOut;
  String? submittedEmail;
  String? submittedPassword;

  @override
  Future<Session> signIn({
    required String email,
    required String password,
    required DeviceRegistration device,
  }) {
    attempts++;
    submittedEmail = email;
    submittedPassword = password;
    if (!submitted.isCompleted) submitted.complete();
    return login.future;
  }

  @override
  Future<Session> refresh(String refreshToken) async {
    refreshes.add(refreshToken);
    return await onRefresh!(refreshToken);
  }

  @override
  Future<void> signOut(String accessToken) async {
    revoked.add(accessToken);
    await onSignOut?.call();
  }
}

AuthController controllerFor(FixtureTransport api, SessionStore store) =>
    AuthController(
      sessionStore: store,
      transport: api,
      deviceRegistration: (_) async => device,
      now: () => now,
    );

class FailingClearStore extends MemorySessionStore {
  FailingClearStore(super.session);
  bool fail = true;

  @override
  Future<void> clear() async {
    if (fail) throw Exception('storage locked');
    await super.clear();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'publishes a saved session and deduplicates simultaneous submissions',
    () async {
      final api = FixtureTransport();
      final store = MemorySessionStore();
      final controller = controllerFor(api, store);
      addTearDown(controller.dispose);
      await controller.restore();
      final first = controller.signIn(
        email: ' user@example.test ',
        password: ' password ',
      );
      await api.submitted.future;
      await controller.signIn(email: 'other@example.test', password: 'other');
      expect(controller.status, AuthStatus.submitting);
      expect(controller.user, isNull);
      expect(api.attempts, 1);
      expect(api.submittedEmail, user.email);
      expect(api.submittedPassword, ' password ');
      api.login.complete(session());
      await first;
      expect(store.session?.session.user, user);
      expect(controller.user, user);
    },
  );

  test('invalid login remains signed out and writes no session', () async {
    final api = FixtureTransport();
    final store = MemorySessionStore();
    final controller = controllerFor(api, store);
    addTearDown(controller.dispose);
    await controller.restore();
    final pending = controller.signIn(email: user.email, password: 'password');
    await api.submitted.future;
    api.login.completeError(
      const AuthFailure(AuthFailureKind.invalidCredentials),
    );
    await pending;
    expect(controller.status, AuthStatus.signedOut);
    expect(controller.errorMessage, 'Invalid email or password.');
    expect(store.session, isNull);
  });

  test('valid session restores without a refresh', () async {
    final api = FixtureTransport();
    final controller = controllerFor(
      api,
      MemorySessionStore(StoredSession(session())),
    );
    addTearDown(controller.dispose);
    await controller.restore();
    expect(controller.status, AuthStatus.signedIn);
    expect(api.refreshes, isEmpty);
  });

  test('expired session refreshes once and persists rotated token', () async {
    final api = FixtureTransport()
      ..onRefresh = (_) => session(refresh: 'rotated');
    final store = MemorySessionStore(StoredSession(session(expired: true)));
    final controller = controllerFor(api, store);
    addTearDown(controller.dispose);
    await Future.wait([controller.restore(), controller.restore()]);
    expect(api.refreshes, ['fixture-refresh']);
    expect(store.session?.session.refreshToken, 'rotated');
    expect(controller.status, AuthStatus.signedIn);
  });

  for (final failure in [
    AuthFailureKind.expired,
    AuthFailureKind.unavailable,
    AuthFailureKind.deviceRevoked,
  ]) {
    test(
      'refresh failure $failure ends the online session without replay',
      () async {
        final api = FixtureTransport()
          ..onRefresh = (_) => throw AuthFailure(failure);
        final store = MemorySessionStore(StoredSession(session(expired: true)));
        final controller = controllerFor(api, store);
        addTearDown(controller.dispose);
        await controller.restore();
        expect(controller.status, AuthStatus.signedOut);
        expect(controller.failure, failure);
        expect(store.session, isNull);
        await controller.restore();
        expect(api.refreshes, ['fixture-refresh']);
      },
    );
  }

  test(
    'an undelivered refresh (offline) keeps the session and retries online',
    () async {
      var offline = true;
      final api = FixtureTransport()
        ..onRefresh = (_) {
          if (offline) throw const AuthUndelivered();
          return session(refresh: 'rotated');
        };
      final store = MemorySessionStore(StoredSession(session(expired: true)));
      final controller = controllerFor(api, store);
      addTearDown(controller.dispose);
      await controller.restore();
      expect(controller.status, AuthStatus.signedIn);
      expect(controller.user, isNotNull);
      expect(store.session?.session.refreshToken, 'fixture-refresh');
      expect(await controller.ensureOnlineSession(), isFalse);
      offline = false;
      expect(await controller.ensureOnlineSession(), isTrue);
      expect(api.refreshes, [
        'fixture-refresh',
        'fixture-refresh',
        'fixture-refresh',
      ]);
      expect(store.session?.session.refreshToken, 'rotated');
    },
  );

  test('refresh refuses a different account', () async {
    const other = AuthUser(
      id: 'other',
      email: 'other@example.test',
      displayName: 'Other',
    );
    final api = FixtureTransport()
      ..onRefresh = (_) => session(refresh: 'rotated', account: other);
    final store = MemorySessionStore(StoredSession(session(expired: true)));
    final controller = controllerFor(api, store);
    addTearDown(controller.dispose);
    await controller.restore();
    expect(controller.failure, AuthFailureKind.invalidResponse);
    expect(controller.user, isNull);
    expect(store.session, isNull);
  });

  test(
    'sign-out removes the visible session and clears storage before revoke',
    () async {
      final store = MemorySessionStore(StoredSession(session()));
      final api = FixtureTransport()
        ..onSignOut = () {
          expect(store.session, isNull);
          throw const AuthFailure(AuthFailureKind.unavailable);
        };
      final controller = controllerFor(api, store);
      addTearDown(controller.dispose);
      await controller.restore();
      final pending = controller.signOut();
      expect(controller.user, isNull);
      await pending;
      expect(controller.status, AuthStatus.signedOut);
      expect(api.revoked, ['fixture-access']);
    },
  );

  test(
    'retry after a failed sign-out clear cannot restore the old user',
    () async {
      final store = FailingClearStore(StoredSession(session()));
      final controller = controllerFor(FixtureTransport(), store);
      addTearDown(controller.dispose);
      await controller.restore();
      await controller.signOut();
      expect(controller.status, AuthStatus.recoveryRequired);
      expect(controller.user, isNull);
      store.fail = false;
      await controller.restore();
      expect(controller.status, AuthStatus.signedOut);
      expect(store.session, isNull);
    },
  );

  test(
    'secure-store adapter scopes records by backend and clears only its own',
    () async {
      FlutterSecureStorage.setMockInitialValues({'unrelated': 'preserved'});
      const storage = FlutterSecureStorage();
      final first = SecureSessionStore(
        apiBaseUri: Uri.parse('https://one.example.test/v1'),
        storage: storage,
      );
      final second = SecureSessionStore(
        apiBaseUri: Uri.parse('https://two.example.test/v1'),
        storage: storage,
      );
      await first.write(StoredSession(session()));
      expect((await first.read())?.session.expiresAt, session().expiresAt);
      expect(await second.read(), isNull);
      await second.write(StoredSession(session(refresh: 'other-scope')));
      await first.clear();
      expect(await first.read(), isNull);
      expect((await second.read())?.session.refreshToken, 'other-scope');
      expect(await storage.read(key: 'unrelated'), 'preserved');
    },
  );
}
