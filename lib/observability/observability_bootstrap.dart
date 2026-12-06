import 'dart:io' show Platform;

import 'observability.dart';
import 'posthog_sink.dart';

/// Builds telemetry from build-time values. An empty [sentryDsn] or
/// [posthogKey] leaves that channel off, so tests and dev builds send nothing.
Future<Observability> startObservability({
  String sentryDsn = '',
  String posthogKey = '',
  String posthogHost = '',
  String environment = 'development',
  String version = '1.0.0',
  String build = '1',
  String dist = '',
  AnalyticsSink? analyticsSink,
}) async {
  final sink =
      analyticsSink ??
      (posthogKey.isEmpty
          ? null
          : await PostHogSink.setup(apiKey: posthogKey, host: posthogHost));
  return Observability.init(
    ObservabilityConfig(
      context: ReleaseContext(
        version: version,
        build: dist.isEmpty ? build : dist,
        environment: environment,
        platform: Platform.operatingSystem,
      ),
      sentryDsn: sentryDsn,
      sentryEnabled: sentryDsn.isNotEmpty,
      posthogKey: posthogKey,
      posthogHost: posthogHost,
      analyticsEnabled: posthogKey.isNotEmpty,
    ),
    analyticsSink: sink,
  );
}
