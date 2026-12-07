// AC-SAVE-01 (SB-SAVE-1, SB-BUD-1): Android savings journey on one emulator,
// run phase by phase by scripts/e2e/savings_journey.py.
//
// Phases (each a fresh app process started with the production app.main):
//   setup    online: register (API fixture), sign in and create the budget in
//            the normal UI; add an account, a Food category and one expense
//            this month through the app's BudgetController write path.
//   savings  offline: open the Savings page and, in its UI, add income (one
//            payroll, one RRSP match that stays out of cash flow), add a
//            monthly payment and apply it to the month, add a goal, set this
//            month's target and import pasted text (draft → review → confirm).
//            The figures read off the Overview, Monthly payments, Projection
//            and History screens must equal the domain projection of the live
//            controller AND of a fresh fold of the persisted operation log,
//            and Savings "Spendings" must equal the dashboard's "Spent".
//   restart  offline cold start: the same screens show the same figures and
//            the ledger fingerprint digest is unchanged.
//
// The SavingsPage is reached through BudgetHome's "Savings" navigation
// destination, the app's real entry point.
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
import 'package:symply_budget_flutter/savings/savings_actions.dart';
import 'package:symply_budget_flutter/savings/savings_page.dart';
import 'package:symply_budget_flutter/ui_kit/ui_kit.dart' show formatMinor;

import 'support/shell_nav.dart';

import 'package:symply_budget_flutter/vault/local_account.dart';

const _runId = String.fromEnvironment('SYMPLY_E2E_RUN_ID');
const _phase = String.fromEnvironment('SYMPLY_E2E_PHASE');
const _device = String.fromEnvironment('SYMPLY_E2E_DEVICE');
const _endpoint = String.fromEnvironment('SYMPLY_AUTH_API_BASE_URL');
const _inputEncoded = String.fromEnvironment('SYMPLY_E2E_INPUT');

final _validId = RegExp(r'^[a-z0-9-]{6,24}$').hasMatch(_runId);
final _email = 'savings-journey-$_runId@example.test';
final _password = 'Gate-Only88!$_runId-7sVqP'; // Synthetic only.

/// UI keys whose text is compared across phases and against the domain.
const _overviewKeys = [
  'savings-overview-net',
  'savings-overview-cash-flow',
  'savings-overview-ytd',
  'savings-overview-ytd-cash-flow',
  'savings-overview-income-total',
  'savings-overview-monthly-payments',
  'savings-overview-spendings',
  'savings-overview-spending-total',
];

String _stage = 'configuration';
final _checks = <String, bool>{};
final _out = <String, Object?>{};
final _notes = <String, Object?>{};
bool _reportEnabled = false;
late final Map<String, dynamic> _input;
final _http = http.Client();

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Android savings journey $_phase', (tester) async {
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
        case 'savings':
          await _savings(tester);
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
      fail('Savings phase $_phase failed at $_stage: ${_notes['error']}');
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
    displayName: 'Savings journey $_runId',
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
  await _enterLabel(tester, 'Budget name', 'Savings journey $_runId');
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
  final food = budget.newId();
  await budget.edit(
    entity: EntityKind.category,
    id: food,
    fields: {'groupId': group, 'name': 'Food', 'order': 0, 'archived': false},
  );
  await budget.addTransaction(
    kind: 'expense',
    amount: const Money(8765),
    accountId: budget.view.accounts.single.id,
    date: '${budget.currentMonth}-01',
    categoryId: food,
    payee: 'Savings grocer',
  );
  _out['month'] = budget.currentMonth;
  _out['opCount'] = budget.operations.length;
}

Future<void> _savings(WidgetTester tester) async {
  await _requireUnreachable();
  _reach('cold-start');
  await app.main();
  await _waitFor(tester, find.byType(BudgetHome));
  final budget = _budget(tester);
  _currency = budget.view.currency;
  final month = budget.currentMonth;
  _require('sameMonth', month == _input['month']);
  final year = int.parse(month.substring(0, 4));
  final m = int.parse(month.substring(5, 7));
  await _openSavings(tester, budget);
  _require('savingsEmpty', budget.savings.income.isEmpty);

  _reach('income');
  await _tapKey(tester, 'savings-tab-income');
  await _tapKey(tester, 'savings-add-income');
  await _enter(tester, 'amount', '0');
  await _tapKey(tester, 'savings-save');
  await _waitFor(tester, find.textContaining('not_positive'));
  _checks['invalidAmountRejected'] = budget.savings.income.isEmpty;
  await _enter(tester, 'amount', '4200.00');
  await _tapKey(tester, 'savings-save');
  await _waitUntil(tester, () => budget.savings.income.length == 1);
  await _tapKey(tester, 'savings-add-income');
  await _enter(tester, 'custom-source', 'RRSP matching');
  await _enter(tester, 'amount', '150');
  await _tapKey(tester, 'savings-save');
  await _waitUntil(tester, () => budget.savings.income.length == 2);
  _require(
    'matchOutOfCashFlow',
    budget.savings.income.any(
      (e) => e.sourceType == 'rrsp_matching' && e.excludedFromCashflow,
    ),
  );

  _reach('monthly-payments');
  // RN: the Overview Spending card's "Monthly payments" row (U6).
  await _tapKey(tester, 'savings-tab-overview');
  await _tapKey(tester, 'savings-overview-monthly-payments-open');
  await _waitFor(tester, find.byKey(const ValueKey('savings-recurring-total')));
  await _tapKey(tester, 'savings-add-recurring');
  await _enter(tester, 'label', 'Rent');
  await _enter(tester, 'amount', '1500');
  await _enter(tester, 'day', '1');
  await _tapKey(tester, 'savings-save');
  await _waitUntil(tester, () => budget.savings.recurring.length == 1);
  await _tapKey(tester, 'savings-apply-recurring');
  await _waitUntil(tester, () => budget.savings.spending.length == 1);
  await _tapKey(tester, 'savings-apply-recurring');
  await _waitFor(tester, find.text('Applied 0, already there 1'));
  _out['recurringUi'] = _textOf(tester, 'savings-recurring-total');
  _require(
    'recurringTotal',
    _out['recurringUi'] ==
        _money(recurringPayments(budget.savings, year: year, month: m).total),
  );
  await tester.pageBack();
  await _settle(tester, const Duration(milliseconds: 600));

  _reach('goal');
  await _tapKey(tester, 'savings-tab-goals');
  await _tapKey(tester, 'savings-add-goal');
  await _enter(tester, 'name', 'Trip');
  await _enter(tester, 'target', '1200');
  await _enter(tester, 'current', '200');
  await _enter(tester, 'allocation', '100');
  await _tapKey(tester, 'savings-save');
  await _waitUntil(tester, () => budget.savings.goals.length == 1);

  _reach('target');
  await _tapKey(tester, 'savings-tab-projection');
  await _scrollTo(tester, 'savings-projection-month-$m');
  await _tapKey(tester, 'savings-projection-month-$m');
  await _enter(tester, 'target', '1000');
  await _tap(
    tester,
    find
        .ancestor(
          of: find.text('Save'),
          matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
        )
        .first,
  );
  await _waitUntil(tester, () => budget.savings.targets[month] == 100000);

  _reach('import');
  // RN: Income → "Import (AI)" opens in the income scope; this journey
  // imports bills too, so it widens the scope to Everything (U6).
  await _tapKey(tester, 'savings-tab-income');
  await _tapKey(tester, 'savings-income-ai-import');
  await _tap(tester, find.byType(DropdownButton<SavingsImportScope>));
  await _tap(tester, find.text('Everything').hitTestable());
  await _enter(tester, 'import-text', 'Phone bill 45.00\nCoffee 4.50');
  await _tapKey(tester, 'savings-import-analyze');
  await _waitFor(tester, find.text('Coffee'));
  _require('draftNotPersisted', budget.savings.recurring.length == 1);
  await _tapKey(tester, 'savings-import-confirm');
  await _waitUntil(tester, () => budget.savings.recurring.length == 2);
  _require(
    'importedRows',
    budget.savings.spending.length == 2 &&
        budget.savings.recurring.any((p) => p.source == 'ai_import'),
  );

  _reach('agreement');
  final values = await _collect(tester, budget, year, m);
  _out['values'] = values;
  _out['ledgerSha256'] = await _sha256(
    BudgetState.fold(budget.operations).fingerprint,
  );
  _out['opIds'] = _ids(budget);
}

Future<void> _restart(WidgetTester tester) async {
  await _requireUnreachable();
  _reach('cold-start');
  _notes['pid'] = pid;
  await app.main();
  await _waitFor(tester, find.byType(BudgetHome));
  final budget = _budget(tester);
  _require(
    'restoredWithoutSignIn',
    find.widgetWithText(FilledButton, 'Sign in').evaluate().isEmpty,
  );
  _require(
    'ledgerDurable',
    await _sha256(BudgetState.fold(budget.operations).fingerprint) ==
        _input['ledgerSha256'],
  );
  _require(
    'opIdsDurable',
    canonicalJson(_ids(budget)) == canonicalJson(_input['opIds']),
  );
  _currency = budget.view.currency;
  final month = budget.currentMonth;
  final year = int.parse(month.substring(0, 4));
  final m = int.parse(month.substring(5, 7));
  await _openSavings(tester, budget);
  final values = await _collect(tester, budget, year, m);
  _out['values'] = values;
  _require(
    'figuresDurable',
    canonicalJson(values) == canonicalJson(_input['values']),
  );
  _out['ledgerSha256'] = _input['ledgerSha256'];
}

// ------------------------------------------------------------- agreement --

/// Reads every compared figure off the screens and checks it against the
/// live projection and a fresh fold of the persisted operation log.
Future<Map<String, Object?>> _collect(
  WidgetTester tester,
  BudgetController budget,
  int year,
  int month,
) async {
  final period = monthKey(year, month);
  final persisted = SavingsLedger.from(
    BudgetState.fold(budget.operations).view,
    currentMonth: budget.currentMonth,
  );
  final live = budget.savings;
  final o = savingsOverview(live, year, month);
  final p = savingsOverview(persisted, year, month);
  final expected = {
    'savings-overview-net': o.netSavings,
    'savings-overview-cash-flow': o.cashFlow,
    'savings-overview-ytd': o.ytdNet,
    'savings-overview-ytd-cash-flow': o.ytdCashFlow,
    'savings-overview-income-total': o.income.total,
    'savings-overview-monthly-payments': o.monthlyPayments,
    'savings-overview-spendings': o.spendings,
    'savings-overview-spending-total': o.spendingTotal,
  };
  _require(
    'persistedOverview',
    p.netSavings == o.netSavings && p.ytdNet == o.ytdNet,
  );
  _require(
    'spendingsIsDashboardSpent',
    o.spendings == budget.summary(period).totals.spent.minor,
  );
  _require(
    'monthlyPaymentsIsRecurringTotal',
    o.monthlyPayments ==
        recurringPayments(live, year: year, month: month).total,
  );
  _require(
    'netIsIncomeLessSpending',
    o.netSavings == o.income.total - o.monthlyPayments - o.spendings,
  );
  _require(
    'historyRowIsOverview',
    yearHistory(live, year).months[month - 1].net == o.netSavings,
  );

  await _tapKey(tester, 'savings-tab-overview');
  final ui = <String, String>{};
  for (final key in _overviewKeys) {
    await _scrollTo(tester, key);
    ui[key] = _textOf(tester, key);
    // RN whole-unit format; the exact amounts are asserted on [expected].
    _require('ui-$key', ui[key] == _rn(expected[key]!));
  }

  await _tapKey(tester, 'savings-tab-projection');
  final projection = budget.savingsProjectionFor(year);
  final persistedProjection = savingsProjection(
    persisted,
    year,
    nowYear: year,
    nowMonth: month,
  );
  _require(
    'persistedProjection',
    persistedProjection.projectedYearEnd == projection.projectedYearEnd &&
        persistedProjection.actualToDate == projection.actualToDate,
  );
  _require(
    'projectionMonthIsHistory',
    projection.months[month - 1].actualNet == o.netSavings,
  );
  _require(
    'targetGraded',
    projection.months[month - 1].targetCents == 100000 &&
        projection.months[month - 1].goalHit == (o.netSavings >= 100000),
  );
  await _scrollTo(tester, 'savings-projection-year-end');
  await _scrollTo(tester, 'savings-projection-to-date');
  ui['savings-projection-year-end'] = _textOf(
    tester,
    'savings-projection-year-end',
  );
  ui['savings-projection-to-date'] = _textOf(
    tester,
    'savings-projection-to-date',
  );
  _require(
    'ui-projection',
    ui['savings-projection-year-end'] == _rn(projection.projectedYearEnd) &&
        ui['savings-projection-to-date'] == _rn(projection.actualToDate),
  );

  // RN: Previous years lives under More → Insights, not on Savings (U6).
  await _shell.more(tester, 'settings-row-budget-year-history');
  await _waitFor(tester, find.byType(SavingsHistoryPage));
  // The history ListView builds lazily: the totals sit below twelve month
  // rows, off screen on a phone, so scroll them into the tree first.
  await _scrollTo(
    tester,
    'savings-history-total-net',
    scrollable: find.descendant(
      of: find.byType(SavingsHistoryPage),
      matching: find.byType(Scrollable),
    ),
  );
  ui['savings-history-total-net'] = _textOf(
    tester,
    'savings-history-total-net',
  );
  _require(
    'ui-history',
    ui['savings-history-total-net'] ==
        _money(yearHistory(live, year).totals.net),
  );
  await tester.pageBack();
  await _settle(tester, const Duration(milliseconds: 600));
  await _shell.tab(tester, 'Savings');
  await _tapKey(tester, 'savings-tab-overview');
  return {
    'ui': ui,
    'domain': {
      ...expected,
      'projectedYearEnd': projection.projectedYearEnd,
      'actualToDate': projection.actualToDate,
      'goals': live.goals.length,
      'income': live.income.length,
      'recurring': live.recurring.length,
      'spending': live.spending.length,
    },
  };
}

// ---------------------------------------------------------------- helpers --

String _currency = 'CAD';
String _money(int minor) =>
    formatMinor(minor, _currency, displayCurrency: _currency);
String _rn(int minor) =>
    formatMinor(minor, _currency, displayCurrency: _currency);

BudgetController _budget(WidgetTester tester) => tester
    .widget<BudgetHome>(find.byType(BudgetHome, skipOffstage: false))
    .controller;

List<String> _ids(BudgetController budget) =>
    budget.operations.map((op) => op.opId).toList()..sort();

Future<void> _openSavings(WidgetTester tester, BudgetController budget) async {
  _reach('open-savings');
  // The real entry point: BudgetHome's "Savings" navigation destination.
  await _shell.tab(tester, 'Savings');
  _require(
    'savingsPageOnController',
    tester.widget<SavingsPage>(find.byType(SavingsPage)).controller == budget,
  );
  await _waitFor(tester, find.byKey(const ValueKey('savings-period-label')));
}

String _textOf(WidgetTester tester, String key) =>
    tester.widget<Text>(find.byKey(ValueKey(key))).data ?? '';

/// Brings the row keyed [key] on screen. A row only in the cache extent is
/// built but offstage for finders, so it is always ensured visible.
Future<void> _scrollTo(
  WidgetTester tester,
  String key, {
  Finder? scrollable,
}) async {
  final target = find.byKey(ValueKey(key), skipOffstage: false);
  if (target.evaluate().isEmpty) {
    final list =
        (scrollable ??
                find.descendant(
                  of: find.byKey(const ValueKey('savings-list')),
                  matching: find.byType(Scrollable),
                ))
            .first;
    // The list keeps its offset across Savings tabs: rows above it are not
    // built, so scan from the top.
    tester.state<ScrollableState>(list).position.jumpTo(0);
    await tester.pump();
    if (target.evaluate().isEmpty) {
      await tester.scrollUntilVisible(
        find.byKey(ValueKey(key)),
        200,
        scrollable: list,
      );
    }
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

const _shell = ShellNav(_tap, _settle);
