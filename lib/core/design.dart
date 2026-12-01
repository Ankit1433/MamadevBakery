import 'package:flutter/material.dart';

abstract final class BakeryColors {
  static const cream = Color(0xFFFAF7F2);
  static const paper = Color(0xFFFFFEFC);
  static const chocolate = Color(0xFF33211D);
  static const muted = Color(0xFF73635B);
  static const orange = Color(0xFFDE572F);
  static const orangeDark = Color(0xFFAB3819);
  static const peach = Color(0xFFFBE9DF);
  static const line = Color(0xFFE9DFD6);
  static const green = Color(0xFF416644);
}

ThemeData bakeryTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final colors =
      ColorScheme.fromSeed(
        seedColor: BakeryColors.orange,
        brightness: brightness,
      ).copyWith(
        primary: dark ? const Color(0xFFFFB49A) : BakeryColors.orangeDark,
        surface: dark ? const Color(0xFF231A17) : BakeryColors.cream,
        onSurface: dark ? const Color(0xFFF7E8DF) : BakeryColors.chocolate,
      );
  return ThemeData(
    useMaterial3: true,
    fontFamily: 'Roboto',
    fontFamilyFallback: const ['NotoSansGujarati', 'NotoSansDevanagari'],
    colorScheme: colors,
    scaffoldBackgroundColor: colors.surface,
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: dark ? const Color(0xFF302421) : BakeryColors.paper,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(48, 48),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    ),
  );
}
