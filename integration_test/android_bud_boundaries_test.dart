// AC-BUD-04 (SB-BUD-2, SB-BUD-4, SB-SPEND-1): Android offline spending
// boundaries journey on one emulator, run phase by phase by
// scripts/e2e/bud_boundaries_journey.py.
//
// Phases (each a fresh app process started with the production app.main):
//   setup            online: register (API fixture), sign in, create budget.
//   offline-detail   offline: in the normal budget UI, an expense with tags,
//                    discount and a 13 % tax rate; invalid tax/tag/claim input
//                    refused without a write; a pet claim with reimbursement;
//                    a partial return (tax scaled); then the spending list
//                    (search filter, bulk tag add, bulk delete).
//   offline-restart  offline, after a host force-stop: identical values,
//                    ledger digest and detail fields.
//
// The spending list is opened by pushing SpendingListPage on the budget
// home's navigator until the home wires its own entry point (the page and
// its row callback are the public surface; see the W10 report).
//
// flutter test integration_test/android_bud_boundaries_test.dart -d <emulator> \
//   --no-uninstall --dart-define=SYMPLY_AUTH_API_BASE_URL=http://127.0.0.1:18080/v1 \
//   --dart-define=SYMPLY_E2E_RUN_ID=<run> --dart-define=SYMPLY_E2E_PHASE=<p> \
//   --dart-define=SYMPLY_E2E_DEVICE=<avd> --dart-define=SYMPLY_E2E_INPUT=<b64>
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
import 'package:symply_budget_flutter/budget_ui/spending_list_page.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/domain/budget_controller.dart';
import 'package:symply_budget_flutter/ui_kit/format.dart';
import 'package:symply_budget_flutter/main.dart' as app;
import 'package:symply_budget_flutter/vault/encrypted_vault.dart';

import 'support/shell_nav.dart';

import 'package:symply_budget_flutter/vault/local_account.dart';

const _runId = String.fromEnvironment('SYMPLY_E2E_RUN_ID');
const _phase = String.fromEnvironment('SYMPLY_E2E_PHASE');
const _device = String.fromEnvironment('SYMPLY_E2E_DEVICE');
const _endpoint = String.fromEnvironment('SYMPLY_AUTH_API_BASE_URL');
const _inputEncoded = String.fromEnvironment('SYMPLY_E2E_INPUT');

final _validId = RegExp(r'^[a-z0-9-]{6,24}$').hasMatch(_runId);
final _email = 'bud-boundaries-$_runId@example.test';
final _password = 'Gate-Only88!$_runId-4bQzV'; // Synthetic only.

const _chequing = 'Chequing';
const _category = 'Groceries';
const _hardware = 'Boundary hardware';
const _vet = 'Boundary vet';
const _paint = 'Boundary paint';

String _stage = 'configuration';
final _checks = <String, bool>{};
final _out = <String, Object?>{};
final _notes = <String, Object?>{};
bool _reportEnabled = false;
late final Map<String, dynamic> _input;
final _http = http.Client();

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Android spending boundaries journey $_phase', (tester) async {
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
        case 'offline-detail':
          await _offlineDetail(tester);
        case 'offline-restart':
          await _offlineRestart(tester);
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
      fail(
        'Spending boundaries phase $_phase failed at $_stage: '
        '${_notes['error']}',
      );
    }
  }, timeout: const Timeout(Duration(minutes: 20)));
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
    displayName: 'Boundaries journey $_runId',
  );
  _out['userId'] = user.id;
  _reach('sign-in');
  await app.main();
  await openEmailSignIn(tester);
  await _enterLabel(tester, 'Email', _email);
  await _enterLabel(tester, 'Password', _password);
  await _tap(tester, find.widgetWithText(FilledButton, 'Sign in'));
  await _waitFor(tester, find.text('Welcome to Symply Budget'));
  _reach('create-budget');
  await _tap(tester, find.widgetWithText(FilledButton, 'Continue'));
  await _waitFor(tester, find.text('Create your budget'));
  await _enterLabel(tester, 'Budget name', 'Boundaries $_runId');
  await _tap(tester, find.widgetWithText(FilledButton, 'Create budget'));
  await _waitFor(tester, find.byType(BudgetHome));
  _require('emptyBudget', _budget(tester).view.transactions.isEmpty);
  _out['setupOpIds'] = _ids(_budget(tester));
  await _persisted(tester);
}

Future<void> _offlineDetail(WidgetTester tester) async {
  await _requireUnreachable();
  await _coldStart(tester);
  _require(
    'setupLedgerRestored',
    _ids(_budget(tester))
        .toSet()
        .containsAll(Set<String>.from(_input['setupOpIds'] as List)),
  );

  _reach('seed-account-category');
  await _tab(tester, 'Dashboard');
  await _tapLabel(tester, 'Add account');
  await _enterKey(tester, 'name', _chequing);
  await _enterKey(tester, 'amount', '1000.00');
  await _save(tester);
  await _tapLabel(tester, 'Add category');
  await _enterKey(tester, 'name', _category);
  await _save(tester);
  _out['chequingId'] = _budget(tester).view.accounts.single.id;

  // Step 1: expense with tags, discount and a 13 % rate on 100.00.
  _reach('step1-detail-expense');
  await _openNewExpense(tester, '100.00', _hardware);
  await _enterKey(tester, 'tags', '#Bathroom, roof, bathroom');
  await _tap(tester, find.byKey(const ValueKey('switch-discount')));
  await _enterKey(tester, 'saved', '2.50');
  await _choose(tester, 'Sales tax', 'Rate (%)');
  await _enterKey(tester, 'taxRate', '13');
  await _save(tester);
  var hardware = _row(tester, _hardware);
  _out['hardwareId'] = hardware.id;
  _require(
    'step1-detail',
    hardware.amount.minor == 11300 &&
        hardware.tax.minor == 1300 &&
        hardware.saved.minor == 250 &&
        canonicalJson(hardware.tags) == canonicalJson(['Bathroom', 'roof']),
  );
  await _expectValues(tester, 'step1', spent: 'CAD 113.00');

  // Step 2: invalid input is refused in the form and writes nothing.
  _reach('step2-invalid');
  final opsBefore = _budget(tester).operations.length;
  await _openNewExpense(tester, '10.00', 'Boundary invalid');
  await _enterKey(
    tester,
    'tags',
    [for (var i = 0; i < 11; i++) 't$i'].join(','),
  );
  await _choose(tester, 'Sales tax', 'Rate (%)');
  await _enterKey(tester, 'taxRate', '30.01');
  await _choose(tester, 'Insurance claim', 'Health');
  await _enterKey(tester, 'followUp', '2026-02-30');
  await _tap(
    tester,
    find
        .ancestor(
          of: find.text('Save'),
          matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
        )
        .first,
  );
  await _settle(tester, const Duration(milliseconds: 600));
  for (final message in [
    'Use at most 10 tags.',
    'Enter a rate from 0 to 30% in steps of 0.025.',
    'Enter a valid date as YYYY-MM-DD.',
  ]) {
    _require('step2-shows-$message', find.text(message).evaluate().isNotEmpty);
  }
  await _tap(tester, find.byTooltip('Close editor'));
  await _waitUntil(
    tester,
    () => find.byKey(const ValueKey('field-amount')).evaluate().isEmpty,
  );
  _require('step2-noWrite', _budget(tester).operations.length == opsBefore);

  // Step 3: pet claim 50.00 with 20.00 reimbursed counts 30.00 net.
  _reach('step3-claim');
  await _openNewExpense(tester, '50.00', _vet);
  await _choose(tester, 'Insurance claim', 'Pet');
  await _enterKey(tester, 'reimbursed', '20.00');
  await _save(tester);
  final vet = _row(tester, _vet);
  _out['vetId'] = vet.id;
  _require(
    'step3-claim',
    vet.claimType == 'pet' &&
        vet.reimbursed.minor == 2000 &&
        vet.netAmount.minor == 3000 &&
        claimStatus(vet) == ClaimStatus.partial,
  );
  await _expectValues(tester, 'step3', spent: 'CAD 143.00');

  // Step 4: a partial return of 56.50 halves the spending and its tax.
  _reach('step4-return');
  await _openEditor(tester, _hardware);
  await _tap(tester, find.byKey(const ValueKey('budget-item-return')));
  await _waitFor(tester, find.byKey(const ValueKey('field-returnAmount')));
  await _enter(
    tester,
    find.byKey(const ValueKey('field-returnAmount')),
    '56.50',
  );
  _require(
    'step4-effectShown',
    find.text(r'This spending drops to $57.').evaluate().isNotEmpty,
  );
  await _tap(tester, find.byKey(const ValueKey('budget-return-submit')));
  await _waitUntil(
    tester,
    () =>
        find
            .byKey(const ValueKey('budget-return-summary'))
            .evaluate()
            .isEmpty &&
        find.byKey(const ValueKey('field-amount')).evaluate().isEmpty &&
        !_budget(tester).saving,
  );
  hardware = _row(tester, _hardware);
  _require(
    'step4-reduced',
    hardware.amount.minor == 5650 &&
        hardware.tax.minor == 650 &&
        hardware.saved.minor == 250,
  );
  await _expectValues(tester, 'step4', spent: 'CAD 86.50');

  // Step 5: spending list: filter, bulk tag, bulk delete.
  _reach('step5-list');
  await _openNewExpense(tester, '10.00', _paint);
  await _save(tester);
  _out['paintId'] = _row(tester, _paint).id;
  final home = tester.element(find.byType(BudgetHome));
  // Read the controller before pushing: the route builder may rebuild while
  // the finder is mid-traversal.
  final budget = _budget(tester);
  unawaited(
    Navigator.of(home).push<void>(
      MaterialPageRoute(
        builder: (_) =>
            SpendingListPage(controller: budget, month: budget.currentMonth),
      ),
    ),
  );
  // Search lives in the "Filter spending" sheet (RN BudgetSpendingFilterSheet).
  await _waitFor(tester, find.byKey(const ValueKey('spending-filters')));
  await _tap(tester, find.byKey(const ValueKey('spending-filters')));
  await _waitFor(tester, find.byKey(const ValueKey('spending-search')));
  await _enter(tester, find.byKey(const ValueKey('spending-search')), 'pets');
  final step5Rows = _visibleRows();
  _notes['step5Rows'] = step5Rows;
  // Dart List == is identity: compare the contents (the original check could
  // never pass, a defect since the journey was written).
  _require(
    'step5-filterClaimWords',
    step5Rows.length == 1 && step5Rows.single == '$_vet · \$30',
  );
  await _enter(tester, find.byKey(const ValueKey('spending-search')), '');
  await _tap(tester, find.byKey(const ValueKey('spending-filter-close')));
  _reach('step5-bulk-tags');
  await _tap(tester, find.byKey(const ValueKey('toggle-select')));
  for (final key in ['hardwareId', 'paintId']) {
    await _tap(tester, find.byKey(ValueKey('select-${_out[key]}')));
  }
  await _tapLabel(tester, 'Edit 2'); // OutlinedButton.icon subclass
  // RN BudgetBulkEditSheet.tsx menu (:28-34, :134-160).
  await _waitFor(tester, find.text('Edit 2 spendings'));
  await _tap(tester, find.byKey(const ValueKey('budget-bulk-edit-tags')));
  await _enter(tester, find.byKey(const ValueKey('field-bulkValue')), 'Deck');
  await _tap(tester, find.byKey(const ValueKey('budget-bulk-edit-apply')));
  await _waitUntil(
    tester,
    () =>
        find.byKey(const ValueKey('field-bulkValue')).evaluate().isEmpty &&
        !_budget(tester).saving,
  );
  _require(
    'step5-bulkTags',
    canonicalJson(_row(tester, _hardware).tags) ==
            canonicalJson(['Bathroom', 'roof', 'Deck']) &&
        canonicalJson(_row(tester, _paint).tags) == canonicalJson(['Deck']),
  );
  _reach('step5-bulk-delete');
  await _tap(tester, find.byKey(const ValueKey('toggle-select')));
  await _tap(tester, find.byKey(ValueKey('select-${_out['paintId']}')));
  await _tapLabel(tester, 'Delete 1'); // FilledButton.icon subclass
  await _waitFor(tester, find.text('Delete 1 selected spending?'));
  await _tap(
    tester,
    find.descendant(
      of: find.byType(AlertDialog),
      matching: find.widgetWithText(TextButton, 'Delete'),
    ),
  );
  await _waitUntil(
    tester,
    () =>
        find.byType(AlertDialog).evaluate().isEmpty && !_budget(tester).saving,
  );
  _require(
    'step5-bulkDeleted',
    !_budget(tester).view.transactions.any((t) => t.id == _out['paintId']),
  );
  await _tap(tester, find.byTooltip('Back'));
  await _waitFor(tester, find.byKey(const ValueKey('tab-index')));

  final values = await _expectValues(tester, 'final', spent: 'CAD 86.50');
  _out['finalValues'] = values;
  _out['ledgerSha256'] = await _persisted(tester);
  _out['opIds'] = _ids(_budget(tester));
  _out['detail'] = _detail(tester);
}

Future<void> _offlineRestart(WidgetTester tester) async {
  await _requireUnreachable();
  await _coldStart(tester);
  for (final key in ['chequingId', 'hardwareId', 'vetId', 'paintId']) {
    _out[key] = _input[key];
  }
  final values = await _expectValues(tester, 'restart', spent: 'CAD 86.50');
  _require(
    'valuesIdenticalAfterRestart',
    canonicalJson(values) == canonicalJson(_input['finalValues']),
  );
  _require(
    'ledgerUnchangedAcrossRestart',
    await _persisted(tester) == _input['ledgerSha256'],
  );
  _require(
    'opIdsIdentical',
    canonicalJson(_ids(_budget(tester))) == canonicalJson(_input['opIds']),
  );
  _require(
    'detailIdentical',
    canonicalJson(_detail(tester)) == canonicalJson(_input['detail']),
  );
}

/// Detail fields of the journey rows, as read back from the controller.
Map<String, Object?> _detail(WidgetTester tester) {
  final view = _budget(tester).view;
  BudgetEntity? row(String key) =>
      view.transactions.where((t) => t.id == _out[key]).firstOrNull;
  final hardware = row('hardwareId')!;
  final vet = row('vetId')!;
  return {
    'hardware': {
      'amount': hardware.amount.minor,
      'tax': hardware.tax.minor,
      'saved': hardware.saved.minor,
      'tags': hardware.tags,
    },
    'vet': {
      'amount': vet.amount.minor,
      'reimbursed': vet.reimbursed.minor,
      'net': vet.netAmount.minor,
      'status': claimStatus(vet).name,
    },
    'paintDeleted': row('paintId') == null,
  };
}

// --------------------------------------------------------- value checking --

Future<Map<String, Object?>> _expectValues(
  WidgetTester tester,
  String step, {
  required String spent,
}) async {
  _reach('values-$step');
  await _tab(tester, 'Dashboard');
  await _waitUntil(tester, () => !_budget(tester).saving);
  final chequing = _out['chequingId'] as String;
  final ui = <String, Object?>{
    'spent': _text(tester, 'total-Spent'),
    'remaining': _text(tester, 'total-Remaining'),
    'chequing': _text(tester, 'balance-$chequing'),
  };
  final budget = _budget(tester);
  final state = await _persistedState();
  final summary = monthSummary(state.view, budget.currentMonth);
  final extras = spendingExtras(state.view, budget.currentMonth);
  // Exact amounts are checked on the persisted summary; the UI shows them in
  // the RN whole-unit format (budgetFormat.ts).
  _require('persisted-spent-$step', summary.totals.spent.toString() == spent);
  final persisted = <String, Object?>{
    'spent': formatMoney(summary.totals.spent),
    'remaining': formatMoney(summary.totals.remaining),
    'chequing': formatMoney(accountBalance(state.view, chequing)),
  };
  _require(
    'controllerMatchesPersisted-$step',
    state.fingerprint == BudgetState.fold(budget.operations).fingerprint,
  );
  _require(
    'ui-spent-$step',
    ui['spent'] == formatMoney(Money.parse(spent.substring(4), 'CAD')),
  );
  for (final key in ui.keys) {
    _require('uiEqualsPersisted-$key-$step', ui[key] == persisted[key]);
  }
  final spentMinor = Money.parse(spent.substring(4), 'CAD').minor;
  _require(
    'balanceIsOpeningMinusNet-$step',
    accountBalance(state.view, chequing).minor == 100000 - spentMinor,
  );
  return {
    'ui': ui,
    'persisted': persisted,
    'saved': extras.saved.minor,
    'tax': extras.tax.minor,
    'month': budget.currentMonth,
  };
}

Future<BudgetState> _persistedState() async {
  final account = await ActiveVaultAccountStore().read();
  _require('activeVaultAccount', account != null);
  final vault = await EncryptedVault.open(
    backend: account!.backend,
    userId: account.userId,
  );
  final snapshot = await vault.readDevice();
  return BudgetState.fromJson(
    Map<String, Object?>.from(snapshot['ledger'] as Map),
  );
}

Future<String> _persisted(WidgetTester tester) async {
  _reach('persisted-ledger');
  final state = await _persistedState();
  _require(
    'persistedEqualsController',
    state.fingerprint ==
        BudgetState.fold(_budget(tester).operations).fingerprint,
  );
  final digest = await _sha256(state.fingerprint);
  _out['ledgerSha256'] = digest;
  _out['opCount'] = state.operations.length;
  return digest;
}

// ------------------------------------------------------------ app driving --

Future<void> _coldStart(WidgetTester tester) async {
  _reach('cold-start');
  _notes['pid'] = pid;
  await app.main();
  await _waitFor(tester, find.byType(BudgetHome));
  _require(
    'restoredWithoutSignIn',
    find.widgetWithText(FilledButton, 'Sign in').evaluate().isEmpty,
  );
}

Future<void> _openNewExpense(
  WidgetTester tester,
  String amount,
  String payee,
) async {
  await _tab(tester, 'Spending');
  await _openAddTransaction(tester);
  await _waitFor(tester, find.byKey(const ValueKey('field-amount')));
  await _choose(tester, 'Account', _chequing);
  await _choose(tester, 'Category', _category);
  await _enterKey(tester, 'amount', amount);
  await _enterKey(tester, 'payee', payee);
}

Future<void> _openEditor(WidgetTester tester, String payee) async {
  await _tab(tester, 'Spending');
  await _tap(
    tester,
    find.byWidgetPredicate(
      (widget) =>
          widget is Tooltip &&
          (widget.message ?? '').startsWith('Edit $payee on '),
    ),
  );
  await _waitFor(tester, find.text('Edit transaction'));
}

List<String> _visibleRows() => [
  for (final element in find.byType(ListTile).evaluate())
    if ((element.widget as ListTile)
        case ListTile(
          key: ValueKey<String>(:final value),
          title: Text(:final data?),
        )
        when value.startsWith('spending-'))
      data,
];

BudgetEntity _row(WidgetTester tester, String payee) =>
    _budget(tester).view.transactions
        .firstWhere((t) => t.fields['payee'] == payee);

Future<void> _choose(WidgetTester tester, String label, String choice) async {
  if (label == 'Transaction type') {
    // RN Type pills (BudgetItemFormScreen.tsx:1459-1514), not a dropdown.
    await _tap(tester, find.byKey(ValueKey('kind-${choice.toLowerCase()}')));
    return;
  }
  if (label == 'Category') {
    // RN picker row + "Select category" modal (BudgetItemFormScreen.tsx
    // :1845-1880, :2041-2190), not a dropdown.
    await _tap(
      tester,
      find.byKey(const ValueKey('budget-item-category-picker')),
    );
    await _tap(
      tester,
      find
          .descendant(
            of: find.byKey(const ValueKey('budget-item-category-sheet')),
            matching: find.text(choice),
          )
          .last,
    );
    await _settle(tester, const Duration(milliseconds: 400));
    return;
  }
  final field = find.byWidgetPredicate(
    (widget) =>
        widget is DropdownButtonFormField<String> &&
        widget.key is ValueKey<String> &&
        (widget.key! as ValueKey<String>).value.startsWith('$label-'),
    description: 'dropdown $label',
  );
  await _tap(tester, field);
  final item = find
      .descendant(
        of: find.byType(DropdownMenuItem<String>),
        matching: find.text(choice),
      )
      .last;
  await _tap(tester, item);
  await _settle(tester, const Duration(milliseconds: 400));
}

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

String? _text(WidgetTester tester, String key) {
  final finder = find.byKey(ValueKey(key));
  return finder.evaluate().length == 1
      ? tester.widget<Text>(finder).data
      : null;
}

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
