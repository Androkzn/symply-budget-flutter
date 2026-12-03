import 'package:flutter/foundation.dart';

enum AuthStatus { signedOut, submitting, signedIn, failure }

class AuthUser {
  const AuthUser({
    required this.id,
    required this.email,
    required this.displayName,
  });

  final String id;
  final String email;
  final String displayName;
}

class AuthFailure implements Exception {
  const AuthFailure(this.message);

  final String message;

  @override
  String toString() => message;
}

abstract interface class AuthRepository {
  Future<AuthUser> signIn({required String email, required String password});

  Future<void> signOut();
}

class AuthController extends ChangeNotifier {
  AuthController(this._repository);

  final AuthRepository _repository;
  AuthStatus status = AuthStatus.signedOut;
  AuthUser? user;
  String? errorMessage;

  Future<void> signIn({required String email, required String password}) async {
    status = AuthStatus.submitting;
    errorMessage = null;
    notifyListeners();
    try {
      user = await _repository.signIn(email: email.trim(), password: password);
      status = AuthStatus.signedIn;
    } on AuthFailure catch (error) {
      status = AuthStatus.failure;
      errorMessage = error.message;
    } catch (_) {
      status = AuthStatus.failure;
      errorMessage = 'Unable to sign in. Please try again.';
    }
    notifyListeners();
  }

  Future<void> signOut() async {
    await _repository.signOut();
    user = null;
    status = AuthStatus.signedOut;
    errorMessage = null;
    notifyListeners();
  }
}

/// Temporary local adapter for the vertical slice. It will be replaced by the
/// typed HTTP adapter without changing the controller or screens.
class DemoAuthRepository implements AuthRepository {
  @override
  Future<AuthUser> signIn({
    required String email,
    required String password,
  }) async {
    await Future<void>.delayed(const Duration(milliseconds: 150));
    if (email.isEmpty || password.isEmpty) {
      throw const AuthFailure('Please enter your email and password.');
    }
    if (!email.contains('@') || password.length < 8) {
      throw const AuthFailure('Invalid email or password.');
    }
    return AuthUser(
      id: 'local-demo-user',
      email: email,
      displayName: 'Budget member',
    );
  }

  @override
  Future<void> signOut() async {}
}
