import 'dart:io';
import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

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
  late final Future<String> _coreStoragePath;
  late final Future<void> _coreInitialization;
  late final Future<bool> _auditVerification;

  @override
  void initState() {
    super.initState();
    _coreStoragePath = _prepareCoreStorage();
    _coreInitialization = _coreStoragePath.then((path) async {
      final deviceId = await _stableInstallId(path);
      await StBridge.initialize(storagePath: path, deviceId: deviceId);
    });
    _auditVerification = _coreInitialization.then(
      (_) => StBridge.verifyAuditChain(),
    );
  }

  Future<String> _prepareCoreStorage() async {
    final support = await getApplicationSupportDirectory();
    final root = Directory('${support.path}/soundtitle');
    await root.create(recursive: true);
    return root.path;
  }

  Future<String> _stableInstallId(String storagePath) async {
    final file = File('$storagePath/device-id');
    try {
      final existing = (await file.readAsString()).trim();
      if (RegExp(r'^[a-f0-9]{32}$').hasMatch(existing)) {
        return existing;
      }
    } on FileSystemException {
      // First launch creates an installation-scoped stable id below.
    }
    final random = Random.secure();
    final generated = List<int>.generate(
      16,
      (_) => random.nextInt(256),
    ).map((value) => value.toRadixString(16).padLeft(2, '0')).join();
    final temporary = File('$storagePath/device-id.tmp');
    await temporary.writeAsString(generated, flush: true);
    try {
      await temporary.rename(file.path);
    } on FileSystemException {
      if (!await file.exists()) rethrow;
      await temporary.delete().catchError((_) => temporary);
    }
    return (await file.readAsString()).trim();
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
      builder: (context, snapshot) {
        final ready =
            snapshot.connectionState == ConnectionState.done &&
            !snapshot.hasError;
        return FutureBuilder<bool>(
          future: ready ? _auditVerification : null,
          builder: (context, auditSnapshot) => SoundTitleHomePage(
            isGreen: false,
            round: 0,
            enrollmentAvailable: false,
            coreReady: ready,
            auditValid: auditSnapshot.data == true,
          ),
        );
      },
    ),
  );
}
