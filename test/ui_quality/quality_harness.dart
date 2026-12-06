// AC-UI-01 / SB-QUALITY-1 quality harness: renders a critical screen on a
// phone (390x844) and a tablet (1024x1366) in light and dark themes, plus a
// phone at font scale 2.0, and
// checks layout errors, Flutter's accessibility guidelines, semantics labels
// on every interactive control, and keyboard activation.
import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:symply_budget_flutter/app_theme.dart';

class QualityConfig {
  const QualityConfig(
    this.name,
    this.size,
    this.brightness, {
    this.textScale = 1,
  });
  final String name;
  final Size size;
  final Brightness brightness;

  /// System font scale; 2.0 matches the Android journey's large-font pass.
  final double textScale;
}

const phoneLight = QualityConfig(
  'phone-light',
  Size(390, 844),
  Brightness.light,
);
const phoneDark = QualityConfig('phone-dark', Size(390, 844), Brightness.dark);
const tabletLight = QualityConfig(
  'tablet-light',
  Size(1024, 1366),
  Brightness.light,
);
const tabletDark = QualityConfig(
  'tablet-dark',
  Size(1024, 1366),
  Brightness.dark,
);
const phoneLargeText = QualityConfig(
  'phone-large-text',
  Size(390, 844),
  Brightness.light,
  textScale: 2,
);
const qualityConfigs = [
  phoneLight,
  phoneDark,
  tabletLight,
  tabletDark,
  phoneLargeText,
];

/// Puts the test surface into [config]: logical size and system brightness.
void applySurface(WidgetTester tester, QualityConfig config) {
  tester.view.physicalSize = config.size;
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.platformBrightnessTestValue = config.brightness;
  tester.platformDispatcher.textScaleFactorTestValue = config.textScale;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
}

/// The app shell used by the production entry point: same light/dark themes,
/// dark mode chosen by the platform brightness.
Widget qualityApp(Widget home) => MaterialApp(
  theme: symplyTheme(Brightness.light),
  darkTheme: symplyTheme(Brightness.dark),
  home: home,
);

/// Shows the screen under test; called once per configuration on a fresh tree.
typedef ShowScreen = Future<void> Function(WidgetTester tester);

/// Renders [show] in every configuration and fails with every finding.
Future<void> auditScreen(
  WidgetTester tester,
  String screen,
  ShowScreen show, {
  List<QualityConfig> configs = qualityConfigs,
}) async {
  final failures = <String>[];
  for (final config in configs) {
    applySurface(tester, config);
    await tester.pumpWidget(const SizedBox.shrink());
    final errors = <FlutterErrorDetails>[];
    final previous = FlutterError.onError;
    FlutterError.onError = errors.add;
    try {
      await show(tester);
      await tester.pump();
    } finally {
      FlutterError.onError = previous;
    }
    final pending = tester.takeException();
    void fail(String category, String message) => failures.add(
      'UIQ-FAIL $category $screen ${config.name}: '
      '${message.split('\n').take(3).join(' | ')}',
    );
    for (final error in errors) {
      final where = RegExp(r'lib/[\w/]+\.dart:\d+')
          .firstMatch(error.toString())
          ?.group(0);
      fail(
        error.exception.toString().contains('overflowed')
            ? 'overflow'
            : 'render',
        '${error.exceptionAsString().split('\n').first} at ${where ?? '?'}',
      );
    }
    if (pending != null) fail('render', '$pending');
    failures.addAll(
      (await qualityFindings(tester))
          .map((f) => 'UIQ-FAIL ${f.$1} $screen ${config.name}: ${f.$2}'),
    );
  }
  await tester.pumpWidget(const SizedBox.shrink());
  for (final line in failures) {
    // Collected by the AC-UI-01 notes (failure counts per category).
    debugPrint(line);
  }
  expect(failures, isEmpty, reason: failures.join('\n'));
}

/// Accessibility findings for the screen currently on the surface, as
/// (category, message) pairs.
Future<List<(String, String)>> qualityFindings(WidgetTester tester) async {
  final handle = tester.ensureSemantics();
  await tester.pump();
  final findings = <(String, String)>[];
  try {
    for (final (category, guideline) in <(String, AccessibilityGuideline)>[
      ('android-tap-target', androidTapTargetGuideline),
      ('ios-tap-target', iOSTapTargetGuideline),
      ('labeled-tap-target', labeledTapTargetGuideline),
      ('text-contrast', textContrastGuideline),
    ]) {
      final result = await guideline.evaluate(tester);
      if (!result.passed) {
        for (final reason in result.reason!.split('\n\n')) {
          if (reason.trim().isEmpty) continue;
          findings.add((category, reason.split('\n').take(2).join(' | ')));
        }
      }
    }
    for (final node in unlabeledControls(tester)) {
      findings.add(('semantics-label', node));
    }
  } finally {
    handle.dispose();
  }
  return findings;
}

/// Every interactive semantics node (tap, long press, text field, toggle,
/// checkbox, slider, adjustable) that a screen reader would announce without
/// a name. Requires semantics to be enabled.
List<String> unlabeledControls(WidgetTester tester) {
  final missing = <String>[];
  void visit(SemanticsNode node) {
    node.visitChildren((child) {
      visit(child);
      return true;
    });
    if (node.isMergedIntoParent ||
        node.isInvisible ||
        node.flagsCollection.isHidden) {
      return;
    }
    final data = node.getSemanticsData();
    final flags = data.flagsCollection;
    final interactive =
        data.hasAction(ui.SemanticsAction.tap) ||
        data.hasAction(ui.SemanticsAction.longPress) ||
        data.hasAction(ui.SemanticsAction.increase) ||
        flags.isTextField ||
        flags.isSlider ||
        flags.isChecked != ui.CheckedState.none ||
        flags.isToggled != ui.Tristate.none;
    if (!interactive) return;
    if (data.label.trim().isEmpty &&
        data.tooltip.trim().isEmpty &&
        data.hint.trim().isEmpty) {
      missing.add(
        '${flags.isTextField ? 'text field' : 'control'} without a label at '
        '${node.rect} value="${data.value}"',
      );
    }
  }

  for (final view in tester.binding.renderViews) {
    final root = view.owner?.semanticsOwner?.rootSemanticsNode;
    if (root != null) visit(root);
  }
  return missing;
}

bool _focusWithin(Element target) {
  final context = FocusManager.instance.primaryFocus?.context;
  if (context == null) return false;
  if (context == target) return true;
  var found = false;
  context.visitAncestorElements((element) {
    found = element == target;
    return !found;
  });
  return found;
}

/// Tabs from a cleared focus until [target] holds keyboard focus, then
/// activates it with [key] (Enter or Space) and waits for [activated].
Future<void> expectKeyboardActivation(
  WidgetTester tester,
  Finder target, {
  required LogicalKeyboardKey key,
  required FutureOr<bool> Function() activated,
  int maxTabs = 80,
}) async {
  // Lazily built list items may only exist once focus scrolls to them.
  bool reached() {
    final found = target.evaluate();
    return found.length == 1 && _focusWithin(found.single);
  }

  FocusManager.instance.primaryFocus?.unfocus();
  await tester.pump();
  var tabs = 0;
  while (!reached()) {
    if (++tabs > maxTabs) {
      fail('Tab never reached $target within $maxTabs presses');
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump(const Duration(milliseconds: 50));
  }
  await tester.sendKeyEvent(key);
  for (var i = 0; i < 10 && !await activated(); i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(
    await activated(),
    isTrue,
    reason: '${key.keyLabel} did not activate $target',
  );
}

/// The screen shows a readable message instead of an empty surface; in a
/// scrolling page the message must be reachable by scrolling.
Future<void> expectMessage(WidgetTester tester, Pattern text) async {
  final matches = find.textContaining(text, findRichText: true);
  final scrollable = find.byType(Scrollable);
  for (final delta in [200.0, -200.0]) {
    if (matches.evaluate().isNotEmpty || scrollable.evaluate().isEmpty) break;
    try {
      await tester.scrollUntilVisible(
        matches,
        delta,
        scrollable: scrollable.first,
        maxScrolls: 30,
      );
    } on StateError {
      // The message is not in this direction.
    }
  }
  expect(matches, findsWidgets, reason: 'no message matching "$text"');
  final box = tester.renderObject<RenderBox>(matches.first);
  expect(box.hasSize && box.size.height > 0, isTrue);
}

/// A bottom navigation destination by its label (also when the bar shows
/// icons only at large font sizes).
Finder destination(String label) => find.byWidgetPredicate(
  (w) => w is NavigationDestination && w.label == label,
  description: 'destination $label',
);
