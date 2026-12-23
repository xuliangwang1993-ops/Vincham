import 'package:material_ui/material_ui.dart';

import 'soundtitle_tokens.dart';

ThemeData buildSoundTitleTheme() => ThemeData(
  brightness: Brightness.dark,
  scaffoldBackgroundColor: StColors.background,
  colorScheme: const ColorScheme.dark(
    primary: StColors.primary,
    secondary: StColors.accent,
    surface: StColors.card,
    error: StColors.redKey,
    onPrimary: StColors.foreground,
    onSecondary: Colors.black,
    onSurface: StColors.foreground,
  ),
  textTheme: const TextTheme(
    displayLarge: StType.display,
    headlineSmall: StType.title,
    bodyLarge: StType.body,
    labelLarge: StType.label,
    bodySmall: StType.caption,
  ),
  cardTheme: CardThemeData(
    color: StColors.card,
    elevation: 0,
    margin: EdgeInsets.zero,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.all(Radius.circular(StRadius.lg)),
    ),
  ),
  pageTransitionsTheme: PageTransitionsTheme(
    builders: <TargetPlatform, PageTransitionsBuilder>{
      TargetPlatform.iOS: FadeUpwardsPageTransitionsBuilder(),
      TargetPlatform.android: FadeUpwardsPageTransitionsBuilder(),
    },
  ),
);
