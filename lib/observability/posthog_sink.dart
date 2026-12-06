import 'package:posthog_flutter/posthog_flutter.dart';

import 'observability.dart';

/// Production PostHog sink. Only scrubbed, allowlisted properties reach it
/// (see [Observability.trackEvent]). Autocapture, lifecycle events and
/// session replay are off: they could expose on-screen financial text.
class PostHogSink implements AnalyticsSink {
  PostHogSink._();

  static Future<PostHogSink> setup({
    required String apiKey,
    String host = '',
  }) async {
    final config = PostHogConfig(apiKey)
      ..captureApplicationLifecycleEvents = false
      ..sessionReplay = false
      ..debug = false;
    if (host.isNotEmpty) config.host = host;
    await Posthog().setup(config);
    return PostHogSink._();
  }

  @override
  Future<void> capture(String name, Map<String, Object> properties) =>
      Posthog().capture(eventName: name, properties: properties);
}
