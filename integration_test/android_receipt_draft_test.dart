// AC-AI-02 (SB-AI-2): Android receipt-draft journey on one emulator, run
// phase by phase by scripts/e2e/receipt_draft_journey.py.
//
// Phases (each a fresh app process started with the production app.main):
//   setup    online: register (API fixture), sign in, create the budget in
//            the normal UI; add an account and a Groceries category through
//            the app's BudgetController write path.
//   receipt  offline: push ReceiptDraftPage over BudgetHome with the
//            deterministic FakeReceiptExtractor and FakeReceiptImagePicker
//            (test mode only; no provider and no camera plugin exist). Scan,
//            review and edit, CANCEL: the ledger digest and op ids equal the
//            pre-scan values. Repeat, edit, CONFIRM with a double tap: exactly
//            two expense ops (one per line, one batch) and no duplicates. A
//            gate denial reaches no extractor.
//   restart  offline cold start: the confirmed rows are durable and the
//            ledger digest equals the one recorded after confirm; a draft left
//            open at kill time (phase receipt ends mid-review of a third scan)
//            left nothing behind.
//
// The page is pushed over BudgetHome by the test; its production entry and a
// real extractor/picker are wired by the integrator.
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
import 'package:symply_budget_flutter/budget_ui/budget_home.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/domain/budget_controller.dart';
import 'package:symply_budget_flutter/main.dart' as app;
import 'package:symply_budget_flutter/ai/ai_entitlement.dart';
import 'package:symply_budget_flutter/ai/receipts/receipt_extractor.dart';
import 'package:symply_budget_flutter/ai/receipts/receipt_page.dart';
import 'package:symply_budget_flutter/ui_kit/format.dart';
import 'package:symply_budget_flutter/vault/local_account.dart';

const _runId = String.fromEnvironment('SYMPLY_E2E_RUN_ID');
const _phase = String.fromEnvironment('SYMPLY_E2E_PHASE');
const _device = String.fromEnvironment('SYMPLY_E2E_DEVICE');
const _endpoint = String.fromEnvironment('SYMPLY_AUTH_API_BASE_URL');
const _inputEncoded = String.fromEnvironment('SYMPLY_E2E_INPUT');

final _validId = RegExp(r'^[a-z0-9-]{6,24}$').hasMatch(_runId);
final _email = 'receipt-journey-$_runId@example.test';
final _password = 'Gate-Only88!$_runId-7sVqP'; // Synthetic only.

String _stage = 'configuration';
final _checks = <String, bool>{};
final _out = <String, Object?>{};
final _notes = <String, Object?>{};
bool _reportEnabled = false;
late final Map<String, dynamic> _input;
final _http = http.Client();

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Android receipt journey $_phase', (tester) async {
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
        case 'receipt':
          await _receipt(tester);
        case 'restart':
          await _restart(tester);
        default:
          _require('knownPhase', false);
      }
      _require('allChecks', _checks.values.every((value) => value));
      _stage = 'assertions-complete';
      await _report('PASS');
    } catch (error, stack) {
      _notes['error'] = error is _GateFailure
          ? error.check
          : error.runtimeType.toString();
      if (error is! _GateFailure) {
        _notes['errorText'] = _clip('$error');
        _notes['errorStack'] = _clip('$stack');
      }
      await _report('FAIL');
      fail('Receipt phase $_phase failed at $_stage: ${_notes['error']}');
    }
  }, timeout: const Timeout(Duration(minutes: 25)));
}

// ----------------------------------------------------------------- phases --

Future<void> _setup(WidgetTester tester) async {
  _reach('register');
  final api = SpringAuthApi(baseUri: Uri.parse(_endpoint), client: _http);
  final store = SecureSessionStore(apiBaseUri: api.baseUri);
  _require('freshDevice', await store.read() == null);
  _require('noActiveVault', await ActiveVaultAccountStore().read() == null);
  final user = await api.register(
    email: _email,
    password: _password,
    displayName: 'Receipt journey $_runId',
  );
  _out['userId'] = user.id;
  _checks['registered'] = true;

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
  await _enterLabel(tester, 'Budget name', 'Receipt journey $_runId');
  await _tap(tester, find.widgetWithText(FilledButton, 'Create budget'));
  await _waitFor(tester, find.byType(BudgetHome));

  _reach('budget-data');
  final budget = _budget(tester);
  _require('emptyBudget', budget.view.accounts.isEmpty);
  await budget.addAccount('Chequing', const Money(0));
  final group = budget.newId();
  await budget.edit(
    entity: EntityKind.categoryGroup,
    id: group,
    fields: {'name': 'Living', 'order': 0},
  );
  final groceries = budget.newId();
  await budget.edit(
    entity: EntityKind.category,
    id: groceries,
    fields: {
      'groupId': group,
      'name': 'Groceries',
      'order': 0,
      'archived': false,
    },
  );
  await budget.addTransaction(
    kind: 'expense',
    amount: const Money(8765),
    accountId: budget.view.accounts.single.id,
    date: '${budget.currentMonth}-01',
    categoryId: groceries,
    payee: 'Seed grocer',
  );
  _out['month'] = budget.currentMonth;
  _out['opCount'] = budget.operations.length;
}

List<BudgetOp> _expenseOps(BudgetController b) =>
    b.operations.where((o) => o.entity == EntityKind.transaction).toList();

Future<String> _digest(BudgetController b) async =>
    _sha256(BudgetState.fold(b.operations).fingerprint);

AiGateDecision _allow() => const AiGateDecision.allow();

Future<void> _pushPage(
  WidgetTester tester,
  BudgetController budget,
  FakeReceiptExtractor extractor, {
  AiGateDecision Function()? gate,
}) async {
  await _waitFor(tester, find.byType(BudgetHome));
  final context = tester.element(find.byType(BudgetHome).first);
  unawaited(
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ReceiptDraftPage(
          controller: budget,
          extractor: extractor,
          picker: FakeReceiptImagePicker(),
          gate: gate ?? _allow,
        ),
      ),
    ),
  );
  await _waitFor(tester, find.byKey(const ValueKey('receipt-scan-library')));
}

Future<void> _scanAndEdit(WidgetTester tester) async {
  await _tapKey(tester, 'receipt-scan-library');
  await _waitFor(tester, find.byKey(const ValueKey('receipt-item-1')));
  await _enter(tester, 'item-amount-0', '6.00');
  await _scrollTo(tester, 'receipt-confirm');
}

Future<void> _receipt(WidgetTester tester) async {
  await _requireUnreachable();
  _reach('cold-start');
  await app.main();
  await _waitFor(tester, find.byType(BudgetHome));
  final budget = _budget(tester);
  _currency = budget.view.currency;
  final baseOps = budget.operations.length;
  final baseIds = _ids(budget);
  final baseDigest = await _digest(budget);
  final baseTx = _expenseOps(budget).length;

  _reach('gate-denied');
  final denied = FakeReceiptExtractor();
  await _pushPage(
    tester,
    budget,
    denied,
    gate: () => const AiGateDecision.deny(AiDenial.unknown),
  );
  await _tapKey(tester, 'receipt-scan-library');
  await _waitFor(tester, find.byKey(const ValueKey('receipt-denied')));
  _require('deniedNoExtraction', denied.calls == 0);
  _require('deniedNoWrite', budget.operations.length == baseOps);
  await tester.pageBack();
  await _settle(tester, const Duration(milliseconds: 600));

  _reach('review-cancel');
  final first = FakeReceiptExtractor();
  await _pushPage(tester, budget, first);
  await _scanAndEdit(tester);
  _require('extractorCalledOnce', first.calls == 1);
  _require('draftNotPersisted', budget.operations.length == baseOps);
  _require(
    'editShownInTotal',
    _textOf(tester, 'receipt-total') == _money(600 + 399),
  );
  await _tapKey(tester, 'receipt-cancel');
  await _settle(tester, const Duration(milliseconds: 600));
  _require('cancelNoOps', budget.operations.length == baseOps);
  _require('cancelDigestUnchanged', await _digest(budget) == baseDigest);
  _require(
    'cancelOpIdsUnchanged',
    canonicalJson(_ids(budget)) == canonicalJson(baseIds),
  );
  _out['digestAfterCancel'] = await _digest(budget);

  _reach('review-back');
  await _pushPage(tester, budget, FakeReceiptExtractor());
  await _scanAndEdit(tester);
  await tester.pageBack();
  await _settle(tester, const Duration(milliseconds: 600));
  _require('backDigestUnchanged', await _digest(budget) == baseDigest);

  _reach('review-confirm');
  await _pushPage(tester, budget, FakeReceiptExtractor());
  await _scanAndEdit(tester);
  final confirm = find.byKey(const ValueKey('receipt-confirm'));
  await _waitFor(tester, confirm);
  // Double tap: two taps with no pump between them.
  await tester.tap(confirm.hitTestable());
  await tester.tap(confirm.hitTestable(), warnIfMissed: false);
  await _waitUntil(tester, () => _expenseOps(budget).length > baseTx);
  await _settle(tester, const Duration(seconds: 1));
  final added = _expenseOps(budget).length - baseTx;
  _out['opsAdded'] = added;
  _require(
    'exactlyTwoRows',
    added == 2 && budget.operations.length == baseOps + 2,
  );
  final rows = budget.view.transactions
      .where((t) => t.fields['payee'] == 'Corner Market')
      .toList();
  _require('noDuplicates', rows.length == 2);
  _require('editedAmount', rows.any((t) => t.amount.minor == 600));
  _require('pageClosed', find.byType(ReceiptDraftPage).evaluate().isEmpty);
  _out['ledgerSha256'] = await _digest(budget);
  _out['opIds'] = _ids(budget);

  _reach('open-draft-at-kill');
  await _pushPage(tester, budget, FakeReceiptExtractor());
  await _scanAndEdit(tester);
  _require('openDraftNoWrite', await _digest(budget) == _out['ledgerSha256']);
}

Future<void> _restart(WidgetTester tester) async {
  await _requireUnreachable();
  _reach('cold-start');
  _notes['pid'] = pid;
  await app.main();
  await _waitFor(tester, find.byType(BudgetHome));
  final budget = _budget(tester);
  _currency = budget.view.currency;
  _require(
    'restoredWithoutSignIn',
    find.widgetWithText(FilledButton, 'Sign in').evaluate().isEmpty,
  );
  _require('ledgerDurable', await _digest(budget) == _input['ledgerSha256']);
  _require(
    'opIdsDurable',
    canonicalJson(_ids(budget)) == canonicalJson(_input['opIds']),
  );
  _require(
    'confirmedRowsDurable',
    budget.view.transactions
            .where((t) => t.fields['payee'] == 'Corner Market')
            .length ==
        2,
  );
  _out['ledgerSha256'] = _input['ledgerSha256'];
}

// ---------------------------------------------------------------- helpers --

String _currency = 'CAD';
String _money(int minor) =>
    formatMinor(minor, _currency, decimals: 2);

BudgetController _budget(WidgetTester tester) => tester
    .widget<BudgetHome>(find.byType(BudgetHome, skipOffstage: false))
    .controller;

List<String> _ids(BudgetController budget) =>
    budget.operations.map((op) => op.opId).toList()..sort();

String _textOf(WidgetTester tester, String key) =>
    tester.widget<Text>(find.byKey(ValueKey(key))).data ?? '';

/// Brings the target on screen before it is read or tapped: jump the review
/// list to the top, scroll until the key is built, then ensureVisible.
Future<void> _scrollTo(WidgetTester tester, String key) async {
  final target = find.byKey(ValueKey(key), skipOffstage: false);
  final list = find
      .descendant(
        of: find.byKey(const ValueKey('receipt-list')),
        matching: find.byType(Scrollable),
      )
      .first;
  if (target.evaluate().isEmpty) {
    tester.state<ScrollableState>(list).position.jumpTo(0);
    await tester.pump();
    await tester.scrollUntilVisible(
      find.byKey(ValueKey(key)),
      200,
      scrollable: list,
    );
  }
  await tester.ensureVisible(target);
  await tester.pump();
}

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
      null,
      value,
      finder: find.byWidgetPredicate(
        (widget) =>
            widget is TextField && widget.decoration?.labelText == label,
        description: 'field labeled $label',
      ),
    );

Future<void> _enter(
  WidgetTester tester,
  String? field,
  String value, {
  Finder? finder,
}) async {
  final target = finder ?? find.byKey(ValueKey('field-$field'));
  await _waitFor(tester, target);
  await tester.ensureVisible(target);
  await tester.enterText(target, value);
  await tester.pump();
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await _waitUntil(tester, () => finder.evaluate().isNotEmpty);
  await tester.ensureVisible(finder);
  await _settle(tester, const Duration(milliseconds: 300));
  _require('tappable', finder.hitTestable().evaluate().length == 1);
  await tester.tap(finder.hitTestable());
  await tester.pump();
  await _settle(tester, const Duration(milliseconds: 300));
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
