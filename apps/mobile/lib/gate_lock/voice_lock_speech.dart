import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../platform/speech_listener.dart';
import '../port/port_native_channels.dart';
import 'port_lock_audio.dart';

/// One captured spoken attempt.
class SpokenAttempt {
  const SpokenAttempt({
    this.transcript,
    this.wavBytes,
    this.sttAvailable = true,
    this.message = '',
  });

  /// Speech-to-text result, or null when nothing was recognised.
  final String? transcript;

  /// 16 kHz mono PCM16 WAV of the same utterance, when the platform can
  /// provide it (needed for a voiceprint check).
  final Uint8List? wavBytes;

  /// False when this platform has no speech-to-text path at all.
  final bool sttAvailable;
  final String message;
}

/// Captures one spoken passphrase.
abstract class VoiceLockSpeech {
  Future<SpokenAttempt> capture({String lang = 'zh-CN'});

  /// Human readable description of the STT path in use.
  String get description;
}

/// Reuses the speech-to-text paths already in the app:
///
/// - Web: browser Web Speech API (`listenOnce`). No audio bytes, so no
///   voiceprint.
/// - Android: offline Vosk Chinese model already bundled for digit read-out,
///   through a new `listenPhrase` call that returns the full text and WAV.
/// - iOS: existing native WAV recording (`vincham.port/media`) plus Apple
///   on-device speech recognition (`SFSpeechRecognizer`) on that recording.
/// - Other platforms: no STT; reports unavailable.
class PlatformVoiceLockSpeech implements VoiceLockSpeech {
  const PlatformVoiceLockSpeech({
    this.lockVerifier,
    this.windowsRecordDuration = const Duration(seconds: 6),
  });

  /// Backend verifier used on Windows (defaults to the shared instance).
  final PortLockAudioVerifier? lockVerifier;

  /// How long Windows records after the user taps "read passphrase".
  /// The voiceprint check needs at least 3 seconds of audio.
  final Duration windowsRecordDuration;

  static const MethodChannel _platform = MethodChannel(
    'com.soundtitle.soundtitle/platform',
  );

  @override
  String get description {
    if (kIsWeb) return '浏览器语音识别（Web Speech API）';
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        return '本机离线识别（Vosk 中文模型）';
      case TargetPlatform.iOS:
        return '本机录音 + Apple 语音识别';
      case TargetPlatform.windows:
        return '本机录音 + Port 后端语音识别（需登录 Port）';
      default:
        return '此平台暂无语音识别';
    }
  }

  @override
  Future<SpokenAttempt> capture({String lang = 'zh-CN'}) async {
    if (kIsWeb) {
      if (!speechRecognitionSupported) {
        return const SpokenAttempt(
          sttAvailable: false,
          message: '此浏览器不支持语音识别，请使用 Chrome、Edge 或 Safari',
        );
      }
      final text = await listenOnce(lang: lang);
      return SpokenAttempt(transcript: text);
    }
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        return _captureAndroid(lang);
      case TargetPlatform.iOS:
        return _captureIos(lang);
      case TargetPlatform.windows:
        return _captureWindows(lang);
      default:
        return const SpokenAttempt(
          sttAvailable: false,
          message: '此平台暂未接入语音识别，无法用口令开锁',
        );
    }
  }

  Future<SpokenAttempt> _captureAndroid(String lang) async {
    try {
      final res = await _platform.invokeMapMethod<String, dynamic>(
        'listenPhrase',
        {'timeoutSeconds': 8},
      );
      if (res == null) return const SpokenAttempt(message: '没有识别结果');
      final wav = res['wav'];
      return SpokenAttempt(
        transcript: res['text'] as String?,
        wavBytes: wav is Uint8List ? wav : null,
        sttAvailable: res['available'] != false,
        message: (res['message'] as String?) ?? '',
      );
    } on MissingPluginException {
      return const SpokenAttempt(sttAvailable: false, message: '此版本未接入语音识别');
    } on PlatformException catch (e) {
      return SpokenAttempt(message: e.message ?? '语音识别失败');
    }
  }

  Future<SpokenAttempt> _captureIos(String lang) async {
    final started = await PortNativeChannels.startWavRecording();
    if (!started.ok) {
      return SpokenAttempt(message: started.message);
    }
    await Future<void>.delayed(const Duration(seconds: 5));
    final rec = await PortNativeChannels.stopWavRecording();
    if (!rec.ok || rec.bytes.isEmpty) {
      return SpokenAttempt(message: rec.message);
    }
    try {
      final res = await _platform.invokeMapMethod<String, dynamic>(
        'transcribeWav',
        {'bytes': rec.bytes, 'lang': lang},
      );
      return SpokenAttempt(
        transcript: res?['text'] as String?,
        wavBytes: rec.bytes,
        sttAvailable: res?['available'] != false,
        message: (res?['message'] as String?) ?? '',
      );
    } on MissingPluginException {
      return SpokenAttempt(
        wavBytes: rec.bytes,
        sttAvailable: false,
        message: '此版本未接入语音识别',
      );
    } on PlatformException catch (e) {
      return SpokenAttempt(wavBytes: rec.bytes, message: e.message ?? '语音识别失败');
    }
  }

  /// Windows: record 16 kHz mono PCM16 WAV with the native recorder, then ask
  /// the Port backend (/api/lock/verify) for the transcript. The passphrase
  /// comparison itself happens locally against the stored salted hashes.
  Future<SpokenAttempt> _captureWindows(String lang) async {
    final started = await PortNativeChannels.startWavRecording();
    if (!started.ok) {
      return SpokenAttempt(message: started.message);
    }
    await Future<void>.delayed(windowsRecordDuration);
    final rec = await PortNativeChannels.stopWavRecording();
    if (!rec.ok || rec.bytes.isEmpty) {
      return SpokenAttempt(
        message: rec.message.isEmpty ? '没有录到声音，请检查麦克风权限' : rec.message,
      );
    }
    final verifier = lockVerifier ?? PortLockAudioVerifier.instance;
    if (!await verifier.hasSession()) {
      return SpokenAttempt(
        wavBytes: rec.bytes,
        sttAvailable: false,
        message: 'Windows 需要登录 Port 才能识别口令，请在下方登录 Port',
      );
    }
    final r = await verifier.verify(rec.bytes);
    if (r == null) {
      return SpokenAttempt(
        wavBytes: rec.bytes,
        sttAvailable: false,
        message: 'Windows 需要登录 Port 才能识别口令，请在下方登录 Port',
      );
    }
    if (r.httpStatus != 200) {
      return SpokenAttempt(
        wavBytes: rec.bytes,
        sttAvailable: !r.unauthorized,
        message: r.unauthorized
            ? 'Port 登录已过期，请在下方重新登录 Port'
            : (r.message.isEmpty ? 'Port 后端识别失败' : r.message),
      );
    }
    if (!r.sttOk) {
      return SpokenAttempt(
        wavBytes: rec.bytes,
        message: r.sttError.isEmpty ? '语音识别服务暂时不可用' : r.sttError,
      );
    }
    return SpokenAttempt(transcript: r.transcript, wavBytes: rec.bytes);
  }
}
