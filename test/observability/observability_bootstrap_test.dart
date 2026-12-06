import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/observability/observability.dart';
import 'package:symply_budget_flutter/observability/observability_bootstrap.dart';

void main() {
  test('default no-DSN startup is a silent no-op and does not throw', () async {
    final onError = FlutterError.onError;
    final obs = await startObservability();
    expect(obs.sentryActive, isFalse);
    expect(obs.analyticsActive, isFalse);
    expect(FlutterError.onError, same(onError));
    await obs.captureException(StateError('x'), StackTrace.current);
    await obs.trackEvent(AnalyticsEvent.appOpened);
    await obs.dispose();
  });
}
