// AC-PENSION-01 (SB-PENSION-1, SB-BUD-1): Android pension journey on one
// emulator, run phase by phase by scripts/e2e/pension_journey.py.
//
// Phases (each a fresh app process started with the production app.main):
//   setup    online: register (API fixture), sign in and create the budget in
//            the normal UI.
//   pension  offline: open the Pension page and, in its UI, set RRSP room for
//            "You", reject a zero contribution (nothing written), add a TFSA
//            contribution with an employer match for "You" and an RRSP
//            contribution for "Partner", set a monthly RRSP amount (written on
//            re-open), edit January in the months sheet (backfill), set a
//            percent goal and try a pasted statement import (draft → owner →
//            confirm, refused with nothing written as RN does for a
//            balance-only draft). Every figure read off the Room and
//            Contributions tabs and the per-member totals must equal the
//            domain projection of the live controller AND of a fresh fold of
//            the persisted operation log; member totals must sum to the
//            household totals and to the per-member transaction sums.
//   restart  offline cold start: the same screens show the same figures and
//            the ledger fingerprint digest and op ids are unchanged.
//
// PensionPage is pushed over BudgetHome by the test: BudgetHome has no
// Pension entry yet (the integrator wires it; RN places it as the "Pension"
// budget sub-view, BudgetScreen.tsx:281, 552-553).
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
import 'package:symply_budget_flutter/pension/pension_actions.dart';
import 'package:symply_budget_flutter/pension/pension_page.dart';
import 'package:symply_budget_flutter/ui_kit/format.dart';
import 'package:symply_budget_flutter/vault/local_account.dart';

const _runId = String.fromEnvironment('SYMPLY_E2E_RUN_ID');
const _phase = String.fromEnvironment('SYMPLY_E2E_PHASE');
const _device = String.fromEnvironment('SYMPLY_E2E_DEVICE');
const _endpoint = String.fromEnvironment('SYMPLY_AUTH_API_BASE_URL');
const _inputEncoded = String.fromEnvironment('SYMPLY_E2E_INPUT');

final _validId = RegExp(r'^[a-z0-9-]{6,24}$').hasMatch(_runId);
final _email = 'pension-journey-$_runId@example.test';
final _password = 'Gate-Only88!$_runId-7sVqP'; // Synthetic only.

/// A second household member for ownership (synthetic roster entry).
const _partner = '00000000-0000-4000-8000-00000000beef';

String _stage = 'configuration';
final _checks = <String, bool>{};
final _out = <String, Object?>{};
final _notes = <String, Object?>{};
bool _reportEnabled = false;
late final Map<String, dynamic> _input;
final _http = http.Client();

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Android pension journey $_phase', (tester) async {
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
        case 'pension':
          await _pension(tester);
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
      fail('Pension phase $_phase failed at $_stage: ${_notes['error']}');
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
    displayName: 'Pension journey $_runId',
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
  await _enterLabel(tester, 'Budget name', 'Pension journey $_runId');
  await _tap(tester, find.widgetWithText(FilledButton, 'Create budget'));
  await _waitFor(tester, find.byType(BudgetHome));
  final budget = _budget(tester);
  _require('emptyPension', budget.pension.accounts.isEmpty);
  _out['month'] = budget.currentMonth;
  _out['opCount'] = budget.operations.length;
}

Future<void> _pension(WidgetTester tester) async {
  await _requireUnreachable();
  _reach('cold-start');
  await app.main();
  await _waitFor(tester, find.byType(BudgetHome));
  final budget = _budget(tester);
  _currency = budget.view.currency;
  final month = budget.currentMonth;
  _require('sameMonth', month == _input['month']);
  final year = int.parse(month.substring(0, 4));
  _require('limitsConfigured', savingsLimits.containsKey(year));
  final me = budget.memberId;
  await _openPension(tester, budget);
  _require('pensionEmpty', budget.pension.accounts.isEmpty);

  _reach('room');
  await _tapKey(tester, 'pension-tab-room');
  await _tapKey(tester, 'pension-room-add');
  await _tapKey(tester, 'pension-entry-member-$me');
  await _tapKey(tester, 'pension-entry-type-rrsp');
  await _enter(tester, 'primary', '5000');
  await _tapKey(tester, 'pension-save');
  await _waitUntil(
    tester,
    () => budget.pension.memberLine(me, 'rrsp')?.startingRoom == 500000,
  );

  _reach('contribution');
  await _tapKey(tester, 'pension-tab-contributions');
  await _tapKey(tester, 'pension-contribution-add');
  await _tapKey(tester, 'pension-entry-member-$me');
  await _tapKey(tester, 'pension-entry-type-tfsa');
  await _enter(tester, 'primary', '0');
  final before = budget.operations.length;
  await _tapKey(tester, 'pension-save');
  await _waitFor(tester, find.textContaining('not_positive'));
  _checks['invalidAmountRejected'] = budget.operations.length == before;
  await _enter(tester, 'primary', '300');
  await _tapKey(tester, 'pension-entry-employer-toggle');
  await _tapKey(tester, 'pension-save');
  await _waitUntil(tester, () => budget.pension.transactions.length == 2);
  await _tapKey(tester, 'pension-contribution-add');
  await _tapKey(tester, 'pension-entry-member-$_partner');
  await _tapKey(tester, 'pension-entry-type-rrsp');
  await _enter(tester, 'primary', '150');
  await _tapKey(tester, 'pension-save');
  await _waitUntil(tester, () => budget.pension.transactions.length == 3);

  _reach('recurring');
  await _tapKey(tester, 'pension-recurring-add');
  await _tapKey(tester, 'pension-entry-member-$me');
  await _tapKey(tester, 'pension-entry-type-rrsp');
  await _enter(tester, 'primary', '100');
  // No match yet, so the separate employer amount is shown
  // (PensionEntrySheet.tsx:153-156).
  await _enter(tester, 'employer', '50');
  await _tapKey(tester, 'pension-save');
  await _waitUntil(
    tester,
    () => budget.pension.memberLine(me, 'rrsp')?.employerMatch == 5000,
  );
  // Re-opening writes the due legs (localRegisteredApi.ts:263).
  await _tap(tester, find.byTooltip('Back'));
  await _settle(tester, const Duration(milliseconds: 600));
  await _openPension(tester, budget);
  await _waitUntil(tester, () => budget.pension.pendingRegular.isEmpty);

  _reach('backfill');
  final rrsp = budget.pension.memberLine(me, 'rrsp')!.id;
  await _tapKey(tester, 'pension-tab-contributions');
  await _scrollTo(tester, 'pension-contribution-edit-months-$rrsp');
  await _tapKey(tester, 'pension-contribution-edit-months-$rrsp');
  await _enter(tester, 'self-1', '80');
  await _enter(tester, 'employer-1', '40');
  await _tapKey(tester, 'pension-backfill-save');
  await _waitUntil(
    tester,
    () =>
        budget.pensionMemberMonthly(me, 'rrsp', year)[0] ==
        (month: 1, self: 8000, employer: 4000),
  );

  _reach('goal');
  await _tapKey(tester, 'pension-tab-goals');
  await _tapKey(tester, 'pension-goal-add');
  await _tapKey(tester, 'pension-entry-member-$me');
  await _tapKey(tester, 'pension-entry-type-rrsp');
  await _tapKey(tester, 'pension-entry-goalmode-percent');
  await _enter(tester, 'primary', '50');
  await _tapKey(tester, 'pension-save');
  await _waitUntil(
    tester,
    () => budget.pension.memberLine(me, 'rrsp')?.annualGoalPct == 50,
  );

  _reach('import');
  final beforeImport = budget.operations.length;
  await _tap(tester, find.byTooltip('Import'));
  await _enter(tester, 'import-text', 'RRSP statement\nRRSP 12,345.67');
  await _tapKey(tester, 'pension-import-analyze');
  await _waitFor(tester, find.byKey(const ValueKey('pension-import-draft-0')));
  _require('draftNotPersisted', budget.operations.length == beforeImport);
  await _tapKey(tester, 'pension-import-member-0-$_partner');
  await _tapKey(tester, 'pension-import-confirm');
  await _waitFor(tester, find.textContaining('Nothing to add'));
  _require(
    'balanceOnlyImportRefused',
    budget.operations.length == beforeImport,
  );
  await tester.pageBack();
  await _settle(tester, const Duration(milliseconds: 600));

  _reach('agreement');
  final values = await _collect(tester, budget, year);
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
  final year = int.parse(budget.currentMonth.substring(0, 4));
  await _openPension(tester, budget);
  await _settle(tester, const Duration(milliseconds: 600));
  _require(
    'openWritesNothing',
    canonicalJson(_ids(budget)) == canonicalJson(_input['opIds']),
  );
  final values = await _collect(tester, budget, year);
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
) async {
  final live = budget.pension;
  final persisted = PensionLedger.from(
    BudgetState.fold(budget.operations).view,
    currentMonth: budget.currentMonth,
  );
  final o = projectOverview(live, year);
  final p = projectOverview(persisted, year);
  final me = budget.memberId;
  _require(
    'persistedOverview',
    p.totals.balance == o.totals.balance &&
        p.totals.contributed == o.totals.contributed &&
        p.totals.roomRemaining == o.totals.roomRemaining &&
        p.groups.length == o.groups.length,
  );
  // Ownership: member groups add up to the household and to the rows.
  var balance = 0, contributed = 0;
  for (final g in o.groups) {
    balance += g.totals.balance;
    contributed += g.totals.contributed;
    _require(
      'groupOwnsItsAccounts',
      g.accounts.every((r) => r.account.memberId == g.memberId),
    );
  }
  _require('membersSumToHousehold', balance == o.totals.balance);
  _require('contributedSumToHousehold', contributed == o.totals.contributed);
  final byMember = contributionsByMember(live, year);
  _require(
    'transactionsAgreeWithGroups',
    o.groups.every((g) => (byMember[g.memberId] ?? 0) == g.totals.contributed),
  );
  _require(
    'ownersAreMeAndPartner',
    o.groups.map((g) => g.memberId).toSet().containsAll({me, _partner}),
  );
  // RN PensionRoomView/ContributionsView rows (no household totals card):
  // each row's figures must equal the domain line.
  final expected = <String, String>{
    for (final r in o.lines())
      if ((r.account.startingRoom ?? 0) > 0) ...{
        'pension-room-${r.account.id}': r.result.roomRemaining < 0
            ? '${_money(-r.result.roomRemaining)} over your room'
            : '${_money(r.result.roomRemaining)} room remaining',
      },
  };
  final contributedUi = <String, String>{
    for (final r in contributionLines(o)) ...{
      'pension-contributed-${r.account.id}': _money(
        r.result.usedSelf + r.result.usedEmployer,
      ),
      'pension-split-${r.account.id}': r.result.usedEmployer > 0
          ? 'You ${_money(r.result.usedSelf)} · Employer '
                '${_money(r.result.usedEmployer)}'
          : 'You ${_money(r.result.usedSelf)}',
    },
  };

  await _scope(tester, 'all');
  await _tapKey(tester, 'pension-tab-room');
  final ui = <String, String>{};
  for (final e in expected.entries) {
    await _scrollTo(tester, e.key);
    ui[e.key] = _textOf(tester, e.key);
    _require('ui-${e.key}', ui[e.key] == e.value);
  }
  await _tapKey(tester, 'pension-tab-contributions');
  for (final e in contributedUi.entries) {
    await _scrollTo(tester, e.key);
    ui[e.key] = _textOf(tester, e.key);
    _require('ui-${e.key}', ui[e.key] == e.value);
  }
  _require(
    'uiNoCodeStyleMoney',
    find.textContaining('$_currency ').evaluate().isEmpty,
  );
  // One member's scope shows exactly that member's rows.
  await _scope(tester, _partner);
  final scoped = contributionLines(o, memberId: _partner, all: false);
  for (final r in scoped) {
    await _scrollTo(tester, 'pension-row-${r.account.id}');
  }
  ui['partner-scope-rows'] = '${scoped.length}';
  _require(
    'ui-partner-scope',
    scoped.isNotEmpty &&
        _textOf(tester, 'pension-member-switcher-title') != 'Everyone' &&
        contributionLines(o)
            .where((r) => r.account.memberId != _partner)
            .every(
              (r) => find
                  .byKey(
                    ValueKey('pension-row-${r.account.id}'),
                    skipOffstage: false,
                  )
                  .evaluate()
                  .isEmpty,
            ),
  );
  await _scope(tester, 'all');
  return {
    'ui': ui,
    'domain': {
      ...expected,
      ...contributedUi,
      'contributed': o.totals.contributed,
      'goalPct': o.totals.goalPct,
      'accounts': live.accounts.length,
      'transactions': live.transactions.length,
    },
  };
}

// ---------------------------------------------------------------- helpers --

String _currency = 'CAD';

/// RN formatBudgetCurrency (the Pension views): whole units, symbol first.
String _money(int minor) =>
    formatMinor(minor, _currency, displayCurrency: _currency);

/// PensionMemberSwitcher.tsx: open the header switcher, pick a scope.
Future<void> _scope(WidgetTester tester, String member) async {
  await _tapKey(tester, 'pension-member-switcher-trigger');
  await _tapKey(tester, 'pension-member-$member');
}

BudgetController _budget(WidgetTester tester) => tester
    .widget<BudgetHome>(find.byType(BudgetHome, skipOffstage: false))
    .controller;

List<String> _ids(BudgetController budget) =>
    budget.operations.map((op) => op.opId).toList()..sort();

Future<void> _openPension(WidgetTester tester, BudgetController budget) async {
  _reach('open-pension');
  // BudgetHome has no Pension entry yet; push the page over it on the same
  // controller (see the header).
  unawaited(
    Navigator.of(tester.element(find.byType(BudgetHome))).push(
      MaterialPageRoute<void>(
        builder: (_) => PensionPage(
          controller: budget,
          members: {budget.memberId: 'You', _partner: 'Partner'},
        ),
      ),
    ),
  );
  await _waitFor(tester, find.byKey(const ValueKey('pension-year-label')));
  _require(
    'pensionPageOnController',
    tester.widget<PensionPage>(find.byType(PensionPage)).controller == budget,
  );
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
                  of: find.byKey(const ValueKey('pension-list')),
                  matching: find.byType(Scrollable),
                ))
            .first;
    // The list keeps its offset across Pension tabs: rows above it are not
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
