import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// The same night-time palette as the Mac app.
class AppTheme {
  static const accent = Color(0xFFA899FF);
  static const accentDeep = Color(0xFF6B54F2);
  static const glow = Color(0xFF7DA8FF);
  static const background = Color(0xFF0E0D17);
  static const surface = Color(0xFF17152A);
  static const card = Color(0x0FFFFFFF);
  static const subtle = Color(0x99FFFFFF);
  static const faint = Color(0x59FFFFFF);
  static const online = Color(0xFF5BD68A);
  static const offline = Color(0xFFF26B6B);

  static const accentGradient = LinearGradient(colors: [accent, glow], begin: Alignment.topLeft, end: Alignment.bottomRight);

  /// Most movement: quick to start, settles without a wobble.
  static const spring = Curves.easeOutCubic;
  static const fast = Duration(milliseconds: 180);
  static const medium = Duration(milliseconds: 320);
  static const slow = Duration(milliseconds: 520);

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
      dialogTheme: const DialogThemeData(backgroundColor: surface),
      bottomSheetTheme: const BottomSheetThemeData(backgroundColor: surface, showDragHandle: true),
      popupMenuTheme: const PopupMenuThemeData(color: surface),
      snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating, backgroundColor: surface),
      focusColor: accent.withValues(alpha: 0.18),
      splashFactory: InkSparkle.splashFactory,
      pageTransitionsTheme: const PageTransitionsTheme(builders: {
        TargetPlatform.android: FadeForwardsPageTransitionsBuilder(),
        TargetPlatform.windows: FadeForwardsPageTransitionsBuilder(),
        TargetPlatform.linux: FadeForwardsPageTransitionsBuilder(),
        TargetPlatform.macOS: FadeForwardsPageTransitionsBuilder(),
      }),
      sliderTheme: const SliderThemeData(
        activeTrackColor: accent,
        thumbColor: Colors.white,
        inactiveTrackColor: Color(0x33FFFFFF),
        trackHeight: 4,
        overlayShape: RoundSliderOverlayShape(overlayRadius: 14),
      ),
    );
  }
}
