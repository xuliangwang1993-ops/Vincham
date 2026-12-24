import 'package:flutter/services.dart';

/// Calls the platform's offline digit recogniser (Vosk on Android,
/// SFSpeechRecognizer on iOS). Returns digits only, e.g. "482913".
class VoiceDigitsChannel {
  static const MethodChannel _channel = MethodChannel('soundtitle_voice');

  static Future<String> listen({int timeoutSeconds = 8}) async {
    final text = await _channel.invokeMethod<String>('listenDigits', {
      'timeoutSeconds': timeoutSeconds,
    });
    return (text ?? '').replaceAll(RegExp(r'[^0-9]'), '');
  }
}
