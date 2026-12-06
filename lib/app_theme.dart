import 'package:material_ui/material_ui.dart';

/// The app's light and dark themes (SB-QUALITY-1). The platform brightness
/// picks one (`ThemeMode.system`), so dark mode follows the device setting.
ThemeData symplyTheme(Brightness brightness) => ThemeData(
  colorScheme: ColorScheme.fromSeed(
    seedColor: const Color(0xFF1F766C),
    brightness: brightness,
  ),
  useMaterial3: true,
);
