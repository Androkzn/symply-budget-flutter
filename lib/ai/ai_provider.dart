// SB-AI-1 local layer. RN e112797 citations are in comments; see
// .sdd/evidence/flutter-ai-byok-notes.md for the contract gaps.

/// RN src/api/aiAccess.ts:10 `AIProviderId`.
enum AiProvider {
  openai('OpenAI'),
  anthropic('Claude'),
  gemini('Gemini');

  const AiProvider(this.label);
  final String label;

  /// RN useAIAccessEntry.ts:78-83 and providerMeta providerLabel.
  static AiProvider? parse(String? value) {
    for (final p in values) {
      if (p.name == value) return p;
    }
    return null;
  }
}

/// RN src/components/ai/providerMeta.ts:39 `CONSENT_VERSION`.
const aiConsentVersion = '2026-07-21';

/// RN connect.tsx:89-90: a key shorter than 8 characters (after trim) is never
/// connectable, and a key is always trimmed before use (connect.tsx:84).
const aiMinKeyLength = 8;

/// RN src/utils/aiProviderSecrets.ts:18-22 (key-shaped patterns).
final _keyShaped = <RegExp>[
  RegExp(r'\bsk-[A-Za-z0-9_-]{8,}'),
  RegExp(r'\bAIza[0-9A-Za-z_-]{10,}'),
];
final _urlSecret = RegExp(
  r'([?&](?:key|api_key|access_token)=)[^&\s"'
  "'"
  r']+',
  caseSensitive: false,
);

/// RN aiProviderSecrets.ts:24-37 `scrubProviderSecrets`. The exact key is
/// removed first (split/join, never a regex: keys hold metacharacters).
String scrubProviderSecrets(String text, [String? apiKey]) {
  var out = text;
  if (apiKey != null && apiKey.length >= aiMinKeyLength) {
    out = out.split(apiKey).join('[redacted-key]');
  }
  for (final pattern in _keyShaped) {
    out = out.replaceAll(pattern, '[redacted-key]');
  }
  return out.replaceAllMapped(_urlSecret, (m) => '${m[1]}[redacted-key]');
}
