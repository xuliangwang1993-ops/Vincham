import 'package:material_ui/material_ui.dart';

import 'soundtitle_tokens.dart';

/// Two switchable visual skins for the Vin-Cham four-tab shell.
enum VinChamSkin { porcelainRedwood, brassMechanical }

extension VinChamSkinLabel on VinChamSkin {
  String get label => switch (this) {
    VinChamSkin.porcelainRedwood => '青花瓷 · 红木',
    VinChamSkin.brassMechanical => '黄铜机械',
  };

  VinChamSkin get next => switch (this) {
    VinChamSkin.porcelainRedwood => VinChamSkin.brassMechanical,
    VinChamSkin.brassMechanical => VinChamSkin.porcelainRedwood,
  };
}

/// Skin palette kept in the design layer so pages never own raw colors or
/// shadows.
class VinChamPalette {
  const VinChamPalette({
    required this.background,
    required this.cardSurface,
    required this.cardBorder,
    required this.onSurface,
    required this.primary,
    required this.onPrimary,
    required this.red,
    required this.onRed,
    required this.redwood,
    required this.redwoodDark,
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
  final Color red;
  final Color onRed;
  final Color redwood;
  final Color redwoodDark;
  final Color navSurface;
  final Color navIndicator;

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

const VinChamPalette _porcelainRedwood = VinChamPalette(
  background: Color(0xFFF7F5EF),
  cardSurface: Color(0xFFFFFDF8),
  cardBorder: Color(0xFFD8CDBB),
  onSurface: Color(0xFF1F2733),
  primary: Color(0xFF214B76),
  onPrimary: Color(0xFFFFFDF8),
  red: Color(0xFF9B2D2F),
  onRed: Color(0xFFFFF6E8),
  redwood: Color(0xFF5C2E1F),
  redwoodDark: Color(0xFF3A1811),
  navSurface: Color(0xFFEFEADF),
  navIndicator: Color(0x33214B76),
  lanternGradient: [Color(0xFFC04D48), Color(0xFF9B2D2F), Color(0xFF5C2E1F)],
  lanternBorder: Color(0xFF5C2E1F),
  lanternShadows: [
    BoxShadow(
      color: Color(0x559B2D2F),
      blurRadius: 24,
      spreadRadius: -6,
      offset: Offset(0, 10),
    ),
    BoxShadow(
      color: Color(0x44F0C779),
      blurRadius: 18,
      spreadRadius: 1,
      offset: Offset(0, -3),
    ),
  ],
  lanternForeground: Color(0xFFFFF3D8),
  lanternProgress: Color(0xFFF2D09B),
  lanternTrack: Color(0x4DFFFFFF),
  jadeGradient: [Color(0xFF3AA686), Color(0xFF1E7A63), Color(0xFF145746)],
  jadeBorder: Color(0xFFC9A45C),
  jadeShadows: [
    BoxShadow(
      color: Color(0x4D1E7A63),
      blurRadius: 22,
      spreadRadius: -5,
      offset: Offset(0, 9),
    ),
  ],
  jadeForeground: Color(0xFFF4FFF9),
  jadeProgress: Color(0xFFF0D79E),
  jadeTrack: Color(0x4DFFFFFF),
);

const VinChamPalette _brassMechanical = VinChamPalette(
  background: Color(0xFF1B1E22),
  cardSurface: Color(0xFF252A30),
  cardBorder: Color(0xFF3D454E),
  onSurface: Color(0xFFF0E7D8),
  primary: Color(0xFFC9A45C),
  onPrimary: Color(0xFF1B1E22),
  red: Color(0xFF8F3A34),
  onRed: Color(0xFFFFF1DC),
  redwood: Color(0xFF6B4428),
  redwoodDark: Color(0xFF2E2118),
  navSurface: Color(0xFF14171A),
  navIndicator: Color(0x33C9A45C),
  lanternGradient: [Color(0xFFC3784E), Color(0xFF8F3A34), Color(0xFF4A1F1D)],
  lanternBorder: Color(0xFFC9A45C),
  lanternShadows: [
    BoxShadow(
      color: Color(0x558F3A34),
      blurRadius: 24,
      spreadRadius: -6,
      offset: Offset(0, 10),
    ),
    BoxShadow(
      color: Color(0x44C9A45C),
      blurRadius: 18,
      spreadRadius: 1,
      offset: Offset(0, -3),
    ),
  ],
  lanternForeground: Color(0xFFFFF3D6),
  lanternProgress: Color(0xFFE8C987),
  lanternTrack: Color(0x33FFFFFF),
  jadeGradient: [Color(0xFF4CA88A), Color(0xFF2D7D66), Color(0xFF1B5243)],
  jadeBorder: Color(0xFFC9A45C),
  jadeShadows: [
    BoxShadow(
      color: Color(0x552D7D66),
      blurRadius: 22,
      spreadRadius: -5,
      offset: Offset(0, 9),
    ),
  ],
  jadeForeground: Color(0xFFF3FFF8),
  jadeProgress: Color(0xFFE8C987),
  jadeTrack: Color(0x33FFFFFF),
);

VinChamPalette vinChamPalette(VinChamSkin skin) => switch (skin) {
  VinChamSkin.porcelainRedwood => _porcelainRedwood,
  VinChamSkin.brassMechanical => _brassMechanical,
};

ThemeData buildVinChamTheme(VinChamSkin skin) {
  final palette = vinChamPalette(skin);
  final isPorcelain = skin == VinChamSkin.porcelainRedwood;
  final baseScheme = isPorcelain
      ? const ColorScheme.light(
          primary: Color(0xFF214B76),
          onPrimary: Color(0xFFFFFDF8),
          secondary: Color(0xFF9B2D2F),
          onSecondary: Color(0xFFFFF6E8),
          surface: Color(0xFFF7F5EF),
          onSurface: Color(0xFF1F2733),
          error: Color(0xFF9B2D2F),
          onError: Color(0xFFFFF6E8),
        )
      : const ColorScheme.dark(
          primary: Color(0xFFC9A45C),
          onPrimary: Color(0xFF1B1E22),
          secondary: Color(0xFF8F3A34),
          onSecondary: Color(0xFFFFF1DC),
          surface: Color(0xFF1B1E22),
          onSurface: Color(0xFFF0E7D8),
          error: Color(0xFF8F3A34),
          onError: Color(0xFFFFF1DC),
        );
  final colorScheme = baseScheme.copyWith(
    outline: palette.redwood,
    outlineVariant: palette.cardBorder,
  );

  return ThemeData(
    brightness: isPorcelain ? Brightness.light : Brightness.dark,
    useMaterial3: true,
    scaffoldBackgroundColor: palette.background,
    colorScheme: colorScheme,
    textTheme: const TextTheme(
      displayLarge: StType.display,
      headlineSmall: StType.title,
      bodyLarge: StType.body,
      labelLarge: StType.label,
      bodySmall: StType.caption,
    ),
    appBarTheme: AppBarThemeData(
      backgroundColor: palette.background,
      foregroundColor: palette.onSurface,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
    ),
    cardTheme: CardThemeData(
      color: palette.cardSurface,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(StRadius.lg)),
        side: BorderSide(color: palette.cardBorder),
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: palette.navSurface,
      indicatorColor: palette.navIndicator,
      elevation: 0,
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: palette.primary,
      linearTrackColor: palette.cardBorder,
    ),
    pageTransitionsTheme: PageTransitionsTheme(
      builders: <TargetPlatform, PageTransitionsBuilder>{
        TargetPlatform.iOS: FadeUpwardsPageTransitionsBuilder(),
        TargetPlatform.android: FadeUpwardsPageTransitionsBuilder(),
      },
    ),
  );
}
