import 'package:material_ui/material_ui.dart';

import 'bridge/st_bridge.dart';
import 'design/soundtitle_theme.dart';
import 'pages/enroll_page.dart';
import 'pages/gate_page.dart';
import 'pages/home_page.dart';
import 'pages/post_process_page.dart';
import 'pages/recordings_page.dart';
import 'pages/settings_page.dart';

class SoundTitleApp extends StatefulWidget {
  const SoundTitleApp({super.key});

  @override
  State<SoundTitleApp> createState() => _SoundTitleAppState();
}

class _SoundTitleAppState extends State<SoundTitleApp> {
  late final Future<void> _coreInitialization;

  @override
  void initState() {
    super.initState();
    _coreInitialization = StBridge.initialize(
      storagePath: '/soundtitle',
      deviceId: 'mobile-device',
    );
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'SoundTitle',
    debugShowCheckedModeBanner: false,
    theme: buildSoundTitleTheme(),
    routes: {
      '/enroll': (_) => const EnrollPage(round: 1),
      '/gate': (_) => const GatePage(isGreen: false),
      '/recordings': (_) => const RecordingsPage(),
      '/post-process': (_) => const PostProcessPage(),
      '/settings': (_) => const SettingsPage(),
    },
    home: FutureBuilder<void>(
      future: _coreInitialization,
      builder: (context, snapshot) => SoundTitleHomePage(
        isGreen: false,
        round: 0,
        enrollmentAvailable: false,
        coreReady:
            snapshot.connectionState == ConnectionState.done &&
            !snapshot.hasError,
      ),
    ),
  );
}
