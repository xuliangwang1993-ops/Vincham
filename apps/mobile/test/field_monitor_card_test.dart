import 'package:flutter/services.dart';
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:soundtitle/components/field_monitor_card.dart';
import 'package:soundtitle/services/field_monitor_service.dart';

class _FakeFieldMonitorService implements FieldMonitorService {
  final controller = StreamController<FieldMonitorSnapshot>.broadcast();
  int startCalls = 0;
  int stopCalls = 0;
  FieldMonitorMode? lastMode;
  double? lastGain;
  String? errorMessage;

  @override
  Stream<FieldMonitorSnapshot> get events => controller.stream;

  @override
  Future<FieldMonitorSnapshot> getStatus() async => FieldMonitorSnapshot.initial;

  @override
  Future<FieldMonitorSnapshot> updateSettings({
    double? gainDb,
    double? noiseGateDb,
    double? monitorGain,
  }) async {
    return FieldMonitorSnapshot.initial;
  }

  @override
  Future<FieldMonitorSnapshot> start({
    required FieldMonitorMode mode,
    required double gainDb,
    required double noiseGateDb,
    required double monitorGain,
  }) async {
    startCalls++;
    lastMode = mode;
    lastGain = gainDb;
    if (errorMessage != null) {
      throw PlatformException(code: 'FIELD_MONITOR_START_FAILED', message: errorMessage);
    }
    return FieldMonitorSnapshot(
      running: true,
      mode: mode,
      gainDb: gainDb,
      noiseGateDb: noiseGateDb,
      peakDb: -32.0,
      rmsDb: -18.0,
      appliedGainDb: gainDb,
      elapsedSeconds: 5,
      outputPath: '',
    );
  }

  @override
  Future<FieldMonitorSnapshot> stop({String reason = '用户停止'}) async {
    stopCalls++;
    return FieldMonitorSnapshot(
      running: false,
      mode: lastMode ?? FieldMonitorMode.monitor,
      gainDb: lastGain ?? 18,
      noiseGateDb: -62,
      peakDb: -120,
      rmsDb: -120,
      appliedGainDb: 0,
      elapsedSeconds: 12,
      outputPath: '/var/mobile/Containers/Data/Documents/field-recordings/monitor_test.wav',
      stoppedReason: reason,
    );
  }


  @override
  Future<List<Map<String, dynamic>>> listRecordings() async => const [];

  @override
  Future<void> playRecording(String path) async {}

  @override
  Future<void> stopPlayback() async {}

  @override
  Future<void> shareRecording(String path) async {}


  String? lastEnhancedPath;

  @override
  Future<String> enhanceRecording(
    String path, {
    required double noiseReductionDb,
    required double targetLevelDb,
  }) async {
    lastEnhancedPath = path;
    return path.replaceAll('.wav', '_clean.wav');
  }

  Future<void> dispose() => controller.close();
}

void main() {
  test('FieldMonitorSnapshot parses native map and formats meters/duration', () {
    final snap = FieldMonitorSnapshot.fromMap({
      'running': true,
      'mode': 'record_only',
      'gainDb': 24.0,
      'noiseGateDb': -58,
      'peakDb': -24.2,
      'rmsDb': -30.1,
      'appliedGainDb': 20.0,
      'elapsedSeconds': 65.4,
      'outputPath': '/tmp/a.wav',
    });
    expect(snap.running, isTrue);
    expect(snap.mode, FieldMonitorMode.recordOnly);
    expect(snap.gainDb, 24.0);
    expect(snap.elapsedSeconds, closeTo(65.4, 0.01));
    expect(formatMonitorDuration(65.4), '01:05');
    expect(formatMonitorDuration(0), '00:00');
    expect(formatMonitorDb(-120), '—');
    expect(formatMonitorDb(-24.22), '-24.2 dB');
    expect(normalizeMeterLevel(-120), 0.0);
    expect(normalizeMeterLevel(0), 1.0);
    expect(normalizeMeterLevel(-30), closeTo(0.5, 0.001));
  });

  testWidgets('FieldMonitorCard starts monitor, shows live meter, and stops saving WAV', (tester) async {
    final fake = _FakeFieldMonitorService();
    addTearDown(fake.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: FieldMonitorCard(service: fake)),
        ),
      ),
    );
    expect(find.byKey(const ValueKey('field-monitor-card')), findsOneWidget);
    expect(find.text('开始监听并录音'), findsOneWidget);

    await tester.ensureVisible(find.byKey(const ValueKey('field-monitor-toggle')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('field-monitor-toggle')));
    await tester.pumpAndSettle();

    expect(fake.startCalls, 1);
    expect(fake.lastMode, FieldMonitorMode.monitor);
    expect(find.text('运行中'), findsOneWidget);
    expect(find.text('计时 00:05'), findsOneWidget);
    expect(find.text('峰值 -32.0 dB'), findsOneWidget);

    await tester.ensureVisible(find.byKey(const ValueKey('field-monitor-toggle')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('field-monitor-toggle')));
    await tester.pumpAndSettle();

    expect(fake.stopCalls, 1);
    await tester.pumpAndSettle();
    expect(fake.lastEnhancedPath, isNotNull, reason: 'Stopping with autoEnhance on must run enhancement on saved WAV');
    expect(find.text('已停止'), findsOneWidget);
    expect(find.byKey(const ValueKey('field-monitor-saved-path')), findsOneWidget);
    expect(find.textContaining('field-recordings/monitor_test.wav'), findsOneWidget);
  });

  testWidgets('Switching to record-only hides volume slider and starts record_only mode', (tester) async {
    final fake = _FakeFieldMonitorService();
    addTearDown(fake.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: FieldMonitorCard(service: fake)),
        ),
      ),
    );

    await tester.tap(find.text('纯录音'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('field-monitor-volume-slider')), findsNothing);

    await tester.ensureVisible(find.byKey(const ValueKey('field-monitor-toggle')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('field-monitor-toggle')));
    await tester.pumpAndSettle();

    expect(fake.lastMode, FieldMonitorMode.recordOnly);
    expect(find.text('运行中'), findsOneWidget);
  });

  testWidgets('Surfaces native start error without pretending it started', (tester) async {
    final fake = _FakeFieldMonitorService()..errorMessage = '麦克风权限未开启';
    addTearDown(fake.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: FieldMonitorCard(service: fake)),
        ),
      ),
    );

    await tester.ensureVisible(find.byKey(const ValueKey('field-monitor-toggle')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('field-monitor-toggle')));
    await tester.pumpAndSettle();

    expect(fake.startCalls, 1);
    expect(find.text('已停止'), findsOneWidget);
    expect(find.byKey(const ValueKey('field-monitor-error')), findsOneWidget);
    expect(find.text('麦克风权限未开启'), findsOneWidget);
  });

  testWidgets('FieldMonitorEntryTile navigates to full monitor page from Setting', (tester) async {
    final fake = _FakeFieldMonitorService();
    addTearDown(fake.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: FieldMonitorEntryTile(service: fake)),
      ),
    );
    expect(find.byKey(const ValueKey('field-monitor-entry-tile')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('field-monitor-entry-tile')));
    await tester.pumpAndSettle();
    expect(find.byType(FieldMonitorPage), findsOneWidget);
    expect(find.byKey(const ValueKey('field-monitor-toggle')), findsOneWidget);
  });
}
