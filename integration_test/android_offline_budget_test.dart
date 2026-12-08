// AC-BUD-01 / AC-BUD-02 (SB-BUD-1/2/3, SB-DASH-1): Android offline budget
// journey on one emulator, run phase by phase by
// scripts/e2e/offline_budget_journey.py.
//
// Phases (each a fresh app process started with the production app.main):
//   setup          online: register (API fixture), sign in and create the
//                  budget in the normal UI. SB-LOCK-1 / the RN root layout
//                  require one initial authentication; nothing else is online.
//   offline-crud   offline (airplane mode, no adb reverse): accounts, category,
//                  expense + income create/edit/delete and a 100.00 transfer,
//                  all in the normal budget UI.
//   offline-restart offline, after a host force-stop: everything restored
//                  identically, op log inventory checked.
//
// After every step the values shown in the UI are compared with a projection
// folded from the operations in the persisted encrypted vault snapshot (read
// through the app's own vault API; nothing writes the ledger directly).
//
// flutter test integration_test/android_offline_budget_test.dart -d <emulator> \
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
final _email = 'budget-journey-$_runId@example.test';
final _password = 'Gate-Only88!$_runId-7nLpQ'; // Synthetic only.

const _chequing = 'Chequing';
const _savings = 'Savings';
const _category = 'Groceries';
const _expensePayee = 'Journey grocer';
const _incomePayee = 'Journey payroll';

String _stage = 'configuration';
final _checks = <String, bool>{};
final _out = <String, Object?>{};
final _notes = <String, Object?>{};
final _steps = <String, Object?>{};
bool _reportEnabled = false;
late final Map<String, dynamic> _input;
final _http = http.Client();

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Android offline budget journey $_phase', (tester) async {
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
        case 'offline-crud':
          await _offlineCrud(tester);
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
        'Offline budget phase $_phase failed at $_stage: ${_notes['error']}',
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
    displayName: 'Budget journey $_runId',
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
  await _enterLabel(tester, 'Budget name', 'Offline journey $_runId');
  await _tap(tester, find.widgetWithText(FilledButton, 'Create budget'));
  await _waitFor(tester, find.byType(BudgetHome));
  final budget = _budget(tester);
  _require(
    'emptyBudget',
    budget.view.accounts.isEmpty &&
        budget.view.categories.isEmpty &&
        budget.view.transactions.isEmpty &&
        budget.view.currency == 'CAD',
  );
  _out['setupOpIds'] = _ids(budget);
  await _persisted(tester);
}

Future<void> _offlineCrud(WidgetTester tester) async {
  await _requireUnreachable();
  await _coldStart(tester);
  final setupOps = Set<String>.from(_input['setupOpIds'] as List);
  _require(
    'setupLedgerRestored',
    _ids(_budget(tester)).toSet().containsAll(setupOps),
  );
  _require('noBudgetDataYet', _budget(tester).view.accounts.isEmpty);

  // Step 1: two accounts, a category, an expense and an income.
  _reach('step1-accounts');
  await _tab(tester, 'Dashboard');
  await _tapLabel(tester, 'Add account');
  await _enterKey(tester, 'name', _chequing);
  await _enterKey(tester, 'amount', '1000.00');
  await _save(tester);
  await _tapLabel(tester, 'Add account');
  await _choose(tester, 'Account type', 'Savings');
  await _enterKey(tester, 'name', _savings);
  await _enterKey(tester, 'amount', '0.00');
  await _save(tester);
  _reach('step1-category');
  await _tapLabel(tester, 'Add category');
  await _enterKey(tester, 'name', _category);
  await _save(tester);
  final view = _budget(tester).view;
  _require('twoAccounts', view.accounts.length == 2);
  _out['chequingId'] = _accountId(tester, _chequing);
  _out['savingsId'] = _accountId(tester, _savings);
  _require(
    'accountTypes',
    view.accounts.any((a) => a.name == _savings && a.type == 'savings') &&
        view.accounts.any((a) => a.name == _chequing && a.type == 'chequing'),
  );
  await _expectValues(tester, 'step1-setup', {
    'spent': 'CAD 0.00',
    'income': 'CAD 0.00',
    'chequing': 'CAD 1000.00',
    'savings': 'CAD 0.00',
  });

  _reach('step1-expense');
  await _addTransaction(
    tester,
    kind: 'Expense',
    amount: '25.00',
    payee: _expensePayee,
  );
  _reach('step1-income');
  await _addTransaction(
    tester,
    kind: 'Income',
    amount: '200.00',
    payee: _incomePayee,
  );
  final transactions = _budget(tester).view.transactions;
  _out['expenseId'] = transactions.firstWhere((t) => t.kind == 'expense').id;
  _out['incomeId'] = transactions.firstWhere((t) => t.kind == 'income').id;
  await _expectValues(tester, 'step1', {
    'spent': 'CAD 25.00',
    'income': 'CAD 200.00',
    'budgeted': 'CAD 0.00',
    'remaining': 'CAD -25.00',
    'category': 'Spent CAD 25.00 · Planned CAD 0.00',
    'chequing': 'CAD 1175.00',
    'savings': 'CAD 0.00',
    'transactions': 2,
  });

  // Step 2: edit both amounts, then delete the income (confirm dialog).
  _reach('step2-edit-expense');
  await _editTransaction(tester, _expensePayee, amount: '40.00');
  await _expectValues(tester, 'step2-expense-edited', {
    'spent': 'CAD 40.00',
    'income': 'CAD 200.00',
    'chequing': 'CAD 1160.00',
    'savings': 'CAD 0.00',
  });
  _reach('step2-edit-income');
  await _editTransaction(tester, _incomePayee, amount: '150.00');
  await _expectValues(tester, 'step2-income-edited', {
    'spent': 'CAD 40.00',
    'income': 'CAD 150.00',
    'remaining': 'CAD -40.00',
    'category': 'Spent CAD 40.00 · Planned CAD 0.00',
    'chequing': 'CAD 1110.00',
    'savings': 'CAD 0.00',
    'transactions': 2,
  });
  _reach('step2-delete-income');
  await _editTransaction(tester, _incomePayee, delete: true);
  final before = await _expectValues(tester, 'step2', {
    'spent': 'CAD 40.00',
    'income': 'CAD 0.00',
    'budgeted': 'CAD 0.00',
    'remaining': 'CAD -40.00',
    'category': 'Spent CAD 40.00 · Planned CAD 0.00',
    'chequing': 'CAD 960.00',
    'savings': 'CAD 0.00',
    'transactions': 1,
  });
  await _tab(tester, 'Spending');
  _require(
    'deletedIncomeGone',
    find.textContaining(_incomePayee).evaluate().isEmpty,
  );

  // Step 3: transfer 100.00 Chequing -> Savings.
  _reach('step3-transfer');
  await _addTransaction(
    tester,
    kind: 'Transfer',
    amount: '100.00',
    destination: _savings,
  );
  _out['transferId'] = _budget(tester).view.transactions
      .firstWhere((t) => t.kind == 'transfer')
      .id;
  final after = await _expectValues(tester, 'step3', {
    'spent': 'CAD 40.00',
    'income': 'CAD 0.00',
    'budgeted': 'CAD 0.00',
    'remaining': 'CAD -40.00',
    'category': 'Spent CAD 40.00 · Planned CAD 0.00',
    'chequing': 'CAD 860.00',
    'savings': 'CAD 100.00',
    'transactions': 2,
  });
  // Minor units come from the persisted fold only: the UI shows whole units
  // (RN format, U3) and `_expectValues` already requires UI == formatMoney of
  // each persisted value.
  for (final source in ['persisted']) {
    final b = before[source] as Map<String, Object?>;
    final a = after[source] as Map<String, Object?>;
    _require(
      'transferChequingMinus10000-$source',
      (a['chequingMinor']! as int) - (b['chequingMinor']! as int) == -10000,
    );
    _require(
      'transferSavingsPlus10000-$source',
      (a['savingsMinor']! as int) - (b['savingsMinor']! as int) == 10000,
    );
    for (final total in ['spentMinor', 'incomeMinor', 'remainingMinor']) {
      _require('transferKeeps-$total-$source', a[total] == b[total]);
    }
  }
  _require(
    'transferExcludedFromTotals',
    find.textContaining('Excluded from totals').evaluate().isNotEmpty ||
        await _spendingShows(tester, 'Excluded from totals'),
  );
  final record = await _persisted(tester);
  _out['finalValues'] = after;
  _out['opIds'] = _ids(_budget(tester));
  _out['ledgerSha256'] = record;
  _checkInventory(tester);
}

Future<void> _offlineRestart(WidgetTester tester) async {
  await _requireUnreachable();
  await _coldStart(tester);
  _reach('restart-values');
  _out['chequingId'] = _input['chequingId'];
  _out['savingsId'] = _input['savingsId'];
  _out['expenseId'] = _input['expenseId'];
  _out['incomeId'] = _input['incomeId'];
  _out['transferId'] = _input['transferId'];
  final values = await _expectValues(tester, 'restart', {
    'spent': 'CAD 40.00',
    'income': 'CAD 0.00',
    'budgeted': 'CAD 0.00',
    'remaining': 'CAD -40.00',
    'category': 'Spent CAD 40.00 · Planned CAD 0.00',
    'chequing': 'CAD 860.00',
    'savings': 'CAD 100.00',
    'transactions': 2,
  });
  _require(
    'valuesIdenticalAfterRestart',
    canonicalJson(values) == canonicalJson(_input['finalValues']),
  );
  final ledger = await _persisted(tester);
  _require('ledgerUnchangedAcrossRestart', ledger == _input['ledgerSha256']);
  final ids = _ids(_budget(tester));
  _require(
    'opIdsIdentical',
    canonicalJson(ids) == canonicalJson(_input['opIds']),
  );
  _checkInventory(tester);
  await _tab(tester, 'Spending');
  // U5 Spent rows: payee and RN amount are separate texts (key per row).
  final expense = _budget(tester).view.transactions
      .firstWhere((t) => t.fields['payee'] == _expensePayee);
  _require(
    'expenseVisibleAfterRestart',
    find.text(_expensePayee).evaluate().isNotEmpty &&
        _text(tester, 'spending-amount-${expense.id}') == r'$40',
  );
  _require(
    'incomeStillDeleted',
    find.textContaining(_incomePayee).evaluate().isEmpty,
  );
  _require(
    'transferVisibleAfterRestart',
    find.textContaining('Excluded from totals').evaluate().isNotEmpty,
  );
}

/// The op log holds the create, edit and delete operations of this journey.
void _checkInventory(WidgetTester tester) {
  _reach('op-log-inventory');
  final ops = _budget(tester).operations;
  List<BudgetOp> of(String key) =>
      ops.where((op) => op.entityId == _out[key]).toList()
        ..sort((a, b) => a.hlc.compareTo(b.hlc));
  int amount(BudgetOp op) => Money.fromJson(op.fields!['amount']).minor;
  final expense = of('expenseId');
  _require(
    'expenseCreateEdit',
    expense.length == 2 &&
        expense.every((op) => op.action == OpAction.upsert) &&
        amount(expense[0]) == 2500 &&
        amount(expense[1]) == 4000,
  );
  final income = of('incomeId');
  _require(
    'incomeCreateEditDelete',
    income.length == 3 &&
        income[0].action == OpAction.upsert &&
        amount(income[0]) == 20000 &&
        income[1].action == OpAction.upsert &&
        amount(income[1]) == 15000 &&
        income[2].action == OpAction.delete,
  );
  final transfer = of('transferId');
  _require(
    'transferCreate',
    transfer.length == 1 &&
        amount(transfer.single) == 10000 &&
        transfer.single.fields!['accountId'] == _out['chequingId'] &&
        transfer.single.fields!['toAccountId'] == _out['savingsId'],
  );
  _require(
    'accountsCreated',
    of('chequingId').length == 1 && of('savingsId').length == 1,
  );
  final budget = _budget(tester);
  _require(
    'allOpsAuthoredOnThisDevice',
    ops.every((op) => op.deviceId == budget.deviceId),
  );
  _out['opInventory'] = {
    'total': ops.length,
    'upserts': ops.where((op) => op.action == OpAction.upsert).length,
    'deletes': ops.where((op) => op.action == OpAction.delete).length,
    'expense': [for (final op in expense) '${op.action.name}:${amount(op)}'],
    'income': [
      for (final op in income)
        op.action == OpAction.delete
            ? 'delete'
            : '${op.action.name}:${amount(op)}',
    ],
    'transfer': [for (final op in transfer) '${op.action.name}:${amount(op)}'],
  };
}

// --------------------------------------------------------- value checking --

/// Reads the dashboard values from the UI and from a fold of the persisted
/// vault ledger, requires both to match [expected], and records them.
Future<Map<String, Object?>> _expectValues(
  WidgetTester tester,
  String step,
  Map<String, Object> expected,
) async {
  _reach('values-$step');
  await _tab(tester, 'Dashboard');
  await _waitUntil(tester, () => !_budget(tester).saving);
  final chequing = _out['chequingId'] as String;
  final savings = _out['savingsId'] as String;
  final ui = <String, Object?>{
    'spent': _text(tester, 'total-Spent'),
    'income': _text(tester, 'total-Income'),
    'budgeted': _text(tester, 'total-Budgeted'),
    'remaining': _text(tester, 'total-Remaining'),
    'chequing': _text(tester, 'balance-$chequing'),
    'savings': _text(tester, 'balance-$savings'),
  };
  // Home follows RN BudgetDashboardView (no per-category allocation cards);
  // the "Spent · Planned" line lives on the Planning tab (U4).
  await _tab(tester, 'Planning');
  final categoryLine = find.textContaining(r'Spent $');
  ui['category'] = categoryLine.evaluate().length == 1
      ? tester.widget<Text>(categoryLine).data
      : null;
  await _tab(tester, 'Dashboard');
  final budget = _budget(tester);
  ui['transactions'] = budget.view.transactions.length;

  final state = await _persistedState();
  final view = state.view;
  final summary = monthSummary(view, budget.currentMonth);
  final line = summary.categories.singleOrNull;
  final persisted = <String, Object?>{
    'spent': summary.totals.spent.toString(),
    'income': summary.totals.income.toString(),
    'budgeted': summary.totals.budgeted.toString(),
    'remaining': summary.totals.remaining.toString(),
    'chequing': accountBalance(view, chequing).toString(),
    'savings': accountBalance(view, savings).toString(),
    'category': line == null
        ? null
        : 'Spent ${line.spent} · Planned ${line.budgeted}',
    'transactions': view.transactions.length,
    'transfers': summary.transfers.toString(),
  };
  // The UI renders each persisted value in the RN format (whole units).
  final shown = <String, Object?>{
    for (final key in [
      'spent',
      'income',
      'budgeted',
      'remaining',
      'chequing',
      'savings',
    ])
      key: formatMoney(
        Money.parse((persisted[key]! as String).substring(4), 'CAD'),
      ),
    'category': line == null
        ? null
        : 'Spent ${formatMoney(line.spent)} · '
              'Planned ${formatMoney(line.budgeted)}',
    'transactions': persisted['transactions'],
  };
  persisted.addAll(_minors(persisted));
  _require(
    'controllerMatchesPersisted-$step',
    state.fingerprint == BudgetState.fold(budget.operations).fingerprint,
  );
  for (final entry in expected.entries) {
    _require(
      'persisted-${entry.key}-$step',
      persisted[entry.key] == entry.value,
    );
  }
  for (final key in ui.keys) {
    _require('uiShowsPersisted-$key-$step', ui[key] == shown[key]);
  }
  final record = {
    'ui': ui,
    'persisted': persisted,
    'month': budget.currentMonth,
  };
  _steps[step] = record;
  _out['steps'] = _steps;
  return record;
}

Map<String, Object?> _minors(Map<String, Object?> values) => {
  for (final key in ['spent', 'income', 'remaining', 'chequing', 'savings'])
    if (values[key] case final String text)
      '${key}Minor': Money.parse(text.substring(4), 'CAD').minor,
};

Future<bool> _spendingShows(WidgetTester tester, String text) async {
  await _tab(tester, 'Spending');
  final shown = find.textContaining(text).evaluate().isNotEmpty;
  await _tab(tester, 'Dashboard');
  return shown;
}

/// Projection rebuilt only from the operations of the persisted snapshot.
Future<BudgetState> _persistedState() async {
  final account = await ActiveVaultAccountStore().read();
  _require('activeVaultAccount', account != null);
  final vault = await EncryptedVault.open(
    backend: account!.backend,
    userId: account.userId,
  );
  final snapshot = await vault.readDevice();
  final stored = BudgetState.fromJson(
    Map<String, Object?>.from(snapshot['ledger'] as Map),
  );
  return BudgetState.fold(stored.operations);
}

/// Records the persisted ledger digest; it must equal the controller's log.
Future<String> _persisted(WidgetTester tester) async {
  _reach('persisted-ledger');
  final state = await _persistedState();
  final budget = _budget(tester);
  _require(
    'persistedEqualsController',
    state.fingerprint == BudgetState.fold(budget.operations).fingerprint,
  );
  final digest = await _sha256(state.fingerprint);
  _out['ledgerSha256'] = digest;
  _out['opCount'] = state.operations.length;
  _out['projectionSha256'] = await _sha256(
    canonicalJson([for (final e in state.view.entities) e.toJson()]),
  );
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
  _out['deviceId'] = _budget(tester).deviceId;
}

Future<void> _addTransaction(
  WidgetTester tester, {
  required String kind,
  required String amount,
  String? payee,
  String? destination,
}) async {
  await _tab(tester, 'Spending');
  await _openAddTransaction(tester);
  await _waitFor(tester, find.byKey(const ValueKey('field-amount')));
  if (kind != 'Expense') await _choose(tester, 'Transaction type', kind);
  await _choose(tester, 'Account', _chequing);
  if (destination != null) {
    await _choose(tester, 'Destination account', destination);
  } else {
    await _choose(tester, 'Category', _category);
  }
  await _enterKey(tester, 'amount', amount);
  if (payee != null) await _enterKey(tester, 'payee', payee);
  await _save(tester);
}

Future<void> _editTransaction(
  WidgetTester tester,
  String payee, {
  String? amount,
  bool delete = false,
}) async {
  await _tab(tester, 'Spending');
  final edit = find.byWidgetPredicate(
    (widget) =>
        widget is Tooltip &&
        (widget.message ?? '').startsWith('Edit $payee on '),
  );
  await _tap(tester, edit);
  await _waitFor(tester, find.text('Edit transaction'));
  if (amount != null) {
    await _enterKey(tester, 'amount', amount);
    await _save(tester);
    return;
  }
  if (!delete) return;
  // TextButton.icon is a TextButton subclass; match any ButtonStyleButton.
  await _tapLabel(tester, 'Delete transaction');
  await _waitFor(tester, find.text('Delete transaction?'));
  await _tap(
    tester,
    find.descendant(
      of: find.byType(AlertDialog),
      matching: find.widgetWithText(FilledButton, 'Delete'),
    ),
  );
  await _waitUntil(
    tester,
    () =>
        find.byKey(const ValueKey('field-amount')).evaluate().isEmpty &&
        find.byType(AlertDialog).evaluate().isEmpty &&
        !_budget(tester).saving,
  );
}

/// Opens the dropdown labelled [label] and picks [choice] from its menu.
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

String _accountId(WidgetTester tester, String name) =>
    _budget(tester).view.accounts.firstWhere((a) => a.name == name).id;

BudgetController _budget(WidgetTester tester) => tester
    .widget<BudgetHome>(find.byType(BudgetHome, skipOffstage: false))
    .controller;

List<String> _ids(BudgetController budget) =>
    budget.operations.map((op) => op.opId).toList()..sort();

/// The backend must be unreachable from the app process (airplane mode, no
/// adb reverse); a transport failure or 5xx is required.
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
