import 'package:material_ui/material_ui.dart';

import 'vincham_theme.dart';

/// App-wide theme. The mobile shell defaults to the dark purple
/// security-tech skin (design script v1); the legacy palettes stay available
/// through [buildVinChamTheme].
ThemeData buildSoundTitleTheme() =>
    buildVinChamTheme(VinChamSkin.soundtitleNight);
