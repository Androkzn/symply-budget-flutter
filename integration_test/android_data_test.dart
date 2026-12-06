// AC-DATA-01 Android journey (SB-DATA-1): export opens, the device erases
// itself, the account deletes itself, and a cold start is a clean app.
//
// Driven by scripts/e2e/data_journey.py. Phases (each a fresh app process
// started with the production app.main):
//   export     register (API fixture), sign in, create a budget with data of
//              every section kind, Export budget -> Excel -> Share export. The
//              host sees the Android share sheet open and dismisses it; the
//              app records the staged file, which the host pulls and reads
//              with an independent XLSX reader (python zipfile + XML).
//   erase      cold start into the budget; Data & privacy -> Erase -> confirm.
//              Local inventory (LocalDataWiper.inventory) before is non-empty
//              and after is empty; the app lands on Sign in.
//   delete     sign in again (new device keys), create a budget, Data &
//              privacy -> Delete account -> confirm. Inventory empty after.
//   coldstart  fresh process: Sign in screen, no budget, empty inventory, no
//              session, no active vault; signing in shows "Invalid email or
//              password."
// Every tap target is scrolled on screen (ensureVisible) before it is read or
// tapped. The result is written to files/symply-e2e/<run>-<phase>.json (not
// a directory the wipe owns).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:symply_budget_flutter/auth/spring_auth_api.dart';
import 'package:symply_budget_flutter/budget_ui/budget_home.dart';
import 'package:symply_budget_flutter/data/local_wipe.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/domain/budget_controller.dart';
import 'package:symply_budget_flutter/export/export_page.dart';
import 'package:symply_budget_flutter/main.dart' as app;

import 'support/shell_nav.dart';

import 'package:symply_budget_flutter/vault/local_account.dart';

const _runId = String.fromEnvironment('SYMPLY_E2E_RUN_ID');
const _phase = String.fromEnvironment('SYMPLY_E2E_PHASE');
const _device = String.fromEnvironment('SYMPLY_E2E_DEVICE');
const _endpoint = String.fromEnvironment('SYMPLY_AUTH_API_BASE_URL');

final _validId = RegExp(r'^[a-z0-9-]{6,24}$').hasMatch(_runId);
final _email = 'data-journey-$_runId@example.test';
final _password = 'Gate-Only88!$_runId-9dTqZ'; // Synthetic only.

final _checks = <String, bool>{};
final _out = <String, Object?>{};
final _notes = <String, Object?>{};
var _stage = 'start';
var _reportEnabled = false;
final _http = http.Client();

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Android data journey $_phase', (tester) async {
    try {
      _require('configuration', Platform.isAndroid && _validId);
      _reportEnabled = true;
      final endpoint = Uri.parse(_endpoint);
      _require(
        'debugLoopbackEndpoint',
        endpoint.scheme == 'http' && endpoint.host == '127.0.0.1',
      );
      tester.testTextInput.register();
      addTearDown(tester.testTextInput.unregister);
      _notes['pid'] = pid;
      switch (_phase) {
        case 'export':
          await _export(tester);
        case 'erase':
          await _erase(tester);
        case 'delete':
          await _delete(tester);
        case 'coldstart':
          await _coldStart(tester);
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
      fail('Data phase $_phase failed at $_stage: ${_notes['error']}');
    }
  }, timeout: const Timeout(Duration(minutes: 20)));
}

// ----------------------------------------------------------------- phases --

Future<void> _export(WidgetTester tester) async {
  _reach('register');
  final wiper = await LocalDataWiper.production();
  final fresh = await wiper.inventory();
  _out['freshInventory'] = fresh.toJson();
  _require('freshDevice', _ownedNothing(fresh));
  final api = SpringAuthApi(baseUri: Uri.parse(_endpoint), client: _http);
  final user = await api.register(
    email: _email,
    password: _password,
    displayName: 'Data journey $_runId',
  );
  _out['userId'] = user.id;
  await _signInAndCreate(tester, 'Data journey $_runId');

  _reach('budget-data');
  final budget = _budget(tester);
  await budget.addAccount('Chequing', const Money(150000));
  final account = budget.view.accounts.single.id;
  // Non-transfer transactions need an active category; a fresh account has
  // none, so seed one first (same shape as android_backup_restore_test).
  final group = budget.newId();
  await budget.edit(
    entity: EntityKind.categoryGroup,
    id: group,
    fields: {'name': 'Income', 'order': 0},
  );
  final category = budget.newId();
  await budget.edit(
    entity: EntityKind.category,
    id: category,
    fields: {'groupId': group, 'name': 'Salary', 'order': 0, 'archived': false},
  );
  await budget.addTransaction(
    kind: 'income',
    amount: const Money(420000),
    accountId: account,
    date: '2026-12-01',
    categoryId: category,
    payee: 'Employer',
  );
  await budget.edit(
    entity: EntityKind.wish,
    id: budget.newId(),
    fields: {
      'title': 'Bike',
      'estimate': const Money(90000).toJson(),
      'status': 'active',
      'order': 0,
    },
  );
  await budget.edit(
    entity: EntityKind.monthGoal,
    id: '2026-12',
    fields: {'plannedBudget': const Money(300000).toJson()},
  );
  await budget.edit(
    entity: EntityKind.savingsGoal,
    id: budget.newId(),
    fields: {
      'type': 'custom',
      'name': 'Trip',
      'target': const Money(100000).toJson(),
      'current': const Money(0).toJson(),
      'status': 'active',
    },
  );
  _require('validLedger', budget.view.invalid.isEmpty);

  _reach('export-page');
  await _shell.profile(tester, 'budget-settings-export-link');
  await _waitFor(tester, find.byType(BudgetExportPage));
  await _waitFor(tester, find.text('Excel (.xlsx)'));
  await _tap(tester, find.text('Excel (.xlsx)'));
  final share = find.widgetWithText(FilledButton, 'Share export');
  await _tap(tester, share);
  _reach('share-sheet');
  // The host sees the chooser, records it and presses Back; the share
  // completes and the button comes back.
  await _waitUntil(
    tester,
    () =>
        find.text('Preparing export…').evaluate().isEmpty &&
        share.evaluate().isNotEmpty,
  );
  _require(
    'noExportError',
    find.textContaining('could not').evaluate().isEmpty,
  );

  _reach('locate-file');
  final staged = await _findStagedExport();
  _require('stagedExportFound', staged != null);
  final bytes = await staged!.readAsBytes();
  final zip = ZipDecoder().decodeBytes(bytes, verify: true);
  final workbook = utf8.decode(
    zip.findFile('xl/workbook.xml')!.content as List<int>,
  );
  final sheets = [
    for (final m in RegExp(r'<sheet name="([^"]*)"').allMatches(workbook))
      m.group(1)!,
  ];
  for (final name in [
    'Accounts',
    'Income',
    'Month Goals',
    'Savings Goals',
    'Wishes',
  ]) {
    _require('sheet-$name', sheets.contains(name));
  }
  final dataDir = (await getApplicationSupportDirectory()).parent.path;
  _out['export'] = {
    'name': staged.uri.pathSegments.last,
    'relativePath': staged.path.startsWith(dataDir)
        ? staged.path.substring(dataDir.length + 1)
        : staged.path,
    'sha256': await _sha256Bytes(bytes),
    'bytes': bytes.length,
    'sheets': sheets,
  };
  _out['inventory'] = (await wiper.inventory()).toJson();
}

Future<void> _erase(WidgetTester tester) async {
  _reach('cold-start');
  await app.main();
  await _waitFor(tester, find.byType(BudgetHome));
  final wiper = await LocalDataWiper.production();
  final before = await wiper.inventory();
  _out['before'] = before.toJson();
  _out['beforeByKind'] = before.secureByKind;
  for (final kind in ['vault key', 'active budget', 'session']) {
    _require('before-$kind', (before.secureByKind[kind] ?? 0) > 0);
  }
  _require('before-vault-file', before.files.any((f) => f.endsWith('.vault')));

  _reach('data-page');
  await _shell.profile(tester, 'profile-delete-account');
  await _waitFor(tester, find.text('Data & privacy'));
  await _tapKey(tester, 'data-erase');
  await _waitFor(tester, find.byKey(const ValueKey('data-erase-panel')));
  await _tapKey(tester, 'data-erase-confirm');

  _reach('erased');
  await _waitFor(tester, find.byKey(const ValueKey('data-wipe-summary')));
  _out['summary'] = _textIn(find.byKey(const ValueKey('data-wipe-summary')));
  await _waitFor(tester, find.widgetWithText(FilledButton, 'Sign in'));
  _require('noBudget', find.byType(BudgetHome).evaluate().isEmpty);
  final after = await wiper.inventory();
  _out['after'] = after.toJson();
  _require('afterEmpty', after.isEmpty);
  _require('summaryComplete', '${_out['summary']}'.startsWith('Erased '));
}

Future<void> _delete(WidgetTester tester) async {
  await _signInAndCreate(tester, 'Data journey delete $_runId');
  final wiper = await LocalDataWiper.production();
  final before = await wiper.inventory();
  _out['before'] = before.toJson();
  _require('before-nonEmpty', !before.isEmpty);

  _reach('data-page');
  await _shell.profile(tester, 'profile-delete-account');
  await _waitFor(tester, find.text('Data & privacy'));
  await _tapKey(tester, 'data-delete-account');
  await _waitFor(tester, find.byKey(const ValueKey('data-delete-panel')));
  await _tapKey(tester, 'data-delete-confirm');

  _reach('deleted');
  await _waitFor(tester, find.widgetWithText(FilledButton, 'Sign in'));
  _require(
    'noError',
    find.byKey(const ValueKey('data-error')).evaluate().isEmpty,
  );
  final after = await wiper.inventory();
  _out['after'] = after.toJson();
  _require('afterEmpty', after.isEmpty);
  // The server half (old credentials refused) is checked by the coldstart
  // phase through the sign-in UI, with real device keys.
}

Future<void> _coldStart(WidgetTester tester) async {
  _reach('cold-start');
  await app.main();
  await _waitFor(tester, find.widgetWithText(FilledButton, 'Sign in'));
  _require('noBudget', find.byType(BudgetHome).evaluate().isEmpty);
  final inventory = await (await LocalDataWiper.production()).inventory();
  _out['inventory'] = inventory.toJson();
  _require('nothingOwned', _ownedNothing(inventory));
  _require('noActiveVault', await ActiveVaultAccountStore().read() == null);

  _reach('old-credentials');
  await _enterLabel(tester, 'Email', _email);
  await _enterLabel(tester, 'Password', _password);
  await _tap(tester, find.widgetWithText(FilledButton, 'Sign in'));
  await _waitFor(tester, find.text('Invalid email or password.'));
  _require('stillSignedOut', find.byType(BudgetHome).evaluate().isEmpty);
}

// ---------------------------------------------------------------- helpers --

Future<void> _signInAndCreate(WidgetTester tester, String budgetName) async {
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
  await _enterLabel(tester, 'Budget name', budgetName);
  await _tap(tester, find.widgetWithText(FilledButton, 'Create budget'));
  await _waitFor(tester, find.byType(BudgetHome));
}

/// share_plus stages `XFile.fromData` in the app's cache before handing it
/// to the chooser; find it by the export's file-name pattern.
Future<File?> _findStagedExport() async {
  final roots = [
    await getTemporaryDirectory(),
    (await getApplicationSupportDirectory()).parent,
  ];
  final pattern = RegExp(r'^symply-budget-\d{4}-\d{2}-\d{2}.*\.xlsx$');
  for (final root in roots) {
    if (!await root.exists()) continue;
    await for (final entry in root.list(recursive: true, followLinks: false)) {
      if (entry is File && pattern.hasMatch(entry.uri.pathSegments.last)) {
        return entry;
      }
    }
  }
  return null;
}

/// No secure entry, vault file or staged export. Other cache files the
/// engine may create in a fresh process are recorded, not failed.
bool _ownedNothing(LocalDataInventory inventory) =>
    inventory.secureKeys.isEmpty &&
    !inventory.files.any(
      (f) => f.endsWith('.vault') || f.contains('symply-budget-'),
    );

BudgetController _budget(WidgetTester tester) => tester
    .widget<BudgetHome>(find.byType(BudgetHome, skipOffstage: false))
    .controller;

String _textIn(Finder finder) => [
  for (final element
      in find.descendant(of: finder, matching: find.byType(Text)).evaluate())
    (element.widget as Text).data ?? '',
].join(' ');

Future<void> _tapKey(WidgetTester tester, String key) =>
    _tap(tester, find.byKey(ValueKey(key), skipOffstage: false));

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
  await tester.ensureVisible(finder.first);
  await _settle(tester, const Duration(milliseconds: 300));
  _require('tappable', finder.hitTestable().evaluate().length == 1);
  await tester.tap(finder.hitTestable());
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
  final deadline = DateTime.now().add(const Duration(minutes: 4));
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

Future<String> _sha256Bytes(List<int> bytes) async =>
    (await Sha256().hash(bytes)).bytes
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();

void _reach(String stage) {
  _stage = stage;
  unawaited(_report('RUNNING'));
}

Future<void> _reportTail = Future<void>.value();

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
