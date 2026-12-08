// AC-BACKUP-01 (SB-BACKUP-1/2): Android encrypted backup + restore journey on
// one emulator, run phase by phase by scripts/e2e/backup_restore_journey.py.
//
// Phases (each a fresh app process started with the production app.main):
//   backup   online: register (API fixture), sign in and create the budget in
//            the normal UI; add accounts, a category, transactions (incl. an
//            edit and a delete), a monthly budget and a wish with a note; open
//            Backup & Restore (composed exactly as the integrator will:
//            backup_composition.dart over the app's own VaultAccessController
//            and HouseholdRuntime), tap "Back up now", read the 12 words from
//            the recovery-phrase sheet, confirm, Done.
//   (host)   pull the backup file, derive damaged variants, `pm clear`, push
//            the files back into the app's backup folder.
//   restore  online: sign in again (new device identity), create a fresh
//            budget, then in the Backup & Restore UI: truncated file, damaged
//            header, unsupported version and a wrong (valid) phrase each fail
//            with their typed message and leave local data byte-identical;
//            the intact file with the right phrase restores after the
//            confirmation dialog, and the canonical ledger digest equals the
//            one sealed in phase backup.
//   restart  offline cold start: the restored ledger is durable.
//
// The result is written to files/symply-e2e/<run>-<phase>.json in the app
// sandbox (RUNNING while in flight, then PASS or FAIL) for the host to pull.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'support/email_sign_in.dart';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:symply_budget_flutter/auth/session_store.dart';
import 'package:symply_budget_flutter/auth/spring_auth_api.dart';
import 'package:symply_budget_flutter/backup/backup.dart';
import 'package:symply_budget_flutter/backup/backup_composition.dart';
import 'package:symply_budget_flutter/backup/backup_destinations.dart';
import 'package:symply_budget_flutter/backup/backup_page.dart';
import 'package:symply_budget_flutter/backup/backup_service.dart';
import 'package:symply_budget_flutter/budget_ui/budget_home.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/domain/budget_controller.dart';
import 'package:symply_budget_flutter/main.dart' as app;
import 'package:symply_budget_flutter/vault/encrypted_vault.dart';
import 'package:symply_budget_flutter/vault/local_account.dart';
import 'package:symply_budget_flutter/wishes/wish_actions.dart';

const _runId = String.fromEnvironment('SYMPLY_E2E_RUN_ID');
const _phase = String.fromEnvironment('SYMPLY_E2E_PHASE');
const _device = String.fromEnvironment('SYMPLY_E2E_DEVICE');
const _endpoint = String.fromEnvironment('SYMPLY_AUTH_API_BASE_URL');
const _inputEncoded = String.fromEnvironment('SYMPLY_E2E_INPUT');

final _validId = RegExp(r'^[a-z0-9-]{6,24}$').hasMatch(_runId);
final _email = 'backup-journey-$_runId@example.test';
final _password = 'Gate-Only88!$_runId-4kRvW'; // Synthetic only.

const intactFile = 'symply-budget-backup.json';
const variants = {
  'truncated': 'truncated-symply-budget-backup.json',
  'corruptHeader': 'damaged-header-symply-budget-backup.json',
  'unsupportedVersion': 'future-version-symply-budget-backup.json',
};

String _stage = 'configuration';
final _checks = <String, bool>{};
final _out = <String, Object?>{};
final _notes = <String, Object?>{};
bool _reportEnabled = false;
late final Map<String, dynamic> _input;
final _http = http.Client();

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Android backup restore journey $_phase', (tester) async {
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
        case 'backup':
          await _backup(tester);
        case 'restore':
          await _restore(tester);
        case 'restart':
          await _restart(tester);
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
      fail('Backup phase $_phase failed at $_stage: ${_notes['error']}');
    }
  }, timeout: const Timeout(Duration(minutes: 25)));
}

// ----------------------------------------------------------------- phases --

Future<void> _backup(WidgetTester tester) async {
  _reach('register');
  final api = SpringAuthApi(baseUri: Uri.parse(_endpoint), client: _http);
  final store = SecureSessionStore(apiBaseUri: api.baseUri);
  _require('freshDevice', await store.read() == null);
  _require('noActiveVault', await ActiveVaultAccountStore().read() == null);
  final user = await api.register(
    email: _email,
    password: _password,
    displayName: 'Backup journey $_runId',
  );
  _out['userId'] = user.id;
  _checks['registered'] = true;
  await _signInAndCreate(tester, 'Backup journey $_runId');

  _reach('budget-data');
  final budget = _budget(tester);
  await budget.addAccount('Chequing', const Money(150000));
  await budget.addAccount('Savings', const Money(0), type: 'savings');
  final group = budget.newId();
  await budget.edit(
    entity: EntityKind.categoryGroup,
    id: group,
    fields: {'name': 'Living', 'order': 0},
  );
  final category = budget.newId();
  await budget.edit(
    entity: EntityKind.category,
    id: category,
    fields: {
      'groupId': group,
      'name': 'Groceries',
      'order': 0,
      'archived': false,
    },
  );
  await budget.edit(
    entity: EntityKind.monthBudget,
    id: monthBudgetId(category, budget.currentMonth),
    fields: {'amount': const Money(40000).toJson()},
  );
  final accounts = budget.view.accounts;
  final cheq = accounts.firstWhere((a) => a.name == 'Chequing').id;
  final save = accounts.firstWhere((a) => a.name == 'Savings').id;
  final day = '${budget.currentMonth}-02';
  await budget.addTransaction(
    kind: 'expense',
    amount: const Money(2500),
    accountId: cheq,
    date: day,
    categoryId: category,
    payee: 'Backup grocer',
  );
  final expense = budget.view.transactions.single.id;
  await budget.edit(
    entity: EntityKind.transaction,
    id: expense,
    fields: {'amount': const Money(4000).toJson()},
  );
  await budget.addTransaction(
    kind: 'income',
    amount: const Money(20000),
    accountId: cheq,
    date: day,
    categoryId: category,
    payee: 'Backup payroll',
  );
  final income = budget.view.transactions
      .firstWhere((t) => t.kind == 'income')
      .id;
  await budget.edit(entity: EntityKind.transaction, id: income, delete: true);
  await budget.addTransaction(
    kind: 'transfer',
    amount: const Money(10000),
    accountId: cheq,
    toAccountId: save,
    date: day,
  );
  final wish = await budget.addWish(
    title: 'Bike',
    estimate: const Money(90000),
  );
  await budget.addWishNote(wish, 'Wait for spring');
  await tester.pump();
  final view = budget.view;
  _require('accounts', view.accounts.length == 2);
  _require('transactions', view.transactions.length == 2);
  _require('wish', view.of(EntityKind.wish).length == 1);
  _out['counts'] = _counts(view);
  _out['balances'] = _balances(view);

  _reach('open-backup-page');
  await _openBackupPage(tester);
  _require('noBackupYet', find.text('No backup yet').evaluate().isNotEmpty);
  _reach('back-up-now');
  await _tapKey(tester, 'backup-now');
  await _waitFor(tester, find.text('Your recovery phrase'));
  final words = <String>[];
  for (var i = 1; i <= 12; i++) {
    // D4: words sit in the RN two-column grid; each cell is a Semantics
    // node labelled "Word <n>: <word>" (RecoveryPhraseSheet.tsx:276-281).
    final cell = tester.widget<Semantics>(
      find.byKey(ValueKey('recovery-phrase-word-$i')),
    );
    final label = cell.properties.label!;
    _require('wordLabel-$i', label.startsWith('Word $i: '));
    words.add(label.substring('Word $i: '.length));
  }
  final phrase = words.join(' ');
  _require('phraseValid', await RecoveryPhrase.isValid(phrase));
  _require(
    'doneNeedsConfirmation',
    tester
            .widget<FilledButton>(
              find.byKey(const ValueKey('recovery-phrase-done')),
            )
            .onPressed ==
        null,
  );
  await _tapKey(tester, 'recovery-phrase-confirm');
  await _tapKey(tester, 'recovery-phrase-done');
  await _waitFor(tester, find.text('Backed up 1 budget to this device.'));
  _require('backedUpStatus', find.text('Backed up').evaluate().isNotEmpty);

  _reach('verify-file');
  final folder = await DeviceBackupFolder.open();
  final entries = await folder.list();
  _require(
    'oneBackupFile',
    entries.length == 1 && entries.single.name == intactFile,
  );
  final file = await folder.read(entries.single);
  final header = jsonDecode(file) as Map<String, dynamic>;
  _require(
    'v3Bundle',
    header['format'] == backupFormat && header['version'] == 3,
  );
  for (final secret in ['Backup grocer', 'Chequing', 'Bike', phrase]) {
    _require('noPlaintext-${secret.split(' ').first}', !file.contains(secret));
  }
  _out['fileSha256'] = await _sha256(file);
  _out['fileBytes'] = utf8.encode(file).length;
  _out['folder'] = folder.directory.path;
  _out['phrase'] = phrase; // Synthetic account; needed by phase restore.
  final digests = await _digests();
  _require(
    'personalOnly',
    digests.keys.length == 1 && digests.containsKey('personal'),
  );
  _out['ledgerDigests'] = digests;
  _require(
    'controllerMatchesVault',
    ledgerDigest(BudgetState.fold(_budget(tester).operations)) ==
        digests['personal'],
  );
  _out['opIds'] = _ids(_budget(tester));
  _out['deviceId'] = _budget(tester).deviceId;
}

Future<void> _restore(WidgetTester tester) async {
  _reach('fresh-after-clear');
  final store = SecureSessionStore(apiBaseUri: Uri.parse(_endpoint));
  _require('sessionCleared', await store.read() == null);
  _require('vaultCleared', await ActiveVaultAccountStore().read() == null);
  final folder = await DeviceBackupFolder.open();
  final pushed = {for (final e in await folder.list()) e.name};
  _require(
    'filesPushedBack',
    pushed.containsAll([intactFile, ...variants.values]),
  );
  await _signInAndCreate(tester, 'New phone $_runId');
  final expected = Map<String, Object?>.from(_input['ledgerDigests'] as Map);
  final before = await _digests();
  _require('freshLedgerDiffers', before['personal'] != expected['personal']);
  _out['deviceId'] = _budget(tester).deviceId;
  _notes['deviceIdChanged'] = _out['deviceId'] != _input['deviceId'];

  await _openBackupPage(tester);
  for (final name in [intactFile, ...variants.values]) {
    _require(
      'listed-$name',
      find
          .byKey(ValueKey('backup-entry-$name'), skipOffstage: false)
          .evaluate()
          .isNotEmpty,
    );
  }
  final phrase = _input['phrase'] as String;
  final failures = <String, Object?>{};
  Future<void> attempt(
    String check,
    String file,
    String words,
    BackupFailureKind kind,
  ) async {
    _reach('failure-$check');
    final snapshotBefore = await _vaultFileSha();
    await _chooseFile(tester, file);
    await _enterPhrase(tester, words);
    await _tapKey(tester, 'restore-confirm');
    final message = backupFailureMessage(kind);
    await _waitFor(tester, find.text(message, skipOffstage: false));
    _require(
      'noConfirmDialog-$check',
      find.text('Restore this backup?').evaluate().isEmpty,
    );
    final after = await _digests();
    _require('untouched-$check', canonicalJson(after) == canonicalJson(before));
    _require(
      'vaultFileUnchanged-$check',
      await _vaultFileSha() == snapshotBefore,
    );
    _require('budgetStillOpen-$check', !_budget(tester).locked);
    failures[check] = {
      'file': file,
      'kind': kind.name,
      'message': message,
      'ledgerDigest': after['personal'],
      'vaultFileSha256': snapshotBefore,
    };
    await _tapKey(tester, 'restore-cancel');
  }

  await attempt(
    'truncated',
    variants['truncated']!,
    phrase,
    BackupFailureKind.truncated,
  );
  await attempt(
    'corruptHeader',
    variants['corruptHeader']!,
    phrase,
    BackupFailureKind.corruptHeader,
  );
  await attempt(
    'unsupportedVersion',
    variants['unsupportedVersion']!,
    phrase,
    BackupFailureKind.unsupportedVersion,
  );
  var wrong = await RecoveryPhrase.generate();
  while (wrong == phrase) {
    wrong = await RecoveryPhrase.generate();
  }
  await attempt(
    'wrongPhrase',
    intactFile,
    wrong,
    BackupFailureKind.wrongPhrase,
  );
  await attempt(
    'invalidPhrase',
    intactFile,
    '${phrase.split(' ').skip(1).join(' ')} zzzz',
    BackupFailureKind.invalidPhrase,
  );
  _out['failures'] = failures;

  _reach('restore-intact');
  final stale = _budget(tester);
  await _chooseFile(tester, intactFile);
  await _enterPhrase(tester, '  ${phrase.toUpperCase()}  ');
  await _tapKey(tester, 'restore-confirm');
  await _waitFor(tester, find.text('Restore this backup?'));
  _require(
    'planAdopt',
    find
        .text(
          'Backup journey $_runId: Replaces the empty budget on this device',
        )
        .evaluate()
        .isNotEmpty,
  );
  _require(
    'notYetChanged',
    canonicalJson(await _digests()) == canonicalJson(before),
  );
  await _tapKey(tester, 'restore-apply');
  await _waitFor(tester, find.byKey(const ValueKey('restore-result')));
  _require(
    'resultText',
    find
        .text('Backup journey $_runId restored onto this device.')
        .evaluate()
        .isNotEmpty,
  );
  await _waitUntil(
    tester,
    () => !identical(_budget(tester), stale) && !_budget(tester).locked,
  );
  _require('staleLocked', stale.locked);

  _reach('verify-restore');
  final after = await _digests();
  _require(
    'ledgerDigestIdentical',
    canonicalJson(after) == canonicalJson(expected),
  );
  final budget = _budget(tester);
  _require(
    'controllerDigestIdentical',
    ledgerDigest(BudgetState.fold(budget.operations)) == expected['personal'],
  );
  _require(
    'opIdsIdentical',
    canonicalJson(_ids(budget)) == canonicalJson(_input['opIds']),
  );
  _require(
    'countsIdentical',
    canonicalJson(_counts(budget.view)) == canonicalJson(_input['counts']),
  );
  _require(
    'balancesIdentical',
    canonicalJson(_balances(budget.view)) == canonicalJson(_input['balances']),
  );
  _require('deviceIdentityKept', budget.deviceId == _out['deviceId']);
  _out['ledgerDigests'] = after;
  _out['counts'] = _counts(budget.view);
  _out['balances'] = _balances(budget.view);

  _reach('ui-after-restore');
  Navigator.of(tester.element(find.byType(BackupPage))).pop();
  await _waitFor(tester, find.byType(BudgetHome));
  await _settle(tester, const Duration(seconds: 1));
  _require(
    'dashboardShowsRestoredAccounts',
    find.textContaining('Chequing', skipOffstage: false).evaluate().isNotEmpty,
  );
}

Future<void> _restart(WidgetTester tester) async {
  await _requireUnreachable();
  _reach('cold-start');
  _notes['pid'] = pid;
  await app.main();
  await _waitFor(tester, find.byType(BudgetHome));
  _require(
    'restoredWithoutSignIn',
    find.widgetWithText(FilledButton, 'Sign in').evaluate().isEmpty,
  );
  final digests = await _digests();
  _require(
    'digestDurable',
    canonicalJson(digests) == canonicalJson(_input['ledgerDigests']),
  );
  final budget = _budget(tester);
  _require(
    'controllerDigestDurable',
    ledgerDigest(BudgetState.fold(budget.operations)) ==
        (_input['ledgerDigests'] as Map)['personal'],
  );
  _require(
    'balancesDurable',
    canonicalJson(_balances(budget.view)) == canonicalJson(_input['balances']),
  );
  _out['ledgerDigests'] = digests;
}

// ---------------------------------------------------------------- helpers --

Future<void> _signInAndCreate(WidgetTester tester, String budgetName) async {
  _reach('sign-in');
  await app.main();
  await openEmailSignIn(tester);
  await _enterLabel(tester, 'Email', _email);
  await _enterLabel(tester, 'Password', _password);
  await _tap(tester, find.widgetWithText(FilledButton, 'Sign in'));
  await _waitFor(tester, find.text('Welcome to Symply Budget'));
  _checks['signedIn'] = true;
  _reach('create-budget');
  await _tap(tester, find.widgetWithText(FilledButton, 'Continue'));
  await _waitFor(tester, find.text('Create your budget'));
  await _enterLabel(tester, 'Budget name', budgetName);
  await _tap(tester, find.widgetWithText(FilledButton, 'Create budget'));
  await _waitFor(tester, find.byType(BudgetHome));
  _require('emptyBudget', _budget(tester).view.accounts.isEmpty);
}

Future<void> _openBackupPage(WidgetTester tester) async {
  final root = tester.widget<app.SymplyBudgetApp>(
    find.byType(app.SymplyBudgetApp),
  );
  _require('appComposition', root.localAccess != null);
  unawaited(
    openBackupPage(
      tester.element(find.byType(BudgetHome)),
      access: root.localAccess!,
      households: root.households,
    ),
  );
  await _waitFor(tester, find.text('Backup & Restore'));
  await _waitUntil(
    tester,
    () => find.byType(CircularProgressIndicator).evaluate().isEmpty,
  );
}

Future<void> _chooseFile(WidgetTester tester, String name) async {
  final key = ValueKey('backup-entry-$name');
  final built = find.byKey(key, skipOffstage: false);
  if (built.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      find.byKey(key),
      -200,
      scrollable: find.descendant(
        of: find.byKey(const ValueKey('backup-page')),
        matching: find.byType(Scrollable),
      ),
    );
  }
  await _tap(tester, built);
  await _waitFor(tester, find.byKey(const ValueKey('restore-phrase')));
}

Future<void> _enterPhrase(WidgetTester tester, String phrase) =>
    _enter(tester, find.byKey(const ValueKey('restore-phrase')), phrase);

Future<Map<String, String>> _digests() async {
  final account = await ActiveVaultAccountStore().read();
  _require('activeVaultAccount', account != null);
  final vault = await EncryptedVault.open(
    backend: account!.backend,
    userId: account.userId,
  );
  return BackupService(vault: vault).ledgerDigests();
}

/// SHA-256 of the encrypted vault file(s) on disk: proves "no write at all".
Future<String> _vaultFileSha() async {
  final dir = Directory(
    '${(await getApplicationSupportDirectory()).path}/encrypted-vaults',
  );
  final files =
      dir
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.vault'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  final parts = <String>[];
  for (final file in files) {
    parts.add(await _sha256(await file.readAsString()));
  }
  return _sha256(parts.join(','));
}

Map<String, Object?> _counts(BudgetView view) => {
  'accounts': view.accounts.length,
  'categories': view.categories.length,
  'transactions': view.transactions.length,
  'monthBudgets': view.monthBudgets.length,
  'wishes': view.of(EntityKind.wish).length,
  'wishEntries': view.of(EntityKind.wishEntry).length,
};

Map<String, Object?> _balances(BudgetView view) => {
  for (final account in view.accounts)
    account.name: accountBalance(view, account.id).toString(),
};

BudgetController _budget(WidgetTester tester) => tester
    .widget<BudgetHome>(find.byType(BudgetHome, skipOffstage: false))
    .controller;

List<String> _ids(BudgetController budget) =>
    budget.operations.map((op) => op.opId).toList()..sort();

Future<void> _requireUnreachable() async {
  _reach('backend-unreachable');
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
  _notes['backendProbe'] = observation;
  _require(
    'backendUnreachable',
    !observation.startsWith('http-') ||
        int.parse(observation.substring(5)) >= 500,
  );
}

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
  await tester.ensureVisible(finder);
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

Future<String> _sha256(String value) async =>
    (await Sha256().hash(utf8.encode(value))).bytes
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
