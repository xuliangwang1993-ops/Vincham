import 'dart:convert';
import 'dart:io';

/// Local Vin-Cham preference values.
///
/// These settings only tune thresholds and display parameters. They never
/// carry, mint, or modify the user's confirmation token.
class VoiceSettings {
  const VoiceSettings({
    this.voiceThreshold = defaultVoiceThreshold,
    this.livenessThreshold = defaultLivenessThreshold,
    this.modelEndpoint = defaultModelEndpoint,
    this.hashParams = defaultHashParams,
  }) : assert(
         voiceThreshold >= minThreshold && voiceThreshold <= maxThreshold,
         'voiceThreshold must be between 0.50 and 0.95',
       ),
       assert(
         livenessThreshold >= minThreshold && livenessThreshold <= maxThreshold,
         'livenessThreshold must be between 0.50 and 0.95',
       );

  static const double minThreshold = 0.5;
  static const double maxThreshold = 0.95;
  static const double defaultVoiceThreshold = 0.86;
  static const double defaultLivenessThreshold = 0.90;
  static const String defaultModelEndpoint = '本地优先';
  static const String defaultHashParams = 'SHA-256 · v1';

  static const VoiceSettings defaults = VoiceSettings();

  final double voiceThreshold;
  final double livenessThreshold;
  final String modelEndpoint;
  final String hashParams;

  bool get isValid =>
      _validThreshold(voiceThreshold) &&
      _validThreshold(livenessThreshold) &&
      modelEndpoint.trim().isNotEmpty &&
      hashParams.trim().isNotEmpty;

  VoiceSettings copyWith({
    double? voiceThreshold,
    double? livenessThreshold,
    String? modelEndpoint,
    String? hashParams,
  }) => VoiceSettings(
    voiceThreshold: voiceThreshold ?? this.voiceThreshold,
    livenessThreshold: livenessThreshold ?? this.livenessThreshold,
    modelEndpoint: modelEndpoint ?? this.modelEndpoint,
    hashParams: hashParams ?? this.hashParams,
  );

  Map<String, Object?> toJson() => {
    'voiceThreshold': voiceThreshold,
    'livenessThreshold': livenessThreshold,
    'modelEndpoint': modelEndpoint,
    'hashParams': hashParams,
  };

  static VoiceSettings? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final voice = raw['voiceThreshold'] ?? raw['voice_threshold'];
    final liveness = raw['livenessThreshold'] ?? raw['liveness_threshold'];
    final endpoint = raw['modelEndpoint'] ?? raw['model_endpoint'];
    final hash = raw['hashParams'] ?? raw['hash_params'];
    if (voice is! num || liveness is! num) return null;
    if (endpoint is! String || endpoint.trim().isEmpty) return null;
    if (hash is! String || hash.trim().isEmpty) return null;
    final voiceThreshold = voice.toDouble();
    final livenessThreshold = liveness.toDouble();
    if (!_validThreshold(voiceThreshold) ||
        !_validThreshold(livenessThreshold)) {
      return null;
    }
    return VoiceSettings(
      voiceThreshold: voiceThreshold,
      livenessThreshold: livenessThreshold,
      modelEndpoint: endpoint.trim(),
      hashParams: hash.trim(),
    );
  }

  static bool _validThreshold(double value) =>
      value.isFinite && value >= minThreshold && value <= maxThreshold;

  @override
  bool operator ==(Object other) =>
      other is VoiceSettings &&
      other.voiceThreshold == voiceThreshold &&
      other.livenessThreshold == livenessThreshold &&
      other.modelEndpoint == modelEndpoint &&
      other.hashParams == hashParams;

  @override
  int get hashCode =>
      Object.hash(voiceThreshold, livenessThreshold, modelEndpoint, hashParams);
}

/// Pure Dart JSON persistence for [VoiceSettings].
///
/// [path] is the JSON file path. Writes use a flushed temporary file in the
/// same directory followed by an atomic rename. Missing, unreadable, or
/// malformed files are treated as absent and fall back to [VoiceSettings.defaults].
abstract final class SettingsStore {
  static Future<VoiceSettings> load(String path) async {
    try {
      final file = File(path);
      if (!await file.exists()) return VoiceSettings.defaults;
      final decoded = jsonDecode(await file.readAsString());
      return VoiceSettings.fromJson(decoded) ?? VoiceSettings.defaults;
    } on Object {
      return VoiceSettings.defaults;
    }
  }

  static Future<void> save(String path, VoiceSettings settings) async {
    if (!settings.isValid) {
      throw ArgumentError.value(settings, 'settings', 'invalid voice settings');
    }
    final file = File(path);
    await file.parent.create(recursive: true);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(jsonEncode(settings.toJson()), flush: true);
    await tmp.rename(file.path);
  }
}
