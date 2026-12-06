// AC-OBS-01 (SB-OBS-1): a thrown error and a product event arrive with
// release context but without secrets or financial fields. Goes through the
// real Sentry pipeline (Sentry.init -> captureException -> beforeSend scrub ->
// envelope -> custom Transport). Nothing touches the network.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sentry_flutter/sentry_flutter.dart';
import 'package:symply_budget_flutter/observability/observability.dart';
import 'package:symply_budget_flutter/observability/scrubber.dart';

class _CapturingTransport implements Transport {
  final List<String> payloads = [];
  int sends = 0;

  @override
  Future<SentryId?> send(SentryEnvelope envelope) async {
    sends++;
    for (final item in envelope.items) {
      payloads.add(utf8.decode(await item.dataFactory()));
    }
    return SentryId.newId();
  }

  List<Map<String, dynamic>> get events => [
    for (final p in payloads)
      if (p.startsWith('{') &&
          p.contains('"event_id"') &&
          !p.contains('"session_id"'))
        jsonDecode(p) as Map<String, dynamic>,
  ];
}

class _MemorySink implements AnalyticsSink {
  final List<({String name, Map<String, Object> props})> sent = [];
  @override
  Future<void> capture(String name, Map<String, Object> properties) async =>
      sent.add((name: name, props: properties));
}

const _ctx = ReleaseContext(
  version: '1.2.3',
  build: '45',
  environment: 'staging',
  platform: 'android',
);

// Canaries: every value must be absent in plain, URL-encoded and JSON forms.
const _canaries = <String, String>{
  // Split so secret scanners do not flag this fake canary as a real key.
  'token':
      'sk_'
      'live_9F8e7D6c5B4a3921aAbBcCdDeEfF00112233',
  'jwt': 'eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiI0MiJ9.c2lnbmF0dXJlMTIzNDU',
  'phrase': 'abandon ability able about above absent absorb abstract absurd abuse access accident',
  'email': 'canary.owner@example.org',
  'amount': '4821.37',
  'amountEuro': '€9,876.54',
  'payee': 'Zorbulax Coffee Roasters',
  'note': 'rent for Quentin Fairweather',
  'account': 'Hidden Savings Vault',
  'category': 'Secret Hobby Fund',
  'wish': 'Buy a vintage Vespa scooter',
};

Iterable<String> _forms(String v) sync* {
  yield v;
  yield Uri.encodeComponent(v);
  yield Uri.encodeQueryComponent(v);
  final j = jsonEncode(v);
  yield j.substring(1, j.length - 1);
}

String _blob() =>
    _canaries.values.map((v) => 'x ${_forms(v).join(' | ')}').join(' ; ');

void _expectNoCanary(String haystack, {String where = ''}) {
  var decoded = haystack;
  try {
    decoded = Uri.decodeComponent(haystack);
  } on ArgumentError {
    // not percent-decodable as a whole; the plain checks below still apply
  }
  for (final e in _canaries.entries) {
    for (final f in _forms(e.value)) {
      expect(
        haystack.contains(f),
        isFalse,
        reason:
            '${e.key} leaked ($f) ${haystack.substring((haystack.indexOf(f) - 200).clamp(0, haystack.length), (haystack.indexOf(f) + 80).clamp(0, haystack.length))} $where',
      );
      expect(
        decoded.contains(f),
        isFalse,
        reason: '${e.key} leaked decoded ($f) $where',
      );
    }
  }
}

Future<Observability> _init(
  _CapturingTransport transport, {
  bool sentryEnabled = true,
  String dsn = 'https://public@o0.ingest.invalid/1',
  AnalyticsSink? sink,
  bool analyticsEnabled = true,
}) {
  return Observability.init(
    ObservabilityConfig(
      context: _ctx,
      sentryDsn: dsn,
      sentryEnabled: sentryEnabled,
      posthogKey: 'phc_test_key',
      analyticsEnabled: analyticsEnabled,
    ),
    transport: transport,
    initializer: (configure) => Sentry.init((o) => configure(o)),
    analyticsSink: sink,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FlutterExceptionHandler? savedFlutter;
  late bool Function(Object, StackTrace)? savedPlatform;

  setUp(() {
    savedFlutter = FlutterError.onError;
    savedPlatform = PlatformDispatcher.instance.onError;
    FlutterError.onError = (_) {}; // keep the test binding from failing us
    scrubRegistry.clear();
    for (final k in [
      'payee',
      'note',
      'account',
      'category',
      'wish',
      'phrase',
      'token',
    ]) {
      scrubRegistry.register(_canaries[k]);
    }
  });

  tearDown(() async {
    await Observability.instance?.dispose();
    FlutterError.onError = savedFlutter;
    PlatformDispatcher.instance.onError = savedPlatform;
    scrubRegistry.clear();
  });

  test('thrown error arrives with release context and no canary', () async {
    final t = _CapturingTransport();
    final obs = await _init(t);

    await Sentry.configureScope((s) async {
      await s.setContexts('ledger', {
        'payee': _canaries['payee'],
        'blob': _blob(),
        'nested': {'amount': _canaries['amount'], 'free': _blob()},
      });
      await s.setTag('free', _blob());
    });
    await obs.addBreadcrumb(
      Breadcrumb(
        message: _blob(),
        category: 'ui',
        data: {
          'payee': _canaries['payee'],
          'text': _blob(),
          'json': jsonEncode(_canaries),
        },
      ),
    );
    await obs.addBreadcrumb(
      Breadcrumb(
        message:
            'GET https://api.example.org/join/${_canaries['token']}?token=${_canaries['jwt']}'
            '&email=${Uri.encodeQueryComponent(_canaries['email']!)}',
        category: 'http',
      ),
    );

    final error = StateError(
      'save failed: ${_blob()} :: ${jsonEncode(_canaries)} :: ?q=${Uri.encodeQueryComponent(_blob())}',
    );
    await Sentry.captureEvent(
      SentryEvent(
        throwable: error,
        message: SentryMessage(
          _blob(),
          template: _blob(),
          params: [_canaries['payee']],
        ),
        user: SentryUser(
          id: 'u-1',
          email: _canaries['email'],
          username: _canaries['payee'],
        ),
        request: SentryRequest(
          url:
              'https://api.example.org/reset/${_canaries['token']}?email=${_canaries['email']}',
          data: {'payee': _canaries['payee'], 'amount': _canaries['amount']},
          headers: {
            'Authorization': 'Bearer ${_canaries['token']}',
            'X-Note': _blob(),
          },
          cookies: 'session=${_canaries['token']}',
          queryString: 'note=${_canaries['note']}',
        ),
        // ignore: deprecated_member_use
        extra: {
          'wish': _canaries['wish'],
          'free': _blob(),
          'json': jsonEncode(_canaries),
        },
      ),
      stackTrace: StackTrace.current,
    );
    await obs.captureException(error, StackTrace.current);

    expect(
      t.events,
      isNotEmpty,
      reason: t.payloads
          .map((p) => p.length > 300 ? p.substring(0, 300) : p)
          .join('\n'),
    );
    for (final e in t.events) {
      expect(e['release'], 'budget@1.2.3+45');
      expect(e['dist'], '45');
      expect(e['environment'], 'staging');
      expect((e['tags'] as Map)['platform'], 'android');
      expect((e['tags'] as Map)['app_version'], '1.2.3');
      expect((e['tags'] as Map)['build_number'], '45');
      expect(e['user'], {'id': 'u-1'});
    }
    final withException = t.events
        .where((e) => e['exception'] != null)
        .toList();
    expect(withException, isNotEmpty);
    expect(
      (withException.first['exception']['values'] as List).first['type'],
      'StateError',
    );
    for (final p in t.payloads) {
      _expectNoCanary(p);
    }
    // Something real was scrubbed rather than the whole event being dropped.
    expect(t.payloads.join(), contains(filtered));
  });

  test(
    'FlutterError, PlatformDispatcher and zone hooks report scrubbed errors',
    () async {
      final t = _CapturingTransport();
      await _init(t);

      FlutterError.onError!(
        FlutterErrorDetails(
          exception: StateError('flutter ${_blob()}'),
          stack: StackTrace.current,
        ),
      );
      PlatformDispatcher.instance.onError!(
        StateError('platform ${_blob()}'),
        StackTrace.current,
      );
      final zoneDone = Completer<void>();
      runGuarded(
        () {
          scheduleMicrotask(() => throw StateError('zone ${_blob()}'));
        },
        (e, s) {
          Observability.instance!
              .captureException(e, s)
              .then((_) => zoneDone.complete());
        },
      );
      await zoneDone.future;
      await Future<void>.delayed(const Duration(milliseconds: 100));

      final msgs = [
        for (final e in t.events)
          for (final v in (e['exception']?['values'] as List? ?? const []))
            v['value'] as String,
      ];
      expect(
        msgs.any((m) => m.contains(': flutter ')),
        isTrue,
        reason: '$msgs ${t.payloads.length}',
      );
      expect(msgs.any((m) => m.contains(': platform ')), isTrue);
      expect(msgs.any((m) => m.contains(': zone ')), isTrue);
      for (final p in t.payloads) {
        _expectNoCanary(p);
      }
    },
  );

  test(
    'product event arrives with release context, allowlisted props, no canary',
    () async {
      final t = _CapturingTransport();
      final sink = _MemorySink();
      final obs = await _init(t, sink: sink);

      await obs.trackEvent('household_created', {
        'screen': 'budget_home',
        'count': 3,
        'enabled': true,
        // allowed keys with hostile values:
        'reason': _canaries['payee'],
        'source': _canaries['token'],
        'status': Uri.encodeComponent(_canaries['wish']!),
        'kind': jsonEncode(_canaries),
        'method': _canaries['email'],
        'step': _canaries['amount'],
        // keys outside the allowlist:
        'amount': _canaries['amount'],
        'payee': _canaries['payee'],
        'note': _canaries['note'],
        'accountName': _canaries['account'],
        'categoryName': _canaries['category'],
        'wish': _canaries['wish'],
        'token': _canaries['token'],
        'phrase': _canaries['phrase'],
      });
      await obs.trackEvent('Bad Name With ${_canaries['payee']}', {
        'screen': 'x',
      });

      final names = sink.sent.map((e) => e.name).toList();
      expect(names, ['app_opened', 'household_created']);
      final e = sink.sent.last;
      expect(e.props['brand'], 'budget');
      expect(e.props['platform'], 'android');
      expect(e.props['app_version'], '1.2.3');
      expect(e.props['build_number'], '45');
      expect(e.props['environment'], 'staging');
      expect(e.props['screen'], 'budget_home');
      expect(e.props['count'], 3);
      expect(
        e.props.keys.toSet().difference({
          ...analyticsPropertyAllowlist,
          'brand',
          'platform',
          'app_version',
          'build_number',
          'environment',
        }),
        isEmpty,
      );
      for (final ev in sink.sent) {
        _expectNoCanary(jsonEncode({'n': ev.name, 'p': ev.props}));
      }
    },
  );

  test('disabled telemetry sends nothing', () async {
    // 1. enabled flag off, DSN present, analytics off.
    var t = _CapturingTransport();
    var sink = _MemorySink();
    var obs = await _init(
      t,
      sentryEnabled: false,
      sink: sink,
      analyticsEnabled: false,
    );
    await obs.captureException(
      StateError('boom ${_blob()}'),
      StackTrace.current,
    );
    await obs.captureMessage('hello');
    await obs.trackEvent('app_opened');
    expect(t.sends, 0);
    expect(sink.sent, isEmpty);
    await obs.dispose();

    // 2. empty DSN (RN: intentionally off, no fallback).
    t = _CapturingTransport();
    sink = _MemorySink();
    obs = await _init(t, dsn: '', sink: sink, analyticsEnabled: false);
    await obs.captureException(StateError('boom'), StackTrace.current);
    expect(t.sends, 0);
    expect(sink.sent, isEmpty);
    await obs.dispose();

    // 3. runtime opt-out after init.
    t = _CapturingTransport();
    sink = _MemorySink();
    obs = await _init(t, sink: sink);
    final before = sink.sent.length;
    obs.setTelemetryEnabled(false);
    await obs.captureException(StateError('boom'), StackTrace.current);
    await Sentry.captureException(StateError('direct SDK call'));
    await obs.trackEvent('household_created', {'screen': 'a'});
    expect(t.events, isEmpty);
    expect(sink.sent.length, before);
  });

  test('analytics sink failure never throws into the app', () async {
    final t = _CapturingTransport();
    final obs = await _init(t, sink: _ThrowingSink());
    await obs.trackEvent('sync_completed', {'count': 1});
  });
}

class _ThrowingSink implements AnalyticsSink {
  @override
  Future<void> capture(String name, Map<String, Object> properties) =>
      throw StateError('network down');
}
