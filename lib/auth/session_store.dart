import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'auth_transport.dart';

class StoredSession {
  const StoredSession(this.session);

  final Session session;
}

abstract interface class SessionStore {
  Future<StoredSession?> read();

  Future<void> write(StoredSession stored);

  Future<void> clear();
}

abstract interface class BackendScopedSessionStore {
  Uri get apiBaseUri;
}

class SecureSessionStore implements SessionStore, BackendScopedSessionStore {
  SecureSessionStore({required this.apiBaseUri, FlutterSecureStorage? storage})
    : _key =
          'symply.auth.session.v1.${base64Url.encode(utf8.encode(apiBaseUri.toString()))}',
      _storage =
          storage ??
          const FlutterSecureStorage(
            iOptions: IOSOptions(
              accessibility: KeychainAccessibility.unlocked_this_device,
            ),
            mOptions: MacOsOptions(
              accessibility: KeychainAccessibility.unlocked_this_device,
            ),
          );

  @override
  final Uri apiBaseUri;
  final String _key;
  final FlutterSecureStorage _storage;

  @override
  Future<StoredSession?> read() async {
    final raw = await _storage.read(key: _key);
    if (raw == null) return null;
    final data = jsonDecode(raw);
    if (data is! Map<String, dynamic> || data['version'] != 1) {
      throw const FormatException('Invalid session record');
    }
    final expiresAt = DateTime.tryParse(_required(data, 'expiresAt'));
    if (expiresAt == null || !expiresAt.isUtc) {
      throw const FormatException('Invalid session expiry');
    }
    // 'createdAt' was added for AC-UI-PARITY-PROFILE's "Member since"; a
    // session written before this field existed has no such key, and that
    // must still restore rather than throw.
    final storedCreatedAt = data['createdAt'];
    return StoredSession(
      Session(
        user: AuthUser(
          id: _required(data, 'userId'),
          email: _required(data, 'email'),
          displayName: _required(data, 'displayName'),
          createdAt: storedCreatedAt is String
              ? DateTime.tryParse(storedCreatedAt)
              : null,
        ),
        accessToken: _required(data, 'accessToken'),
        refreshToken: _required(data, 'refreshToken'),
        expiresAt: expiresAt,
        deviceId: _required(data, 'deviceId'),
      ),
    );
  }

  @override
  Future<void> write(StoredSession stored) {
    final session = stored.session;
    return _storage.write(
      key: _key,
      value: jsonEncode({
        'version': 1,
        'userId': session.user.id,
        'email': session.user.email,
        'displayName': session.user.displayName,
        if (session.user.createdAt != null)
          'createdAt': session.user.createdAt!.toUtc().toIso8601String(),
        'accessToken': session.accessToken,
        'refreshToken': session.refreshToken,
        'expiresAt': session.expiresAt.toUtc().toIso8601String(),
        'deviceId': session.deviceId,
      }),
    );
  }

  @override
  Future<void> clear() => _storage.delete(key: _key);

  static String _required(Map<String, dynamic> data, String field) {
    final value = data[field];
    if (value is! String || value.isEmpty) {
      throw const FormatException('Invalid session field');
    }
    return value;
  }
}

class MemorySessionStore implements SessionStore {
  MemorySessionStore([this.session]);

  StoredSession? session;

  @override
  Future<StoredSession?> read() async => session;

  @override
  Future<void> write(StoredSession stored) async => session = stored;

  @override
  Future<void> clear() async => session = null;
}
