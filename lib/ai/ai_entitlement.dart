import 'ai_provider.dart';

/// RN api/aiAccess.ts:12-19 `AIDenialReason` plus the local fail-closed causes.
enum AiDenial {
  featuresOff,
  providerOff,
  unknown, // no entitlement snapshot yet
  offline,
  stale, // snapshot older than maxAge
  leaseExpired, // RN lease_expires_at (aiAccess.ts:50) passed
  serverDenied, // can_use_ai false, any denial_reason incl. unrecognised
  noKey,
  noConsent,
}

/// The last server answer (`GET /ai-access`, RN aiAccess.ts:58-70). The server
/// half has no openapi.yaml operation, so callers supply this; nothing here
/// fabricates one.
class AiEntitlementSnapshot {
  const AiEntitlementSnapshot({
    required this.canUseAi,
    required this.fetchedAt,
    this.denialReason,
    this.leaseExpiresAt,
  });
  final bool canUseAi;
  final String? denialReason;
  final DateTime fetchedAt;

  /// Null means no expiry (RN aiAccess.ts:50).
  final DateTime? leaseExpiresAt;
}

class AiGateDecision {
  const AiGateDecision.allow() : allowed = true, reason = null;
  const AiGateDecision.deny(AiDenial this.reason) : allowed = false;
  final bool allowed;
  final AiDenial? reason;
}

/// Entitlement gate. RN AIAccessGate.tsx:40 and useAIEntitlement.ts:104:
/// allowed only when AI features are on AND the server said `can_use_ai`;
/// useAIEntitlement.ts:60-64 per-provider switches. Fail closed: anything not
/// positively proven (unknown, offline, stale, expired, no key, no consent)
/// denies. Checks run in order so the first cause is reported.
AiGateDecision evaluateAiGate({
  required bool aiFeaturesEnabled,
  required bool providerEnabled,
  required AiEntitlementSnapshot? snapshot,
  required bool online,
  required bool hasKey,
  required bool hasCurrentConsent,
  required DateTime now,
  Duration maxAge = const Duration(minutes: 15),
}) {
  if (!aiFeaturesEnabled) {
    return const AiGateDecision.deny(AiDenial.featuresOff);
  }
  if (!providerEnabled) return const AiGateDecision.deny(AiDenial.providerOff);
  if (snapshot == null) return const AiGateDecision.deny(AiDenial.unknown);
  if (!online) return const AiGateDecision.deny(AiDenial.offline);
  final lease = snapshot.leaseExpiresAt;
  if (lease != null && !now.isBefore(lease)) {
    return const AiGateDecision.deny(AiDenial.leaseExpired);
  }
  final age = now.difference(snapshot.fetchedAt);
  if (age.isNegative || age > maxAge) {
    return const AiGateDecision.deny(AiDenial.stale);
  }
  if (!snapshot.canUseAi) {
    return const AiGateDecision.deny(AiDenial.serverDenied);
  }
  if (!hasKey) return const AiGateDecision.deny(AiDenial.noKey);
  if (!hasCurrentConsent) return const AiGateDecision.deny(AiDenial.noConsent);
  return const AiGateDecision.allow();
}

/// RN useAIAccessEntry.ts:35-91: the single Settings entry row.
class AiAccessEntry {
  const AiAccessEntry({
    required this.show,
    required this.route,
    required this.title,
    required this.subtitle,
  });
  final bool show;
  final String route;
  final String title;
  final String subtitle;
}

AiAccessEntry aiAccessEntry({
  required bool aiFeaturesEnabled,
  required bool byokEnabled,
  required bool subscriptionsEnabled,
  required AiProvider? activeProvider,
  required Set<AiProvider> connected,
}) {
  final has = connected.isNotEmpty;
  return AiAccessEntry(
    show: aiFeaturesEnabled && (byokEnabled || subscriptionsEnabled),
    route: has ? '/ai-access/manage' : '/ai-access',
    title: has ? 'Manage AI access' : 'AI assistance',
    subtitle: activeProvider != null
        ? '${activeProvider.label} active'
        : has
        ? 'Manage connected AI keys'
        : 'Connect OpenAI, Claude, or Gemini',
  );
}
