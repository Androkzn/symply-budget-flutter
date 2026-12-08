// AC-PLAN-01 (SB-PLAN-1, SB-BUD-1, SB-DASH-1): Android planning journey on one
// emulator, run phase by phase by scripts/e2e/planning_journey.py.
//
// Phases (each a fresh app process started with the production app.main):
//   setup          online: register (API fixture), sign in, create the budget
//                  in the normal UI (SB-LOCK-1: one initial authentication).
//   offline-plan   offline: account, category and a 40.00 expense in the
//                  budget UI; then Planning tools: a 500.00 cap for the current
//                  month applied to the rest of the year, a 10% Groceries
//                  sub-budget and a 120.00 planned spending dated this month.
//   offline-restart offline, after a host force-stop: planning and dashboard
//                  values, ledger digest and op inventory restored identically.
//
// After every step the planning view and the dashboard are read from the UI
// and compared with each other and with `planningMonth`/`monthSummary` folded
// from the persisted encrypted vault ledger (read through the app's own vault
// API; nothing writes the ledger directly).
//
// Entry point: PlanningPage is opened from the BudgetHome app bar button with
// tooltip 'Planning tools' (wired by the integrator; see lib/planning).
//
// flutter test integration_test/android_planning_test.dart -d <emulator> \
//   --no-uninstall --dart-define=SYMPLY_AUTH_API_BASE_URL=http://127.0.0.1:18080/v1 \
//   --dart-define=SYMPLY_E2E_RUN_ID=<run> --dart-define=SYMPLY_E2E_PHASE=<p> \
//   --dart-define=SYMPLY_E2E_DEVICE=<avd> --dart-define=SYMPLY_E2E_INPUT=<b64>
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
import 'package:symply_budget_flutter/planning/planning_actions.dart';
import 'package:symply_budget_flutter/planning/planning_page.dart';
import 'package:symply_budget_flutter/vault/encrypted_vault.dart';

import 'support/shell_nav.dart';

import 'package:symply_budget_flutter/vault/local_account.dart';

const _runId = String.fromEnvironment('SYMPLY_E2E_RUN_ID');
const _phase = String.fromEnvironment('SYMPLY_E2E_PHASE');
const _device = String.fromEnvironment('SYMPLY_E2E_DEVICE');
const _endpoint = String.fromEnvironment('SYMPLY_AUTH_API_BASE_URL');
const _inputEncoded = String.fromEnvironment('SYMPLY_E2E_INPUT');

final _validId = RegExp(r'^[a-z0-9-]{6,24}$').hasMatch(_runId);
final _email = 'planning-journey-$_runId@example.test';
final _password = 'Gate-Only88!$_runId-4pWq'; // Synthetic only.

const _chequing = 'Chequing';
const _category = 'Groceries';
const _item = 'Journey desk';
const _planKeys = [
  'Cap',
  'Spent',
  'Remaining',
  'Budgeted',
  'Committed',
  'Income',
  'SubBudgets',
];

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

  testWidgets('Android planning journey $_phase', (tester) async {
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
        case 'offline-plan':
          await _offlinePlan(tester);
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
      fail('Planning phase $_phase failed at $_stage: ${_notes['error']}');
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
    displayName: 'Planning journey $_runId',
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
  await _enterLabel(tester, 'Budget name', 'Planning journey $_runId');
  await _tap(tester, find.widgetWithText(FilledButton, 'Create budget'));
  await _waitFor(tester, find.byType(BudgetHome));
  final budget = _budget(tester);
  _require(
    'emptyBudget',
    budget.view.accounts.isEmpty &&
        budget.view.of(EntityKind.monthGoal).isEmpty &&
        budget.view.currency == 'CAD',
  );
  _out['setupOpIds'] = _ids(budget);
  await _persisted(tester);
}

Future<void> _offlinePlan(WidgetTester tester) async {
  await _requireUnreachable();
  await _coldStart(tester);
  final setupOps = Set<String>.from(_input['setupOpIds'] as List);
  _require(
    'setupLedgerRestored',
    _ids(_budget(tester)).toSet().containsAll(setupOps),
  );
  final month = _budget(tester).currentMonth;
  final m = int.parse(month.substring(5));
  _out['month'] = month;

  // Step 1: dashboard data the planning view must agree with.
  _reach('step1-budget-data');
  await _homeTab(tester, 'Dashboard');
  await _tapLabel(tester, 'Add account');
  await _enterKey(tester, 'name', _chequing);
  await _enterKey(tester, 'amount', '1000.00');
  await _save(tester);
  await _tapLabel(tester, 'Add category');
  await _enterKey(tester, 'name', _category);
  await _save(tester);
  await _homeTab(tester, 'Spending');
  await _openAddTransaction(tester);
  await _waitFor(tester, find.byKey(const ValueKey('field-amount')));
  await _choose(tester, 'Account', _chequing);
  await _choose(tester, 'Category', _category);
  await _enterKey(tester, 'amount', '40.00');
  await _save(tester);
  await _expectValues(tester, 'step1', {
    'Cap': 'Not set',
    'Spent': formatMoney(const Money(4000)),
    'Remaining': formatMoney(const Money(-4000)),
    'Committed': formatMoney(const Money(0)),
  });

  // Step 2: monthly cap, then "Same for rest of year" (first cap of the year).
  _reach('step2-cap');
  await _openPlanning(tester);
  await _planTab(tester, 'Year');
  await _enterKey(tester, 'cap-$m', '500.00');
  await _tap(tester, find.widgetWithText(FilledButton, 'Save 1 month'));
  if (m < 12) {
    await _waitFor(tester, find.text('Apply this budget?'));
    await _tap(
      tester,
      find.widgetWithText(FilledButton, 'Same for rest of year'),
    );
  }
  await _waitUntil(tester, () => !_budget(tester).saving);
  final setCount = 13 - m;
  final year = month.substring(0, 4);
  final annual = formatMoney(Money(50000 * setCount));
  // The summary heads the Year list, scrolled off (and not built) after the
  // December row was edited: bring it back before reading it.
  await _reveal(
    tester,
    find.text('$setCount of 12 months set · $annual planned for $year'),
  );
  _checks['yearSummary'] = true;
  _out['yearSummary'] = {'setCount': setCount, 'annualCap': annual};
  await _expectValues(tester, 'step2', {
    'Cap': formatMoney(const Money(50000)),
    'Spent': formatMoney(const Money(4000)),
    'Remaining': formatMoney(const Money(46000)),
  });

  // Step 3: a 10% Groceries sub-budget (every month of the year).
  _reach('step3-sub-budget');
  await _openPlanning(tester);
  await _planTab(tester, 'Sub-budgets');
  await _tapLabel(tester, 'Add sub-budget');
  // RN sub-budget editor sheet (BudgetSubBudgetsScreen.tsx:403-640).
  await _tap(
    tester,
    find.byKey(const ValueKey('budget-sub-budget-category-picker')),
  );
  await _tap(
    tester,
    find
        .descendant(
          of: find.byKey(const ValueKey('budget-item-category-sheet')),
          matching: find.text(_category),
        )
        .last,
  );
  await _tap(tester, find.byKey(const ValueKey('sub-limit-percent')));
  await _enterKey(tester, 'sub-value', '10');
  await _tap(tester, find.byKey(const ValueKey('budget-sub-budget-save')));
  await _waitUntil(
    tester,
    () =>
        find.byKey(const ValueKey('field-sub-value')).evaluate().isEmpty &&
        !_budget(tester).saving,
  );
  await _reveal(
    tester,
    find.text(
      'Caps ${formatMoney(const Money(5000))} · Monthly cap '
      '${formatMoney(const Money(50000))}',
    ),
  );
  await _expectValues(tester, 'step3', {
    'SubBudgets':
        '1 capped · ${formatMoney(const Money(5000))} of '
        '${formatMoney(const Money(50000))}',
  });

  // Step 4: a planned spending dated in this month.
  _reach('step4-planned-item');
  await _openPlanning(tester);
  await _planTab(tester, 'Timeline');
  await _tapLabel(tester, 'Add planned spending');
  await _enterKey(tester, 'title', _item);
  await _enterKey(tester, 'min', '120.00');
  await _enterKey(tester, 'date', '$month-28');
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
        find.byKey(const ValueKey('field-title')).evaluate().isEmpty &&
        !_budget(tester).saving,
  );
  final finalValues = await _expectValues(tester, 'step4', {
    'Cap': formatMoney(const Money(50000)),
    'Spent': formatMoney(const Money(4000)),
    'Remaining': formatMoney(const Money(46000)),
    'Committed': formatMoney(const Money(12000)),
    'SubBudgets':
        '1 capped · ${formatMoney(const Money(5000))} of '
        '${formatMoney(const Money(50000))}',
  });
  _out['finalValues'] = finalValues['ui'];
  _out['ledgerSha256'] = await _persisted(tester);
  _out['opInventory'] = _inventory(tester);
}

Future<void> _offlineRestart(WidgetTester tester) async {
  await _requireUnreachable();
  await _coldStart(tester);
  final month = _input['month'] as String;
  _require('sameMonth', _budget(tester).currentMonth == month);
  _out['month'] = month;
  final values = await _expectValues(
    tester,
    'restart',
    Map<String, Object>.from(_input['finalValues'] as Map),
  );
  _require(
    'restartEqualsBefore',
    _canonical(values['ui']) == _canonical(_input['finalValues']),
  );
  final digest = await _persisted(tester);
  _require('ledgerDigestUnchanged', digest == _input['ledgerSha256']);
  _out['ledgerSha256'] = digest;
  final inventory = _inventory(tester);
  _require(
    'opInventoryUnchanged',
    _canonical(inventory) == _canonical(_input['opInventory']),
  );
  _out['opInventory'] = inventory;
}

/// Key-order-independent JSON: the host passes phase input with sorted keys.
String _canonical(Object? value) {
  Object? sorted(Object? v) => v is Map
      ? {
          for (final k in v.keys.map((k) => '$k').toList()..sort())
            k: sorted(v[k]),
        }
      : v is List
      ? v.map(sorted).toList()
      : v;
  return jsonEncode(sorted(value));
}

Map<String, Object?> _inventory(WidgetTester tester) {
  final ops = _budget(tester).operations;
  int count(EntityKind k) => ops.where((op) => op.entity == k).length;
  return {
    'total': ops.length,
    'monthGoal': count(EntityKind.monthGoal),
    'subBudget': count(EntityKind.subBudget),
    'plannedItem': count(EntityKind.plannedItem),
    'transaction': count(EntityKind.transaction),
  };
}

// --------------------------------------------------------- value checking --

/// Reads the planning overview and the dashboard from the UI and from a fold
/// of the persisted vault ledger; all three must agree and match [expected].
Future<Map<String, Object?>> _expectValues(
  WidgetTester tester,
  String step,
  Map<String, Object> expected,
) async {
  _reach('values-$step');
  await _waitUntil(tester, () => !_budget(tester).saving);
  await _openPlanning(tester);
  await _planTab(tester, 'Overview');
  final ui = <String, Object?>{
    for (final k in _planKeys) k: _text(tester, 'plan-$k'),
  };
  await _closePlanning(tester);
  await _homeTab(tester, 'Dashboard');
  final dashboard = <String, Object?>{
    for (final k in ['Spent', 'Budgeted', 'Income'])
      k: _text(tester, 'total-$k'),
  };
  _notes['read-$step'] = {'ui': ui, 'dashboard': dashboard};

  final budget = _budget(tester);
  final state = await _persistedState();
  _require(
    'controllerMatchesPersisted-$step',
    state.fingerprint == BudgetState.fold(budget.operations).fingerprint,
  );
  final view = state.view;
  final plan = planningMonth(view, budget.currentMonth);
  final dash = monthSummary(view, budget.currentMonth);
  final sub = plan.subBudgets;
  final persisted = <String, Object?>{
    'Cap': plan.cap == null ? 'Not set' : formatMoney(plan.cap!),
    'Spent': formatMoney(plan.spent),
    'Remaining': formatMoney(plan.remaining),
    'Budgeted': formatMoney(plan.budgeted),
    'Committed': formatMoney(plan.committed),
    'Income': formatMoney(plan.income),
    'SubBudgets': sub.entries.isEmpty
        ? 'No sub-budgets for this month.'
        : '${sub.entries.length} capped · ${formatMoney(sub.totalCap)} of '
              '${formatMoney(sub.plannedBudget)}',
  };
  // Home and Planning both show RN whole units (budgetFormat.ts); both must
  // render the same persisted month summary (money-format sweep,
  // AC-UI-PARITY-THEME).
  final dashTotals = {
    'Spent': dash.totals.spent,
    'Budgeted': dash.totals.budgeted,
    'Income': dash.totals.income,
  };
  // Home's "Budget" row is RN plannedBudget: the monthly cap when one is set,
  // else the allocation total (U4 D1, homeBalance); Planning's Budgeted stays
  // the allocation total.
  final homeShown = {
    ...dashTotals,
    'Budgeted': plan.cap ?? dash.totals.budgeted,
  };
  for (final k in dashboard.keys) {
    _require(
      'dashboardEqualsPlanning-$k-$step',
      dashboard[k] == formatMoney(homeShown[k]!) &&
          ui[k] == formatMoney(dashTotals[k]!),
    );
  }
  _require(
    'persistedPlanUsesDashboardSummary-$step',
    plan.spent == dash.totals.spent &&
        plan.budgeted == dash.totals.budgeted &&
        plan.income == dash.totals.income,
  );
  for (final entry in expected.entries) {
    _require('ui-${entry.key}-$step', ui[entry.key] == entry.value);
    _require(
      'persisted-${entry.key}-$step',
      persisted[entry.key] == entry.value,
    );
  }
  for (final key in ui.keys) {
    _require('uiEqualsPersisted-$key-$step', ui[key] == persisted[key]);
  }
  final record = {
    'ui': ui,
    'dashboard': dashboard,
    'persisted': persisted,
    'month': budget.currentMonth,
  };
  _steps[step] = record;
  _out['steps'] = _steps;
  return record;
}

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

Future<String> _persisted(WidgetTester tester) async {
  _reach('persisted-ledger');
  final state = await _persistedState();
  _require(
    'persistedEqualsController',
    state.fingerprint ==
        BudgetState.fold(_budget(tester).operations).fingerprint,
  );
  _require('noInvalidRecords', state.view.invalid.isEmpty);
  final digest = await _sha256(state.fingerprint);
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

Future<void> _openPlanning(WidgetTester tester) async {
  if (find.byType(PlanningPage).evaluate().isNotEmpty) return;
  await _shell.settings(tester, 'budget-settings-monthly-caps-link');
  await _waitFor(tester, find.byType(PlanningPage));
}

Future<void> _closePlanning(WidgetTester tester) async {
  if (find.byType(PlanningPage).evaluate().isEmpty) return;
  await _tap(tester, find.byTooltip('Back'));
  await _waitUntil(tester, () => find.byType(PlanningPage).evaluate().isEmpty);
}

/// Selects a Planning tools tab and waits for the TabBarView to come to rest
/// on it: mid-animation the target page may not be built yet.
Future<void> _planTab(WidgetTester tester, String name) async {
  const names = ['Overview', 'Year', 'Sub-budgets', 'Timeline', 'All planned'];
  final index = names.indexOf(name);
  _require('knownPlanTab', index >= 0);
  await _tap(
    tester,
    find.descendant(of: find.byType(TabBar), matching: find.text(name)),
  );
  final tabs = DefaultTabController.of(tester.element(find.byType(TabBar)));
  await _waitUntil(
    tester,
    () =>
        tabs.index == index &&
        !tabs.indexIsChanging &&
        tabs.animation!.value == index,
  );
  await _settle(tester, const Duration(milliseconds: 300));
}

Future<void> _homeTab(WidgetTester tester, String name) =>
    _shell.tab(tester, name);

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

/// Lazily built list rows: scroll the vertical list the user sees until
/// [finder] exists, then bring it on screen.
///
/// The list must be on the top route: a route pushed over BudgetHome (e.g.
/// Planning tools) leaves the home list in the tree underneath, and dragging
/// that obscured list never builds the target row. Of the hit-testable
/// vertical scrollables, the tallest is the page list (not a multi-line field).
/// The list is scanned from the top, so rows above the current offset (e.g.
/// the Year summary after editing December) are found too.
Future<void> _reveal(WidgetTester tester, Finder finder) async {
  if (finder.evaluate().isEmpty) {
    await _settle(tester, const Duration(milliseconds: 400));
  }
  if (finder.evaluate().isEmpty) {
    final lists = find
        .byWidgetPredicate(
          (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
        )
        .hitTestable()
        .evaluate()
        .toList();
    if (lists.isNotEmpty) {
      lists.sort((a, b) => b.size!.height.compareTo(a.size!.height));
      final list = find.byElementPredicate((e) => e == lists.first);
      // Start from the top so rows above the current offset are reachable.
      tester.state<ScrollableState>(list).position.jumpTo(0);
      await tester.pump();
      if (finder.evaluate().isEmpty) {
        await tester.scrollUntilVisible(finder, 120, scrollable: list);
      }
    }
  }
  await _waitFor(tester, finder);
  await tester.ensureVisible(finder);
}

Future<void> _enter(WidgetTester tester, Finder finder, String value) async {
  await _reveal(tester, finder);
  await tester.enterText(finder, value);
  await tester.pump();
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await _reveal(tester, finder);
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
  _notes['fieldText'] = {
    for (final element in find.byType(TextField).evaluate())
      if (element.widget.key case ValueKey<String>(:final value))
        value: (element.widget as TextField).controller?.text,
  };
  _notes['focus'] = _clip('${FocusManager.instance.primaryFocus}');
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
