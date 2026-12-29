import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../platform/speech_listener.dart';
import '../port/port_native_channels.dart';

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
  const PlatformVoiceLockSpeech();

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
}
