import "package:material_ui/material_ui.dart";

import "soundtitle_tokens.dart";

/// Vin-Cham skins from the Vin-Cham wireframe:
/// 1. porcelainRedwood — ceramic white, cobalt blue, palace lacquer red.
/// 2. brassMechanical — dark brass, warm gold, aged red.
/// 3. soundtitleNight — dark purple security-tech minimal (default).
enum VinChamSkin { soundtitleNight, porcelainRedwood, brassMechanical }

extension VinChamSkinLabel on VinChamSkin {
  String get label => switch (this) {
    VinChamSkin.soundtitleNight => "深色紫调",
    VinChamSkin.porcelainRedwood => "青花瓷 + 红木",
    VinChamSkin.brassMechanical => "黄铜机械风",
  };

  /// The light porcelain skin stays buildable (palette tests) but leaves
  /// the in-app cycle so switching never mixes light and dark surfaces.
  VinChamSkin get next => switch (this) {
    VinChamSkin.soundtitleNight => VinChamSkin.brassMechanical,
    VinChamSkin.porcelainRedwood => VinChamSkin.soundtitleNight,
    VinChamSkin.brassMechanical => VinChamSkin.soundtitleNight,
  };

  bool get isDark => this != VinChamSkin.porcelainRedwood;
}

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
  cardBorder: Color(0xFFD9CEC0),
  onSurface: Color(0xFF211B19),
  primary: Color(0xFF214B76),
  onPrimary: Color(0xFFFFFFFF),
  secondary: Color(0xFF9B2D2F),
  accent: Color(0xFFA87525),
  onAccent: Color(0xFFFFFFFF),
  muted: Color(0xFFEDE6DA),
  mutedForeground: Color(0xFF726B64),
  destructive: Color(0xFF9B2D2F),
  onDestructive: Color(0xFFFFFFFF),
  ring: Color(0xFF214B76),
  navSurface: Color(0xFFFFFDF8),
  navIndicator: Color(0x1F214B76),
  lanternGradient: [Color(0xFF6B1F20), Color(0xFF9B2D2F)],
  lanternBorder: Color(0xFFD9CEC0),
  lanternShadows: [
    BoxShadow(color: Color(0x449B2D2F), blurRadius: 26, spreadRadius: 2),
  ],
  lanternForeground: Color(0xFFFFD9A0),
  lanternProgress: Color(0xFFA87525),
  lanternTrack: Color(0x33FFFFFF),
  jadeGradient: [Color(0xFF183C35), Color(0xFF23856A)],
  jadeBorder: Color(0xFFA87525),
  jadeShadows: [
    BoxShadow(color: Color(0x3323856A), blurRadius: 18, spreadRadius: -4),
  ],
  jadeForeground: Color(0xFFE8D9A8),
  jadeProgress: Color(0xFFA87525),
  jadeTrack: Color(0x33FFFFFF),
);

const VinChamPalette _brassMechanical = VinChamPalette(
  background: Color(0xFF17191B),
  cardSurface: Color(0xFF252A2D),
  cardBorder: Color(0xFF6F6047),
  onSurface: Color(0xFFF1E5CA),
  primary: Color(0xFF9E7C43),
  onPrimary: Color(0xFF17191B),
  secondary: Color(0xFFC64A3F),
  accent: Color(0xFFD5A857),
  onAccent: Color(0xFF17191B),
  muted: Color(0xFF2F3538),
  mutedForeground: Color(0xFFA89D8A),
  destructive: Color(0xFFC64A3F),
  onDestructive: Color(0xFF17191B),
  ring: Color(0xFFD5A857),
  navSurface: Color(0xFF252A2D),
  navIndicator: Color(0x33D5A857),
  lanternGradient: [Color(0xFF4A1F1B), Color(0xFFC64A3F)],
  lanternBorder: Color(0xFFD5A857),
  lanternShadows: [
    BoxShadow(color: Color(0x66C64A3F), blurRadius: 28, spreadRadius: 2),
  ],
  lanternForeground: Color(0xFFF1E5CA),
  lanternProgress: Color(0xFFD5A857),
  lanternTrack: Color(0x33FFFFFF),
  jadeGradient: [Color(0xFF1E3B32), Color(0xFF6CB58E)],
  jadeBorder: Color(0xFFD5A857),
  jadeShadows: [
    BoxShadow(color: Color(0x336CB58E), blurRadius: 18, spreadRadius: -4),
  ],
  jadeForeground: Color(0xFFF1E5CA),
  jadeProgress: Color(0xFFD5A857),
  jadeTrack: Color(0x33FFFFFF),
);

/// Dark purple security-tech palette (design script v1).
const VinChamPalette _soundtitleNight = VinChamPalette(
  background: Color(0xFF0A0B1A),
  cardSurface: Color(0xFF1A1C26),
  cardBorder: Color(0x0FFFFFFF),
  onSurface: Color(0xFFECEDF5),
  primary: Color(0xFF6048D8),
  onPrimary: Color(0xFFFFFFFF),
  secondary: Color(0xFF4830C0),
  accent: Color(0xFF7860F0),
  onAccent: Color(0xFFFFFFFF),
  muted: Color(0xFF0F111B),
  mutedForeground: Color(0xFF9A9CAB),
  destructive: Color(0xFFE5484D),
  onDestructive: Color(0xFFFFFFFF),
  ring: Color(0xFF6048D8),
  navSurface: Color(0xEB0A0B1A),
  navIndicator: Color(0x00000000),
  lanternGradient: [Color(0xFF1A1C26), Color(0xFF1C1E2B)],
  lanternBorder: Color(0x0FFFFFFF),
  lanternShadows: <BoxShadow>[],
  lanternForeground: Color(0xFFECEDF5),
  lanternProgress: Color(0xFF7860F0),
  lanternTrack: Color(0x14FFFFFF),
  jadeGradient: [Color(0xFF1A1C26), Color(0xFF1C1E2B)],
  jadeBorder: Color(0x0FFFFFFF),
  jadeShadows: <BoxShadow>[],
  jadeForeground: Color(0xFFECEDF5),
  jadeProgress: Color(0xFF7860F0),
  jadeTrack: Color(0x14FFFFFF),
);

VinChamPalette vinChamPaletteFor(VinChamSkin skin) => switch (skin) {
  VinChamSkin.soundtitleNight => _soundtitleNight,
  VinChamSkin.porcelainRedwood => _porcelainRedwood,
  VinChamSkin.brassMechanical => _brassMechanical,
};

ThemeData buildVinChamTheme([VinChamSkin skin = VinChamSkin.soundtitleNight]) {
  final p = vinChamPaletteFor(skin);
  final dark = skin.isDark;
  final night = skin == VinChamSkin.soundtitleNight;
  return ThemeData(
    brightness: dark ? Brightness.dark : Brightness.light,
    useMaterial3: true,
    scaffoldBackgroundColor: p.background,
    colorScheme: ColorScheme(
      brightness: dark ? Brightness.dark : Brightness.light,
      primary: p.primary,
      onPrimary: p.onPrimary,
      secondary: p.secondary,
      onSecondary: p.onPrimary,
      error: p.destructive,
      onError: p.onDestructive,
      surface: p.cardSurface,
      onSurface: p.onSurface,
    ),
    textTheme: const TextTheme(
      displayLarge: StType.display,
      headlineSmall: StType.title,
      bodyLarge: StType.body,
      labelLarge: StType.label,
      bodySmall: StType.caption,
    ),
    appBarTheme: AppBarThemeData(
      backgroundColor: p.background,
      foregroundColor: p.onSurface,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
    ),
    cardTheme: CardThemeData(
      color: p.cardSurface,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.all(Radius.circular(StRadius.lg)),
        side: BorderSide(color: p.cardBorder),
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: p.navSurface,
      indicatorColor: p.navIndicator,
      elevation: 0,
      height: 64,
      labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
      iconTheme: WidgetStateProperty.resolveWith(
        (states) => IconThemeData(
          size: 22,
          color: states.contains(WidgetState.selected)
              ? StColors.accentText
              : StColors.textTertiary,
        ),
      ),
      labelTextStyle: WidgetStateProperty.resolveWith(
        (states) => StType.tab.copyWith(
          color: states.contains(WidgetState.selected)
              ? StColors.accentText
              : StColors.textTertiary,
        ),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: p.primary,
        foregroundColor: p.onPrimary,
        minimumSize: const Size(0, 44),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(StRadius.md),
        ),
        textStyle: StType.button,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: night ? const Color(0xFFCFC8FA) : p.onSurface,
        minimumSize: const Size(0, 44),
        side: BorderSide(
          color: night ? const Color(0x597860F0) : p.cardBorder,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(StRadius.md),
        ),
        textStyle: StType.buttonSecondary,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: night ? StColors.accentText : p.primary,
      ),
    ),
    inputDecorationTheme: InputDecorationThemeData(
      filled: night,
      fillColor: night ? StColors.backgroundAlt : null,
      hintStyle: night
          ? const TextStyle(color: StColors.textTertiary)
          : null,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(StRadius.md),
        borderSide: BorderSide(
          color: night ? const Color(0x0FFFFFFF) : p.cardBorder,
        ),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(StRadius.md),
        borderSide: BorderSide(
          color: night ? const Color(0x0FFFFFFF) : p.cardBorder,
        ),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(StRadius.md),
        borderSide: BorderSide(
          color: night ? StColors.accentHi : p.primary,
        ),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: night ? StColors.card : p.cardSurface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(StRadius.lg),
      ),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: night ? StColors.backgroundAlt : p.cardSurface,
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: night ? StColors.cardHi : p.cardSurface,
      contentTextStyle: night
          ? StType.label.copyWith(color: StColors.foreground)
          : null,
    ),
    dividerTheme: DividerThemeData(
      color: night ? StColors.line : p.cardBorder,
      thickness: 1,
      space: 1,
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: p.accent,
      linearTrackColor: night ? StColors.track : p.cardBorder,
    ),
    sliderTheme: SliderThemeData(
      activeTrackColor: night ? StColors.accentHi : p.accent,
      inactiveTrackColor: night ? StColors.track : p.cardBorder,
      thumbColor: night ? StColors.accentHi : p.accent,
      overlayColor: night ? StColors.accentTint : null,
    ),
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: <TargetPlatform, PageTransitionsBuilder>{
        TargetPlatform.iOS: FadeUpwardsPageTransitionsBuilder(),
        TargetPlatform.android: FadeUpwardsPageTransitionsBuilder(),
      },
    ),
  );
}
