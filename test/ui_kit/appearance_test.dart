// AC-UI-PARITY-THEME (U3): RN AppearanceScreen.tsx + appStore themeMode,
// persisted on this device.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:symply_budget_flutter/app_theme.dart';
import 'package:symply_budget_flutter/ui_kit/ui_kit.dart';

Widget _app(AppearanceController appearance) => ListenableBuilder(
  listenable: appearance,
  builder: (context, _) => MaterialApp(
    theme: symplyTheme(Brightness.light),
    darkTheme: symplyTheme(Brightness.dark),
    themeMode: appearance.themeMode,
    home: Scaffold(body: AppearanceSettings(controller: appearance)),
  ),
);

Brightness _brightness(WidgetTester tester) =>
    Theme.of(tester.element(find.byKey(const ValueKey('appearance-screen'))))
        .brightness;

String _subtitle(WidgetTester tester) => tester
    .widget<Text>(
      find
          .descendant(
            of: find.byKey(const ValueKey('appearance-dark-mode')),
            matching: find.byType(Text),
          )
          .at(1),
    )
    .data!;

void main() {
  test('defaults to system and restores the saved mode', () async {
    final storage = MemoryAppearanceStorage();
    final first = AppearanceController(storage: storage);
    await first.load();
    expect(first.mode, SbThemeMode.system);
    expect(first.themeMode, ThemeMode.system);

    await first.setMode(SbThemeMode.dark);
    expect(storage.value, '{"version":1,"themeMode":"dark"}');

    final second = AppearanceController(storage: storage);
    await second.load();
    expect(second.mode, SbThemeMode.dark);
    expect(second.themeMode, ThemeMode.dark);
  });

  test('unreadable or unknown values fall back to system', () async {
    for (final raw in [
      'not json',
      '{"version":1,"themeMode":"sepia"}',
      '{"version":2,"themeMode":"dark"}',
    ]) {
      final storage = MemoryAppearanceStorage()..value = raw;
      final controller = AppearanceController(storage: storage);
      await controller.load();
      expect(controller.mode, SbThemeMode.system, reason: raw);
    }
  });

  test('the file storage survives a new controller', () async {
    final dir = await Directory.systemTemp.createTemp('appearance');
    addTearDown(() => dir.delete(recursive: true));
    Future<Directory> at() async => dir;
    final first = AppearanceController(storage: FileAppearanceStorage(at));
    await first.load();
    await first.setMode(SbThemeMode.light);
    final second = AppearanceController(storage: FileAppearanceStorage(at));
    await second.load();
    expect(second.mode, SbThemeMode.light);
  });

  testWidgets('RN toggles switch the theme and persist it', (tester) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    final storage = MemoryAppearanceStorage();
    final appearance = AppearanceController(storage: storage);
    await appearance.load();
    await tester.pumpWidget(_app(appearance));

    expect(find.text('THEME'), findsOneWidget);
    expect(_subtitle(tester), 'Following system');
    expect(_brightness(tester), Brightness.light);

    // Dark Mode on: leaves the system, forces dark.
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('appearance-dark-mode')),
        matching: find.byType(Switch),
      ),
    );
    await tester.pumpAndSettle();
    expect(appearance.mode, SbThemeMode.dark);
    expect(_brightness(tester), Brightness.dark);
    expect(_subtitle(tester), 'On');
    expect(storage.value, contains('"dark"'));

    // Use System Theme on: the light platform brightness wins again.
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('appearance-use-system')),
        matching: find.byType(Switch),
      ),
    );
    await tester.pumpAndSettle();
    expect(appearance.mode, SbThemeMode.system);
    expect(_brightness(tester), Brightness.light);
    expect(_subtitle(tester), 'Following system');

    // Use System Theme off keeps the current look (light) as an explicit mode.
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('appearance-use-system')),
        matching: find.byType(Switch),
      ),
    );
    await tester.pumpAndSettle();
    expect(appearance.mode, SbThemeMode.light);
    expect(_subtitle(tester), 'Off');
    expect(storage.value, contains('"light"'));
  });
}
