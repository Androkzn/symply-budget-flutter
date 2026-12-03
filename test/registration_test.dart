// SB-AUTH-1, SB-AUTH-3 / AC-AUTH-01 registration and enrollment subset.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/auth/auth.dart';

import 'auth_test.dart' show FixtureTransport, device, now, session, user;

const password = ' strong passphrase ';

class RegistrationApi extends FixtureTransport
    implements RegistrationTransport {
  final created = Completer<AuthUser>();
  int registrations = 0;
  String? name;
  String? email;
  String? passwordValue;
  @override
  Future<AuthUser> register({
    required String email,
    required String password,
    required String displayName,
  }) {
    registrations++;
    name = displayName;
    this.email = email;
    passwordValue = password;
    return created.future;
  }
}

class WriteFailureStore extends MemorySessionStore {
  @override
  Future<void> write(StoredSession session) async => throw Exception('locked');
}

Future<void> submit(AuthController c) => c.register(
  displayName: ' Fixture ',
  email: ' user@example.test ',
  password: password,
  confirmation: password,
);
AuthController makeController(
  RegistrationApi api, {
  SessionStore? store,
  Future<DeviceRegistration> Function(String)? identity,
}) => AuthController(
  sessionStore: store ?? MemorySessionStore(),
  transport: api,
  deviceRegistration: identity ?? (_) async => device,
  now: () => now,
);
void main() {
  test(
    'legacy AuthTransport remains sign-in compatible without registration',
    () async {
      final c = AuthController(
        sessionStore: MemorySessionStore(),
        transport: FixtureTransport(),
        deviceRegistration: (_) async => device,
      );
      addTearDown(c.dispose);
      await c.restore();
      expect(c.canSignIn, isTrue);
      expect(c.canRegister, isFalse);
      await submit(c);
      expect(c.registrationError, contains('unavailable'));
    },
  );

  test('deduplicates across register, login and device enrollment; persists session', () async {
    final api = RegistrationApi();
    final store = MemorySessionStore();
    final identity = Completer<DeviceRegistration>();
    final c = makeController(
      api,
      store: store,
      identity: (_) => identity.future,
    );
    addTearDown(c.dispose);
    await c.restore();
    final pending = submit(c);
    await submit(c);
    await c.signIn(email: user.email, password: password);
    expect(api.registrations, 1);
    expect(api.name, 'Fixture');
    expect(api.email, user.email);
    expect(api.passwordValue, password);
    expect(api.attempts, 0);
    api.created.complete(user);
    await Future<void>.delayed(Duration.zero);
    expect(c.status, AuthStatus.submitting);
    await submit(c);
    identity.complete(device);
    await api.submitted.future;
    expect(api.attempts, 1);
    expect(api.submittedPassword, password);
    api.login.complete(session());
    await pending;
    expect(c.status, AuthStatus.signedIn);
    expect(c.deviceId, session().deviceId);
    expect(store.session?.session.user, user);
    await c.signOut();
    expect(c.deviceId, isNull);
  });

  for (final kind in AuthFailureKind.values) {
    test(
      'created account then login failure $kind returns Sign In without register replay',
      () async {
        final api = RegistrationApi();
        final c = makeController(api);
        addTearDown(c.dispose);
        await c.restore();
        final pending = submit(c);
        api.created.complete(user);
        await api.submitted.future;
        api.login.completeError(AuthFailure(kind));
        await pending;
        expect(c.status, AuthStatus.signedOut);
        expect(c.user, isNull);
        expect(c.deviceId, isNull);
        expect(c.registrationNotice, startsWith('Account created.'));
        expect(c.canSignIn, isTrue);
        expect(c.canRegister, isFalse);
        await submit(c);
        await c.signIn(email: user.email, password: password);
        expect(api.registrations, 1);
        expect(api.attempts, 2);
      },
    );
  }

  test('device identity failure after creation returns to Sign In', () async {
    final api = RegistrationApi();
    final c = makeController(
      api,
      identity: (_) async =>
          throw const AuthFailure(AuthFailureKind.deviceIdentity),
    );
    addTearDown(c.dispose);
    await c.restore();
    final pending = submit(c);
    api.created.complete(user);
    await pending;
    expect(c.failure, AuthFailureKind.deviceIdentity);
    expect(c.registrationNotice, startsWith('Account created.'));
    expect(api.attempts, 0);
    await submit(c);
    expect(api.registrations, 1);
  });

  test(
    'failed secure save revokes login and retains account-created recovery',
    () async {
      final api = RegistrationApi();
      final c = makeController(api, store: WriteFailureStore());
      addTearDown(c.dispose);
      await c.restore();
      final pending = submit(c);
      api.created.complete(user);
      await api.submitted.future;
      api.login.complete(session());
      await pending;
      expect(c.status, AuthStatus.signedOut);
      expect(c.failure, AuthFailureKind.storage);
      expect(api.revoked, ['fixture-access']);
      expect(c.canRegister, isFalse);
    },
  );

  for (final kind in RegistrationFailureKind.values) {
    test('registration $kind has explicit retry or sign-in recovery', () async {
      final api = RegistrationApi();
      final c = makeController(api);
      addTearDown(c.dispose);
      await c.restore();
      final pending = submit(c);
      api.created.completeError(RegistrationFailure(kind));
      await pending;
      final uncertain =
          kind == RegistrationFailureKind.unknown ||
          kind == RegistrationFailureKind.rejected;
      expect(c.status, AuthStatus.signedOut);
      expect(c.canRegister, !uncertain);
      expect(c.registrationNotice != null, uncertain);
      expect(api.attempts, 0);
      if (uncertain) {
        await submit(c);
        expect(api.registrations, 1);
      }
    });
  }

  test(
    'unexpected registration exception also requires sign-in recovery',
    () async {
      final api = RegistrationApi();
      final c = makeController(api);
      addTearDown(c.dispose);
      await c.restore();
      final pending = submit(c);
      api.created.completeError(Exception('private upstream'));
      await pending;
      expect(c.registrationNotice, isNot(contains('private upstream')));
      expect(c.canRegister, isFalse);
    },
  );

  test(
    'all invalid fields stop dispatch; Unicode password policy matches Ionic',
    () async {
      final api = RegistrationApi();
      final c = makeController(api);
      addTearDown(c.dispose);
      await c.restore();
      for (final (name, email, pwd, confirm) in [
        ('', user.email, password, password),
        ('Fixture', '', password, password),
        ('Fixture', 'user@example', password, password),
        ('Fixture', user.email, password, 'different'),
        ('a' * 81, user.email, password, password),
        ('Fixture', user.email, 'short', 'short'),
        ('Fixture', user.email, 'a' * 129, 'a' * 129),
        ('Fixture', user.email, user.email, user.email),
      ]) {
        await c.register(
          displayName: name,
          email: email,
          password: pwd,
          confirmation: confirm,
        );
        expect(c.registrationError, isNotNull);
      }
      expect(api.registrations, 0);
      expect(
        validateRegistration(
          displayName: 'Fixture',
          email: user.email,
          password: '😀' * 12,
          confirmation: '😀' * 12,
        ),
        isNull,
      );
      expect(
        validateRegistration(
          displayName: 'Fixture',
          email: user.email,
          password: '😀' * 129,
          confirmation: '😀' * 129,
        ),
        isNotNull,
      );
    },
  );
}
