import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'ai_provider.dart';

/// OS secure storage seam. Production is [SecureAiStore]; tests use memory.
abstract interface class AiSecureStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class SecureAiStore implements AiSecureStore {
  SecureAiStore([FlutterSecureStorage? storage])
    : _storage =
          storage ??
          const FlutterSecureStorage(
            iOptions: IOSOptions(
              accessibility: KeychainAccessibility.unlocked_this_device,
            ),
            mOptions: MacOsOptions(
              accessibility: KeychainAccessibility.unlocked_this_device,
            ),
          );
  final FlutterSecureStorage _storage;
  @override
  Future<String?> read(String key) => _storage.read(key: key);
  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);
  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

/// A vault failure. [code] is fixed text: neither the key nor the underlying
/// platform error (which may echo it) is ever carried.
class AiKeyVaultException implements Exception {
  const AiKeyVaultException(this.code);
  final String code;
  @override
  String toString() => 'AiKeyVaultException: $code';
}

/// BYOK key vault. RN src/services/aiKeyVault.ts: the OS keychain is the only
/// durable home (:1-9); keys are env + provider scoped (:21-23); a write that
/// did not happen is reported in every build (:33-41); a read failure throws
/// rather than pretending there is no key (:57-69, fail closed).
///
/// Deviation (safer than RN :76-80, which swallows delete errors): a failed
/// delete throws, so a caller never believes a key is gone when it is not.
class AiKeyVault {
  AiKeyVault(this._store, {this.production = true, this.log});
  final AiSecureStore _store;
  final bool production;

  /// Diagnostics sink. Receives only fixed codes, scrubbed as defence in depth.
  final void Function(String message)? log;

  /// RN aiKeyVault.ts:17-23 key layout (`.` separated).
  String storageKey(AiProvider p) =>
      'symply.budget.${production ? 'production' : 'staging'}.ai.key.${p.name}';

  Future<void> setKey(AiProvider provider, String apiKey) async {
    final key = apiKey.trim();
    if (key.length < aiMinKeyLength) {
      throw const AiKeyVaultException('key_too_short');
    }
    try {
      await _store.write(storageKey(provider), key);
    } catch (_) {
      log?.call(scrubProviderSecrets('ai-key-vault write failed', key));
      throw const AiKeyVaultException('keychain_write');
    }
  }

  Future<String?> getKey(AiProvider provider) async {
    try {
      final value = await _store.read(storageKey(provider));
      return value == null || value.isEmpty ? null : value;
    } catch (_) {
      log?.call('ai-key-vault read failed');
      throw const AiKeyVaultException('keychain_read');
    }
  }

  Future<bool> hasKey(AiProvider provider) async =>
      await getKey(provider) != null;

  Future<void> deleteKey(AiProvider provider) async {
    try {
      await _store.delete(storageKey(provider));
    } catch (_) {
      log?.call('ai-key-vault delete failed');
      throw const AiKeyVaultException('keychain_delete');
    }
  }
}
