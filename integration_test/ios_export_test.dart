// Physical Share Sheet probe on the exact synthetic fixture only.
// Does not select a recipient, send a message, or claim a file was saved.
// Final AWAITING_NATIVE_OBSERVATION requires a retained CoreDevice screenshot
// showing the actual OS Share Sheet, matched to this process launch.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:symply_budget_flutter/budget_ui/budget_home.dart';
import 'package:symply_budget_flutter/main.dart' as app;
import 'package:symply_budget_flutter/vault/local_account.dart';

import 'support/shell_nav.dart';

const _scope =
    '0609ee264561c3036e278194b9c5a5d3b533e9569612b9e157e78ee5b4a74010';
const _run = String.fromEnvironment('SYMPLY_IOS_GATE_ID');
String _stage = 'configuration';
bool _reportEnabled = false;
final _checks = <String, bool>{};
File get _file => File(
  '${Directory.systemTemp.parent.path}/Documents/symply-ios-export-$_run.json',
);
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  unawaited(
    binding.allTestsPassed.future.then(
      (passed) => _report(
        passed && _stage == 'share-pending'
            ? 'AWAITING_NATIVE_OBSERVATION'
            : 'FAIL',
      ),
    ),
  );
  testWidgets(
    'native export UI invokes real system share without a recipient',
    (tester) async {
      try {
        _require(Platform.isIOS && RegExp(r'^[a-z0-9-]{6,24}$').hasMatch(_run));
        _require(!_file.existsSync());
        final active = await ActiveVaultAccountStore().read();
        _require(active != null);
        final hash = (await Sha256().hash(utf8.encode(active!.scope))).bytes
            .map((b) => b.toRadixString(16).padLeft(2, '0'))
            .join();
        _require(hash == _scope);
        _reportEnabled = true;
        _check('syntheticScope');
        await app.main();
        await _wait(
          tester,
          () => find.byType(BudgetHome).evaluate().isNotEmpty,
        );
        _require(find.text('PIN').evaluate().isEmpty);
        _check('normalAppEntryWithoutPin');
        // Home header avatar (Profile) > Export (current shell; U2 - no
        // toolbar export icon).
        await _shell.profile(tester, 'budget-settings-export-link');
        await _wait(
          tester,
          () => find.text('Choose what to export').evaluate().isNotEmpty,
        );
        await _tap(tester, find.text('Disable all'));
        await _tap(tester, find.text('Spending'));
        await _tap(tester, find.text('CSV text (.csv.txt)'));
        final toggles = tester
            .widgetList<CheckboxListTile>(find.byType(CheckboxListTile))
            .toList();
        _require(toggles.where((w) => w.value == true).length == 1);
        _check('explicitSingleSectionSelection');
        await _tap(tester, find.text('Share export'));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(seconds: 2)),
        );
        await tester.pump();
        _require(find.text('Preparing export…').evaluate().isNotEmpty);
        _require(
          find.textContaining('could not be exported').evaluate().isEmpty,
        );
        _check('realShareInvocationPending');
        _stage = 'share-pending';
      } catch (_) {
        _report('FAIL');
        fail('Native export probe failed at $_stage.');
      }
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

const _shell = ShellNav(_tap, _settle);

void _require(bool value) {
  if (!value) throw StateError('Native export check failed.');
}

Future<void> _settle(WidgetTester tester, Duration duration) async {
  final end = DateTime.now().add(duration);
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 100));
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

void _check(String name) {
  _checks[name] = true;
  _stage = name;
  _report('RUNNING');
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  _require(finder.hitTestable().evaluate().length == 1);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _wait(WidgetTester tester, bool Function() ready) async {
  final until = DateTime.now().add(const Duration(seconds: 25));
  while (!ready()) {
    _require(DateTime.now().isBefore(until));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
  }
  await tester.pumpAndSettle();
}

void _report(String verdict) {
  if (!_reportEnabled) return;
  final temp = File('${_file.path}.tmp');
  temp.writeAsStringSync(
    jsonEncode({
      'runId': _run,
      'pid': pid,
      'verdict': verdict,
      'stage': _stage,
      'checks': _checks,
      'recipientSelected': false,
      'fileSaveVerified': false,
      'updatedAt': DateTime.now().toUtc().toIso8601String(),
    }),
    flush: true,
  );
  temp.renameSync(_file.path);
}
