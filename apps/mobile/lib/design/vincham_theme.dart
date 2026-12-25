import 'package:material_ui/material_ui.dart';

import 'soundtitle_tokens.dart';

/// Vin-Cham Design System (per Design System Master: Banking/Traditional
/// Finance, Minimalism & Swiss, trust navy + premium gold).
///
/// Single palette, no skin switching.
class VinChamPalette {
  const VinChamPalette({
    required this.background,
    required this.cardSurface,
    required this.cardBorder,
    required this.onSurface,
    required this.primary,
    required this.onPrimary,
    required this.secondary,
    required this.accent,
    required this.onAccent,
    required this.muted,
    required this.mutedForeground,
    required this.destructive,
    required this.onDestructive,
    required this.ring,
    required this.navSurface,
    required this.navIndicator,
    required this.lanternGradient,
    required this.lanternBorder,
    required this.lanternShadows,
    required this.lanternForeground,
    required this.lanternProgress,
    required this.lanternTrack,
    required this.jadeGradient,
    required this.jadeBorder,
    required this.jadeShadows,
    required this.jadeForeground,
    required this.jadeProgress,
    required this.jadeTrack,
  });

  final Color background;
  final Color cardSurface;
  final Color cardBorder;
  final Color onSurface;
  final Color primary;
  final Color onPrimary;
  final Color secondary;
  final Color accent;
  final Color onAccent;
  final Color muted;
  final Color mutedForeground;
  final Color destructive;
  final Color onDestructive;
  final Color ring;
  final Color navSurface;
  final Color navIndicator;

  // Key widgets keep the existing "lantern"/"jade" gradient fields but
  // re-tinted to the Master palette.
  final List<Color> lanternGradient;
  final Color lanternBorder;
  final List<BoxShadow> lanternShadows;
  final Color lanternForeground;
  final Color lanternProgress;
  final Color lanternTrack;
  final List<Color> jadeGradient;
  final Color jadeBorder;
  final List<BoxShadow> jadeShadows;
  final Color jadeForeground;
  final Color jadeProgress;
  final Color jadeTrack;
}

const VinChamPalette vinChamPalette = VinChamPalette(
  background: Color(0xFFF8FAFC),
  cardSurface: Color(0xFFFFFFFF),
  cardBorder: Color(0xFFE2E8F0),
  onSurface: Color(0xFF020617),
  primary: Color(0xFF0F172A),
  onPrimary: Color(0xFFFFFFFF),
  secondary: Color(0xFF1E3A8A),
  accent: Color(0xFFA16207),
  onAccent: Color(0xFFFFFFFF),
  muted: Color(0xFFE8ECF1),
  mutedForeground: Color(0xFF475569),
  destructive: Color(0xFFDC2626),
  onDestructive: Color(0xFFFFFFFF),
  ring: Color(0xFF0F172A),
  navSurface: Color(0xFFFFFFFF),
  navIndicator: Color(0x1F0F172A),
  lanternGradient: [Color(0xFF0F172A), Color(0xFF1E3A8A), Color(0xFFA16207)],
  lanternBorder: Color(0xFFA16207),
  lanternShadows: [
    BoxShadow(
      color: Color(0x2E0F172A),
      blurRadius: 24,
      spreadRadius: -6,
      offset: Offset(0, 10),
    ),
    BoxShadow(
      color: Color(0x33A16207),
      blurRadius: 18,
      spreadRadius: 1,
      offset: Offset(0, -3),
    ),
  ],
  lanternForeground: Color(0xFFFFFFFF),
  lanternProgress: Color(0xFFA16207),
  lanternTrack: Color(0x33FFFFFF),
  jadeGradient: [Color(0xFF1E3A8A), Color(0xFF0F172A), Color(0xFFA16207)],
  jadeBorder: Color(0xFFA16207),
  jadeShadows: [
    BoxShadow(
      color: Color(0x2E1E3A8A),
      blurRadius: 22,
      spreadRadius: -5,
      offset: Offset(0, 9),
    ),
  ],
  jadeForeground: Color(0xFFFFFFFF),
  jadeProgress: Color(0xFFA16207),
  jadeTrack: Color(0x33FFFFFF),
);

const VinChamPalette _masterPalette = vinChamPalette;

ThemeData buildVinChamTheme() {
  return ThemeData(
    brightness: Brightness.light,
    useMaterial3: true,
    scaffoldBackgroundColor: _masterPalette.background,
    colorScheme: const ColorScheme.light(
      primary: Color(0xFF0F172A),
      onPrimary: Color(0xFFFFFFFF),
      secondary: Color(0xFF1E3A8A),
      onSecondary: Color(0xFFFFFFFF),
      surface: Color(0xFFF8FAFC),
      onSurface: Color(0xFF020617),
      error: Color(0xFFDC2626),
      onError: Color(0xFFFFFFFF),
    ),
    textTheme: const TextTheme(
      displayLarge: StType.display,
      headlineSmall: StType.title,
      bodyLarge: StType.body,
      labelLarge: StType.label,
      bodySmall: StType.caption,
    ),
    appBarTheme: const AppBarThemeData(
      backgroundColor: Color(0xFFF8FAFC),
      foregroundColor: Color(0xFF020617),
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
    ),
    cardTheme: const CardThemeData(
      color: Color(0xFFFFFFFF),
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(StRadius.lg)),
        side: BorderSide(color: Color(0xFFE2E8F0)),
      ),
    ),
    navigationBarTheme: const NavigationBarThemeData(
      backgroundColor: Color(0xFFFFFFFF),
      indicatorColor: Color(0x1F0F172A),
      elevation: 0,
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(
      color: Color(0xFFA16207),
      linearTrackColor: Color(0xFFE2E8F0),
    ),
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: <TargetPlatform, PageTransitionsBuilder>{
        TargetPlatform.iOS: FadeUpwardsPageTransitionsBuilder(),
        TargetPlatform.android: FadeUpwardsPageTransitionsBuilder(),
      },
    ),
  );
}
