// SUPERSEDED: experimental custom-PIN fixture; not RN product acceptance.
// Retained solely to preserve the historical fixture and its source provenance.
// AC-OFFLINE-01 / SB-LOCK-1, SB-BUD-2, SB-DASH-1: two physical iOS processes.
// Production app.main + native vault + PBKDF2-SHA-256 (600000), no injected I/O.
// First: isolated HTTPS registration fixture, UI login/setup/account/category.
// Restart: stop backend/tunnel (or manually disable connectivity), preserve app
// data and use the SAME endpoint + gate ID with SYMPLY_IOS_GATE_RESTART=true.
// Before startup, require transport failure or HTTP 5xx (including proxy 530).
// This verifies the backend-unavailable local persistence subset. Full
// AC-OFFLINE-01 still needs actual network-disabled observation; airplane mode
// is never inferred from a probe result.
//
// flutter build ios --profile --target integration_test/ios_offline_budget_test.dart \
//   --dart-define=SYMPLY_AUTH_API_BASE_URL="$symply_https_endpoint" \
//   --dart-define=SYMPLY_IOS_GATE_ID="$symply_gate"
// Add --dart-define=SYMPLY_IOS_GATE_RESTART=true for the second build.
// Copy Documents/symply-ios-offline-<id>-first.json and -restart.json via
// CoreDevice. Require PASS/assertions-complete/all checks and distinct launch
// PIDs. Never uninstall, reset Keychain, or change endpoint between phases.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'support/email_sign_in.dart';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:symply_budget_flutter/auth/native_device_identity.dart';
import 'package:symply_budget_flutter/auth/session_store.dart';
import 'package:symply_budget_flutter/auth/spring_auth_api.dart';
import 'package:symply_budget_flutter/budget_ui/budget_home.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/ui_kit/format.dart';
import 'package:symply_budget_flutter/main.dart' as app;
import 'package:symply_budget_flutter/vault/encrypted_vault.dart';
import 'package:symply_budget_flutter/vault/local_account.dart';

const _runId = String.fromEnvironment('SYMPLY_IOS_GATE_ID');
const _endpoint = String.fromEnvironment('SYMPLY_AUTH_API_BASE_URL');
const _restart = bool.fromEnvironment('SYMPLY_IOS_GATE_RESTART');
const _pin = '582639'; // Synthetic only; never reported or logged.
const _phase = _restart ? 'restart' : 'first';
final _validId = RegExp(r'^[a-z0-9-]{6,24}$').hasMatch(_runId);
final _accountName = 'Offline cash $_runId';
const _categoryName = 'Offline groceries';
String _stage = 'configuration';
String? _scopeHash;
String _onlineSessionState = 'not-inspected';
bool _reportEnabled = false;
final _network = <String, Object>{
  'airplaneMode': 'not-observed',
  'internetConnectivity': 'not-measured',
  'backendProbe': 'not-run',
};
final _checks = <String, bool>{
  'physicalSecureEnclave': false,
  'productionKdf': false,
  'activeScope': false,
  if (_restart) ...{
    'firstPhaseEvidence': false,
    'backendUnavailableBeforeStartup': false,
    'offlineUnlock': false,
    'restoredOpeningBalance': false,
    'expenseDashboardAndBalance': false,
    'lockReunlockPersistence': false,
  } else ...{
    'freshActivePointer': false,
    'realRegistration': false,
    'loginWelcome': false,
    'pinSetup': false,
    'accountAndCategory': false,
    'noExpense': false,
  },
};

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  unawaited(
    binding.allTestsPassed.future.then((passed) {
      _report(passed && _stage == 'assertions-complete' ? 'PASS' : 'FAIL');
    }),
  );
  testWidgets(
    'physical iOS offline budget $_phase journey',
    (tester) async {
      try {
        _require(Platform.isIOS && _validId);
        _require(!_resultFile(_phase).existsSync());
        _reportEnabled = true;
        _reach('configuration');
        final endpoint = Uri.parse(_endpoint);
        _require(endpoint.scheme == 'https' && endpoint.host.isNotEmpty);
        final client = http.Client();
        addTearDown(client.close);
        final api = SpringAuthApi(baseUri: endpoint, client: client);
        final accounts = ActiveVaultAccountStore();
        final sessions = SecureSessionStore(apiBaseUri: api.baseUri);
        _require(EncryptedVault.productionIterations == 600000);
        _reach('physical-secure-enclave');
        _require(await const NativeDeviceIdentity().isSupported());
        _checks['physicalSecureEnclave'] = true;
        tester.testTextInput.register();
        addTearDown(tester.testTextInput.unregister);

        if (_restart) {
          _reach('first-phase-evidence');
          final first = jsonDecode(await _resultFile('first').readAsString());
          _require(first is Map<String, dynamic>);
          final evidence = first as Map<String, dynamic>;
          _require(evidence['runId'] == _runId && evidence['phase'] == 'first');
          _require(
            evidence['verdict'] == 'PASS' && evidence['status'] == 'PASS',
          );
          _require(evidence['stage'] == 'assertions-complete');
          _require(evidence['pid'] is int && evidence['pid'] != pid);
          _require(evidence['kdfIterations'] == 600000);
          final checks = evidence['checks'];
          _require(
            checks is Map &&
                checks.isNotEmpty &&
                checks.values.every((v) => v == true),
          );
          _checks['firstPhaseEvidence'] = true;
          _reach('retained-active-scope');
          final active = await accounts.read();
          _require(active != null && active.backend == api.baseUri);
          _scopeHash = await _hash(active!.scope);
          _require(_scopeHash == evidence['scopeSha256']);
          _checks['activeScope'] = true;
          await _checkProductionKdf();
          final stored = await sessions.read();
          if (stored != null) _require(stored.session.user.id == active.userId);
          _onlineSessionState = stored == null
              ? 'absent'
              : stored.session.expiresAt.isAfter(DateTime.now())
              ? 'unexpired'
              : 'expired';

          _reach('backend-unavailable-probe');
          await _requireUnreachable(api.baseUri);
          _checks['backendUnavailableBeforeStartup'] = true;
          _reach('offline-app-entry');
          await app.main();
          await _waitFor(tester, find.text('Unlock your budget'));
          _require(find.text('Welcome to Symply Budget').evaluate().isEmpty);
          _require(
            find.widgetWithText(FilledButton, 'Sign in').evaluate().isEmpty,
          );
          _reach('offline-pin-unlock');
          await _unlock(tester);
          _checks['offlineUnlock'] = true;
          _checkBudget(
            tester,
            balance: 'CAD 100.00',
            spent: 'CAD 0.00',
            transactions: 0,
          );
          _checks['restoredOpeningBalance'] = true;

          _reach('offline-add-expense');
          await _tab(tester, 'Spending');
          await _openAddTransaction(tester);
          await _enterKey(tester, 'amount', '12.34');
          await _enterKey(tester, 'payee', 'Synthetic offline market');
          await _save(tester);
          await _tab(tester, 'Dashboard');
          _checkBudget(
            tester,
            balance: 'CAD 87.66',
            spent: 'CAD 12.34',
            transactions: 1,
          );
          _checks['expenseDashboardAndBalance'] = true;

          _reach('lock-and-reunlock');
          await _tap(tester, find.byTooltip('Lock budget'));
          await _waitFor(tester, find.text('Unlock your budget'));
          _require(find.byType(BudgetHome).evaluate().isEmpty);
          _require(find.text(r'$88').evaluate().isEmpty);
          await _unlock(tester);
          _checkBudget(
            tester,
            balance: 'CAD 87.66',
            spent: 'CAD 12.34',
            transactions: 1,
          );
          final retained = await accounts.read();
          _require(
            retained != null && await _hash(retained.scope) == _scopeHash,
          );
          _checks['lockReunlockPersistence'] = true;
        } else {
          _reach('fresh-active-pointer');
          _require(await accounts.read() == null);
          _require(await sessions.read() == null);
          _checks['freshActivePointer'] = true;
          final email = 'ios-offline-$_runId@example.test';
          final password = 'Gate-Only88!$_runId-7nLpQ';
          _reach('live-registration-fixture');
          final user = await api.register(
            email: email,
            password: password,
            displayName: 'iOS offline acceptance',
          );
          _checks['realRegistration'] = true;
          _network['backendProbe'] = 'registration-201';
          _network['backendUnavailable'] = false;
          _reach('normal-app-login');
          await app.main();
          await openEmailSignIn(tester);
          await _enterLabel(tester, 'Email', email);
          await _enterLabel(tester, 'Password', password);
          await _tap(tester, find.widgetWithText(FilledButton, 'Sign in'));
          await _waitFor(tester, find.text('Welcome to Symply Budget'));
          final stored = await sessions.read();
          _require(stored != null && stored.session.user.id == user.id);
          _require(stored!.session.expiresAt.isAfter(DateTime.now()));
          _onlineSessionState = 'unexpired';
          _checks['loginWelcome'] = true;
          _reach('pin-vault-setup');
          await _tap(tester, find.widgetWithText(FilledButton, 'Continue'));
          await _waitFor(tester, find.text('Protect your budget'));
          await _enterLabel(tester, 'Budget name', 'Offline budget $_runId');
          await _enterLabel(tester, 'PIN', _pin);
          await _enterLabel(tester, 'Confirm PIN', _pin);
          await _tap(
            tester,
            find.widgetWithText(FilledButton, 'Create local vault'),
          );
          await _waitFor(tester, find.byType(BudgetHome));
          _checks['pinSetup'] = true;
          _reach('active-vault-scope');
          final active = await accounts.read();
          _require(
            active != null &&
                active.backend == api.baseUri &&
                active.userId == user.id,
          );
          _scopeHash = await _hash(active!.scope);
          _checks['activeScope'] = true;
          await _checkProductionKdf();
          final initial = tester
              .widget<BudgetHome>(find.byType(BudgetHome))
              .controller
              .view;
          _require(
            initial.accounts.isEmpty &&
                initial.categories.isEmpty &&
                initial.transactions.isEmpty,
          );
          _reach('create-opening-account');
          await _tap(
            tester,
            find.widgetWithText(OutlinedButton, 'Add account'),
          );
          await _enterKey(tester, 'name', _accountName);
          await _enterKey(tester, 'amount', '100.00');
          await _save(tester);
          _reach('create-category');
          await _tap(
            tester,
            find.widgetWithText(OutlinedButton, 'Add category'),
          );
          await _enterKey(tester, 'name', _categoryName);
          await _save(tester);
          _checkBudget(
            tester,
            balance: 'CAD 100.00',
            spent: 'CAD 0.00',
            transactions: 0,
          );
          _checks['accountAndCategory'] = true;
          _checks['noExpense'] = true;
          // Retain the active pointer, encrypted files and Keychain. No logout,
          // clearing, alternate runtime, reduced KDF or direct ledger writes.
        }
        _require(_checks.values.every((value) => value));
        _reach('assertions-complete');
      } catch (_) {
        // No caught error text, credentials, PIN, keys, session or payload dumps.
        _report('FAIL');
        fail('Live iOS offline budget gate failed at $_stage.');
      }
    },
    timeout: const Timeout(Duration(minutes: 15)),
    skip: true, // Superseded; corrected RN native journey required.
  );
}

Future<void> _requireUnreachable(Uri baseUri) async {
  final client = http.Client();
  int? status;
  String observation;
  try {
    final request = http.Request(
      'GET',
      baseUri.replace(path: '${baseUri.path}/me'),
    )..followRedirects = false;
    final response = await client
        .send(request)
        .timeout(const Duration(seconds: 2));
    status = response.statusCode;
    observation = 'http-response';
  } on TimeoutException {
    observation = 'timeout';
  } on SocketException {
    observation = 'connection-failed';
  } on http.ClientException {
    observation = 'transport-failed';
  } finally {
    client.close();
  }
  _network['backendProbe'] = observation;
  final backendUnavailable = status == null || status >= 500;
  _network['backendUnavailable'] = backendUnavailable;
  _network['probeTimeoutMs'] = 2000;
  if (status != null) {
    _network['httpStatus'] = status;
    _network['internetConnectivity'] = 'proxy-reachable';
  }
  _report('RUNNING');
  // A stopped tunnel's 530 proves backend unavailability while the proxy is
  // reachable. Neither that nor transport failure proves airplane mode or
  // device-wide loss of connectivity. Full offline acceptance remains pending
  // separately observed network-disabled evidence.
  _require(backendUnavailable);
}

Future<void> _checkProductionKdf() async {
  _reach('production-kdf-metadata');
  _require(_scopeHash != null);
  const keychain = FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.unlocked_this_device,
    ),
  );
  final raw = await keychain.read(key: 'symply.vault.v1.$_scopeHash');
  _require(raw != null);
  final record = jsonDecode(raw!);
  _require(record is Map && record['wrapped'] is Map);
  final wrapped = (record as Map)['wrapped'] as Map;
  _require(
    wrapped['kdf'] == 'PBKDF2-SHA-256' && wrapped['iterations'] == 600000,
  );
  _checks['productionKdf'] = true;
}

void _checkBudget(
  WidgetTester tester, {
  required String balance,
  required String spent,
  required int transactions,
}) {
  final finder = find.byType(BudgetHome);
  _require(finder.evaluate().length == 1);
  final home = tester.widget<BudgetHome>(finder);
  final view = home.controller.view;
  _require(!home.controller.saving && !home.controller.locked);
  _require(view.invalid.isEmpty && view.currency == 'CAD');
  _require(
    view.accounts.length == 1 && view.accounts.single.name == _accountName,
  );
  _require(
    view.categories.length == 1 && view.categories.single.name == _categoryName,
  );
  _require(view.transactions.length == transactions);
  // Exact amounts on the controller; the UI shows them in the RN whole-unit
  // format (budgetFormat.ts).
  _require(
    home.controller
            .summary(home.controller.currentMonth)
            .totals
            .spent
            .toString() ==
        spent,
  );
  _require(accountBalance(view, view.accounts.single.id).toString() == balance);
  String shown(String exact) =>
      formatMoney(Money.parse(exact.substring(4), 'CAD'));
  _require(
    tester.widget<Text>(find.byKey(const ValueKey('total-Spent'))).data ==
        shown(spent),
  );
  _require(
    tester
            .widget<Text>(
              find.byKey(ValueKey('balance-${view.accounts.single.id}')),
            )
            .data ==
        shown(balance),
  );
  if (transactions == 1) {
    final transaction = view.transactions.single;
    _require(transaction.kind == 'expense' && transaction.amount.minor == 1234);
    _require(
      transaction.accountId == view.accounts.single.id &&
          transaction.categoryId == view.categories.single.id,
    );
  }
}

Future<void> _unlock(WidgetTester tester) async {
  await _enterLabel(tester, 'PIN', _pin);
  await _tap(tester, find.widgetWithText(FilledButton, 'Unlock'));
  await _waitFor(tester, find.byType(BudgetHome));
}

Future<void> _tab(WidgetTester tester, String name) => _tap(
  tester,
  find.descendant(of: find.byType(NavigationBar), matching: find.text(name)),
);

Future<void> _save(WidgetTester tester) async {
  await _tap(
    tester,
    find
        .ancestor(
          of: find.text('Save'),
          matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
        )
        .first,
  );
  await _waitUntil(
    tester,
    () =>
        find.byKey(const ValueKey('field-name')).evaluate().isEmpty &&
        find.byKey(const ValueKey('field-amount')).evaluate().isEmpty,
  );
}

Future<void> _enterLabel(
  WidgetTester tester,
  String label,
  String value,
) async {
  final finder = find.byWidgetPredicate(
    (widget) => widget is TextField && widget.decoration?.labelText == label,
    description: 'field labeled $label',
  );
  await _enter(tester, finder, value);
}

Future<void> _enterKey(WidgetTester tester, String key, String value) =>
    _enter(tester, find.byKey(ValueKey('field-$key')), value);

Future<void> _enter(WidgetTester tester, Finder finder, String value) async {
  _require(finder.evaluate().length == 1);
  await tester.ensureVisible(finder);
  await tester.enterText(finder, value);
  await tester.pump();
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  _require(finder.hitTestable().evaluate().length == 1);
  await tester.tap(finder);
  await tester.pump();
}

Future<void> _waitFor(WidgetTester tester, Finder finder) =>
    _waitUntil(tester, () => finder.evaluate().length == 1);

Future<void> _waitUntil(WidgetTester tester, bool Function() ready) async {
  final deadline = DateTime.now().add(const Duration(minutes: 4));
  while (DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 100));
    if (ready()) {
      await tester.pumpAndSettle();
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  _require(false);
}

Future<String> _hash(String scope) async =>
    (await Sha256().hash(utf8.encode(scope))).bytes
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();

void _require(bool condition) {
  if (!condition) throw StateError('Gate check failed.');
}

File _resultFile(String phase) => File(
  '${Directory.systemTemp.parent.path}/Documents/symply-ios-offline-$_runId-$phase.json',
);

void _reach(String stage) {
  _stage = stage;
  _report('RUNNING');
}

void _report(String verdict) {
  if (!Platform.isIOS || !_validId || !_reportEnabled) return;
  final result = _resultFile(_phase);
  result.parent.createSync(recursive: true);
  File('${result.path}.tmp')
    ..writeAsStringSync(
      jsonEncode({
        'runId': _runId,
        'phase': _phase,
        'pid': pid,
        'verdict': verdict,
        'status': verdict,
        'stage': _stage,
        'checks': _checks,
        'scopeSha256': _scopeHash,
        'kdfIterations': EncryptedVault.productionIterations,
        'onlineSessionState': _onlineSessionState,
        'networkEvidence': _network,
        'updatedAt': DateTime.now().toUtc().toIso8601String(),
      }),
      flush: true,
    )
    ..renameSync(result.path);
}

/// U5: the Spending add flows sit behind the RN "+ Add" corner FAB
/// (budget-add-menu) and its sheet.
Future<void> _openAddTransaction(WidgetTester tester) async {
  await _tap(tester, find.byKey(const ValueKey('budget-add-menu')));
  await _tap(tester, find.byKey(const ValueKey('add-sheet-transaction')));
}
