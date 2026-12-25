import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:soundtitle/platform/settings_store.dart';

void main() {
  late Directory dir;
  late String path;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('st-settings-');
    path = '${dir.path}/soundtitle/voice-settings.json';
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test('missing file returns the existing UI defaults', () async {
    final loaded = await SettingsStore.load(path);
    expect(loaded, VoiceSettings.defaults);
    expect(loaded.voiceThreshold, 0.86);
    expect(loaded.livenessThreshold, 0.90);
    expect(loaded.modelEndpoint, '本地优先');
    expect(loaded.hashParams, 'SHA-256 · v1');
  });

  test('settings round-trip through an atomic JSON file', () async {
    const settings = VoiceSettings(
      voiceThreshold: 0.72,
      livenessThreshold: 0.93,
      modelEndpoint: '本地优先',
      hashParams: 'SHA-256 · v1',
    );

    await SettingsStore.save(path, settings);

    final file = File(path);
    expect(file.existsSync(), isTrue);
    expect(File('$path.tmp').existsSync(), isFalse);
    final decoded =
        jsonDecode(await file.readAsString()) as Map<String, Object?>;
    expect(decoded['voiceThreshold'], 0.72);
    expect(decoded['livenessThreshold'], 0.93);
    expect(decoded['modelEndpoint'], '本地优先');
    expect(decoded['hashParams'], 'SHA-256 · v1');
    expect(decoded.containsKey('confirmationToken'), isFalse);

    final loaded = await SettingsStore.load(path);
    expect(loaded, settings);
  });

  test('saving again atomically replaces the previous settings', () async {
    await SettingsStore.save(
      path,
      const VoiceSettings(voiceThreshold: 0.60, livenessThreshold: 0.61),
    );
    const replacement = VoiceSettings(
      voiceThreshold: 0.94,
      livenessThreshold: 0.95,
    );

    await SettingsStore.save(path, replacement);

    expect(await SettingsStore.load(path), replacement);
    expect(File('$path.tmp').existsSync(), isFalse);
  });

  test('malformed, incomplete, or out-of-range files are ignored', () async {
    final file = File(path);
    await file.parent.create(recursive: true);

    final invalidContents = <String>[
      '{broken',
      '[]',
      '{}',
      jsonEncode({
        'voiceThreshold': 0.49,
        'livenessThreshold': 0.90,
        'modelEndpoint': '本地优先',
        'hashParams': 'SHA-256 · v1',
      }),
      jsonEncode({
        'voiceThreshold': 0.86,
        'livenessThreshold': 0.96,
        'modelEndpoint': '本地优先',
        'hashParams': 'SHA-256 · v1',
      }),
      jsonEncode({
        'voiceThreshold': '0.86',
        'livenessThreshold': 0.90,
        'modelEndpoint': '本地优先',
        'hashParams': 'SHA-256 · v1',
      }),
      jsonEncode({
        'voiceThreshold': 0.86,
        'livenessThreshold': 0.90,
        'modelEndpoint': '',
        'hashParams': 'SHA-256 · v1',
      }),
    ];

    for (final content in invalidContents) {
      await file.writeAsString(content);
      final loaded = await SettingsStore.load(path);
      expect(loaded, VoiceSettings.defaults);
    }
  });

  test('snake_case JSON fields remain readable', () async {
    final file = File(path);
    await file.parent.create(recursive: true);
    await file.writeAsString(
      jsonEncode({
        'voice_threshold': 0.81,
        'liveness_threshold': 0.88,
        'model_endpoint': '本地优先',
        'hash_params': 'SHA-256 · v1',
      }),
    );

    final loaded = await SettingsStore.load(path);
    expect(loaded.voiceThreshold, 0.81);
    expect(loaded.livenessThreshold, 0.88);
  });
}
