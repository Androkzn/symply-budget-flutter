// AC-UI-01 (SB-QUALITY-1): Android UI quality journey on one emulator, run
// phase by phase by scripts/e2e/ui_quality_journey.py. The host sets the
// system font scale (2.0) and dark mode (`cmd uimode night`) between phases;
// the app follows them like any member's device.
//
// Phases (each a fresh app process started with the production app.main):
//   setup       online, light: register (API fixture); sign-in and budget
//               creation screens inspected; budget created and seeded in the
//               normal UI (account, category, expense).
//   tour-light  offline, light, font scale 2.0: every critical screen.
//   tour-dark   offline, dark, font scale 2.0: every critical screen, then
//               sign out and an offline sign-in attempt (error message).
//
// Every screen: no framework errors (overflow/render), Flutter's Android/iOS
// tap target, labeled tap target and text contrast guidelines, a label on
// every interactive semantics node (TalkBack-style, `tester.ensureSemantics`),
// and a PNG of the frame saved for the host to pull.
//
// flutter test integration_test/android_ui_quality_test.dart -d <emulator> \
//   --no-uninstall --dart-define=SYMPLY_AUTH_API_BASE_URL=http://127.0.0.1:18080/v1 \
//   --dart-define=SYMPLY_E2E_RUN_ID=<run> --dart-define=SYMPLY_E2E_PHASE=<p> \
//   --dart-define=SYMPLY_E2E_DEVICE=<avd> --dart-define=SYMPLY_E2E_INPUT=<b64>
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'support/email_sign_in.dart';

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:symply_budget_flutter/auth/session_store.dart';
import 'package:symply_budget_flutter/auth/spring_auth_api.dart';
import 'package:symply_budget_flutter/backup/backup_page.dart';
import 'package:symply_budget_flutter/budget_ui/budget_home.dart';
import 'package:symply_budget_flutter/budget_ui/spending_list_page.dart';
import 'package:symply_budget_flutter/data/data_controls.dart';
import 'package:symply_budget_flutter/domain/budget_controller.dart';
import 'package:symply_budget_flutter/households/join_page.dart';
import 'package:symply_budget_flutter/main.dart' as app;
import 'package:symply_budget_flutter/planning/planning_page.dart';
import 'package:symply_budget_flutter/ui_kit/shell.dart' show SbTabBar;
import 'package:symply_budget_flutter/vault/local_account.dart';

import 'support/shell_nav.dart';
import '../test/ui_quality/quality_harness.dart' show qualityFindings;

const _runId = String.fromEnvironment('SYMPLY_E2E_RUN_ID');
const _phase = String.fromEnvironment('SYMPLY_E2E_PHASE');
const _device = String.fromEnvironment('SYMPLY_E2E_DEVICE');
const _endpoint = String.fromEnvironment('SYMPLY_AUTH_API_BASE_URL');
const _inputEncoded = String.fromEnvironment('SYMPLY_E2E_INPUT');

final _validId = RegExp(r'^[a-z0-9-]{6,24}$').hasMatch(_runId);
final _email = 'ui-quality-$_runId@example.test';
final _password = 'Gate-Only88!$_runId-7uQz'; // Synthetic only.

String _stage = 'configuration';
final _checks = <String, bool>{};
final _out = <String, Object?>{};
final _notes = <String, Object?>{};
final _screens = <String, Object?>{};
final _errors = <FlutterErrorDetails>[];
bool _reportEnabled = false;
late final Map<String, dynamic> _input;
final _http = http.Client();

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Android UI quality journey $_phase', (tester) async {
    final previous = FlutterError.onError;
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
      _out['screens'] = _screens;
      _out['platform'] = _platform(tester);
      _require(
        'systemTextScale',
        (tester.platformDispatcher.textScaleFactor -
                    (_input['textScale'] as num? ?? 1))
                .abs() <
            0.01,
      );
      _require(
        'systemBrightness',
        tester.platformDispatcher.platformBrightness.name ==
            (_input['brightness'] ?? 'light'),
      );
      // Overflow and render errors are findings of the screen they occur on.
      FlutterError.onError = _errors.add;
      switch (_phase) {
        case 'setup':
          await _setup(tester);
        case 'tour-light':
          await _tour(tester, signOut: false);
        case 'tour-dark':
          await _tour(tester, signOut: true);
        default:
          _require('knownPhase', false);
      }
      FlutterError.onError = previous;
      _require('allScreensClean', _screens.values.every(_clean));
      _require('allChecks', _checks.values.every((value) => value));
      _stage = 'assertions-complete';
      await _report('PASS');
    } catch (error) {
      FlutterError.onError = previous;
      _notes['error'] = error is _GateFailure
          ? error.check
          : error.runtimeType.toString();
      if (error is! _GateFailure) _notes['errorText'] = _clip('$error');
      await _report('FAIL');
      fail('UI quality phase $_phase failed at $_stage: ${_notes['error']}');
    }
  }, timeout: const Timeout(Duration(minutes: 20)));
}

bool _clean(Object? screen) =>
    screen is Map && (screen['findings'] as List).isEmpty;

Map<String, Object?> _platform(WidgetTester tester) {
  final view = tester.view;
  return {
    'textScale': tester.platformDispatcher.textScaleFactor,
    'brightness': tester.platformDispatcher.platformBrightness.name,
    'logicalSize': [
      (view.physicalSize.width / view.devicePixelRatio).round(),
      (view.physicalSize.height / view.devicePixelRatio).round(),
    ],
    'devicePixelRatio': view.devicePixelRatio,
  };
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
    displayName: 'UI quality $_runId',
  );
  _out['userId'] = user.id;
  _checks['registered'] = true;
  _reach('sign-in');
  await app.main();
  await _waitFor(tester, find.byKey(const Key('auth-sign-in-email')));
  await _inspect(tester, 'sign-in');
  await openEmailSignIn(tester);
  await _inspect(tester, 'sign-in-email');
  await _enterLabel(tester, 'Email', _email);
  await _enterLabel(tester, 'Password', _password);
  await _tap(tester, find.widgetWithText(FilledButton, 'Sign in'));
  await _waitFor(tester, find.text('Welcome to Symply Budget'));
  await _inspect(tester, 'welcome');
  _reach('create-budget');
  await _tap(tester, find.widgetWithText(FilledButton, 'Continue'));
  await _waitFor(tester, find.text('Create your budget'));
  await _inspect(tester, 'vault-create');
  await _enterLabel(tester, 'Budget name', 'UI quality $_runId');
  await _tap(tester, find.widgetWithText(FilledButton, 'Create budget'));
  await _waitFor(tester, find.byType(BudgetHome));
  _reach('seed');
  await _tapLabel(tester, 'Add account');
  await _enterKey(tester, 'name', 'Chequing');
  await _enterKey(tester, 'amount', '1000.00');
  await _save(tester);
  await _tapLabel(tester, 'Add category');
  await _enterKey(tester, 'name', 'Groceries');
  await _save(tester);
  await _homeTab(tester, 'Spending');
  await _openAddTransaction(tester);
  await _waitFor(tester, find.byKey(const ValueKey('field-amount')));
  await _choose(tester, 'Account', 'Chequing');
  await _choose(tester, 'Category', 'Groceries');
  await _enterKey(tester, 'amount', '40.00');
  await _enterKey(tester, 'payee', 'Corner store');
  await _save(tester);
  _require('seeded', _budget(tester).view.transactions.length == 1);
  await _waitUntil(tester, () => !_budget(tester).saving);
  await _settle(tester, const Duration(seconds: 1));
}

Future<void> _tour(WidgetTester tester, {required bool signOut}) async {
  await _requireUnreachable();
  _reach('cold-start');
  _notes['pid'] = pid;
  await app.main();
  await _waitFor(tester, find.byType(BudgetHome));
  _require(
    'restoredWithoutSignIn',
    find.widgetWithText(FilledButton, 'Sign in').evaluate().isEmpty,
  );

  await _homeTab(tester, 'Dashboard');
  await _inspect(tester, 'dashboard');
  await _homeTab(tester, 'Spending');
  await _inspect(tester, 'spending');
  // AC-UI-PARITY-DIALOGS D1: the RN add-actions sheet itself.
  await _tap(tester, find.byKey(const ValueKey('budget-add-menu')));
  await _waitFor(tester, find.byKey(const ValueKey('add-sheet-transaction')));
  await _inspect(tester, 'add-sheet');
  await _tap(tester, find.byKey(const ValueKey('add-sheet-transaction')));
  await _waitFor(tester, find.byKey(const ValueKey('field-amount')));
  await _inspect(tester, 'add-transaction');
  await _back(tester, () => find.byKey(const ValueKey('field-amount')));
  await _tap(
    tester,
    find.byWidgetPredicate(
      (w) => w is Tooltip && (w.message ?? '').startsWith('Edit Corner store'),
    ),
  );
  await _waitFor(tester, find.text('Edit transaction'));
  await _inspect(tester, 'edit-transaction');
  final returnRow = find.byKey(const ValueKey('budget-item-return'));
  if (returnRow.evaluate().isNotEmpty) {
    await _tap(tester, returnRow);
    await _waitFor(tester, find.byKey(const ValueKey('budget-return-summary')));
    await _inspect(tester, 'return-sheet');
    await _back(
      tester,
      () => find.byKey(const ValueKey('budget-return-summary')),
    );
  }
  await _back(tester, () => find.text('Edit transaction'));
  await _tap(tester, find.byKey(const ValueKey('spending-see-all')));
  await _waitFor(tester, find.byType(SpendingListPage));
  await _inspect(tester, 'spending-list');
  await _back(tester, () => find.byType(SpendingListPage));

  await _homeTab(tester, 'Planning');
  await _inspect(tester, 'home-planning');
  await _shell.settings(tester, 'budget-settings-monthly-caps-link');
  await _waitFor(tester, find.byType(PlanningPage));
  await _tap(
    tester,
    find.descendant(of: find.byType(TabBar), matching: find.text('Overview')),
  );
  await _settle(tester, const Duration(milliseconds: 800));
  await _inspect(tester, 'planning-overview');
  await _tap(
    tester,
    find.descendant(
      of: find.byType(TabBar),
      matching: find.text('All planned'),
    ),
  );
  await _settle(tester, const Duration(milliseconds: 800));
  await _inspect(tester, 'planning-all-planned');
  await _back(tester, () => find.byType(PlanningPage));

  await _homeTab(tester, 'Wishes');
  await _inspect(tester, 'wishes');
  await _homeTab(tester, 'Savings');
  await _inspect(tester, 'savings');
  await _homeTab(tester, 'Pension');
  await _inspect(tester, 'pension');
  await _homeTab(tester, 'Dashboard');

  _reach('households');
  await _homeTab(tester, 'More');
  await _inspect(tester, 'more');
  await _tap(
    tester,
    find.byKey(const ValueKey('settings-row-household-members')),
  );
  await _waitFor(tester, find.text('Join a household'));
  await _inspect(tester, 'households');
  await _tap(tester, find.byKey(const Key('households-join')));
  await _waitFor(tester, find.byType(JoinHouseholdPage));
  await _inspect(tester, 'join');
  await _enter(tester, find.byKey(const Key('join-code')), 'ABCD2345');
  await _tap(tester, find.byKey(const Key('join-submit')));
  // The confirmation dialog has its own "Join" button over the page's one.
  await _waitFor(tester, find.byKey(const Key('join-confirm')));
  await _tap(
    tester,
    find.descendant(
      of: find.byKey(const Key('join-confirm')),
      matching: find.widgetWithText(FilledButton, 'Join'),
    ),
  );
  await _waitFor(tester, find.byKey(const Key('join-error')));
  _out['joinOfflineMessage'] = tester
      .widget<Text>(find.byKey(const Key('join-error')))
      .data;
  await _inspect(tester, 'join-offline-error');
  await _back(tester, () => find.byType(JoinHouseholdPage));
  await _back(tester, () => find.text('Join a household'));

  _reach('backup');
  await _shell.profile(tester, 'budget-settings-backup-link');
  await _waitFor(tester, find.byType(BackupPage));
  await _waitFor(tester, find.byKey(const ValueKey('backup-now')));
  await _inspect(tester, 'backup');
  await _back(tester, () => find.byType(BackupPage));

  _reach('data');
  await _shell.profile(tester, 'profile-delete-account');
  await _waitFor(tester, find.byType(DataControlsPage));
  await _inspect(tester, 'data-privacy');
  await _tap(tester, find.byKey(const ValueKey('data-delete-account')));
  await _waitFor(tester, find.byKey(const ValueKey('data-delete-panel')));
  await _inspect(tester, 'data-delete-confirm');
  await _tap(tester, find.byKey(const ValueKey('data-delete-cancel')));
  await _back(tester, () => find.byType(DataControlsPage));

  if (!signOut) return;
  _reach('sign-out');
  await _shell.more(tester, 'settings-row-sign-out');
  await _waitFor(tester, find.byKey(const ValueKey('sign-out-confirm-dialog')));
  await _inspect(tester, 'sign-out-confirm');
  await _tap(tester, find.byKey(const ValueKey('sign-out-confirm-ok')));
  await openEmailSignIn(tester);
  await _inspect(tester, 'signed-out');
  await _enterLabel(tester, 'Email', _email);
  await _enterLabel(tester, 'Password', _password);
  await _tap(tester, find.widgetWithText(FilledButton, 'Sign in'));
  await _waitFor(tester, find.textContaining('unavailable'));
  _out['signInOfflineMessage'] = (tester.widget<Text>(
    find.textContaining('unavailable').first,
  )).data;
  await _inspect(tester, 'sign-in-offline-error');
}

// -------------------------------------------------------------- inspection --

/// Accessibility, layout and theme findings for the screen on display, plus
/// a PNG of the frame.
Future<void> _inspect(WidgetTester tester, String name) async {
  _reach('inspect-$name');
  await _settle(tester, const Duration(milliseconds: 600));
  final findings = <String>[
    for (final error in _errors)
      '${error.exception.toString().contains('overflowed') ? 'overflow' : 'render'}: '
          '${_clip(error.exceptionAsString().split('\n').first)}',
  ];
  _errors.clear();
  final occluded = <String>[];
  final bar = find.byType(SbTabBar);
  final barRect = bar.evaluate().length == 1 ? tester.getRect(bar) : null;
  for (final (category, message) in await qualityFindings(tester)) {
    // Text scrolling under the floating tab bar (RN design) is sampled from
    // the bar's pixels, not its own background: not a contrast finding.
    // The semantics rect in the message is parent-local, so the node's text
    // is located by its label and checked against the bar in global space.
    final label = _label.firstMatch(message)?.group(1);
    if (category == 'text-contrast' && barRect != null && label != null) {
      final texts = find.textContaining(label, findRichText: true);
      if (texts.evaluate().any(
        (e) => tester
            .getRect(find.byElementPredicate((x) => x == e))
            .overlaps(barRect),
      )) {
        occluded.add(_clip(message));
        continue;
      }
    }
    findings.add('$category: ${_clip(message)}');
  }
  final context = tester.element(find.byType(Scaffold).last);
  final theme = Theme.of(context);
  final expected = _input['brightness'] ?? 'light';
  if (theme.brightness.name != expected) {
    findings.add('theme: ${theme.brightness.name}, expected $expected');
  }
  final scale = MediaQuery.textScalerOf(context).scale(10) / 10;
  final wanted = (_input['textScale'] as num? ?? 1).toDouble();
  if ((scale - wanted).abs() > 0.01) {
    findings.add('text-scale: $scale, expected $wanted');
  }
  var semanticNodes = 0;
  final handle = tester.ensureSemantics();
  await tester.pump();
  for (final view in tester.binding.renderViews) {
    view.owner?.semanticsOwner?.rootSemanticsNode?.visitChildren((node) {
      void count(SemanticsNode n) {
        semanticNodes++;
        n.visitChildren((c) {
          count(c);
          return true;
        });
      }

      count(node);
      return true;
    });
  }
  handle.dispose();
  if (semanticNodes < 3) findings.add('semantics: tree is empty');
  final shot = await _screenshot(tester, name);
  _screens[name] = {
    'findings': findings,
    'occludedByTabBar': occluded,
    'semanticNodes': semanticNodes,
    'brightness': theme.brightness.name,
    'textScale': scale,
    'screenshot': shot,
  };
  await _report('RUNNING');
}

final _label = RegExp(r'label: "([^"]+)"');

Future<String> _screenshot(WidgetTester tester, String name) async {
  final view = tester.binding.renderViews.first;
  final layer = view.debugLayer! as OffsetLayer;
  final image = await layer.toImage(view.paintBounds, pixelRatio: 0.5);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  final file = File('${(await _evidenceDir()).path}/$_runId-$_phase-$name.png');
  await file.writeAsBytes(bytes!.buffer.asUint8List(), flush: true);
  return file.uri.pathSegments.last;
}

Future<Directory> _evidenceDir() async {
  final directory = Directory(
    '${(await getApplicationSupportDirectory()).path}/symply-e2e',
  );
  await directory.create(recursive: true);
  return directory;
}

// ---------------------------------------------------------------- helpers --

/// Back once (the route's own back handling, like the Android back button
/// inside the app) and wait until [gone] finds nothing. `maybePop` never
/// leaves the app from its first route.
Future<void> _back(WidgetTester tester, Finder Function() gone) async {
  _require(
    'back-$_stage',
    await tester.state<NavigatorState>(find.byType(Navigator).last).maybePop(),
  );
  await _waitUntil(tester, () => gone().evaluate().isEmpty);
  await _settle(tester, const Duration(milliseconds: 300));
}

Future<void> _homeTab(WidgetTester tester, String name) =>
    _shell.tab(tester, name);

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

/// Lazily built rows: scroll the tallest visible vertical list from the top
/// until [finder] exists, then bring it on screen.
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
  _require('tappable-$_stage', finder.hitTestable().evaluate().length == 1);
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

String _clip(String text) => text.length > 300 ? text.substring(0, 300) : text;

Future<void> _write(String verdict) async {
  if (!_reportEnabled) return;
  final directory = await _evidenceDir();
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
