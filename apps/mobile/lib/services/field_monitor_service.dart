import 'package:flutter/services.dart';

enum FieldMonitorMode { monitor, recordOnly }

extension FieldMonitorModeLabel on FieldMonitorMode {
  String get wireName => this == FieldMonitorMode.monitor ? 'monitor' : 'record_only';

  String get label => this == FieldMonitorMode.monitor ? '监听外放' : '纯录音';

  static FieldMonitorMode fromWire(String? value) =>
      value == 'record_only' ? FieldMonitorMode.recordOnly : FieldMonitorMode.monitor;
}

class FieldMonitorSnapshot {
  const FieldMonitorSnapshot({
    required this.running,
    required this.mode,
    required this.gainDb,
    required this.noiseGateDb,
    required this.peakDb,
    required this.rmsDb,
    required this.appliedGainDb,
    required this.elapsedSeconds,
    required this.outputPath,
    this.stoppedReason = '',
  });

  factory FieldMonitorSnapshot.fromMap(Map<dynamic, dynamic> map) {
    double toDouble(Object? v, [double fallback = 0]) {
      if (v is num) return v.toDouble();
      if (v is String) return double.tryParse(v) ?? fallback;
      return fallback;
    }

    return FieldMonitorSnapshot(
      running: map['running'] == true,
      mode: FieldMonitorModeLabel.fromWire(map['mode']?.toString()),
      gainDb: toDouble(map['gainDb'], 18),
      noiseGateDb: toDouble(map['noiseGateDb'], -62),
      peakDb: toDouble(map['peakDb'], -120),
      rmsDb: toDouble(map['rmsDb'], -120),
      appliedGainDb: toDouble(map['appliedGainDb'], 0),
      elapsedSeconds: toDouble(map['elapsedSeconds']),
      outputPath: (map['outputPath'] ?? '').toString(),
      stoppedReason: (map['stoppedReason'] ?? '').toString(),
    );
  }

  static const initial = FieldMonitorSnapshot(
    running: false,
    mode: FieldMonitorMode.monitor,
    gainDb: 18,
    noiseGateDb: -62,
    peakDb: -120,
    rmsDb: -120,
    appliedGainDb: 0,
    elapsedSeconds: 0,
    outputPath: '',
  );

  final bool running;
  final FieldMonitorMode mode;
  final double gainDb;
  final double noiseGateDb;
  final double peakDb;
  final double rmsDb;
  final double appliedGainDb;
  final double elapsedSeconds;
  final String outputPath;
  final String stoppedReason;

  FieldMonitorSnapshot copyWith({
    bool? running,
    FieldMonitorMode? mode,
    double? gainDb,
    double? noiseGateDb,
    double? monitorVolume,
    double? peakDb,
    double? rmsDb,
    double? appliedGainDb,
    double? elapsedSeconds,
    String? outputPath,
  }) {
    return FieldMonitorSnapshot(
      running: running ?? this.running,
      mode: mode ?? this.mode,
      gainDb: gainDb ?? this.gainDb,
      noiseGateDb: noiseGateDb ?? this.noiseGateDb,
      peakDb: peakDb ?? this.peakDb,
      rmsDb: rmsDb ?? this.rmsDb,
      appliedGainDb: appliedGainDb ?? this.appliedGainDb,
      elapsedSeconds: elapsedSeconds ?? this.elapsedSeconds,
      outputPath: outputPath ?? this.outputPath,
      stoppedReason: stoppedReason,
    );
  }
}

String formatMonitorDuration(double seconds) {
  final total = seconds.isFinite && seconds > 0 ? seconds.floor() : 0;
  final m = (total ~/ 60).toString().padLeft(2, '0');
  final s = (total % 60).toString().padLeft(2, '0');
  return '$m:$s';
}

String formatMonitorDb(double db) {
  if (db <= -119.5) return '—';
  return '${db.toStringAsFixed(1)} dB';
}

/// Normalized 0..1 meter width for a -60..0 dBFS range.
double normalizeMeterLevel(double db) {
  if (db <= -60) return 0.0;
  if (db >= 0) return 1.0;
  return ((db + 60) / 60).clamp(0.0, 1.0).toDouble();
}

class FieldMonitorService {
  FieldMonitorService({
    MethodChannel? methodChannel,
    EventChannel? eventChannel,
  })  : _method = methodChannel ?? const MethodChannel('com.soundtitle.soundtitle/field_monitor'),
        _events = eventChannel ?? const EventChannel('com.soundtitle.soundtitle/field_monitor_events');

  final MethodChannel _method;
  final EventChannel _events;
  Stream<FieldMonitorSnapshot>? _stream;

  Future<List<Map<String, dynamic>>> listRecordings() async {
    final res = await _method.invokeMethod<dynamic>('listRecordings');
    if (res is List) {
      return res.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    }
    return const [];
  }

  Future<void> playRecording(String path) async {
    await _method.invokeMethod<dynamic>('playRecording', {'path': path});
  }

  Future<void> stopPlayback() async {
    await _method.invokeMethod<dynamic>('stopPlayback');
  }

  Future<void> shareRecording(String path) async {
    await _method.invokeMethod<dynamic>('shareRecording', {'path': path});
  }

  /// Runs FFT spectral-subtraction denoiser + leveler on [path] and returns the `_clean.wav` path.
  Future<String> enhanceRecording(
    String path, {
    required double noiseReductionDb,
    required double targetLevelDb,
  }) async {
    final res = await _method.invokeMethod<dynamic>('enhanceRecording', <String, dynamic>{
      'path': path,
      'noiseReductionDb': noiseReductionDb,
      'targetLevelDb': targetLevelDb,
    });
    if (res is Map && res['cleanPath'] != null) {
      return res['cleanPath'].toString();
    }
    throw PlatformException(code: 'ENHANCE_FAILED', message: '未返回增强文件');
  }

  Stream<FieldMonitorSnapshot> get events {
    return _stream ??= _events
        .receiveBroadcastStream()
        .where((e) => e is Map)
        .map((e) => FieldMonitorSnapshot.fromMap(e as Map));
  }

  Future<FieldMonitorSnapshot> getStatus() async {
    final res = await _method.invokeMethod<dynamic>('getStatus');
    if (res is Map) return FieldMonitorSnapshot.fromMap(res);
    return FieldMonitorSnapshot.initial;
  }

  Future<FieldMonitorSnapshot> start({
    required FieldMonitorMode mode,
    required double gainDb,
    required double noiseGateDb,
    required double monitorGain,
  }) async {
    final res = await _method.invokeMethod<dynamic>('start', <String, dynamic>{
      'mode': mode.wireName,
      'gainDb': gainDb,
      'noiseGateDb': noiseGateDb,
      'monitorGain': monitorGain,
    });
    if (res is Map) return FieldMonitorSnapshot.fromMap(res);
    return getStatus();
  }

  Future<FieldMonitorSnapshot> updateSettings({
    double? gainDb,
    double? noiseGateDb,
    double? monitorGain,
  }) async {
    final res = await _method.invokeMethod<dynamic>('updateSettings', <String, dynamic>{
      'gainDb': gainDb,
      'noiseGateDb': noiseGateDb,
      'monitorGain': monitorGain,
    });
    if (res is Map) return FieldMonitorSnapshot.fromMap(res);
    return getStatus();
  }

  Future<FieldMonitorSnapshot> stop({String reason = '用户停止'}) async {
    final res = await _method.invokeMethod<dynamic>('stop', <String, dynamic>{
      'reason': reason,
    });
    if (res is Map) return FieldMonitorSnapshot.fromMap(res);
    return getStatus();
  }
}
