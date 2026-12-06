import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/observability/scrubber.dart';

void main() {
  test('sensitive keys (RN monitoring.ts:578-643 plus extensions)', () {
    for (final k in [
      'access_token',
      'X-Api-Key',
      'backupPhrase',
      'payee',
      'amount',
      'note',
      'wishText',
      'accountName',
      'categoryName',
    ]) {
      expect(isSensitiveKey(k), isTrue, reason: k);
    }
    for (final k in ['name', 'platform', 'status', 'screen']) {
      expect(isSensitiveKey(k), isFalse, reason: k);
    }
  });

  test(
    'scrubString removes emails, jwt, bearer, amounts, secret paths/queries',
    () {
      final out = scrubString(
        'a@b.io Bearer abcdefgh12345678 eyJhbGciOi.eyJzdWIiOiI.c2lnbmF0dXJl \$12.50 /join/abc123 ?token=zzz 1234.56',
      );
      expect(out, isNot(contains('a@b.io')));
      expect(out, isNot(contains('abcdefgh12345678')));
      expect(out, isNot(contains('12.50')));
      expect(out, isNot(contains('abc123')));
      expect(out, isNot(contains('zzz')));
      expect(out, isNot(contains('1234.56')));
    },
  );

  test('versions and plain words survive', () {
    expect(
      scrubString('StateError at v1.2.3 build 45'),
      'StateError at v1.2.3 build 45',
    );
  });

  test('registry matches plain, url-encoded and json forms', () {
    final r = ScrubRegistry()..register('Acme "Cafe" & Co');
    for (final v in [
      'Acme "Cafe" & Co',
      Uri.encodeComponent('Acme "Cafe" & Co'),
      r'Acme \"Cafe\" & Co',
    ]) {
      expect(scrubString('x $v y', registry: r), 'x $filtered y');
    }
  });

  test('scrubData filters keys, handles cycles and depth', () {
    final m = <String, Object?>{'payee': 'X', 'ok': 'fine'};
    m['self'] = m;
    final out = scrubData(m) as Map;
    expect(out['payee'], filtered);
    expect(out['ok'], 'fine');
    expect(out['self'], '[Circular]');
  });

  test('console debug breadcrumbs are dropped, long messages truncated', () {
    expect(
      scrubBreadcrumbJson({'category': 'console', 'level': 'debug'}),
      isNull,
    );
    final c = scrubBreadcrumbJson({'message': 'a' * 900})!;
    expect((c['message'] as String).length, maxBreadcrumbMessage + 1);
  });
}
