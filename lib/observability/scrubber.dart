/// PII / secret scrubbing for Sentry events and PostHog properties.
///
/// Ported from the RN reference (`src/services/monitoring.ts` @ e112797):
/// key lists :578-640, regexes :645-659, `scrubString` :666-682,
/// `scrubData` :684-703, SDK contexts :705, `scrubEvent` :742-785,
/// `scrubBreadcrumb` :790-815. Baseline-driven extensions (SB-OBS-1, RN's
/// PostHog only JSON-sanitises): the same scrubber is applied to analytics,
/// literal-value registry (payee / account / category / wish text cannot be
/// recognised by pattern), URL-decoded scanning, bare money decimals, and
/// extra sensitive keys (category, wish, merchant, title ...).
library;

import 'dart:convert';

const String filtered = '[Filtered]';

const List<String> _sensitiveKeyParts = [
  // RN :578-621
  'authorization', 'cookie', 'token', 'secret', 'password', 'passcode',
  'passphrase', 'apikey', 'privatekey', 'mnemonic', 'seedphrase', 'phrase',
  'recoverycode', 'recoverykey', 'backupkey', 'email', 'phone', 'amount',
  'balance', 'price', 'salary', 'income', 'description', 'memo', 'payee',
  'merchant', 'iban', 'accountnumber', 'cardnumber', 'cvv', 'cvc', 'address',
  'signature', 'firstname', 'lastname', 'fullname', 'displayname', 'username',
  'householdname', 'membername', 'accountname',
  // Baseline extension: Flutter models name these fields explicitly.
  'categoryname', 'wish', 'categorytitle', 'accounttitle', 'cents', 'minor',
  'dsn', 'credential', 'bearer', 'session', 'cipher', 'plaintext',
];

const Set<String> _sensitiveKeysExact = {
  // RN :623-637
  'pin', 'dek', 'kek', 'key', 'seed', 'note', 'notes', 'body', 'requestbody',
  'responsebody', 'payload', 'arguments',
  // extension
  'title', 'category', 'account', 'text', 'content', 'query', 'q',
};

/// RN :639-643 `isSensitiveKey`.
bool isSensitiveKey(String key) {
  final n = key.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
  if (n.isEmpty) return false;
  if (_sensitiveKeysExact.contains(n)) return true;
  return _sensitiveKeyParts.any(n.contains);
}

final RegExp _emailRe = RegExp(
  r'[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}',
  caseSensitive: false,
);
final RegExp _jwtRe = RegExp(
  r'\beyJ[A-Za-z0-9_-]{5,}\.[A-Za-z0-9_-]{5,}\.[A-Za-z0-9_-]{5,}',
);
final RegExp _bearerRe = RegExp(
  r'\b(Bearer|Basic|Token)\s+[A-Za-z0-9._~+/=-]{8,}',
  caseSensitive: false,
);
final RegExp _currencyRe = RegExp(
  r"(?:[$€£¥₽₴₹₩]|US\$|A\$|C\$)\s?-?\d+(?:[.,'\s]\d+)*|\b-?\d+(?:[.,']\d+)*\s?(?:USD|EUR|GBP|RUB|UAH|JPY|CAD|AUD|CHF|PLN|INR)\b",
);
final RegExp _secretPathRe = RegExp(
  r'''(/(?:join|j|invite|invites|reset|reset-password|verify|magic|magic-link|token|tokens|recover|recovery)/)([^/?#\s"']+)''',
  caseSensitive: false,
);
final RegExp _secretQueryRe = RegExp(
  r'''([?&][^=&#\s]*(?:token|code|secret|key|password|email|sig|signature|auth)[^=&#\s]*)=([^&#\s"']*)''',
  caseSensitive: false,
);
final RegExp _mnemonicRe = RegExp(r'\b(?:[a-z]{3,8}\s+){11,23}[a-z]{3,8}\b');
final RegExp _opaqueRe = RegExp(r'[A-Za-z0-9+_-]{40,}={0,2}');
// Extension: bare money decimals ("1234.56", "1,234.56", "12.5") in free text.
final RegExp _bareMoneyRe = RegExp(
  r'(?<![\w.])-?\d{1,3}(?:[,\s]\d{3})*[.,]\d{1,2}(?!\w|[.,]\d)|(?<![\w.])-?\d+[.,]\d{1,2}(?!\w|[.,]\d)',
);
// Extension: key=value / "key":"value" pairs in a free-text blob whose key is sensitive.
final RegExp _kvRe = RegExp(
  r'''(["']?)([A-Za-z_][A-Za-z0-9_\-]*)\1(\s*[:=]\s*)("(?:[^"\\]|\\.)*"|'[^']*'|[^\s,;&}\]]+)''',
);

/// Literal values that must never leave the device (payee names, account and
/// category names, wish text, tokens). Matched in plain, URL-encoded,
/// form-encoded and JSON-escaped forms, case-insensitively.
class ScrubRegistry {
  final Set<String> _values = <String>{};
  List<RegExp>? _compiled;

  void register(String? value) {
    final v = value?.trim() ?? '';
    if (v.length < 3) return; // too short to match safely
    if (_values.add(v)) _compiled = null;
  }

  void clear() {
    _values.clear();
    _compiled = null;
  }

  Iterable<String> _forms(String v) {
    final jsonForm = jsonEncode(v);
    return <String>{
      v,
      Uri.encodeComponent(v),
      Uri.encodeFull(v),
      Uri.encodeQueryComponent(v),
      jsonForm.substring(1, jsonForm.length - 1),
      // Lowercase percent-hex (some encoders emit %2f).
      Uri.encodeComponent(
        v,
      ).replaceAllMapped(RegExp(r'%[0-9A-F]{2}'), (m) => m[0]!.toLowerCase()),
    };
  }

  String apply(String input) {
    if (_values.isEmpty) return input;
    final regs = _compiled ??=
        (_values.expand(_forms).toList()
              ..sort((a, b) => b.length.compareTo(a.length)))
            .map((f) => RegExp(RegExp.escape(f), caseSensitive: false))
            .toList();
    var out = input;
    for (final r in regs) {
      out = out.replaceAll(r, filtered);
    }
    return out;
  }
}

/// Process-wide registry the app feeds with sensitive literals.
final ScrubRegistry scrubRegistry = ScrubRegistry();

String _scrubOnce(
  String value, {
  required bool aggressive,
  ScrubRegistry? registry,
}) {
  var out = (registry ?? scrubRegistry).apply(value);
  out = out
      .replaceAll(_jwtRe, filtered)
      .replaceAllMapped(_bearerRe, (m) => '${m[1]} $filtered')
      .replaceAll(_emailRe, '[email]')
      .replaceAllMapped(_secretPathRe, (m) => '${m[1]}$filtered')
      .replaceAllMapped(_secretQueryRe, (m) => '${m[1]}=$filtered')
      .replaceAll(_currencyRe, '[amount]')
      .replaceAllMapped(_kvRe, (m) {
        if (!isSensitiveKey(m[2]!)) return m[0]!;
        return '${m[1]}${m[2]}${m[1]}${m[3]}$filtered';
      })
      .replaceAll(_bareMoneyRe, '[amount]');
  if (aggressive) {
    out = out
        .replaceAll(_mnemonicRe, filtered)
        .replaceAllMapped(
          _opaqueRe,
          (m) =>
              RegExp(r'\d').hasMatch(m[0]!) &&
                  RegExp(r'[A-Za-z]').hasMatch(m[0]!)
              ? filtered
              : m[0]!,
        );
  }
  return out;
}

final RegExp _pctRunRe = RegExp(r'(?:%[0-9A-Fa-f]{2})+');

/// Decodes every valid `%XX` run, leaving stray `%` alone (never throws).
String _lenientPercentDecode(String v) => v.replaceAllMapped(_pctRunRe, (m) {
  final hex = m[0]!;
  final bytes = <int>[
    for (var i = 0; i < hex.length; i += 3)
      int.parse(hex.substring(i + 1, i + 3), radix: 16),
  ];
  return utf8.decode(bytes, allowMalformed: true);
});

/// RN :666 `scrubString`. Also scans the percent-decoded and
/// JSON-unescaped views so encoded canaries cannot slip through.
String scrubString(
  String value, {
  bool aggressive = false,
  ScrubRegistry? registry,
}) {
  if (value.isEmpty) return value;
  var out = _scrubOnce(value, aggressive: aggressive, registry: registry);
  // Scan decoded views (layered percent-encoding, JSON escapes) up to 3 deep.
  var view = out;
  for (var i = 0; i < 3 && (view.contains('%') || view.contains(r'\')); i++) {
    var decoded = _lenientPercentDecode(view.replaceAll('+', ' '));
    if (decoded.contains(r'\')) {
      try {
        decoded = jsonDecode('"${decoded.replaceAll('"', r'\"')}"') as String;
      } catch (_) {}
    }
    if (decoded == view) break;
    final again = _scrubOnce(decoded, aggressive: true, registry: registry);
    if (again != decoded) out = again;
    view = decoded;
  }
  return out;
}

/// RN :684 `scrubData`: deep-scrub any structure (depth cap 8, cycles).
Object? scrubData(
  Object? value, {
  int depth = 0,
  Set<Object>? seen,
  ScrubRegistry? registry,
}) {
  if (value == null) return null;
  if (value is String) {
    return scrubString(value, aggressive: true, registry: registry);
  }
  if (value is num || value is bool) return value;
  if (depth > 8) return '[Truncated]';
  final s = seen ?? Set<Object>.identity();
  if (value is Map || value is Iterable) {
    if (!s.add(value)) return '[Circular]';
  }
  if (value is Iterable) {
    return value
        .map((e) => scrubData(e, depth: depth + 1, seen: s, registry: registry))
        .toList();
  }
  if (value is Map) {
    final out = <String, Object?>{};
    value.forEach((k, v) {
      final key = k.toString();
      final cleanKey = scrubString(key, registry: registry);
      out[cleanKey] = isSensitiveKey(key)
          ? filtered
          : scrubData(v, depth: depth + 1, seen: s, registry: registry);
    });
    return out;
  }
  // Unknown objects (Errors, enums, DateTime ...): stringify then scrub.
  return scrubString(value.toString(), aggressive: true, registry: registry);
}

/// Contexts populated by the SDK itself (RN :705 plus Flutter equivalents).
const Set<String> sdkContexts = {
  'trace',
  'device',
  'os',
  'app',
  'runtime',
  'culture',
  'browser',
  'gpu',
  'flutter_context',
  'profile',
  'replay',
  'feedback',
  'cloud_resource',
};

/// RN :742 `scrubEvent`, applied to the event JSON so no field is missed
/// (message, exception values, extra, contexts, tags, request, user,
/// breadcrumbs, spans, transaction). Never throws; on failure returns input.
Map<String, dynamic> scrubEventJson(
  Map<String, dynamic> event, {
  ScrubRegistry? registry,
}) {
  try {
    final e = Map<String, dynamic>.from(event);
    String sc(Object? v, {bool aggressive = true}) =>
        scrubString(v.toString(), aggressive: aggressive, registry: registry);

    Object? scrubMessage(Object? m) {
      if (m is String) return sc(m);
      if (m is Map) {
        return {
          for (final en in m.entries)
            en.key: en.key == 'params'
                ? scrubData(en.value, registry: registry)
                : (en.value is String ? sc(en.value) : en.value),
        };
      }
      return m;
    }

    // Extension: messages and exception values are scrubbed aggressively
    // (RN :666 keeps them non-aggressive to protect grouping; baseline
    // SB-OBS-1 requires phrases / opaque keys gone from every string).
    if (e['message'] != null) e['message'] = scrubMessage(e['message']);
    if (e['logentry'] != null) e['logentry'] = scrubMessage(e['logentry']);
    if (e['transaction'] is String) e['transaction'] = sc(e['transaction']);
    if (e['culprit'] is String) e['culprit'] = sc(e['culprit']);
    final ex = e['exception'];
    if (ex is Map && ex['values'] is List) {
      e['exception'] = {
        ...ex,
        'values': [
          for (final v in ex['values'] as List)
            if (v is Map)
              {
                ...v,
                if (v['value'] is String) 'value': sc(v['value']),
                if (v['type'] is String) 'type': sc(v['type']),
                if (v['stacktrace'] is Map)
                  'stacktrace': _scrubStack(v['stacktrace'] as Map, registry),
              }
            else
              v,
        ],
      };
    }
    if (e["extra"] != null) {
      e['extra'] = scrubData(e['extra'], registry: registry);
    }
    final ctxs = e['contexts'];
    if (ctxs is Map) {
      e['contexts'] = {
        for (final en in ctxs.entries)
          en.key: sdkContexts.contains(en.key)
              ? en.value
              : scrubData(en.value, registry: registry),
      };
    }
    final tags = e['tags'];
    if (tags is Map) {
      e['tags'] = {
        for (final en in tags.entries)
          en.key: en.value is String && !safeTagKeys.contains(en.key)
              ? sc(en.value)
              : en.value,
      };
    }
    final req = e['request'];
    if (req is Map) {
      final r = Map<String, dynamic>.from(req);
      r.remove('cookies');
      r.remove('data');
      if (r['url'] is String) r['url'] = sc(r['url']);
      if (r['query_string'] != null) r['query_string'] = filtered;
      if (r["headers"] != null) {
        r['headers'] = scrubData(r['headers'], registry: registry);
      }
      e['request'] = r;
    }
    final user = e['user'];
    if (user is Map) {
      // Opaque id only — never email / username / IP (RN :771).
      e['user'] = user['id'] != null ? {'id': user['id']} : <String, dynamic>{};
    }
    final crumbs = e['breadcrumbs'];
    if (crumbs is Map && crumbs['values'] is List) {
      e['breadcrumbs'] = {
        ...crumbs,
        'values': _crumbList(crumbs['values'] as List, registry),
      };
    } else if (crumbs is List) {
      e['breadcrumbs'] = _crumbList(crumbs, registry);
    }
    final spans = e['spans'];
    if (spans is List) {
      e['spans'] = [
        for (final s in spans)
          if (s is Map)
            {
              ...s,
              if (s['description'] is String)
                'description': sc(s['description'], aggressive: true),
              if (s['data'] != null)
                'data': scrubData(s['data'], registry: registry),
            }
          else
            s,
      ];
    }
    // Threads may carry stack vars.
    final threads = e['threads'];
    if (threads is Map && threads['values'] is List) {
      e['threads'] = {
        ...threads,
        'values': [
          for (final t in threads['values'] as List)
            if (t is Map && t['stacktrace'] is Map)
              {
                ...t,
                'stacktrace': _scrubStack(t['stacktrace'] as Map, registry),
              }
            else
              t,
        ],
      };
    }
    return e;
  } catch (_) {
    return event;
  }
}

Map<String, dynamic> _scrubStack(Map st, ScrubRegistry? registry) {
  return {
    for (final en in st.entries)
      en.key.toString(): en.key == 'frames' && en.value is List
          ? [
              for (final f in en.value as List)
                if (f is Map)
                  {
                    for (final fe in f.entries)
                      fe.key.toString(): switch (fe.key) {
                        'vars' => scrubData(fe.value, registry: registry),
                        'context_line' || 'pre_context' || 'post_context' =>
                          scrubData(fe.value, registry: registry),
                        _ => fe.value,
                      },
                  }
                else
                  f,
            ]
          : en.value,
  };
}

/// Release-context tags set by [Observability]; values are not user data.
const Set<String> safeTagKeys = {
  'brand',
  'platform',
  'environment',
  'app_version',
  'build_number',
};

const int maxBreadcrumbMessage = 500;

List<Map<String, dynamic>> _crumbList(List crumbs, ScrubRegistry? registry) => [
  for (final c in crumbs)
    if (c is Map)
      ?scrubBreadcrumbJson(Map<String, dynamic>.from(c), registry: registry),
];

/// RN :790 `scrubBreadcrumb` (null result = drop; debug console crumbs dropped).
Map<String, dynamic>? scrubBreadcrumbJson(
  Map<String, dynamic> crumb, {
  ScrubRegistry? registry,
}) {
  try {
    final c = Map<String, dynamic>.from(crumb);
    if (c['category'] == 'console') {
      if (c['level'] == 'debug') return null;
      if (c['data'] is Map) {
        c['data'] = Map<String, dynamic>.from(c['data'] as Map)
          ..remove('arguments');
      }
    }
    if (c['message'] is String) {
      final s = scrubString(
        c['message'] as String,
        aggressive: true,
        registry: registry,
      );
      c['message'] = s.length > maxBreadcrumbMessage
          ? '${s.substring(0, maxBreadcrumbMessage)}…'
          : s;
    }
    if (c['data'] != null) c['data'] = scrubData(c['data'], registry: registry);
    return c;
  } catch (_) {
    return crumb;
  }
}
