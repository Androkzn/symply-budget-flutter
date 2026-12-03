import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/auth/auth.dart';

void main() {
  test('sign-in exposes submitting then signed-in state', () async {
    final controller = AuthController(DemoAuthRepository());
    final states = <AuthStatus>[];
    controller.addListener(() => states.add(controller.status));

    await controller.signIn(
      email: 'member@example.com',
      password: 'password123',
    );

    expect(states, [AuthStatus.submitting, AuthStatus.signedIn]);
    expect(controller.user?.email, 'member@example.com');
  });

  test('invalid credentials stay signed out with a safe message', () async {
    final controller = AuthController(DemoAuthRepository());

    await controller.signIn(email: 'not-an-email', password: 'short');

    expect(controller.status, AuthStatus.failure);
    expect(controller.errorMessage, 'Invalid email or password.');
    expect(controller.user, isNull);
  });
}
