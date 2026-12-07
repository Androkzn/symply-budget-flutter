// AC-OFFLINE-01 / AC-LOCK-01 (SB-LOCK-1/2): Android Budget-A lock journeys.
//
// One phase per invocation, run by scripts/e2e/lock_offline_journey.py. Each
// phase starts the production app.main in a fresh process and drives the
// normal UI. The OS biometric prompt is answered by the host (emulator
// fingerprint touches, BACK, device PIN): when the app is about to raise it,
// this test prints
//   SYMPLY_E2E_AWAIT <run> <phase> <n> <action>
// and then waits for the app's visible reaction. Nothing here touches the
// vault or the lock store directly; it only reads the budget controller and
// the visible totals.
//
// flutter test integration_test/android_lock_offline_test.dart -d <emulator>
//   --no-uninstall --dart-define=SYMPLY_AUTH_API_BASE_URL=http://127.0.0.1:18080/v1
//   --dart-define=SYMPLY_E2E_RUN_ID=<run> --dart-define=SYMPLY_E2E_PHASE=<p>
//   --dart-define=SYMPLY_E2E_DEVICE=<avd> --dart-define=SYMPLY_E2E_INPUT=<b64>
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'support/email_sign_in.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:symply_budget_flutter/auth/session_store.dart';
import 'package:symply_budget_flutter/auth/spring_auth_api.dart';
import 'package:symply_budget_flutter/budget_ui/budget_home.dart';
import 'package:symply_budget_flutter/domain/budget_controller.dart';
import 'package:symply_budget_flutter/domain/projections.dart';
import 'package:symply_budget_flutter/ui_kit/format.dart';
import 'package:symply_budget_flutter/lock/biometric_lock.dart';
import 'package:symply_budget_flutter/lock/lock_pages.dart';

import 'support/shell_nav.dart';

import 'package:symply_budget_flutter/main.dart' as app;

const _runId = String.fromEnvironment('SYMPLY_E2E_RUN_ID');
const _phase = String.fromEnvironment('SYMPLY_E2E_PHASE');
const _device = String.fromEnvironment('SYMPLY_E2E_DEVICE');
const _endpoint = String.fromEnvironment('SYMPLY_AUTH_API_BASE_URL');
const _inputEncoded = String.fromEnvironment('SYMPLY_E2E_INPUT');

final _validId = RegExp(r'^[a-z0-9-]{6,24}$').hasMatch(_runId);
final _journey = _phase.startsWith('a-') ? 'offline' : 'lock';
final _email = 'lock-$_journey-$_runId@example.test';
final _password = 'Gate-Only88!$_runId-4kQz'; // Synthetic only.

const _accountName = 'Cash';
const _categoryName = 'Groceries';
const _offlinePayee = 'Offline grocer';

String _stage = 'configuration';
final _checks = <String, bool>{};
final _out = <String, Object?>{};
final _notes = <String, Object?>{};
bool _reportEnabled = false;
var _awaits = 0;
final _http = http.Client();

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Android lock/offline $_phase', (tester) async {
    try {
      _require('configuration', Platform.isAndroid && _validId);
      final input = _inputEncoded.isEmpty
          ? <String, dynamic>{}
          : jsonDecode(utf8.decode(base64Url.decode(_inputEncoded)))
                as Map<String, dynamic>;
      _reportEnabled = true;
      final endpoint = Uri.parse(_endpoint);
      _require(
        'debugLoopbackEndpoint',
        endpoint.scheme == 'http' && endpoint.host == '127.0.0.1',
      );
      tester.testTextInput.register();
      addTearDown(tester.testTextInput.unregister);
      switch (_phase) {
        case 'a-setup':
          await _offlineSetup(tester);
        case 'a-offline-unlock':
          await _offlineUnlock(tester, input);
        case 'a-offline-restart':
          await _offlineRestart(tester, input);
        case 'b-setup':
          await _lockSetup(tester);
        case 'b-fail-retry':
          await _failRetry(tester);
        case 'b-passcode':
          await _passcode(tester);
        case 'b-biometric-off':
          await _biometricThenOff(tester);
        case 'b-off-restart':
          await _offRestart(tester);
        default:
          _require('knownPhase', false);
      }
      _require('allChecks', _checks.values.every((value) => value));
      _stage = 'assertions-complete';
      await _report('PASS');
    } catch (error) {
      _notes['error'] = error is _GateFailure
          ? error.check
          : error.runtimeType.toString();
      if (error is! _GateFailure) _notes['errorText'] = _clip('$error');
      await _report('FAIL');
      fail('Lock phase $_phase failed at $_stage: ${_notes['error']}');
    }
  }, timeout: const Timeout(Duration(minutes: 20)));
}

// ------------------------------------------------- Journey A: AC-OFFLINE-01 --

/// Online: sign in, create the budget, accept the one-time enrollment offer
/// with the enrolled finger, add an account and a category, then sign out
/// (session revoked; quick sign-in kept).
Future<void> _offlineSetup(WidgetTester tester) async {
  await _registerAndSignIn(tester);
  await _createBudget(tester, 'Offline budget $_runId');
  await _acceptEnrollmentOffer(tester);
  // _acceptEnrollmentOffer leaves the More tab selected (U2 shell: tabs keep
  // their own state; Back only pops the pushed biometric settings page).
  // Home has the "Add account" / "Add category" dashboard actions.
  await _shell.tab(tester, 'Home');
  _reach('seed-budget');
  await _tapLabel(tester, 'Add account');
  await _enterKey(tester, 'name', _accountName);
  await _enterKey(tester, 'amount', '500.00');
  await _save(tester);
  await _tapLabel(tester, 'Add category');
  await _enterKey(tester, 'name', _categoryName);
  await _save(tester);
  _out['before'] = _totals(tester);
  _require('seeded', _budget(tester).view.accounts.length == 1);
  await _signOutToQuickSignIn(tester);
}

/// Offline cold start: the lock screen (not the budget, not the password
/// form) -> enrolled finger -> budget -> add an expense -> totals updated.
Future<void> _offlineUnlock(
  WidgetTester tester,
  Map<String, dynamic> input,
) async {
  await _requireUnreachable();
  await _coldStartLocked(tester);
  _reach('biometric-unlock');
  await _tapKey(tester, 'auth-biometric-login');
  _await('finger-ok');
  await _waitFor(tester, find.byType(BudgetHome));
  _checks['unlockedOffline'] = true;
  final before = _totals(tester);
  _require('totalsMatchSetup', _sameTotals(before, input['before']));
  _reach('add-expense');
  await _tab(tester, 'Spending');
  await _openAddTransaction(tester);
  await _enterKey(tester, 'amount', '12.34');
  await _enterKey(tester, 'payee', _offlinePayee);
  await _save(tester);
  await _tab(tester, 'Dashboard');
  final after = _totals(tester);
  _out['after'] = after;
  _require('spentUpdated', after['Spent'] != before['Spent']);
  // Home shows RN whole units (U3); the exact amounts come from the
  // controller, and the UI must render them in the RN format.
  final budget = _budget(tester);
  final summary = monthSummary(budget.view, budget.currentMonth);
  final balance = accountBalance(budget.view, budget.view.accounts.single.id);
  _out['afterMinor'] = {
    'spent': summary.totals.spent.minor,
    'balance': balance.minor,
  };
  _require(
    'spentIsExpense',
    budget.view.transactions.any(
          (t) => t.kind == 'expense' && t.amount.minor == 1234,
        ) &&
        after['Spent'] == formatMoney(summary.totals.spent),
  );
  _require(
    'balanceUpdated',
    balance.minor == 48766 && after['balance'] == formatMoney(balance),
  );
  final view = _budget(tester).view;
  _require(
    'expenseRecorded',
    view.transactions.length == 1 &&
        view.transactions.single.fields['payee'] == _offlinePayee,
  );
  _out['transactionId'] = view.transactions.single.id;
  await _requireUnreachable();
}

/// Offline cold start after the unlock: open (signed in), expense and totals
/// persisted.
Future<void> _offlineRestart(
  WidgetTester tester,
  Map<String, dynamic> input,
) async {
  await _requireUnreachable();
  _reach('cold-start');
  _notes['pid'] = pid;
  await app.main();
  await _waitFor(tester, find.byType(BudgetHome));
  _require(
    'noLockAfterUnlock',
    find.byType(QuickSignInPage).evaluate().isEmpty,
  );
  final totals = _totals(tester);
  _out['totals'] = totals;
  _require('totalsPersisted', _sameTotals(totals, input['after']));
  final view = _budget(tester).view;
  _require(
    'expensePersisted',
    view.transactions.length == 1 &&
        view.transactions.single.id == input['transactionId'],
  );
}

// ---------------------------------------------------- Journey B: AC-LOCK-01 --

/// Online: decline the offer, then the Settings toggle: a cancelled prompt
/// leaves it off with RN's alert, the enrolled finger turns it on; sign out.
Future<void> _lockSetup(WidgetTester tester) async {
  await _registerAndSignIn(tester);
  await _createBudget(tester, 'Lock budget $_runId');
  _reach('decline-offer');
  await _waitFor(tester, find.byKey(const Key('auth-biometric-skip')));
  _out['offerTitle'] = _visibleTexts().firstWhere(
    (text) => text.startsWith('Enable '),
    orElse: () => '',
  );
  await _tapKey(tester, 'auth-biometric-skip');
  await _waitUntil(
    tester,
    () => find.byKey(const Key('auth-biometric-skip')).evaluate().isEmpty,
  );
  _reach('settings-cancel');
  await _shell.tab(tester, 'More'); // Face ID toggle is inline (U8)
  await _waitFor(tester, find.byKey(const Key('settings-toggle-biometric')));
  _require(
    'toggleOff',
    find.text('Enable for faster login').evaluate().length == 1,
  );
  await _tapKey(tester, 'settings-toggle-biometric');
  _await('cancel');
  await _waitFor(tester, find.text('Failed'));
  _out['enableFailedText'] = _visibleTexts()
      .where((t) => t.startsWith('Could not enable'))
      .toList();
  await _tap(tester, find.text('OK'));
  _require(
    'stillOff',
    find.text('Enable for faster login').evaluate().length == 1,
  );
  _reach('settings-enable');
  await _tapKey(tester, 'settings-toggle-biometric');
  _await('finger-ok');
  await _waitFor(tester, find.text('Enabled for quick sign in'));
  _checks['enabledViaSettings'] = true;
  await _shell.tab(tester, 'Home');
  await _waitFor(tester, find.byType(BudgetHome));
  await _signOutToQuickSignIn(tester);
}

/// Wrong finger then cancel -> RN failure message, still locked. Wrong finger
/// until the OS stops accepting biometrics (its retry limit and delay) ->
/// the OS passcode (device PIN) -> budget. No app-side counter or wipe.
Future<void> _failRetry(WidgetTester tester) async {
  await _coldStartLocked(tester);
  _reach('wrong-then-cancel');
  await _tapKey(tester, 'auth-biometric-login');
  _await('wrong-then-cancel');
  await _attemptEnded(tester);
  _require(
    'failureMessage',
    find.text(biometricFailureMessage).evaluate().length == 1,
  );
  _require('stillLocked', find.byType(BudgetHome).evaluate().isEmpty);
  _reach('wrong-until-lockout');
  await _tapKey(tester, 'auth-biometric-login');
  _await('wrong-until-lockout');
  await _attemptEnded(tester);
  if (find.byType(BudgetHome).evaluate().isEmpty) {
    // The OS ended the prompt (e.g. it locked the device); the app shows
    // RN's message, keeps the lock and lets the member try again.
    _out['lockoutEndedPrompt'] = true;
    _require(
      'failureMessageAfterLockout',
      find.text(biometricFailureMessage).evaluate().length == 1,
    );
    _reach('passcode-after-lockout');
    await _tapKey(tester, 'auth-biometric-login');
    _await('use-pin');
    await _waitFor(tester, find.byType(BudgetHome));
  }
  _checks['unlockedByPasscodeAfterLockout'] = true;
  await _signOutToQuickSignIn(tester, expectRevocation: false);
}

/// Waits until a biometric attempt has finished: the budget opened or the
/// lock screen is idle again.
Future<void> _attemptEnded(WidgetTester tester) => _waitUntil(
  tester,
  () =>
      find.byType(BudgetHome).evaluate().isNotEmpty ||
      (find.text('Authenticating...').evaluate().isEmpty &&
          find.byKey(const Key('quick-sign-in-error')).evaluate().isNotEmpty),
);

/// The OS prompt's own "Use PIN" fallback, chosen up front.
Future<void> _passcode(WidgetTester tester) async {
  await _coldStartLocked(tester);
  _reach('use-pin');
  await _tapKey(tester, 'auth-biometric-login');
  _await('use-pin');
  await _waitFor(tester, find.byType(BudgetHome));
  _checks['unlockedByPasscode'] = true;
  await _signOutToQuickSignIn(tester, expectRevocation: false);
}

/// Enrolled finger unlocks; the offer is never shown again; turning the
/// setting off needs no prompt and sign-out then goes to the password form.
Future<void> _biometricThenOff(WidgetTester tester) async {
  await _coldStartLocked(tester);
  _reach('finger-unlock');
  await _tapKey(tester, 'auth-biometric-login');
  _await('finger-ok');
  await _waitFor(tester, find.byType(BudgetHome));
  _checks['unlockedByFinger'] = true;
  _reach('no-second-offer');
  await _settle(tester, const Duration(seconds: 3));
  _require(
    'offerNotRepeated',
    find.byKey(const Key('auth-biometric-skip')).evaluate().isEmpty,
  );
  _reach('setting-off');
  await _shell.tab(tester, 'More'); // Face ID toggle is inline (U8)
  await _waitFor(tester, find.text('Enabled for quick sign in'));
  await _tapKey(tester, 'settings-toggle-biometric');
  await _waitFor(tester, find.text('Enable for faster login'));
  await _shell.tab(tester, 'Home');
  await _waitFor(tester, find.byType(BudgetHome));
  _reach('sign-out-off');
  await _shell.signOut(tester);
  await openEmailSignIn(tester);
  _require('noQuickSignIn', find.byType(QuickSignInPage).evaluate().isEmpty);
}

/// Setting off: a cold start shows the password form, never a lock screen.
Future<void> _offRestart(WidgetTester tester) async {
  _reach('cold-start');
  _notes['pid'] = pid;
  await app.main();
  await openEmailSignIn(tester);
  _require('noQuickSignIn', find.byType(QuickSignInPage).evaluate().isEmpty);
  _require('noBudget', find.byType(BudgetHome).evaluate().isEmpty);
}

// ------------------------------------------------------------ app driving --

void _await(String action) {
  _awaits++;
  _reach('await-$action');
  // ignore: avoid_print
  print('SYMPLY_E2E_AWAIT $_runId $_phase $_awaits $action');
}

Future<void> _registerAndSignIn(WidgetTester tester) async {
  _reach('register');
  final api = SpringAuthApi(baseUri: Uri.parse(_endpoint), client: _http);
  final store = SecureSessionStore(apiBaseUri: api.baseUri);
  _require('freshDevice', await store.read() == null);
  final user = await api.register(
    email: _email,
    password: _password,
    displayName: 'Lock $_journey $_runId',
  );
  _out['userId'] = user.id;
  _reach('sign-in');
  await app.main();
  await openEmailSignIn(tester);
  await _enterLabel(tester, 'Email', _email);
  await _enterLabel(tester, 'Password', _password);
  await _tap(tester, find.widgetWithText(FilledButton, 'Sign in'));
  await _waitFor(tester, find.text('Welcome to Symply Budget'));
  _checks['signedIn'] = true;
}

Future<void> _createBudget(WidgetTester tester, String name) async {
  _reach('create-budget');
  await _tap(tester, find.widgetWithText(FilledButton, 'Continue'));
  await _waitFor(tester, find.text('Create your budget'));
  await _enterLabel(tester, 'Budget name', name);
  await _tap(tester, find.widgetWithText(FilledButton, 'Create budget'));
  await _waitFor(tester, find.byType(BudgetHome));
  _checks['budgetCreated'] = true;
}

Future<void> _acceptEnrollmentOffer(WidgetTester tester) async {
  _reach('enrollment-offer');
  await _waitFor(tester, find.byKey(const Key('auth-biometric-enable')));
  _out['offerTitle'] = _visibleTexts().firstWhere(
    (text) => text.startsWith('Enable ') && text.endsWith('?'),
    orElse: () => '',
  );
  await _tapKey(tester, 'auth-biometric-enable');
  _await('finger-ok');
  await _waitUntil(
    tester,
    () => find.byKey(const Key('auth-biometric-enable')).evaluate().isEmpty,
  );
  _reach('enrollment-check');
  await _shell.tab(tester, 'More'); // Face ID toggle is inline (U8)
  await _waitFor(tester, find.text('Enabled for quick sign in'));
  _checks['enrolledViaOffer'] = true;
  await _shell.tab(tester, 'Home');
  await _waitFor(tester, find.byType(BudgetHome));
}

/// Sign out with quick sign-in on: the session record is cleared and the
/// server session revoked (AUTH_CONTRACT.md:18, 29); the lock screen shows.
Future<void> _signOutToQuickSignIn(
  WidgetTester tester, {
  bool expectRevocation = true,
}) async {
  _reach('sign-out');
  final store = SecureSessionStore(apiBaseUri: Uri.parse(_endpoint));
  final token = (await store.read())?.session.accessToken;
  if (expectRevocation) {
    _require('storedSession', token != null);
    _require('tokenLiveBeforeSignOut', await _me(token!) == 200);
  } else {
    // Quick sign-in opens the local budget only; no online session exists.
    _require('noOnlineSession', token == null);
  }
  await _shell.signOut(tester);
  await _waitFor(tester, find.byType(QuickSignInPage));
  _require('sessionCleared', await store.read() == null);
  _require(
    'biometricButton',
    find.byKey(const Key('auth-biometric-login')).evaluate().length == 1,
  );
  _out['quickSignInLabel'] = _visibleTexts().firstWhere(
    (text) => text.startsWith('Sign in with ') && !text.contains('email'),
    orElse: () => '',
  );
  if (!expectRevocation) return;
  for (var attempt = 0; attempt < 40; attempt++) {
    if (await _me(token!) == 401) {
      _checks['serverRevoked'] = true;
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 250));
  }
  _require('serverRevoked', false);
}

Future<void> _coldStartLocked(WidgetTester tester) async {
  _reach('cold-start');
  _notes['pid'] = pid;
  await app.main();
  await _waitFor(tester, find.byType(QuickSignInPage));
  await _waitFor(tester, find.byKey(const Key('auth-biometric-login')));
  _require('budgetNotOpen', find.byType(BudgetHome).evaluate().isEmpty);
  _require(
    'noPasswordForm',
    find.widgetWithText(FilledButton, 'Sign in').evaluate().isEmpty,
  );
  // RN LoginScreen.tsx:84-89: nothing prompts until the button is tapped.
  await _settle(tester, const Duration(seconds: 2));
  _require(
    'stillOnLockScreen',
    find.byType(QuickSignInPage).evaluate().length == 1,
  );
}

Map<String, String> _totals(WidgetTester tester) {
  final account = _budget(tester).view.accounts.single;
  return {
    for (final key in ['Budgeted', 'Spent', 'Remaining', 'Income'])
      key: _text(tester, 'total-$key') ?? '',
    'balance': _text(tester, 'balance-${account.id}') ?? '',
  };
}

bool _sameTotals(Map<String, String> actual, Object? expected) =>
    expected is Map &&
    actual.length == expected.length &&
    actual.entries.every((e) => expected[e.key] == e.value);

BudgetController _budget(WidgetTester tester) => tester
    .widget<BudgetHome>(find.byType(BudgetHome, skipOffstage: false))
    .controller;

/// The backend must be unreachable from the app process.
Future<void> _requireUnreachable() async {
  final client = http.Client();
  String observation;
  try {
    final response = await client
        .get(Uri.parse('$_endpoint/me'))
        .timeout(const Duration(seconds: 4));
    observation = 'http-${response.statusCode}';
  } on TimeoutException {
    observation = 'timeout';
  } on SocketException {
    observation = 'connection-failed';
  } on http.ClientException {
    observation = 'transport-failed';
  } finally {
    client.close();
  }
  ((_notes['backendProbes'] ??= <String>[]) as List<String>).add(observation);
  _require(
    'backendUnreachable',
    !observation.startsWith('http-') ||
        int.parse(observation.substring(5)) >= 500,
  );
}

Future<int> _me(String token) async {
  final client = http.Client();
  try {
    final response = await client.get(
      Uri.parse('$_endpoint/me'),
      headers: {'authorization': 'Bearer $token'},
    );
    return response.statusCode;
  } finally {
    client.close();
  }
}

String? _text(WidgetTester tester, String key) {
  final finder = find.byKey(ValueKey(key), skipOffstage: false);
  if (finder.evaluate().isEmpty) return null;
  return tester.widget<Text>(finder).data;
}

List<String> _visibleTexts() => [
  for (final element in find.byType(Text).evaluate())
    if ((element.widget as Text).data case final String text) text,
];

Future<void> _tab(WidgetTester tester, String name) => _shell.tab(tester, name);

Future<void> _tapLabel(WidgetTester tester, String label) => _tap(
  tester,
  find
      .ancestor(
        of: find.text(label),
        matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
      )
      .first,
);

Future<void> _tapKey(WidgetTester tester, String key) async {
  final finder = find.byKey(Key(key));
  await _waitFor(tester, finder);
  await _tap(tester, finder);
}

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
        find.byKey(const ValueKey('field-amount')).evaluate().isEmpty &&
        find.byKey(const ValueKey('field-name')).evaluate().isEmpty &&
        !_budget(tester).saving,
  );
}

Future<void> _enterLabel(WidgetTester tester, String label, String value) =>
    _enter(
      tester,
      find.byWidgetPredicate(
        (widget) =>
            widget is TextField && widget.decoration?.labelText == label,
        description: 'field labeled $label',
      ),
      value,
    );

Future<void> _enterKey(WidgetTester tester, String key, String value) =>
    _enter(tester, find.byKey(ValueKey('field-$key')), value);

Future<void> _enter(WidgetTester tester, Finder finder, String value) async {
  await _waitFor(tester, finder);
  await tester.ensureVisible(finder);
  await tester.enterText(finder, value);
  await tester.pump();
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await _waitUntil(tester, () => finder.evaluate().isNotEmpty);
  await tester.ensureVisible(finder);
  await _settle(tester, const Duration(milliseconds: 300));
  _require('tappable', finder.hitTestable().evaluate().length == 1);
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

Future<void> _waitFor(WidgetTester tester, Finder finder) =>
    _waitUntil(tester, () => finder.evaluate().isNotEmpty);

Future<void> _waitUntil(WidgetTester tester, bool Function() ready) async {
  final deadline = DateTime.now().add(const Duration(minutes: 3));
  while (DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 100));
    if (ready()) {
      await tester.pump(const Duration(milliseconds: 300));
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  _notes['visibleText'] = _visibleTexts().map(_clip).take(40).toList();
  _require('timeout-$_stage', false);
}

// -------------------------------------------------------------- reporting --

class _GateFailure implements Exception {
  const _GateFailure(this.check);
  final String check;
}

void _require(String check, bool condition) {
  _checks[check] = (_checks[check] ?? true) && condition;
  if (!condition) throw _GateFailure(check);
}

void _reach(String stage) {
  _stage = stage;
  unawaited(_report('RUNNING'));
}

Future<void> _reportTail = Future<void>.value();

/// Serialized so a late RUNNING write never replaces the final verdict.
Future<void> _report(String verdict) =>
    _reportTail = _reportTail.then((_) => _write(verdict), onError: (_) {});

String _clip(String text) => text.length > 400 ? text.substring(0, 400) : text;

Future<void> _write(String verdict) async {
  if (!_reportEnabled) return;
  final directory = Directory(
    '${(await getApplicationSupportDirectory()).path}/symply-e2e',
  );
  await directory.create(recursive: true);
  final result = File('${directory.path}/$_runId-$_phase.json');
  final temporary = File('${result.path}.$verdict.tmp');
  await temporary.writeAsString(
    jsonEncode({
      'runId': _runId,
      'phase': _phase,
      'device': _device,
      'pid': pid,
      'verdict': verdict,
      'stage': _stage,
      'checks': _checks,
      'out': _out,
      'notes': _notes,
      'updatedAt': DateTime.now().toUtc().toIso8601String(),
    }),
    flush: true,
  );
  await temporary.rename(result.path);
}

const _shell = ShellNav(_tap, _settle);

/// U5: the Spending add flows sit behind the RN "+ Add" corner FAB
/// (budget-add-menu) and its sheet.
Future<void> _openAddTransaction(WidgetTester tester) async {
  await _tap(tester, find.byKey(const ValueKey('budget-add-menu')));
  await _tap(tester, find.byKey(const ValueKey('add-sheet-transaction')));
}
