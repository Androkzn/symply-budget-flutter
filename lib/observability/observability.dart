/// Observability facade: Sentry diagnostics + PostHog product analytics with
/// secrets and financial content scrubbed (SB-OBS-1, AC-OBS-01).
///
/// RN reference (`src/services/monitoring.ts` / `analytics.ts` @ e112797):
/// * opt-in: empty DSN / key => off, no fallback (monitoring.ts:305-316,
///   analytics.ts:63-90); `enabled` flag gates sending (monitoring.ts:~167).
/// * release context: `release: brand@version+build`, `dist: build`
///   (monitoring.ts:239-240), tags brand/platform/environment, analytics
///   super-properties brand/platform/app_version/build_number/environment.
/// * `sendDefaultPii:false` (:244), screenshots off (:255), scrubbers wired to
///   `beforeSend` / `beforeSendTransaction` / `beforeBreadcrumb` (:290-291).
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:sentry_flutter/sentry_flutter.dart';

import 'scrubber.dart';

/// Where the app is running; becomes Sentry release/dist/environment and
/// analytics super-properties.
@immutable
class ReleaseContext {
  const ReleaseContext({
    required this.version,
    required this.build,
    required this.environment,
    required this.platform,
    this.brand = 'budget',
  });

  final String version;
  final String build;
  final String environment;
  final String platform;
  final String brand;

  /// RN monitoring.ts:239 `${brandId}@${APP_VERSION}+${BUILD_NUMBER}`.
  String get release => '$brand@$version+$build';

  Map<String, String> get tags => {
    'brand': brand,
    'platform': platform,
    'environment': environment,
    'app_version': version,
    'build_number': build,
  };
}

@immutable
class ObservabilityConfig {
  const ObservabilityConfig({
    required this.context,
    this.sentryDsn = '',
    this.sentryEnabled = false,
    this.posthogKey = '',
    this.posthogHost = '',
    this.analyticsEnabled = false,
  });

  final ReleaseContext context;

  /// Empty DSN => Sentry intentionally off (RN :305-316).
  final String sentryDsn;
  final bool sentryEnabled;

  /// Empty key => analytics intentionally off (RN analytics.ts:75-90).
  final String posthogKey;
  final String posthogHost;
  final bool analyticsEnabled;
}

/// Destination for scrubbed product events (PostHog in production, an
/// in-memory list in tests).
abstract class AnalyticsSink {
  Future<void> capture(String name, Map<String, Object> properties);
}

/// Properties an analytics event may carry. Anything else is dropped before
/// the sink sees it (baseline-driven allowlist; RN only JSON-sanitises).
const Set<String> analyticsPropertyAllowlist = {
  'screen',
  'source',
  'result',
  'status',
  'kind',
  'step',
  'count',
  'duration_ms',
  'error_code',
  'plan',
  'method',
  'locale',
  'enabled',
  'feature',
  'reason',
};

/// Suggested event names (RN analytics.ts:34-45 `AnalyticsEvent`).
abstract final class AnalyticsEvent {
  static const appOpened = 'app_opened';
  static const signedIn = 'signed_in';
  static const signedOut = 'signed_out';
  static const onboardingCompleted = 'onboarding_completed';
  static const householdCreated = 'household_created';
  static const householdJoined = 'household_joined';
  static const backupExported = 'backup_exported';
  static const syncCompleted = 'sync_completed';
}

final RegExp _eventNameRe = RegExp(r'^[a-z][a-z0-9_]{0,63}$');
final RegExp _safeValueRe = RegExp(r'^[A-Za-z0-9_.:-]{1,64}$');

/// Returns the allowed, scrubbed properties (never throws).
Map<String, Object> sanitizeAnalyticsProperties(Map<String, Object?>? props) {
  final out = <String, Object>{};
  if (props == null) return out;
  props.forEach((k, v) {
    if (!analyticsPropertyAllowlist.contains(k) || v == null) return;
    if (v is bool) {
      out[k] = v;
    } else if (v is int) {
      out[k] = v;
    } else if (v is double) {
      if (v.isFinite) out[k] = v;
    } else if (v is String) {
      if (!_safeValueRe.hasMatch(v)) return;
      if (scrubString(v, aggressive: true) != v) return;
      out[k] = v;
    }
  });
  return out;
}

typedef SentryInitializer = Future<void> Function(
  FutureOr<void> Function(SentryOptions) configure,
);

/// Installs FlutterError / PlatformDispatcher handlers. Returns a restore
/// function. Same error object is reported once.
VoidCallback installErrorHooks(
  void Function(Object error, StackTrace? stack) report,
) {
  final prevFlutter = FlutterError.onError;
  final prevPlatform = PlatformDispatcher.instance.onError;
  Object? last;
  void once(Object e, StackTrace? s) {
    if (identical(last, e)) return;
    last = e;
    report(e, s);
  }

  FlutterError.onError = (details) {
    once(details.exception, details.stack);
    if (prevFlutter != null) {
      prevFlutter(details);
    } else {
      FlutterError.presentError(details);
    }
  };
  PlatformDispatcher.instance.onError = (e, s) {
    once(e, s);
    return prevPlatform?.call(e, s) ?? true;
  };
  return () {
    FlutterError.onError = prevFlutter;
    PlatformDispatcher.instance.onError = prevPlatform;
  };
}

/// Zone guard for code outside the framework's reach.
R? runGuarded<R>(R Function() body, void Function(Object, StackTrace) report) =>
    runZonedGuarded(body, report);

class Observability {
  Observability._(this.config, this._analytics);

  final ObservabilityConfig config;
  final AnalyticsSink? _analytics;
  bool _telemetryEnabled = true;
  bool _sentryActive = false;
  VoidCallback? _restoreHooks;

  static Observability? _instance;
  static Observability? get instance => _instance;

  bool get sentryActive => _sentryActive && _telemetryEnabled;
  bool get analyticsActive =>
      _analytics != null &&
      config.analyticsEnabled &&
      config.posthogKey.isNotEmpty &&
      _telemetryEnabled;

  /// User-level opt-out switch (disabled telemetry sends nothing).
  // ignore: avoid_positional_boolean_parameters
  void setTelemetryEnabled(bool value) => _telemetryEnabled = value;

  /// Initialise telemetry. [initializer] defaults to `SentryFlutter.init`;
  /// tests pass `Sentry.init` plus a capturing [transport].
  static Future<Observability> init(
    ObservabilityConfig config, {
    Transport? transport,
    SentryInitializer? initializer,
    AnalyticsSink? analyticsSink,
    bool installHooks = true,
  }) async {
    final obs = Observability._(config, analyticsSink);
    _instance = obs;
    // RN :305-316: no DSN => silent no-op, no fallback project.
    if (config.sentryDsn.isNotEmpty && config.sentryEnabled) {
      final init = initializer ?? ((cfg) => SentryFlutter.init((o) => cfg(o)));
      await init(
        (options) => obs.configureSentry(options, transport: transport),
      );
      obs._sentryActive = config.sentryEnabled;
      if (installHooks) {
        obs._restoreHooks = installErrorHooks(obs.captureException);
      }
    }
    if (obs.analyticsActive) {
      unawaited(obs.trackEvent(AnalyticsEvent.appOpened));
    }
    return obs;
  }

  /// Applies every Sentry option / scrub hook. Public for tests.
  void configureSentry(SentryOptions o, {Transport? transport}) {
    final c = config;
    o
      ..dsn = c.sentryDsn
      ..release = c.context.release
      ..dist = c.context.build
      ..environment = c.context.environment
      ..sendDefaultPii = false
      ..attachStacktrace = true
      ..maxBreadcrumbs = 150
      ..debug = false
      ..tracesSampleRate = null
      ..beforeSend = _beforeSend
      ..beforeBreadcrumb = _beforeBreadcrumb;
    if (transport != null) o.transport = transport;
    if (o is SentryFlutterOptions) {
      o
        ..attachScreenshot = false
        ..attachViewHierarchy = false
        ..reportSilentFlutterErrors = false
        ..enableAutoPerformanceTracing = false;
    }
  }

  FutureOr<SentryEvent?> _beforeSend(SentryEvent event, Hint hint) {
    if (!sentryActive) return null;
    try {
      // jsonDecode(jsonEncode()) normalises nested maps to Map<String, dynamic>.
      final clean = jsonDecode(
        jsonEncode(scrubEventJson(event.toJson())),
      ) as Map<String, dynamic>;
      final out = SentryEvent.fromJson(clean);
      out
        ..release ??= config.context.release
        ..dist ??= config.context.build
        ..environment ??= config.context.environment;
      out.tags = {...?out.tags, ...config.context.tags};
      return out;
    } catch (_) {
      // Never ship an unscrubbed event if scrubbing fails.
      return null;
    }
  }

  Breadcrumb? _beforeBreadcrumb(Breadcrumb? crumb, Hint hint) {
    if (crumb == null || !sentryActive) return null;
    try {
      final clean = scrubBreadcrumbJson(crumb.toJson());
      if (clean == null) return null;
      return Breadcrumb.fromJson(
        jsonDecode(jsonEncode(clean)) as Map<String, dynamic>,
      );
    } catch (_) {
      return null;
    }
  }

  /// Report an error (also the FlutterError / PlatformDispatcher / zone sink).
  Future<void> captureException(Object error, [StackTrace? stack]) async {
    if (!sentryActive) return;
    await Sentry.captureException(error, stackTrace: stack);
  }

  Future<void> captureMessage(String message) async {
    if (!sentryActive) return;
    await Sentry.captureMessage(message);
  }

  Future<void> addBreadcrumb(Breadcrumb crumb) async {
    if (!sentryActive) return;
    await Sentry.addBreadcrumb(crumb);
  }

  /// Opaque user id only (RN identifyMonitoringUser :382).
  Future<void> identify(String? opaqueUserId) async {
    if (!sentryActive) return;
    await Sentry.configureScope(
      (s) =>
          s.setUser(opaqueUserId == null ? null : SentryUser(id: opaqueUserId)),
    );
  }

  /// Product event. Name must be snake_case; properties are allowlisted and
  /// scrubbed; release context rides as super-properties.
  Future<void> trackEvent(String name, [Map<String, Object?>? props]) async {
    final sink = _analytics;
    if (sink == null || !analyticsActive) return;
    if (!_eventNameRe.hasMatch(name) || scrubString(name) != name) return;
    final ctx = config.context;
    final merged = <String, Object>{
      ...sanitizeAnalyticsProperties(props),
      'brand': ctx.brand,
      'platform': ctx.platform,
      'app_version': ctx.version,
      'build_number': ctx.build,
      'environment': ctx.environment,
    };
    try {
      await sink.capture(name, merged);
    } catch (_) {
      // Analytics must never throw into the app.
    }
  }

  Future<void> dispose() async {
    _restoreHooks?.call();
    _restoreHooks = null;
    if (_sentryActive) await Sentry.close();
    _sentryActive = false;
    if (identical(_instance, this)) _instance = null;
  }
}
