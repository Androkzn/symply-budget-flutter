import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/export/budget_export.dart';
import 'package:symply_budget_flutter/export/export_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));
  test('selection is isolated by backend and account; does not overwrite other secure records', () async {
    const storage = FlutterSecureStorage();
    await storage.write(key: 'unrelated-account-key', value: 'sentinel');
    final first = ScopedExportPreferences('https://one.test/v1\u0000user-a');
    final second = ScopedExportPreferences('https://two.test/v1\u0000user-a');
    final third = ScopedExportPreferences('https://one.test/v1\u0000user-b');
    expect(await first.read(), isNull);
    await first.write({ExportSection.spending});
    await second.write({ExportSection.income});
    expect(await first.read(), {ExportSection.spending});
    expect(await second.read(), {ExportSection.income});
    expect(await third.read(), isNull);
    expect(await storage.read(key: 'unrelated-account-key'), 'sentinel');
    final records = await storage.readAll();
    expect(
      records.keys
          .where((k) => k.startsWith('symply.export.'))
          .every((k) => !k.contains('user-a')),
      isTrue,
    );
  });
  test('partial previous selection defaults newly introduced sections on, matching RN', () async {
    const storage = FlutterSecureStorage();
    final prefs = ScopedExportPreferences('scope');
    await prefs.write({});
    final key = (await storage.readAll()).keys.single;
    await storage.write(
      key: key,
      value: jsonEncode({
        'v': 1,
        'sections': {'spending': false},
      }),
    );
    expect(
      await prefs.read(),
      ExportSection.values.toSet()..remove(ExportSection.spending),
    );
  });
  test('malformed or unknown saved format fails closed and is never rewritten on read', () async {
    const storage = FlutterSecureStorage();
    final prefs = ScopedExportPreferences('scope');
    await prefs.write({});
    final key = (await storage.readAll()).keys.single;
    for (final raw in [
      '{',
      jsonEncode({'v': 9, 'sections': {}}),
      jsonEncode({
        'v': 1,
        'sections': {'spending': 'false'},
      }),
    ]) {
      await storage.write(key: key, value: raw);
      await expectLater(prefs.read(), throwsFormatException);
      expect(await storage.read(key: key), raw);
    }
  });
}
