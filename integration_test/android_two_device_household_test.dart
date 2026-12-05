// AC-HH-01 / AC-SYNC-01 (SB-HH-2/3, SB-SYNC-1/3): Android Budget-A/B journey.
//
// One phase of a two-device journey, run on one emulator per invocation by
// scripts/e2e/two_device_household.py. Every phase starts the production
// app.main in a fresh process and drives the normal UI: sign-in, budget
// setup, budget forms, the Households hub, invite, join, the owner's join
// requests panel and sign-out. Nothing writes the ledger or relay directly;
// the test only reads the vault (budget controller, outbox and inbox state) to
// record digests.
//
// flutter test integration_test/android_two_device_household_test.dart \
//   -d <emulator> --no-uninstall \
//   --dart-define=SYMPLY_AUTH_API_BASE_URL=http://127.0.0.1:18080/v1 \
//   --dart-define=SYMPLY_E2E_RUN_ID=<run> --dart-define=SYMPLY_E2E_PHASE=<p> \
//   --dart-define=SYMPLY_E2E_ROLE=owner|invitee \
//   --dart-define=SYMPLY_E2E_DEVICE=<avd> \
//   --dart-define=SYMPLY_E2E_INPUT=<base64url JSON from the host>
//
// The result is written to files/symply-e2e/<run>-<phase>.json inside the app
// sandbox (RUNNING while in flight, then PASS or FAIL) for the host to pull.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:symply_budget_flutter/auth/auth_transport.dart' show AuthUser;
import 'package:symply_budget_flutter/auth/registration.dart';
import 'package:symply_budget_flutter/auth/session_store.dart';
import 'package:symply_budget_flutter/backup/recovery_phrase.dart';
import 'package:symply_budget_flutter/auth/spring_auth_api.dart';
import 'package:symply_budget_flutter/budget_ui/budget_home.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/domain/budget_controller.dart';
import 'package:symply_budget_flutter/households/household_service.dart';
import 'package:symply_budget_flutter/households/households_page.dart';
import 'package:symply_budget_flutter/main.dart' as app;
import 'package:symply_budget_flutter/sync/crypto.dart' show exportHdkRaw;
import 'package:symply_budget_flutter/sync/durable_inbox.dart';
import 'package:symply_budget_flutter/sync/durable_outbox.dart';

const _runId = String.fromEnvironment('SYMPLY_E2E_RUN_ID');
const _phase = String.fromEnvironment('SYMPLY_E2E_PHASE');
const _role = String.fromEnvironment('SYMPLY_E2E_ROLE');
const _device = String.fromEnvironment('SYMPLY_E2E_DEVICE');
const _endpoint = String.fromEnvironment('SYMPLY_AUTH_API_BASE_URL');
const _inputEncoded = String.fromEnvironment('SYMPLY_E2E_INPUT');

final _validId = RegExp(r'^[a-z0-9-]{6,24}$').hasMatch(_runId);
final _owner = _role == 'owner';
final _email = 'two-device-$_role-$_runId@example.test';
final _password = 'Gate-Only88!$_runId-7nLpQ'; // Synthetic only.
final _displayName = _owner ? 'Budget-A owner $_runId' : 'Budget-B $_runId';

// AC-ZK-01: scripts/e2e/zk_scan.py passes synthetic canary values under the
// input key "canary" (every phase); without it the AC-HH-01/AC-SYNC-01 values
// below are used unchanged.
Map<String, dynamic> get _canary =>
    (_input['canary'] as Map<String, dynamic>?) ?? const {};
bool get _zk => _canary.isNotEmpty;
String _c(String key, String fallback) => (_canary[key] as String?) ?? fallback;
String get _accountName => _c('accountName', 'Shared cash');
String get _categoryName => _c('categoryName', 'Groceries');
String get _preInvitePayee => _c('payee', 'Pre-invite market');
String get _openingAmount => _c('openingAmount', '500.00');
String get _expenseAmount => _c('expenseAmount', '12.34');
int get _openingMinor => Money.parse(_openingAmount, 'CAD').minor;
int get _expenseMinor => Money.parse(_expenseAmount, 'CAD').minor;
String get _ownerBudgetName => _c('budgetName', 'Household budget $_runId');
String get _inviteeBudgetName =>
    _c('inviteeBudgetName', 'Invitee personal $_runId');
String get _offlinePayee => _owner
    ? _c('offlinePayeeOwner', 'Owner offline cafe')
    : _c('offlinePayeeInvitee', 'Invitee bakery');
String get _offlineAmount => _owner ? '7.25' : '4.50';
String get _editPayee => _owner
    ? _c('editPayeeOwner', 'Edited on Budget-A')
    : _c('editPayeeInvitee', 'Edited on Budget-B');

String _stage = 'configuration';
final _checks = <String, bool>{};
final _out = <String, Object?>{};
final _notes = <String, Object?>{};
bool _reportEnabled = false;
late final Map<String, dynamic> _input;
HouseholdService? _service;
final _http = http.Client();

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Android two-device household $_phase ($_role)', (tester) async {
    try {
      _require('configuration', Platform.isAndroid && _validId);
      _require('role', _role == 'owner' || _role == 'invitee');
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
        case 'owner-setup':
          await _ownerSetup(tester);
        case 'invitee-join':
          await _inviteeJoin(tester);
        case 'owner-approve':
          await _ownerApprove(tester);
        case 'invitee-complete':
          await _inviteeComplete(tester);
        case 'owner-offline-edit' || 'invitee-offline-edit':
          await _offlineEdit(tester);
        case 'owner-offline-restart' || 'invitee-offline-restart':
          await _offlineRestart(tester);
        case 'owner-sync-1' || 'invitee-sync-1':
          await _syncOne(tester);
        case 'owner-sync-2' || 'invitee-sync-2':
          await _syncTwo(tester);
        case 'owner-signout' || 'invitee-signout':
          await _signOut(tester);
        default:
          _require('knownPhase', false);
      }
      _require('allChecks', _checks.values.every((value) => value));
      _stage = 'assertions-complete';
      // Written before the runner exits; a later framework failure still
      // fails the host-side flutter exit code.
      await _report('PASS');
    } catch (error) {
      _notes['error'] = error is _GateFailure
          ? error.check
          : error.runtimeType.toString();
      if (error is! _GateFailure) _notes['errorText'] = _clip('$error');
      await _report('FAIL');
      fail('Two-device phase $_phase failed at $_stage: ${_notes['error']}');
    }
  }, timeout: const Timeout(Duration(minutes: 20)));
}

// ----------------------------------------------------------------- phases --

Future<void> _ownerSetup(WidgetTester tester) async {
  await _registerAndSignIn(tester);
  await _createBudget(tester, _ownerBudgetName);
  _reach('pre-invite-history');
  await _tapLabel(tester, 'Add account');
  await _enterKey(tester, 'name', _accountName);
  await _enterKey(tester, 'amount', _openingAmount);
  await _save(tester);
  await _tapLabel(tester, 'Add category');
  await _enterKey(tester, 'name', _categoryName);
  await _save(tester);
  await _tab(tester, 'Spending');
  await _tapLabel(tester, 'Add transaction');
  await _enterKey(tester, 'amount', _expenseAmount);
  await _enterKey(tester, 'payee', _preInvitePayee);
  if (_canary['note'] case final String note) {
    await _enterKey(tester, 'note', note);
  }
  await _save(tester);
  if (_zk) await _addWish(tester);
  final view = _budget(tester).view;
  _require(
    'preInviteHistory',
    view.accounts.length == 1 &&
        view.categories.length == 1 &&
        view.transactions.length == 1 &&
        view.of(EntityKind.wish).length == (_zk ? 1 : 0),
  );
  if (_canary['note'] case final String note) {
    _require('noteStored', view.transactions.single.fields['note'] == note);
  }
  _out['contestedId'] = view.transactions.single.id;
  _out['contestedPayee'] = _preInvitePayee;

  _reach('share-budget');
  await _openHouseholds(tester);
  await _tapKey(tester, 'households-share');
  await _tapIn(tester, find.byType(AlertDialog), 'Share budget');
  await _waitFor(tester, find.text('Your budget is now a household budget'));
  await _waitUntil(tester, () => _onHome());
  final local = await _service!.localState();
  _require(
    'householdOwnerBound',
    local.activeHouseholdId != null &&
        local.households[local.activeHouseholdId] == HouseholdRole.owner,
  );
  _out['householdId'] = local.activeHouseholdId;
  _require(
    'historyKeptAfterShare',
    _budget(tester).view.transactions.length == 1,
  );

  _reach('history-uploaded');
  await _drained(tester, local.activeHouseholdId!);
  if (_zk) {
    await _backUpWithPhrase(tester);
    await _recordKeyMaterial(local.activeHouseholdId!);
  }

  _reach('create-invite');
  await _openHouseholds(tester);
  await _tapKey(tester, 'households-invite');
  await _tapKey(tester, 'invite-create');
  await _waitFor(tester, find.byKey(const Key('invite-code')));
  final code = tester
      .widget<SelectableText>(find.byKey(const Key('invite-code')))
      .data!;
  _require(
    'inviteCodeShown',
    RegExp(r'^[A-Z0-9]{4}-[A-Z0-9]{4}$').hasMatch(code),
  );
  _out['inviteCode'] = code;
  await _recordLedger(tester);
}

Future<void> _inviteeJoin(WidgetTester tester) async {
  await _registerAndSignIn(tester);
  await _createBudget(tester, _inviteeBudgetName);
  _out['displayName'] = _displayName;
  _reach('join-with-code');
  await _openHouseholds(tester);
  await _tapKey(tester, 'households-join');
  await _enter(
    tester,
    find.byKey(const Key('join-code')),
    _input['inviteCode'] as String,
  );
  await _tapKey(tester, 'join-submit');
  await _waitFor(tester, find.byKey(const Key('join-confirm')));
  await _tapIn(tester, find.byKey(const Key('join-confirm')), 'Join');
  _reach('waiting-panel');
  await _waitFor(tester, find.byKey(const Key('households-waiting')));
  _require(
    'waitingCopyShown',
    find.text('Waiting for approval').evaluate().length == 1,
  );
  final local = await _service!.localState();
  _require(
    'pendingJoinRecorded',
    local.pendingJoin?.householdId == _input['householdId'] &&
        local.activeHouseholdId == null,
  );
  _require(
    'noHouseholdDataBeforeApproval',
    _budget(tester).view.transactions.isEmpty,
  );
}

Future<void> _ownerApprove(WidgetTester tester) async {
  await _coldStart(tester);
  _reach('join-requests-panel');
  await _openHouseholds(tester);
  final name = _input['inviteeName'] as String;
  await _waitFor(tester, find.text(name));
  final cards = find.byWidgetPredicate(
    (widget) =>
        widget.key is ValueKey<String> &&
        (widget.key! as ValueKey<String>).value.startsWith('join-request-'),
  );
  _require('oneJoinRequest', cards.evaluate().length == 1);
  _reach('approve');
  await _tapIn(tester, cards, 'Approve');
  await _waitFor(tester, find.text('$name can now join'));
  await _waitFor(tester, find.text('No one is waiting to join.'));
  _checks['approved'] = true;
}

Future<void> _inviteeComplete(WidgetTester tester) async {
  await _coldStart(tester, capture: false);
  _reach('check-again');
  await _openHouseholds(tester, mayComplete: true);
  // Opening the hub quietly checks a pending join; tap "Check again" when the
  // panel is still offered, otherwise the quiet check already completed it.
  final deadline = DateTime.now().add(const Duration(minutes: 2));
  var tapped = false;
  while (!_onHome() && DateTime.now().isBefore(deadline)) {
    final again = find.widgetWithText(FilledButton, 'Check again');
    if (!tapped && again.hitTestable().evaluate().length == 1) {
      final button = tester.widget<FilledButton>(again);
      if (button.onPressed != null) {
        await tester.tap(again);
        tapped = true;
      }
    }
    await tester.pump(const Duration(milliseconds: 250));
  }
  _notes['joinCompletedBy'] = tapped ? 'check-again' : 'quiet-check-on-open';
  _require(
    'joinedSnack',
    find.text('You joined the household').evaluate().isNotEmpty || _onHome(),
  );
  final householdId = _input['householdId'] as String;
  final local = await _service!.localState();
  _require(
    'householdAdultBound',
    local.activeHouseholdId == householdId &&
        local.households[householdId] == HouseholdRole.adult &&
        local.pendingJoin == null &&
        local.hasPersonalBudget,
  );

  _reach('full-history');
  final ownerOps = List<String>.from(_input['ownerOpIds'] as List);
  await _waitForOps(tester, ownerOps);
  await _drained(tester, householdId);
  final ledger = await _recordLedger(tester);
  _require('fullHistoryLedgerEqual', ledger == _input['ownerLedgerSha256']);
  _require(
    'fullHistoryProjectionEqual',
    _out['projectionSha256'] == _input['ownerProjectionSha256'],
  );
  await _tab(tester, 'Spending');
  _require(
    'preInviteVisible',
    find.textContaining(_preInvitePayee).evaluate().isNotEmpty,
  );
  await _tab(tester, 'Dashboard');
  _require(
    'spentTotalShown',
    _text(tester, 'total-Spent') ==
        Money(_expenseMinor, currency: 'CAD').toString(),
  );
}

Future<void> _offlineEdit(WidgetTester tester) async {
  await _requireUnreachable();
  await _coldStart(tester);
  final before = _ids(_budget(tester));
  _reach('offline-add-expense');
  await _tab(tester, 'Spending');
  await _tapLabel(tester, 'Add transaction');
  await _enterKey(tester, 'amount', _offlineAmount);
  await _enterKey(tester, 'payee', _offlinePayee);
  await _save(tester);
  _reach('offline-edit-shared-expense');
  final edit = find.byWidgetPredicate(
    (widget) =>
        widget is IconButton &&
        (widget.tooltip ?? '').startsWith('Edit ${_input['contestedPayee']} '),
  );
  await _tap(tester, edit);
  await _enterKey(tester, 'payee', _editPayee);
  if (!_owner) await _enterKey(tester, 'amount', '15.00');
  await _save(tester);
  final budget = _budget(tester);
  final added = _ids(budget).difference(before);
  _require('twoOwnOfflineOps', added.length == 2);
  _require(
    'opsAuthoredHere',
    budget.operations
        .where((op) => added.contains(op.opId))
        .every((op) => op.deviceId == budget.deviceId),
  );
  final contested = budget.view.transactions.firstWhere(
    (t) => t.id == _input['contestedId'],
  );
  _require('localEditVisible', contested.fields['payee'] == _editPayee);
  _out['newOpIds'] = added.toList()..sort();
  // Give the scheduler its edit trigger; it must fail without losing data.
  await _settle(tester, const Duration(seconds: 3));
  final householdId = (await _service!.localState()).activeHouseholdId!;
  final acked = await _acknowledged(householdId);
  _require('notSentWhileOffline', acked.intersection(added).isEmpty);
  await _recordLedger(tester);
}

Future<void> _offlineRestart(WidgetTester tester) async {
  await _requireUnreachable();
  await _coldStart(tester);
  _reach('offline-persistence');
  final budget = _budget(tester);
  final expected = Set<String>.from(_input['expectOpIds'] as List);
  _require('offlineOpsPersisted', _ids(budget).containsAll(expected));
  final ledger = await _recordLedger(tester);
  _require(
    'ledgerUnchangedAcrossRestart',
    ledger == _input['expectLedgerSha256'],
  );
  await _tab(tester, 'Spending');
  _require(
    'offlineExpenseVisible',
    find.textContaining(_offlinePayee).evaluate().isNotEmpty,
  );
}

Future<void> _syncOne(WidgetTester tester) async {
  await _coldStart(tester);
  final householdId = await _householdId();
  _reach('sync-round-startup');
  await _drained(tester, householdId);
  final own = List<String>.from(_input['ownNewOpIds'] as List);
  _require(
    'ownOfflineOpsAcknowledged',
    (await _acknowledged(householdId)).containsAll(own),
  );
  if (_input['peerNewOpIds'] case final List<dynamic> peer) {
    await _waitForOps(tester, List<String>.from(peer));
  }
  _reach('sync-round-resume');
  await _resume(tester);
  await _drained(tester, householdId);
  await _recordLedger(tester);
}

Future<void> _syncTwo(WidgetTester tester) async {
  await _coldStart(tester);
  final householdId = await _householdId();
  _reach('sync-round-startup');
  final all = List<String>.from(_input['allOpIds'] as List);
  await _waitForOps(tester, all);
  await _drained(tester, householdId);
  _reach('sync-round-resume');
  await _resume(tester);
  await _drained(tester, householdId);
  final budget = _budget(tester);
  _require('exactOpInventory', _ids(budget).containsAll(all));
  _require('noInvalidRecords', budget.view.invalid.isEmpty);
  final ledger = await _recordLedger(tester);
  final contested = budget.view.transactions.firstWhere(
    (t) => t.id == _input['contestedId'],
  );
  // Each edit op carries every transaction field, so the later HLC wins all.
  final edits =
      budget.operations
          .where(
            (op) =>
                op.entityId == _input['contestedId'] &&
                op.action == OpAction.upsert,
          )
          .toList()
        ..sort((a, b) {
          final hlc = a.hlc.compareTo(b.hlc);
          return hlc != 0 ? hlc : a.opId.compareTo(b.opId);
        });
  _require('threeContestedWrites', edits.length == 3);
  _require(
    'lastWriterWins',
    contested.fields['payee'] == edits.last.fields!['payee'] &&
        canonicalJson(contested.fields['amount']) ==
            canonicalJson(edits.last.fields!['amount']),
  );
  _out['contestedWinner'] = contested.fields['payee'];
  final winnerAmount = Money.fromJson(contested.fields['amount']).minor;
  final spent = winnerAmount + 725 + 450;
  final totals = _out['totals'] as Map<String, Object?>;
  _require('exactSpent', totals['spentMinor'] == spent);
  _require('exactBalance', totals['balanceMinor'] == _openingMinor - spent);
  _require('threeTransactions', budget.view.transactions.length == 3);
  await _tab(tester, 'Dashboard');
  _require(
    'dashboardSpent',
    _text(tester, 'total-Spent') == Money(spent, currency: 'CAD').toString(),
  );
  if (_input['peerLedgerSha256'] case final String peer) {
    _require('convergedLedger', ledger == peer);
    _require(
      'convergedProjection',
      _out['projectionSha256'] == _input['peerProjectionSha256'],
    );
  }
  if (_zk) await _recordKeyMaterial(householdId);
}

Future<void> _signOut(WidgetTester tester) async {
  await _coldStart(tester);
  final householdId = await _householdId();
  await _drained(tester, householdId);
  final ledger = await _recordLedger(tester);
  _require('finalLedgerStable', ledger == _input['expectLedgerSha256']);
  _reach('sign-out');
  final api = SpringAuthApi(baseUri: Uri.parse(_endpoint), client: _http);
  final store = SecureSessionStore(apiBaseUri: api.baseUri);
  // Restoring the session online renews it when needed; then sign out.
  final stored = await store.read();
  _require('storedSession', stored != null);
  final token = stored!.session.accessToken;
  final before = await _me(token);
  _notes['meBeforeSignOut'] = before;
  _require('tokenLiveBeforeSignOut', before == 200);
  await _tap(tester, find.byTooltip('Sign out').first);
  await _waitFor(tester, find.widgetWithText(FilledButton, 'Sign in'));
  _require('sessionCleared', await store.read() == null);
  for (var attempt = 0; attempt < 40; attempt++) {
    if (await _me(token) == 401) {
      _checks['serverRevoked'] = true;
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 250));
  }
  _require('serverRevoked', false);
}

// ------------------------------------------------------------ app driving --

Future<void> _registerAndSignIn(WidgetTester tester) async {
  _reach('register');
  final api = SpringAuthApi(baseUri: Uri.parse(_endpoint), client: _http);
  final store = SecureSessionStore(apiBaseUri: api.baseUri);
  _require('freshDevice', await store.read() == null);
  // The shared isolated stand throttles registration per address (429) when
  // other host-side gates register at the same time; back off and retry.
  AuthUser? user;
  for (var attempt = 1; user == null; attempt++) {
    try {
      user = await api.register(
        email: _email,
        password: _password,
        displayName: _displayName,
      );
    } on RegistrationFailure catch (failure) {
      if (failure.kind != RegistrationFailureKind.throttled || attempt >= 12) {
        rethrow;
      }
      _notes['registerThrottled'] = attempt;
      await Future<void>.delayed(const Duration(seconds: 10));
    }
  }
  _out['userId'] = user.id;
  _checks['registered'] = true;
  _reach('sign-in');
  await app.main();
  await _waitFor(tester, find.widgetWithText(FilledButton, 'Sign in'));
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
  _out['deviceId'] = _budget(tester).deviceId;
  _checks['budgetCreated'] = true;
}

/// AC-ZK-01: one wish with a canary title, notes and estimate, through the
/// normal Wishes tab and form.
Future<void> _addWish(WidgetTester tester) async {
  _reach('zk-add-wish');
  await _tab(tester, 'Wishes');
  await _tap(tester, find.widgetWithText(FloatingActionButton, 'New wish'));
  await _enterKey(tester, 'title', _canary['wishTitle'] as String);
  await _enterKey(tester, 'notes', _canary['wishNotes'] as String);
  await _enterKey(tester, 'estimate', _canary['wishEstimate'] as String);
  await _tap(tester, find.widgetWithText(FilledButton, 'Save'));
  await _waitUntil(
    tester,
    () =>
        find.byKey(const ValueKey('field-title')).evaluate().isEmpty &&
        !_budget(tester).saving,
  );
  await _tab(tester, 'Dashboard');
}

/// AC-ZK-01: a real local backup from the app bar, recording the recovery
/// phrase the sheet shows (synthetic account) so the scan can look for it.
Future<void> _backUpWithPhrase(WidgetTester tester) async {
  _reach('zk-backup');
  await _tap(tester, find.byTooltip('Backup & restore'));
  await _waitFor(tester, find.byKey(const ValueKey('backup-page')));
  await _waitUntil(
    tester,
    () => find.byType(CircularProgressIndicator).evaluate().isEmpty,
  );
  await _tapKey(tester, 'backup-now');
  await _waitFor(tester, find.text('Your recovery phrase'));
  final words = <String>[];
  for (var i = 1; i <= 12; i++) {
    final chip = tester.widget<Chip>(
      find.byKey(ValueKey('recovery-phrase-word-$i')),
    );
    final label = (chip.label as Text).data!;
    _require('phraseWord-$i', label.startsWith('$i. '));
    words.add(label.substring('$i. '.length));
  }
  final phrase = words.join(' ');
  _require('phraseValid', await RecoveryPhrase.isValid(phrase));
  await _tapKey(tester, 'recovery-phrase-confirm');
  await _tapKey(tester, 'recovery-phrase-done');
  await _waitFor(tester, find.textContaining('Backed up '));
  _out['recoveryPhrase'] = phrase; // Synthetic; searched for by the scan.
  await _back(tester);
}

/// AC-ZK-01: raw household data keys from this device's keyring (synthetic
/// household on the isolated stand) so the host can search for their bytes.
Future<void> _recordKeyMaterial(String householdId) async {
  final ring = await _outbox(householdId).keyring();
  _require('keyringPresent', ring.isNotEmpty);
  _out['householdKeys'] = {
    for (final entry in ring.entries)
      '${entry.key}': base64Encode(await exportHdkRaw(entry.value)),
  };
}

Future<void> _coldStart(WidgetTester tester, {bool capture = true}) async {
  _reach('cold-start');
  _notes['pid'] = pid;
  await app.main();
  await _waitFor(tester, find.byType(BudgetHome));
  _require(
    'restoredWithoutSignIn',
    find.widgetWithText(FilledButton, 'Sign in').evaluate().isEmpty,
  );
  _out['deviceId'] = _budget(tester).deviceId;
  if (!capture) return;
  // Capture the household service through the normal hub, then return.
  await _openHouseholds(tester);
  await _back(tester);
}

/// Opens the hub. With [mayComplete], a pending join may finish (and pop the
/// hub) before it settles: the service is captured from the first frame.
Future<void> _openHouseholds(
  WidgetTester tester, {
  bool mayComplete = false,
}) async {
  await _tap(tester, find.byTooltip('Open navigation menu'));
  await _tap(tester, find.text('Households'));
  await _waitUntil(tester, () {
    final page = find.byType(HouseholdsPage);
    if (page.evaluate().isNotEmpty) {
      _service = tester.widget<HouseholdsPage>(page).service;
    }
    if (mayComplete && _service != null && _onHome()) return true;
    return find.byKey(const Key('households-switcher')).evaluate().isNotEmpty;
  });
}

Future<void> _back(WidgetTester tester) async {
  if (_onHome()) return;
  await _tap(tester, find.byTooltip('Back'));
  await _waitUntil(tester, () => _onHome());
}

bool _onHome() =>
    find.byType(HouseholdsPage).evaluate().isEmpty &&
    find.byType(BudgetHome).evaluate().length == 1;

BudgetController _budget(WidgetTester tester) => tester
    .widget<BudgetHome>(find.byType(BudgetHome, skipOffstage: false))
    .controller;

Set<String> _ids(BudgetController budget) =>
    budget.operations.map((op) => op.opId).toSet();

Future<String> _householdId() async {
  final id = (await _service!.localState()).activeHouseholdId;
  _require('householdBound', id != null);
  return id!;
}

Future<void> _resume(WidgetTester tester) async {
  // Simulated lifecycle transition through the engine's lifecycle channel;
  // HouseholdRuntime schedules a sync round on resume. "inactive" keeps
  // frames enabled ("paused" stops them and stalls the test's pumps).
  for (final state in [
    'AppLifecycleState.inactive',
    'AppLifecycleState.resumed',
  ]) {
    await tester.binding.defaultBinaryMessenger
        .handlePlatformMessage(
          'flutter/lifecycle',
          const StringCodec().encodeMessage(state),
          (_) {},
        )
        .timeout(const Duration(seconds: 5));
  }
  _require(
    'lifecycleResumed',
    tester.binding.lifecycleState == AppLifecycleState.resumed,
  );
  await _settle(tester, const Duration(milliseconds: 300));
  _notes['resumeTriggers'] = ((_notes['resumeTriggers'] as int?) ?? 0) + 1;
}

/// Every own operation acknowledged by the relay, nothing pending in either
/// direction and nothing quarantined.
Future<void> _drained(WidgetTester tester, String householdId) async {
  final deadline = DateTime.now().add(const Duration(minutes: 3));
  var nudged = DateTime.now();
  while (DateTime.now().isBefore(deadline)) {
    final budget = _budget(tester);
    if (!budget.locked && !budget.saving) {
      final own = budget.operations
          .where((op) => op.deviceId == budget.deviceId)
          .map((op) => op.opId)
          .toSet();
      final outbox = _outbox(householdId);
      final inbox = _inbox(householdId);
      final pending = await outbox.pending();
      final acked = await _acknowledged(householdId);
      final deferred = await inbox.pending();
      final quarantined = await inbox.quarantined();
      _out['outboxPending'] = pending.length;
      _out['inboxDeferred'] = deferred.length;
      _out['inboxQuarantined'] = quarantined.length;
      _out['ownOps'] = own.length;
      if (pending.isEmpty &&
          deferred.isEmpty &&
          quarantined.isEmpty &&
          acked.containsAll(own)) {
        _checks['drained-$_stage'] = true;
        return;
      }
      _require('noQuarantine', quarantined.isEmpty);
    }
    if (DateTime.now().difference(nudged) > const Duration(seconds: 20)) {
      nudged = DateTime.now();
      await _resume(tester);
    }
    await _settle(tester, const Duration(milliseconds: 500));
  }
  _require('drained-$_stage', false);
}

Future<void> _waitForOps(WidgetTester tester, List<String> opIds) async {
  final deadline = DateTime.now().add(const Duration(minutes: 3));
  var nudged = DateTime.now();
  while (DateTime.now().isBefore(deadline)) {
    final budget = _budget(tester);
    if (!budget.locked && _ids(budget).containsAll(opIds)) {
      _checks['received-$_stage'] = true;
      return;
    }
    if (DateTime.now().difference(nudged) > const Duration(seconds: 20)) {
      nudged = DateTime.now();
      await _resume(tester);
    }
    await _settle(tester, const Duration(milliseconds: 500));
  }
  _require('received-$_stage', false);
}

DurableOutbox _outbox(String householdId) => DurableOutbox(
  vault: _service!.vault,
  householdId: householdId,
  deviceId: _service!.deviceId,
  memberId: _service!.memberId,
);

DurableInbox _inbox(String householdId) => DurableInbox(
  vault: _service!.vault,
  householdId: householdId,
  deviceId: _service!.deviceId,
  memberId: _service!.memberId,
);

Future<Set<String>> _acknowledged(String householdId) async {
  final outbox = _outbox(householdId);
  final pending = (await outbox.pending()).map((s) => s.opId).toSet();
  return (await outbox.queuedOrAcknowledgedIds()).difference(pending);
}

/// Records canonical digests of the full op history and the projection.
Future<String> _recordLedger(WidgetTester tester) async {
  final budget = _budget(tester);
  final state = BudgetState.fold(budget.operations);
  final projection = canonicalJson([
    for (final entity in state.view.entities) entity.toJson(),
  ]);
  final ledger = await _sha256(state.fingerprint);
  final view = state.view;
  final month = budget.currentMonth;
  final summary = monthSummary(view, month);
  final account = view.accounts.singleOrNull;
  _out['ledgerSha256'] = ledger;
  _out['projectionSha256'] = await _sha256(projection);
  _out['projectionJson'] = projection;
  _out['opCount'] = budget.operations.length;
  _out['opIds'] = _ids(budget).toList()..sort();
  _out['totals'] = {
    'month': month,
    'spentMinor': summary.totals.spent.minor,
    'spent': summary.totals.spent.toString(),
    'balanceMinor': account == null
        ? null
        : accountBalance(view, account.id).minor,
    'transactions': view.transactions.length,
  };
  return ledger;
}

/// The backend must be unreachable from the app process (no adb reverse,
/// airplane mode); a transport failure or 5xx is required.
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

String? _text(WidgetTester tester, String key) =>
    tester.widget<Text>(find.byKey(ValueKey(key))).data;

Future<void> _tab(WidgetTester tester, String name) => _tap(
  tester,
  find.descendant(of: find.byType(NavigationBar), matching: find.text(name)),
);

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

Future<void> _tapIn(WidgetTester tester, Finder scope, String text) async {
  final target = find.descendant(of: scope, matching: find.text(text));
  await _waitFor(tester, target);
  await _tap(tester, target);
}

Future<void> _save(WidgetTester tester) async {
  await _tap(tester, find.widgetWithText(FilledButton, 'Save'));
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

Future<String> _sha256(String value) async =>
    (await Sha256().hash(utf8.encode(value))).bytes
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();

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
      'role': _role,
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
