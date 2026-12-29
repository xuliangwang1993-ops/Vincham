import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../platform/local_fs.dart';
import '../platform/support_dir.dart';

/// Persisted gate voice-lock record.
///
/// Holds only salted hashes (PBKDF2-HMAC-SHA256) of the normalised phrase and
/// of each single-character deletion of it, plus non-secret lock settings and
/// the failed-attempt counter. The phrase itself is never stored.
class VoiceLockRecord {
  const VoiceLockRecord({
    required this.enabled,
    this.saltB64 = '',
    this.hashB64 = '',
    this.iterations = 60000,
    this.deletionHashesB64 = const [],
    this.phraseLength = 0,
    this.fuzzyThreshold = defaultFuzzyThreshold,
    this.idleTimeoutSeconds = defaultIdleTimeoutSeconds,
    this.requireVoiceprint = true,
    this.failedAttempts = 0,
    this.backoffUntilMs = 0,
  });

  static const double defaultFuzzyThreshold = 0.85;
  static const int defaultIdleTimeoutSeconds = 120;

  final bool enabled;
  final String saltB64;
  final String hashB64;
  final int iterations;

  /// Hashes (same salt) of the normalised phrase with one character removed.
  /// Lets a hash-only record tolerate one dropped character from STT.
  final List<String> deletionHashesB64;

  /// Length of the normalised phrase without spaces (not secret-critical,
  /// used only to bound fuzzy comparisons).
  final int phraseLength;
  final double fuzzyThreshold;
  final int idleTimeoutSeconds;
  final bool requireVoiceprint;
  final int failedAttempts;
  final int backoffUntilMs;

  bool get hasPassphrase => saltB64.isNotEmpty && hashB64.isNotEmpty;

  VoiceLockRecord copyWith({
    bool? enabled,
    String? saltB64,
    String? hashB64,
    int? iterations,
    List<String>? deletionHashesB64,
    int? phraseLength,
    double? fuzzyThreshold,
    int? idleTimeoutSeconds,
    bool? requireVoiceprint,
    int? failedAttempts,
    int? backoffUntilMs,
  }) => VoiceLockRecord(
    enabled: enabled ?? this.enabled,
    saltB64: saltB64 ?? this.saltB64,
    hashB64: hashB64 ?? this.hashB64,
    iterations: iterations ?? this.iterations,
    deletionHashesB64: deletionHashesB64 ?? this.deletionHashesB64,
    phraseLength: phraseLength ?? this.phraseLength,
    fuzzyThreshold: fuzzyThreshold ?? this.fuzzyThreshold,
    idleTimeoutSeconds: idleTimeoutSeconds ?? this.idleTimeoutSeconds,
    requireVoiceprint: requireVoiceprint ?? this.requireVoiceprint,
    failedAttempts: failedAttempts ?? this.failedAttempts,
    backoffUntilMs: backoffUntilMs ?? this.backoffUntilMs,
  );

  Map<String, Object?> toJson() => {
    'v': 1,
    'enabled': enabled,
    'salt': saltB64,
    'hash': hashB64,
    'iterations': iterations,
    'kdf': 'PBKDF2-HMAC-SHA256',
    'deletionHashes': deletionHashesB64,
    'phraseLength': phraseLength,
    'fuzzyThreshold': fuzzyThreshold,
    'idleTimeoutSeconds': idleTimeoutSeconds,
    'requireVoiceprint': requireVoiceprint,
    'failedAttempts': failedAttempts,
    'backoffUntilMs': backoffUntilMs,
  };

  static VoiceLockRecord fromJson(Object? raw) {
    if (raw is! Map) return const VoiceLockRecord(enabled: false);
    final threshold = raw['fuzzyThreshold'];
    final idle = raw['idleTimeoutSeconds'];
    return VoiceLockRecord(
      enabled: raw['enabled'] == true,
      saltB64: raw['salt'] is String ? raw['salt'] as String : '',
      hashB64: raw['hash'] is String ? raw['hash'] as String : '',
      iterations: raw['iterations'] is int ? raw['iterations'] as int : 60000,
      deletionHashesB64: [
        for (final h in (raw['deletionHashes'] as List? ?? const []))
          if (h is String) h,
      ],
      phraseLength: raw['phraseLength'] is int ? raw['phraseLength'] as int : 0,
      fuzzyThreshold: threshold is num
          ? threshold.toDouble().clamp(0.6, 1.0)
          : defaultFuzzyThreshold,
      idleTimeoutSeconds: idle is int && idle >= 0
          ? idle
          : defaultIdleTimeoutSeconds,
      requireVoiceprint: raw['requireVoiceprint'] != false,
      failedAttempts: raw['failedAttempts'] is int
          ? raw['failedAttempts'] as int
          : 0,
      backoffUntilMs: raw['backoffUntilMs'] is int
          ? raw['backoffUntilMs'] as int
          : 0,
    );
  }
}

/// Storage for the lock record.
abstract class VoiceLockStore {
  Future<VoiceLockRecord> read();
  Future<void> write(VoiceLockRecord record);

  /// Where the record lives, for display in Settings.
  String get description;
}

/// In-memory store for tests.
class MemoryVoiceLockStore implements VoiceLockStore {
  MemoryVoiceLockStore([this._record = const VoiceLockRecord(enabled: false)]);
  VoiceLockRecord _record;
  String? lastWrittenJson;

  @override
  Future<VoiceLockRecord> read() async => _record;

  @override
  Future<void> write(VoiceLockRecord record) async {
    _record = record;
    lastWrittenJson = jsonEncode(record.toJson());
  }

  @override
  String get description => 'memory';
}

/// Platform-backed store.
///
/// - Android: record encrypted with an AES-GCM key held in the Android
///   Keystore; ciphertext in app-private preferences.
/// - iOS: record kept in the Keychain (ThisDeviceOnly).
/// - Web / desktop: no OS secure store is wired yet, so the salted-hash
///   record is kept in app storage (browser localStorage on web). It never
///   contains the phrase.
class PlatformVoiceLockStore implements VoiceLockStore {
  const PlatformVoiceLockStore();

  static const MethodChannel channel = MethodChannel(
    'com.soundtitle.soundtitle/platform',
  );
  static const String _fileName = 'gate-voice-lock.json';

  bool get _usesNativeSecureStore =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  Future<String> _fallbackPath() async =>
      '${await applicationSupportPath()}/soundtitle/$_fileName';

  @override
  Future<VoiceLockRecord> read() async {
    String? raw;
    if (_usesNativeSecureStore) {
      try {
        raw = await channel.invokeMethod<String>('voiceLockSecureRead');
      } on MissingPluginException {
        raw = null;
      } on PlatformException {
        raw = null;
      }
    }
    if (raw == null) {
      try {
        final path = await _fallbackPath();
        if (await LocalFs.exists(path)) raw = await LocalFs.readAsString(path);
      } on Object {
        raw = null;
      }
    }
    if (raw == null || raw.trim().isEmpty) {
      return const VoiceLockRecord(enabled: false);
    }
    try {
      return VoiceLockRecord.fromJson(jsonDecode(raw));
    } on Object {
      return const VoiceLockRecord(enabled: false);
    }
  }

  @override
  Future<void> write(VoiceLockRecord record) async {
    final encoded = jsonEncode(record.toJson());
    if (_usesNativeSecureStore) {
      try {
        final ok = await channel.invokeMethod<bool>('voiceLockSecureWrite', {
          'value': encoded,
        });
        if (ok == true) return;
      } on MissingPluginException {
        // Fall through to app storage.
      } on PlatformException {
        // Fall through to app storage.
      }
    }
    final path = await _fallbackPath();
    await LocalFs.createDirectory(path.substring(0, path.lastIndexOf('/')));
    await LocalFs.writeAsStringAtomic(path, encoded);
  }

  @override
  String get description => _usesNativeSecureStore
      ? '系统安全存储（Android Keystore / iOS 钥匙串）'
      : '本机应用存储（仅保存加盐哈希）';
}
