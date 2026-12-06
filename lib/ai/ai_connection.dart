import 'dart:convert';

import 'ai_key_vault.dart';
import 'ai_preferences.dart';
import 'ai_provider.dart';

class AiAccessException implements Exception {
  const AiAccessException(this.code);
  final String code;
  @override
  String toString() => 'AiAccessException: $code';
}

/// RN api/aiAccess.ts:52-55: the per-provider data-sharing consent
/// (`consent_version`, `consent_at`; Apple 5.1.2(i) audit trail).
class AiConsent {
  const AiConsent(this.version, this.acceptedAt);
  final String version;
  final DateTime acceptedAt;
  bool get isCurrent => version == aiConsentVersion;
}

/// Connect, re-key, delete and model choice for BYOK providers.
///
/// RN connect.tsx:90 (connect needs the acknowledgement), :157-161 (key saved,
/// consent stamped with `CONSENT_VERSION` and now), aiAccess.ts:120-124 (a
/// re-key never rewrites consent), provider/[provider].tsx:92-94 (delete
/// removes the key). Consent is stored locally because the server record has
/// no contract in openapi.yaml.
class AiConnections {
  AiConnections({
    required this.store,
    required this.vault,
    required this.preferences,
    this.production = true,
  });
  final AiSecureStore store;
  final AiKeyVault vault;
  final AiPreferences preferences;
  final bool production;

  String _consentKey(AiProvider p) =>
      'symply.budget.${production ? 'production' : 'staging'}.ai.consent.${p.name}';

  Future<AiConsent?> consent(AiProvider p) async {
    try {
      final raw = await store.read(_consentKey(p));
      if (raw == null) return null;
      final data = jsonDecode(raw);
      if (data is! Map) return null;
      final at = DateTime.tryParse('${data['acceptedAt']}');
      final version = data['version'];
      if (at == null || version is! String) return null;
      return AiConsent(version, at);
    } catch (_) {
      return null; // unreadable consent is no consent (fail closed)
    }
  }

  /// A key is usable only with a stored key and current-version consent.
  Future<bool> isConnected(AiProvider p) async =>
      await vault.hasKey(p) && ((await consent(p))?.isCurrent ?? false);

  Future<void> connect(
    AiProvider provider,
    String apiKey, {
    required bool acknowledged,
    required DateTime now,
  }) async {
    if (!acknowledged) throw const AiAccessException('consent_required');
    await vault.setKey(provider, apiKey);
    try {
      await store.write(
        _consentKey(provider),
        jsonEncode({
          'version': aiConsentVersion,
          'acceptedAt': now.toUtc().toIso8601String(),
        }),
      );
    } catch (_) {
      await vault.deleteKey(provider); // never keep a key without consent
      throw const AiAccessException('consent_write');
    }
  }

  /// Replace the key without touching consent (RN aiAccess.ts:120-124).
  Future<void> replaceKey(AiProvider provider, String apiKey) async {
    if (!((await consent(provider))?.isCurrent ?? false)) {
      throw const AiAccessException('consent_required');
    }
    await vault.setKey(provider, apiKey);
  }

  Future<void> delete(AiProvider provider) async {
    await vault.deleteKey(provider);
    try {
      await store.delete(_consentKey(provider));
    } catch (_) {
      throw const AiAccessException('consent_delete');
    }
    await preferences.setPreferredModel(provider, null);
    if (await preferences.getPreferredProvider() == provider) {
      await preferences.setPreferredProvider(null);
    }
  }

  /// RN useAIEntitlement.ts:93-102 mirrors model + active provider on device.
  Future<void> chooseModel(AiProvider p, String? modelId) async {
    if (!await isConnected(p)) throw const AiAccessException('not_connected');
    await preferences.setPreferredModel(p, modelId);
  }

  Future<void> chooseProvider(AiProvider p) async {
    if (!await isConnected(p)) throw const AiAccessException('not_connected');
    await preferences.setPreferredProvider(p);
  }
}
