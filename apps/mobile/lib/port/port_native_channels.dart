import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../platform/url_opener.dart';
import 'incoming_verification.dart';
import 'otpauth_migration.dart';

/// Bridges iOS/native deep links (vincham://port/...), return-to-app URL opening,
/// on-device PCM16 WAV audio recording, Vision QR/OCR, coarse location, and
/// iOS 18+ Credential Provider App Group TOTP sync.
class PortNativeChannels {
  static const MethodChannel _deepLinkChannel = MethodChannel(
    'vincham.port/deep_link',
  );
  static const MethodChannel _mediaChannel = MethodChannel(
    'vincham.port/media',
  );
  static const MethodChannel _credentialSyncChannel = MethodChannel(
    'vincham.port/credential_sync',
  );
  static const MethodChannel _windowChannel = MethodChannel(
    'vincham.port/window',
  );

  static final StreamController<IncomingVerification> _incomingController =
      StreamController<IncomingVerification>.broadcast();

  static bool _initialized = false;

  static Stream<IncomingVerification> get incomingStream =>
      _incomingController.stream;

  /// Registers the deep-link handler and returns any cold-start deep link.
  static Future<IncomingVerification?> initializeDeepLinks() async {
    if (kIsWeb) return null;
    if (!_initialized) {
      _initialized = true;
      _deepLinkChannel.setMethodCallHandler((call) async {
        if (call.method == 'onDeepLink') {
          final raw = call.arguments as String?;
          if (raw != null && raw.isNotEmpty) {
            final uri = Uri.tryParse(raw);
            if (uri != null) {
              final parsed = VerificationCodeParser.parseDeepLink(uri);
              if (parsed != null) {
                _incomingController.add(parsed);
              }
            }
          }
        }
      });
    }
    try {
      final initial = await _deepLinkChannel.invokeMethod<String>(
        'getInitialLink',
      );
      if (initial != null && initial.isNotEmpty) {
        final uri = Uri.tryParse(initial);
        if (uri != null) {
          return VerificationCodeParser.parseDeepLink(uri);
        }
      }
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
    return null;
  }

  /// Opens a return target URL scheme or universal link (e.g. tg://, commbank://, https://...).
  static Future<bool> openReturnUrl(String url) async {
    if (kIsWeb || url.trim().isEmpty) return false;
    final trimmed = url.trim();
    try {
      final ok = await _deepLinkChannel.invokeMethod<bool>('openUrl', {
        'url': trimmed,
      });
      if (ok == true) return true;
    } on MissingPluginException {
      return openExternalUrl(trimmed);
    } on PlatformException {
      return openExternalUrl(trimmed);
    }
    return openExternalUrl(trimmed);
  }

  /// Starts native 16kHz mono PCM16 WAV microphone recording.
  static Future<({bool ok, String message})> startWavRecording() async {
    if (kIsWeb) {
      return (ok: false, message: 'Web 端请使用浏览器版 Port 录音');
    }
    try {
      final res = await _mediaChannel.invokeMapMethod<String, dynamic>(
        'startRecording',
      );
      final ok = res?['ok'] == true;
      return (
        ok: ok,
        message: (res?['message'] as String?) ?? (ok ? '正在录音' : '无法启动录音'),
      );
    } on MissingPluginException {
      return (ok: false, message: '当前平台未注册原生录音插件');
    } on PlatformException catch (e) {
      return (ok: false, message: e.message ?? '录音权限被拒绝');
    }
  }

  /// Stops recording and returns the recorded PCM16 WAV bytes.
  static Future<({bool ok, Uint8List bytes, String message})>
  stopWavRecording() async {
    if (kIsWeb) {
      return (ok: false, bytes: Uint8List(0), message: 'Web 端不支持原生录音');
    }
    try {
      final res = await _mediaChannel.invokeMapMethod<String, dynamic>(
        'stopRecording',
      );
      final ok = res?['ok'] == true;
      final rawBytes = res?['bytes'];
      final bytes = rawBytes is Uint8List ? rawBytes : Uint8List(0);
      return (
        ok: ok && bytes.isNotEmpty,
        bytes: bytes,
        message: (res?['message'] as String?) ?? (ok ? '录音完成' : '录音失败'),
      );
    } on MissingPluginException {
      return (ok: false, bytes: Uint8List(0), message: '当前平台未注册原生录音插件');
    } on PlatformException catch (e) {
      return (ok: false, bytes: Uint8List(0), message: e.message ?? '停止录音失败');
    }
  }

  /// Picks an image from the photo gallery or captures with the camera, then runs
  /// on-device QR decoding + OCR (iOS Vision framework).
  static Future<
    ({bool ok, List<String> qrPayloads, String ocrText, String message})
  >
  scanImage({required bool fromCamera}) async {
    if (kIsWeb) {
      return (
        ok: false,
        qrPayloads: const <String>[],
        ocrText: '',
        message: '请在 iPhone 原生客户端使用相机/相册识别',
      );
    }
    try {
      final res = await _mediaChannel.invokeMapMethod<String, dynamic>(
        'scanImage',
        {'source': fromCamera ? 'camera' : 'gallery'},
      );
      final ok = res?['ok'] == true;
      final qrs = ((res?['qrPayloads'] as List<dynamic>?) ?? const [])
          .map((e) => e.toString())
          .toList();
      final ocr = (res?['ocrText'] as String?) ?? '';
      return (
        ok: ok,
        qrPayloads: qrs,
        ocrText: ocr,
        message: (res?['message'] as String?) ?? (ok ? '识别完成' : '未识别到内容'),
      );
    } on MissingPluginException {
      return (
        ok: false,
        qrPayloads: const <String>[],
        ocrText: '',
        message: '当前平台未注册原生图像识别插件',
      );
    } on PlatformException catch (e) {
      return (
        ok: false,
        qrPayloads: const <String>[],
        ocrText: '',
        message: e.message ?? '图像识别失败',
      );
    }
  }

  /// Fetches coarse city-level location if OS permission is already granted.
  /// Never requests raw GPS coordinates without permission; returns empty string otherwise.
  static Future<String> getCoarseLocation() async {
    if (kIsWeb) return '';
    try {
      final city = await _mediaChannel.invokeMethod<String>(
        'getCoarseLocation',
      );
      return (city ?? '').trim();
    } on MissingPluginException {
      return '';
    } on PlatformException {
      return '';
    }
  }

  /// Enables or disables Windows kiosk lock mode (fullscreen, always-on-top,
  /// non-minimisable). Note: Ctrl+Alt+Del cannot be blocked by user-mode apps.
  static Future<bool> setKioskLock({required bool locked}) async {
    if (kIsWeb) return false;
    try {
      final ok = await _windowChannel.invokeMethod<bool>('setKioskLock', {
        'locked': locked,
      });
      return ok == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Syncs TOTP entries into the shared iOS App Group for the iOS 18+
  /// ASCredentialProviderExtension (AutoFill one-time codes).
  static Future<bool> syncCredentialProviderAccounts(
    List<ImportedOtpAccount> accounts,
  ) async {
    if (kIsWeb) return false;
    try {
      final payload = accounts
          .map(
            (a) => {
              'issuer': a.issuer,
              'accountName': a.accountName,
              'secretBase32': a.secretBase32,
              'digits': a.digits,
              'period': a.period,
              'algorithm': a.algorithm,
            },
          )
          .toList();
      final ok = await _credentialSyncChannel.invokeMethod<bool>(
        'syncAccounts',
        {'accounts': payload},
      );
      return ok == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}
