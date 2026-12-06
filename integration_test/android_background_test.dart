// AC-BG-01 (SB-NATIVE-3): Android background sync journey, run phase by phase
// by scripts/e2e/background_journey.py.
//
// Phases (each a fresh app process started with the production app.main):
//   setup       online: register (API fixture), sign in, create the budget and
//               share it as a household (so a sync round has a bound engine).
//               app.main registers the 15 minute periodic WorkManager task.
//   post-check  cold start after the host-triggered background wakes: the app
//               is still signed in with the same household bound (a background
//               wake never signs out or creates a household, RN
//               backgroundSync.ts:35,62-64).
// The background wakes themselves are forced by the host with
// `adb shell cmd jobscheduler run -f`; their evidence is the app's own
// files/background-sync.jsonl, read by the host.
//
// flutter test integration_test/android_background_test.dart -d <emulator> \
//   --no-uninstall --dart-define=SYMPLY_AUTH_API_BASE_URL=http://127.0.0.1:18080/v1 \
//   --dart-define=SYMPLY_E2E_RUN_ID=<run> --dart-define=SYMPLY_E2E_PHASE=<p> \
//   --dart-define=SYMPLY_E2E_DEVICE=<avd> --dart-define=SYMPLY_E2E_INPUT=<b64>
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:symply_budget_flutter/auth/session_store.dart';
import 'package:symply_budget_flutter/auth/spring_auth_api.dart';
import 'package:symply_budget_flutter/budget_ui/budget_home.dart';
import 'package:symply_budget_flutter/households/household_service.dart';
import 'package:symply_budget_flutter/households/households_page.dart';
import 'package:symply_budget_flutter/main.dart' as app;
import 'package:symply_budget_flutter/sync/background_entry.dart';
import 'package:symply_budget_flutter/sync/background_sync.dart';
import 'package:symply_budget_flutter/vault/local_account.dart';
import 'package:workmanager/workmanager.dart';

const _runId = String.fromEnvironment('SYMPLY_E2E_RUN_ID');
const _phase = String.fromEnvironment('SYMPLY_E2E_PHASE');
const _device = String.fromEnvironment('SYMPLY_E2E_DEVICE');
const _endpoint = String.fromEnvironment('SYMPLY_AUTH_API_BASE_URL');
const _inputEncoded = String.fromEnvironment('SYMPLY_E2E_INPUT');

final _validId = RegExp(r'^[a-z0-9-]{6,24}$').hasMatch(_runId);
final _email = 'bg-journey-$_runId@example.test';
final _password = 'Gate-Only88!$_runId-3mWxZ'; // Synthetic only.

String _stage = 'configuration';
final _checks = <String, bool>{};
final _out = <String, Object?>{};
final _notes = <String, Object?>{};
bool _reportEnabled = false;
late final Map<String, dynamic> _input;
final _http = http.Client();

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Android background journey $_phase', (tester) async {
    try {
      _require('configuration', Platform.isAndroid && _validId);
      _input = _inputEncoded.isEmpty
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
        case 'setup':
          await _setup(tester);
        case 'post-check':
          await _postCheck(tester);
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
      fail('Background phase $_phase failed at $_stage: ${_notes['error']}');
    }
  }, timeout: const Timeout(Duration(minutes: 20)));
}

Future<void> _setup(WidgetTester tester) async {
  _reach('register');
  final api = SpringAuthApi(baseUri: Uri.parse(_endpoint), client: _http);
  final store = SecureSessionStore(apiBaseUri: api.baseUri);
  _require('freshDevice', await store.read() == null);
  _require('noActiveVault', await ActiveVaultAccountStore().read() == null);
  await api.register(
    email: _email,
    password: _password,
    displayName: 'Background journey $_runId',
  );
  _checks['registered'] = true;
  _reach('sign-in');
  await app.main();
  await _waitFor(tester, find.widgetWithText(FilledButton, 'Sign in'));
  await _enterLabel(tester, 'Email', _email);
  await _enterLabel(tester, 'Password', _password);
  await _tap(tester, find.widgetWithText(FilledButton, 'Sign in'));
  await _waitFor(tester, find.text('Welcome to Symply Budget'));
  _reach('create-budget');
  await _tap(tester, find.widgetWithText(FilledButton, 'Continue'));
  await _waitFor(tester, find.text('Create your budget'));
  await _enterLabel(tester, 'Budget name', 'Background journey $_runId');
  await _tap(tester, find.widgetWithText(FilledButton, 'Create budget'));
  await _waitFor(tester, find.byType(BudgetHome));
  _reach('share-budget');
  await _tap(tester, find.byTooltip('Open navigation menu'));
  await _tap(tester, find.text('Households'));
  await _waitFor(tester, find.byKey(const Key('households-switcher')));
  final service = tester
      .widget<HouseholdsPage>(find.byType(HouseholdsPage))
      .service;
  await _tap(tester, find.byKey(const Key('households-share')));
  await _tap(
    tester,
    find.descendant(
      of: find.byType(AlertDialog),
      matching: find.text('Share budget'),
    ),
  );
  await _waitFor(tester, find.text('Your budget is now a household budget'));
  final local = await service.localState();
  _require('householdOwnerBound', local.activeHouseholdId != null);
  _out['householdId'] = local.activeHouseholdId;
  await _settle(tester, const Duration(seconds: 5));
  // WorkManager never runs a periodic task before it is due, even when the
  // host forces its job, so the host forces two far-delayed one-offs that run
  // the SAME task name and dispatcher as the periodic wake.
  _reach('arm-wakes');
  await Workmanager().initialize(backgroundDispatcher);
  for (final name in ['bg-e2e-online', 'bg-e2e-offline']) {
    await Workmanager().registerOneOffTask(
      name,
      BackgroundSyncTask.taskName,
      initialDelay: const Duration(hours: 6),
      existingWorkPolicy: ExistingWorkPolicy.replace,
    );
  }
  _checks['wakesArmed'] = true;
  _notes['pid'] = pid;
}

Future<void> _postCheck(WidgetTester tester) async {
  _reach('cold-start');
  await app.main();
  await _waitFor(tester, find.byType(BudgetHome));
  _require(
    'stillSignedIn',
    find.widgetWithText(FilledButton, 'Sign in').evaluate().isEmpty,
  );
  await _tap(tester, find.byTooltip('Open navigation menu'));
  await _tap(tester, find.text('Households'));
  await _waitFor(tester, find.byKey(const Key('households-switcher')));
  final service = tester
      .widget<HouseholdsPage>(find.byType(HouseholdsPage))
      .service;
  final local = await service.localState();
  _require(
    'householdUnchanged',
    local.activeHouseholdId == _input['householdId'] &&
        local.households[local.activeHouseholdId] == HouseholdRole.owner,
  );
  _notes['pid'] = pid;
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
  final deadline = DateTime.now().add(const Duration(minutes: 2));
  while (DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 100));
    if (ready()) {
      await tester.pump(const Duration(milliseconds: 300));
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  _notes['visibleText'] = [
    for (final element in find.byType(Text).evaluate())
      if ((element.widget as Text).data case final String text) _clip(text),
  ].take(40).toList();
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
