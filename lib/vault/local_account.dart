import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Locates an account-scoped vault before online session restoration.
class LocalVaultAccount {
  LocalVaultAccount({required this.backend, required this.userId}) {
    if (backend.scheme != 'https' &&
        !(backend.scheme == 'http' &&
            const {'localhost', '127.0.0.1', '::1'}.contains(backend.host))) {
      throw const FormatException('Invalid vault backend');
    }
    if (!backend.hasAuthority ||
        backend.userInfo.isNotEmpty ||
        backend.hasQuery ||
        backend.hasFragment ||
        !RegExp(r'^[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$')
            .hasMatch(userId)) {
      throw const FormatException('Invalid vault account');
    }
  }

  final Uri backend;
  final String userId;

  String get scope => '${backend.toString()}\u0000$userId';

  Map<String, Object> toJson() => {
    'version': 1,
    'backend': backend.toString(),
    'userId': userId,
  };

  factory LocalVaultAccount.fromJson(Object? value) {
    if (value case {
      'version': 1,
      'backend': final String backend,
      'userId': final String id,
    }) {
      return LocalVaultAccount(backend: Uri.parse(backend), userId: id);
    }
    throw const FormatException('Invalid active vault record');
  }
}

class ActiveVaultAccountStore {
  ActiveVaultAccountStore({FlutterSecureStorage? storage})
    : _storage =
          storage ??
          const FlutterSecureStorage(
            iOptions: IOSOptions(
              accessibility: KeychainAccessibility.unlocked_this_device,
            ),
          );

  static const _recordKey = 'symply.vault.active.v1';
  final FlutterSecureStorage _storage;

  Future<LocalVaultAccount?> read() async {
    final record = await _storage.read(key: _recordKey);
    return record == null
        ? null
        : LocalVaultAccount.fromJson(jsonDecode(record));
  }

  Future<void> write(LocalVaultAccount account) =>
      _storage.write(key: _recordKey, value: jsonEncode(account.toJson()));

  Future<void> clear() => _storage.delete(key: _recordKey);
}
