import 'package:material_ui/material_ui.dart';

import 'design/soundtitle_theme.dart';
import 'pages/home_page.dart';

class SoundTitleApp extends StatelessWidget {
  const SoundTitleApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'SoundTitle',
    debugShowCheckedModeBanner: false,
    theme: buildSoundTitleTheme(),
    home: const SoundTitleHomePage(isGreen: false, round: 1),
  );
}
