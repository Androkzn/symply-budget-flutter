// Appearance (light / dark / follow the system), ported from the reference RN
// app (Symply Budget e112797):
// - src/stores/appStore.ts: `themeMode: 'light' | 'dark' | 'system'`,
//   default 'system', persisted with the app store;
// - src/screens/settings/AppearanceScreen.tsx: THEME section with a
//   "Dark Mode" toggle (subtitle "Following system" / "On" / "Off") and a
//   "Use System Theme" toggle ("Match device appearance").
//
// RN also queues `themeMode` through its settings sync. The Flutter contract
// (specification/openapi.yaml) has no theme or appearance setting, so the
// choice is kept on this device only.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../theme/sb_theme.dart';
import 'shell.dart';

/// RN appStore ThemeMode.
enum SbThemeMode { system, light, dark }

/// Where the chosen [SbThemeMode] is kept between launches.
abstract interface class AppearanceStorage {
  Future<String?> read();
  Future<void> write(String value);
}

/// A small JSON file in the app support directory. The preference is not
/// secret, so it does not use the keychain.
class FileAppearanceStorage implements AppearanceStorage {
  FileAppearanceStorage([this._directory]);

  final Future<Directory> Function()? _directory;

  Future<File> _file() async {
    final dir = await (_directory ?? getApplicationSupportDirectory)();
    return File('${dir.path}/appearance.json');
  }

  @override
  Future<String?> read() async {
    final file = await _file();
    return await file.exists() ? file.readAsString() : null;
  }

  @override
  Future<void> write(String value) async {
    final file = await _file();
    await file.parent.create(recursive: true);
    await file.writeAsString(value, flush: true);
  }
}

class MemoryAppearanceStorage implements AppearanceStorage {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String value) async => this.value = value;
}

/// Holds the app's [SbThemeMode]; the app's MaterialApp listens to it.
class AppearanceController extends ChangeNotifier {
  AppearanceController({AppearanceStorage? storage})
    : _storage = storage ?? FileAppearanceStorage();

  final AppearanceStorage _storage;
  SbThemeMode _mode = SbThemeMode.system;

  SbThemeMode get mode => _mode;

  ThemeMode get themeMode => switch (_mode) {
    SbThemeMode.system => ThemeMode.system,
    SbThemeMode.light => ThemeMode.light,
    SbThemeMode.dark => ThemeMode.dark,
  };

  /// Reads the saved mode; a missing or unreadable value stays 'system'
  /// (RN appStore coerces unknown persisted values the same way).
  Future<void> load() async {
    String? raw;
    try {
      raw = await _storage.read();
    } catch (_) {
      raw = null;
    }
    _mode = _decode(raw);
    notifyListeners();
  }

  Future<void> setMode(SbThemeMode mode) async {
    if (mode == _mode) return;
    _mode = mode;
    notifyListeners();
    await _storage.write(jsonEncode({'version': 1, 'themeMode': mode.name}));
  }

  static SbThemeMode _decode(String? raw) {
    if (raw == null) return SbThemeMode.system;
    try {
      if (jsonDecode(raw) case {'version': 1, 'themeMode': final String m}) {
        for (final mode in SbThemeMode.values) {
          if (mode.name == m) return mode;
        }
      }
    } on FormatException {
      // Unreadable reads as the default.
    }
    return SbThemeMode.system;
  }
}

/// The THEME section of RN AppearanceScreen.tsx. RN's COLOR SCHEME section
/// is shown only when more than one accent scheme exists
/// (hasMultipleAccentSchemes); Symply Budget ships tealCoral alone.
class AppearanceSettings extends StatelessWidget {
  const AppearanceSettings({super.key, required this.controller});

  final AppearanceController controller;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final mode = controller.mode;
      final isDark = Theme.of(context).brightness == Brightness.dark;
      return Column(
        key: const ValueKey('appearance-screen'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SbGroupLabel('Theme'),
          _ToggleRow(
            key: const ValueKey('appearance-dark-mode'),
            icon: Icons.dark_mode_outlined,
            title: 'Dark Mode',
            subtitle: mode == SbThemeMode.system
                ? 'Following system'
                : isDark
                ? 'On'
                : 'Off',
            value: isDark,
            onChanged: (v) => unawaited(
              controller.setMode(v ? SbThemeMode.dark : SbThemeMode.light),
            ),
          ),
          _ToggleRow(
            key: const ValueKey('appearance-use-system'),
            icon: Icons.phone_iphone,
            title: 'Use System Theme',
            subtitle: 'Match device appearance',
            value: mode == SbThemeMode.system,
            onChanged: (v) => unawaited(
              controller.setMode(
                v
                    ? SbThemeMode.system
                    : isDark
                    ? SbThemeMode.dark
                    : SbThemeMode.light,
              ),
            ),
          ),
        ],
      );
    },
  );
}

/// RN AppearanceScreen SettingItem: filled card, radius 12, 32 pt icon box,
/// body/medium title, footnote subtitle and a trailing Toggle.
class _ToggleRow extends StatelessWidget {
  const _ToggleRow({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = SbTheme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: SbSpace.sm),
      child: Material(
        color: c.backgroundSecondary,
        borderRadius: BorderRadius.circular(SbRadius.md),
        child: MergeSemantics(
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: SbSpace.base,
              vertical: SbSpace.md,
            ),
            child: Row(
              children: [
                SizedBox.square(
                  dimension: 32,
                  child: Icon(icon, size: 20, color: c.textPrimary),
                ),
                const SizedBox(width: SbSpace.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: SbType.body.style.copyWith(
                          fontWeight: FontWeight.w500,
                          color: c.textPrimary,
                        ),
                      ),
                      Text(
                        subtitle,
                        style: SbType.footnote.style.copyWith(
                          color: c.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                Switch(value: value, onChanged: onChanged),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
