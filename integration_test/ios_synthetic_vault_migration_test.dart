// Test-only repair of our exact experimental offline-1203a fixture.
// Never routes user-owned or unknown records through a custom-PIN UI.
// Build with the original HTTPS endpoint and
// --dart-define=SYMPLY_MIGRATE_OFFLINE_1203A=true.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:symply_budget_flutter/budget_ui/budget_home.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/main.dart' as app;
import 'package:symply_budget_flutter/vault/encrypted_vault.dart';
import 'package:symply_budget_flutter/vault/local_account.dart';

const _scope =
    '0609ee264561c3036e278194b9c5a5d3b533e9569612b9e157e78ee5b4a74010';
const _endpoint = 'https://geo-agenda-networks-portion.trycloudflare.com/v1';
const _key = 'symply.vault.v1.$_scope';
String? _failureType;
List<String> _failureFrames = [];
String _stage = 'configuration';
bool _enabled = false;
final _checks = <String, bool>{};
File get _receipt => File(
  '${Directory.systemTemp.parent.path}/Documents/symply-synthetic-migration-offline-1203a-attempt4.json',
);

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  unawaited(
    binding.allTestsPassed.future.then((passed) {
      _report(passed && _stage == 'assertions-complete' ? 'PASS' : 'FAIL');
    }),
  );
  testWidgets('only proven synthetic fixture migrates without data loss', (
    tester,
  ) async {
    try {
      _require(
        Platform.isIOS &&
            const bool.fromEnvironment('SYMPLY_MIGRATE_OFFLINE_1203A'),
      );
      _require(
        const String.fromEnvironment('SYMPLY_AUTH_API_BASE_URL') == _endpoint,
      );
      _require(!_receipt.existsSync());
      final first = jsonDecode(
        await File(
          '${Directory.systemTemp.parent.path}/Documents/symply-ios-offline-offline-1203a-first.json',
        ).readAsString(),
      ) as Map<String, dynamic>;
      _require(
        first['runId'] == 'offline-1203a' &&
            first['verdict'] == 'PASS' &&
            first['scopeSha256'] == _scope,
      );
      final accounts = ActiveVaultAccountStore();
      final selected = await accounts.read();
      _require(selected != null && selected.backend.toString() == _endpoint);
      _require(await _hash(selected!.scope) == _scope);
      _enabled = true;
      _check('exactSyntheticScope');
      const storage = FlutterSecureStorage(
        iOptions: IOSOptions(
          accessibility: KeychainAccessibility.unlocked_this_device,
        ),
      );
      final original = await storage.read(key: _key);
      _require(original != null && (jsonDecode(original) as Map)['v'] == 1);
      _require(await storage.read(key: '$_key.legacy-preserved.v1') == null);
      final support = await getApplicationSupportDirectory();
      final snapshotFile = File(
        '${support.path}/encrypted-vaults/$_scope.vault',
      );
      // Use the production filename contract, never search for another scope.
      final cipher = await snapshotFile.readAsString();
      _check('legacyRecordAndCipherPresent');
      final vault = await EncryptedVault.open(
        backend: selected.backend,
        userId: selected.userId,
      );
      _stage = 'fixture-migration';
      _report('RUNNING');
      final before = await vault.migrateLegacyFixture('582639');
      _require(
        await storage.read(key: '$_key.legacy-preserved.v1') == original,
      );
      _require(await snapshotFile.readAsString() == cipher);
      _require((jsonDecode((await storage.read(key: _key))!) as Map)['v'] == 2);
      _check('originalWrappedKeyAndCipherRetained');
      await vault.lock();
      final after = await vault.openDevice();
      _require(
        await _hash(jsonEncode(before)) == await _hash(jsonEncode(after)),
      );
      _require((await accounts.read())!.scope == selected.scope);
      _check('snapshotAndActivePointerUnchanged');
      await vault.lock();
      _stage = 'normal-app-entry';
      _report('RUNNING');
      await app.main();
      await _wait(tester, () => find.byType(BudgetHome).evaluate().length == 1);
      _require(
        find.text('PIN').evaluate().isEmpty &&
            find.text('Confirm PIN').evaluate().isEmpty,
      );
      _require(find.text('Unlock your budget').evaluate().isEmpty);
      // RN whole units on screen (\$88 balance, \$12 spent); exact cents on
      // the controller.
      _require(find.text(r'$88').evaluate().isNotEmpty);
      _require(find.text(r'$12').evaluate().isNotEmpty);
      final shownBudget = tester
          .widget<BudgetHome>(find.byType(BudgetHome))
          .controller
          .view;
      _require(
        shownBudget.accounts.any(
          (a) => accountBalance(shownBudget, a.id).minor == 8766,
        ),
      );
      _require(shownBudget.transactions.any((t) => t.amount.minor == 1234));
      _check('normalAppRetainsBalanceAndExpenseWithoutPin');
      _stage = 'assertions-complete';
    } catch (error, stack) {
      _failureFrames = stack
          .toString()
          .split("\n")
          .where(
            (line) =>
                line.contains("package:cryptography") ||
                line.contains("package:symply_budget_flutter/vault/"),
          )
          .take(8)
          .toList();
      _failureType = error.runtimeType.toString();
      _report('FAIL');
      fail(
        'Synthetic migration failed at $_stage; retained data must not be reset.',
      );
    }
  }, timeout: const Timeout(Duration(minutes: 2)));
}

void _require(bool value) {
  if (!value) throw StateError('Synthetic fixture check failed.');
}

Future<String> _hash(String value) async =>
    (await Sha256().hash(utf8.encode(value))).bytes
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
void _check(String name) {
  _checks[name] = true;
  _stage = name;
  _report('RUNNING');
}

Future<void> _wait(WidgetTester tester, bool Function() ready) async {
  final deadline = DateTime.now().add(const Duration(seconds: 25));
  while (!ready()) {
    _require(DateTime.now().isBefore(deadline));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
  }
  await tester.pumpAndSettle();
}

void _report(String verdict) {
  if (!_enabled) return;
  final temp = File('${_receipt.path}.tmp');
  temp.writeAsStringSync(
    jsonEncode({
      'fixture': 'offline-1203a',
      'scopeSha256': _scope,
      'pid': pid,
      'stage': _stage,
      'verdict': verdict,
      'checks': _checks,
      'failureType': _failureType,
      'failureFrames': _failureFrames,
      'productAcceptance': false,
      'purpose': 'synthetic-fixture-format-repair',
      'updatedAt': DateTime.now().toUtc().toIso8601String(),
    }),
    flush: true,
  );
  temp.renameSync(_receipt.path);
}
