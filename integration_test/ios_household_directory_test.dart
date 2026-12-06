// Real normal-app household directory journey on the retained synthetic vault.
// No registration, remote household mutation, ledger write, or account cleanup.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:symply_budget_flutter/auth/auth.dart';
import 'package:symply_budget_flutter/budget_ui/budget_home.dart';
import 'package:symply_budget_flutter/domain/operations.dart';
import 'package:symply_budget_flutter/households/households_page.dart';
import 'package:symply_budget_flutter/main.dart' as app;
import 'package:symply_budget_flutter/vault/encrypted_vault.dart';
import 'package:symply_budget_flutter/vault/local_account.dart';

import 'support/shell_nav.dart';

const _run = String.fromEnvironment('SYMPLY_IOS_GATE_ID');
const _endpoint = String.fromEnvironment('SYMPLY_AUTH_API_BASE_URL');
const _scope =
    '0609ee264561c3036e278194b9c5a5d3b533e9569612b9e157e78ee5b4a74010';
bool _enabled = false;
String _stage = 'configuration';
final _checks = <String, bool>{};
File get _file => File(
  '${Directory.systemTemp.parent.path}/Documents/symply-ios-households-$_run.json',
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
    'normal native budget opens real backend household directory and returns intact',
    (tester) async {
      try {
        _require(Platform.isIOS && RegExp(r'^[a-z0-9-]{6,24}$').hasMatch(_run));
        _require(!_file.existsSync());
        final endpoint = Uri.parse(_endpoint);
        _require(endpoint.scheme == 'https' && endpoint.host.isNotEmpty);
        final accounts = ActiveVaultAccountStore();
        final selected = await accounts.read();
        _require(
          selected != null &&
              selected.backend == endpoint &&
              await _hash(selected.scope) == _scope,
        );
        _enabled = true;
        _check('exactRetainedSyntheticScope');
        final store = SecureSessionStore(apiBaseUri: endpoint);
        final session = await store.read();
        _require(
          session != null && session.session.user.id == selected!.userId,
        );
        final vault = await EncryptedVault.open(
          backend: endpoint,
          userId: selected!.userId,
        );
        final original = await vault.openDevice();
        _require(original['deviceId'] == session!.session.deviceId);
        final before = await _hash(canonicalJson(original));
        await vault.lock();
        _check('nativeSessionAndVaultIdentityMatch');
        _stage = 'https-backend-probe';
        final client = http.Client();
        try {
          final response = await client
              .get(Uri.parse('$_endpoint/me'))
              .timeout(const Duration(seconds: 10));
          _require(response.statusCode == 401);
        } finally {
          client.close();
        }
        _check('realHttpsBackendReachable');
        _stage = 'normal-main';
        await app.main();
        await _until(
          tester,
          () => find.byType(BudgetHome).evaluate().isNotEmpty,
        );
        _require(find.text('PIN').evaluate().isEmpty);
        _check('normalBudgetWithoutPin');
        // More hub > Invite & Household (current shell; U2/U8 - no drawer).
        await _shell.more(tester, 'settings-row-household-members');
        await _until(
          tester,
          () => find.byType(HouseholdsPage).evaluate().isNotEmpty,
        );
        _stage = 'real-directory-load';
        await _until(
          tester,
          () =>
              find
                  .text('No shared households on this device yet.')
                  .evaluate()
                  .isNotEmpty ||
              find
                  .byKey(const ValueKey('households-share'))
                  .evaluate()
                  .isNotEmpty ||
              find.text('Try again').evaluate().isNotEmpty,
        );
        _require(find.text('Try again').evaluate().isEmpty);
        _check('normalAppTypedDirectoryLoaded');
        await _shell.backToTabs(tester);
        _require(find.byType(BudgetHome).evaluate().isNotEmpty);
        _require((await accounts.read())?.scope == selected.scope);
        _require(
          await _hash(canonicalJson(await vault.readDevice())) == before,
        );
        _check('originalBudgetAndPointerUnchanged');
        _stage = 'assertions-complete';
      } catch (_) {
        _report('FAIL');
        fail(
          'Native household UI gate failed at $_stage; existing records retained.',
        );
      }
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}

const _shell = ShellNav(_tap, _settle);

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await _until(tester, () => finder.evaluate().isNotEmpty);
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  _require(finder.hitTestable().evaluate().length == 1);
  await tester.tap(finder);
  await tester.pump();
}

Future<void> _settle(WidgetTester tester, Duration duration) async {
  final end = DateTime.now().add(duration);
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 100));
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

Future<void> _until(WidgetTester tester, bool Function() condition) async {
  final until = DateTime.now().add(const Duration(seconds: 30));
  while (!condition()) {
    _require(DateTime.now().isBefore(until));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
  }
  await tester.pump();
}

void _require(bool value) {
  if (!value) throw StateError('Native household check failed.');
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
      'status': verdict,
      'verdict': verdict,
      'stage': _stage,
      'checks': _checks,
      'transport': 'real-https',
      'networkSetting': 'not-modified',
      'updatedAt': DateTime.now().toUtc().toIso8601String(),
    }),
    flush: true,
  );
  temp.renameSync(_file.path);
}
