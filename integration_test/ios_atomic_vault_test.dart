// Native atomic encrypted-update probe, restricted to our proven synthetic scope.
// No network mutation, PIN prompt, account reset, or retained user data deletion.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:symply_budget_flutter/budget_ui/budget_home.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/main.dart' as app;
import 'package:symply_budget_flutter/vault/encrypted_vault.dart';
import 'package:symply_budget_flutter/vault/local_account.dart';

const _run = String.fromEnvironment('SYMPLY_IOS_GATE_ID');
const _scope =
    '0609ee264561c3036e278194b9c5a5d3b533e9569612b9e157e78ee5b4a74010';
const _probe = '__synthetic_atomic_gate';
bool _enabled = false;
String _stage = 'configuration';
final _checks = <String, bool>{};
File get _file => File(
  '${Directory.systemTemp.parent.path}/Documents/symply-ios-vault-atomic-$_run.json',
);
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  unawaited(
    binding.allTestsPassed.future.then(
      (passed) =>
          _report(passed && _stage == 'assertions-complete' ? 'PASS' : 'FAIL'),
    ),
  );
  testWidgets(
    'physical encrypted snapshot updates retain budget across concurrency and restart',
    (tester) async {
      try {
        _require(Platform.isIOS && RegExp(r'^[a-z0-9-]{6,32}$').hasMatch(_run));
        _require(!_file.existsSync());
        final accounts = ActiveVaultAccountStore();
        final selected = await accounts.read();
        _require(selected != null && await _hash(selected.scope) == _scope);
        _enabled = true;
        _check('exactSyntheticScope');
        final vault = await EncryptedVault.open(
          backend: selected!.backend,
          userId: selected.userId,
        );
        _require(await vault.usesDeviceStorage);
        final original = await vault.openDevice();
        _require(!original.containsKey(_probe));
        final digest = await _hash(canonicalJson(original));
        _check('originalDeviceSnapshotAuthenticated');
        await vault.updateDevice(
          (current) => {
            ...current,
            _probe: {'run': _run, 'count': 0},
          },
        );
        final handles = await Future.wait(
          List.generate(
            12,
            (_) => EncryptedVault.open(
              backend: selected.backend,
              userId: selected.userId,
            ),
          ),
        );
        await Future.wait(
          handles.map(
            (v) => v.updateDevice((current) {
              final probe = Map<String, dynamic>.from(current[_probe] as Map);
              _require(probe['run'] == _run);
              probe['count'] = (probe['count'] as int) + 1;
              return {...current, _probe: probe};
            }),
          ),
        );
        await vault.lock();
        final reopened = await vault.openDevice();
        _require((reopened[_probe] as Map)['count'] == 12);
        _check('concurrentUpdatesDurableAfterKeyClear');
        await vault.updateDevice((current) {
          _require((current[_probe] as Map)['run'] == _run);
          return {...current}..remove(_probe);
        });
        await vault.lock();
        _require(
          await _hash(canonicalJson(await vault.openDevice())) == digest,
        );
        _require((await accounts.read())!.scope == selected.scope);
        _check('originalBudgetAndPointerRestoredExactly');
        await vault.lock();
        await app.main();
        final until = DateTime.now().add(const Duration(seconds: 25));
        while (find.byType(BudgetHome).evaluate().isEmpty) {
          _require(DateTime.now().isBefore(until));
          await tester.pump(const Duration(milliseconds: 100));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)),
          );
        }
        await tester.pumpAndSettle();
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
        _require(find.text('PIN').evaluate().isEmpty);
        _check('normalAppPreservesBalanceAndExpense');
        _stage = 'assertions-complete';
      } catch (_) {
        _report('FAIL');
        fail(
          'Native atomic vault probe failed at $_stage; preserve existing records.',
        );
      }
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

void _require(bool value) {
  if (!value) throw StateError('Native atomic check failed.');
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

void _report(String verdict) {
  if (!_enabled) return;
  final temp = File('${_file.path}.tmp');
  temp.writeAsStringSync(
    jsonEncode({
      'runId': _run,
      'pid': pid,
      'verdict': verdict,
      'stage': _stage,
      'checks': _checks,
      'scopeSha256': _scope,
      'updatedAt': DateTime.now().toUtc().toIso8601String(),
    }),
    flush: true,
  );
  temp.renameSync(_file.path);
}
