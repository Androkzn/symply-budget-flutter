import 'ai_key_vault.dart';
import 'ai_provider.dart';

/// Per-provider model choice and active provider, on device only.
/// RN src/services/aiModelPreference.ts: keys :22-28, provider whitelist :30,
/// set trims and `null` clears :39-69, reads fall back to null on any failure
/// :47-56,:72-79. Holds no secret; it shares the secure store only because the
/// port has no other KV dependency.
class AiPreferences {
  AiPreferences(this._store, {this.production = true});
  final AiSecureStore _store;
  final bool production;

  String get _env => production ? 'production' : 'staging';
  String _modelKey(AiProvider p) => 'symply.budget.$_env.ai.model.${p.name}';
  String get _activeKey => 'symply.budget.$_env.ai.active-provider';

  Future<void> setPreferredModel(AiProvider p, String? modelId) async {
    final value = modelId?.trim() ?? '';
    try {
      value.isEmpty
          ? await _store.delete(_modelKey(p))
          : await _store.write(_modelKey(p), value);
    } catch (_) {
      // RN :64-68: a cache miss only falls back to the default model.
    }
  }

  Future<String?> getPreferredModel(AiProvider p) async {
    try {
      final v = (await _store.read(_modelKey(p)))?.trim();
      return v == null || v.isEmpty ? null : v;
    } catch (_) {
      return null;
    }
  }

  Future<void> setPreferredProvider(AiProvider? p) async {
    try {
      p == null
          ? await _store.delete(_activeKey)
          : await _store.write(_activeKey, p.name);
    } catch (_) {}
  }

  Future<AiProvider?> getPreferredProvider() async {
    try {
      return AiProvider.parse((await _store.read(_activeKey))?.trim());
    } catch (_) {
      return null;
    }
  }
}
