import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// How the app is laid out and coloured, chosen in Settings. The same three as in the Mac app.
enum Look {
  sidebar('Sidebar',
      accent: Color(0xFF7FD1C7), deep: Color(0xFF2F8F88), glow: Color(0xFF9BE3C8),
      background: Color(0xFF1B2024), surface: Color(0xFF232A2F), bar: Color(0xFF14181B)),
  topTen('Top 10',
      accent: Color(0xFFFFC062), deep: Color(0xFFB9741A), glow: Color(0xFFFFD894),
      background: Color(0xFF0A0B0E), surface: Color(0xFF191B21), bar: Color(0xFF111318)),
  ember('Ember',
      accent: Color(0xFFFF9466), deep: Color(0xFFB64A20), glow: Color(0xFFFFB487),
      background: Color(0xFF1A0F0E), surface: Color(0xFF2C1B18), bar: Color(0xFF251614));

  const Look(this.title,
      {required this.accent, required this.deep, required this.glow, required this.background, required this.surface, required this.bar});
  final String title;
  final Color accent, deep, glow, background, surface;
  /// The sidebar or tab bar.
  final Color bar;

  static Look named(String name) => values.where((l) => l.name == name).firstOrNull ?? sidebar;
}

class AppTheme {
  static Look look = Look.sidebar;

  static Color get accent => look.accent;
  static Color get accentDeep => look.deep;
  static Color get glow => look.glow;
  static Color get background => look.background;
  static Color get surface => look.surface;
  static Color get bar => look.bar;
  static const card = Color(0x0FFFFFFF);
  static const subtle = Color(0x99FFFFFF);
  static const faint = Color(0x59FFFFFF);
  static const online = Color(0xFF5BD68A);
  static const offline = Color(0xFFF26B6B);

  static LinearGradient get accentGradient => LinearGradient(colors: [accent, glow], begin: Alignment.topLeft, end: Alignment.bottomRight);

  /// Most movement: quick to start, settles without a wobble.
  static const spring = Curves.easeOutCubic;
  static const fast = Duration(milliseconds: 180);
  static const medium = Duration(milliseconds: 320);
  static const slow = Duration(milliseconds: 520);

  /// The biggest title on Home.
  static TextStyle heroTitle(bool small) => look == Look.topTen
      ? TextStyle(fontFamily: 'BebasNeue', fontSize: small ? 56 : 92, height: 0.95)
      : TextStyle(fontSize: small ? 30 : 46, height: 1.08, fontWeight: FontWeight.w800, letterSpacing: -0.6);

  static ThemeData build() {
    final scheme = ColorScheme.fromSeed(
      seedColor: accentDeep,
      brightness: Brightness.dark,
      primary: accent,
      surface: background,
    );
    final base = ThemeData(useMaterial3: true, colorScheme: scheme, brightness: Brightness.dark);
    return base.copyWith(
      scaffoldBackgroundColor: background,
      canvasColor: background,
      textTheme: base.textTheme.apply(bodyColor: Colors.white, displayColor: Colors.white),
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        systemOverlayStyle: SystemUiOverlayStyle.light,
      ),
      dialogTheme: DialogThemeData(backgroundColor: surface),
      bottomSheetTheme: BottomSheetThemeData(backgroundColor: surface, showDragHandle: true),
      popupMenuTheme: PopupMenuThemeData(color: surface),
      snackBarTheme: SnackBarThemeData(behavior: SnackBarBehavior.floating, backgroundColor: surface),
      focusColor: accent.withValues(alpha: 0.18),
      splashFactory: InkSparkle.splashFactory,
      pageTransitionsTheme: const PageTransitionsTheme(builders: {
        TargetPlatform.android: FadeForwardsPageTransitionsBuilder(),
        TargetPlatform.windows: FadeForwardsPageTransitionsBuilder(),
        TargetPlatform.linux: FadeForwardsPageTransitionsBuilder(),
        TargetPlatform.macOS: FadeForwardsPageTransitionsBuilder(),
      }),
      sliderTheme: SliderThemeData(
        activeTrackColor: accent,
        thumbColor: Colors.white,
        inactiveTrackColor: Color(0x33FFFFFF),
        trackHeight: 4,
        overlayShape: RoundSliderOverlayShape(overlayRadius: 14),
      ),
    );
  }
}
