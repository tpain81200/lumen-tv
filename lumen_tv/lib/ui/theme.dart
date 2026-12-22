import 'package:flutter/material.dart';

/// Lumen TV's look: a deep blue-black canvas, layered surfaces with hairline
/// edges, the logo's teal as the one accent, and focus shown by light (a soft
/// glow and a slight lift) rather than boxes.
abstract final class Ui {
  // Canvas and surfaces, darkest to lightest.
  static const bg = Color(0xFF080B11);
  static const panel = Color(0xFF0F131B);
  static const surface = Color(0xFF151A24);
  static const raised = Color(0xFF1C2230);
  static const line = Color(0x14FFFFFF);
  static const lineStrong = Color(0x24FFFFFF);

  // Text.
  static const text = Color(0xFFF1F4F9);
  static const dim = Color(0xFFA6AEBD);
  static const faint = Color(0xFF6C7486);

  // Accent (the logo's teal) and its tints.
  static const accent = Color(0xFF2EC4B6);
  static const accentBright = Color(0xFF5EEAD4);
  static const onAccent = Color(0xFF032420);
  static const accentWash = Color(0x262EC4B6);
  static const accentGlow = Color(0x592EC4B6);

  // Signals.
  static const live = Color(0xFFFF4D5E);
  static const star = Color(0xFFFFC857);
  static const ok = Color(0xFF3FD08A);
  static const warn = Color(0xFFF2B84B);

  // Shape.
  static const rSm = 8.0;
  static const rMd = 12.0;
  static const rLg = 16.0;
  static const rXl = 22.0;

  static const fast = Duration(milliseconds: 140);
  static const medium = Duration(milliseconds: 220);
  static const ease = Curves.easeOutCubic;

  /// A focused item's light: a thin bright ring and a soft teal halo.
  static List<BoxShadow> glow([double strength = 1]) => [
        BoxShadow(
            color: accentGlow.withValues(alpha: 0.35 * strength), blurRadius: 22, spreadRadius: 1),
      ];

  /// Darkens the bottom (and left) of artwork so text on it stays readable.
  static const scrimBottom = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [Color(0x00080B11), Color(0xB3080B11), Color(0xFF080B11)],
    stops: [0.0, 0.62, 1.0],
  );
  static const scrimLeft = LinearGradient(
    begin: Alignment.centerLeft,
    end: Alignment.centerRight,
    colors: [Color(0xF2080B11), Color(0xA6080B11), Color(0x00080B11)],
    stops: [0.0, 0.45, 0.85],
  );

  // Type scale.
  static const display =
      TextStyle(fontSize: 40, fontWeight: FontWeight.w800, letterSpacing: -0.8, height: 1.08);
  static const title =
      TextStyle(fontSize: 26, fontWeight: FontWeight.w700, letterSpacing: -0.4, height: 1.15);
  static const heading = TextStyle(fontSize: 19, fontWeight: FontWeight.w700, letterSpacing: -0.2);
  static const body = TextStyle(fontSize: 16, height: 1.4, color: dim);
  static const label = TextStyle(fontSize: 15, fontWeight: FontWeight.w600);
  static const caption = TextStyle(fontSize: 13, color: faint, letterSpacing: 0.1);
  static const overline =
      TextStyle(fontSize: 12, fontWeight: FontWeight.w700, letterSpacing: 1.2, color: faint);

  static ThemeData theme() {
    final scheme = ColorScheme.fromSeed(
      seedColor: accent,
      brightness: Brightness.dark,
    ).copyWith(
      primary: accent,
      onPrimary: onAccent,
      surface: surface,
      onSurface: text,
      surfaceContainerHighest: raised,
      outline: lineStrong,
      outlineVariant: line,
    );
    return ThemeData(
      brightness: Brightness.dark,
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: bg,
      canvasColor: bg,
      dividerColor: line,
      splashFactory: NoSplash.splashFactory,
      highlightColor: Colors.transparent,
      textTheme: Typography.whiteMountainView.apply(bodyColor: text, displayColor: text),
      dialogTheme: DialogThemeData(
        backgroundColor: panel,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(rXl), side: const BorderSide(color: line)),
        titleTextStyle: heading.copyWith(fontSize: 22, color: text),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: panel,
        surfaceTintColor: Colors.transparent,
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(rXl))),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: panel,
        surfaceTintColor: Colors.transparent,
        indicatorColor: accentWash,
        labelTextStyle: WidgetStateProperty.resolveWith((s) => TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: s.contains(WidgetState.selected) ? accentBright : dim)),
        iconTheme: WidgetStateProperty.resolveWith(
            (s) => IconThemeData(color: s.contains(WidgetState.selected) ? accentBright : dim)),
      ),
      progressIndicatorTheme:
          const ProgressIndicatorThemeData(color: accent, linearTrackColor: Color(0x22FFFFFF)),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(color: raised, borderRadius: BorderRadius.circular(rSm)),
        textStyle: const TextStyle(color: text, fontSize: 13),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: surface,
        hintStyle: const TextStyle(color: faint),
        border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(rLg), borderSide: const BorderSide(color: line)),
        enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(rLg), borderSide: const BorderSide(color: line)),
        focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(rLg),
            borderSide: const BorderSide(color: accent, width: 2)),
      ),
      scrollbarTheme: ScrollbarThemeData(
        thumbColor: WidgetStateProperty.all(const Color(0x33FFFFFF)),
        radius: const Radius.circular(8),
        thickness: WidgetStateProperty.all(6),
      ),
    );
  }
}
