import 'package:flutter/services.dart';

import 'overlay_channel.dart';

/// Client for the shared `vincham/overlay` platform channel.
///
/// Contract agreed with iOS (`OverlayChannel.swift`, commit 9a20fc4):
/// - `connect` takes a map containing only `profileId` (never a private key);
/// - `disconnect` and `status` take no arguments;
/// - `provision` takes only `profileId` and returns `state` plus a boolean
///   `configured`; the native host performs device registration, session
///   acquisition and signed-profile import, so Dart never handles an
///   enrollment token, device key, WireGuard private key or session credential;
/// - every call returns a map whose `state` is one of
///   `disconnected` / `connecting` / `connected` / `disconnecting` / `error`.
///
/// A missing plugin (other platforms, or iOS builds without the channel)
/// collapses to [OverlayChannelResult.unavailable] and is never reported as
/// connected.
abstract class OverlayChannel {
  Future<OverlayChannelResult> connect(String profileId);
  Future<OverlayChannelResult> disconnect();
  Future<OverlayChannelResult> status();
  Future<OverlayChannelResult> provision(String profileId);
}

class MethodChannelOverlay implements OverlayChannel {
  MethodChannelOverlay({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(channelName);

  static const String channelName = 'vincham/overlay';

  final MethodChannel _channel;

  static final RegExp _profileIdPattern = RegExp(r'^[A-Za-z0-9._-]+$');

  /// Same rule as the iOS validator: a short ASCII identifier, not a path.
  static bool isValidProfileId(String value) =>
      value.isNotEmpty &&
      value.length <= 128 &&
      _profileIdPattern.hasMatch(value);

  Future<OverlayChannelResult> _invoke(
    String method, [
    Map<String, Object?>? args,
  ]) async {
    try {
      final raw = await _channel.invokeMethod<Object?>(method, args);
      return OverlayChannelResult.fromMap(raw);
    } on MissingPluginException {
      return OverlayChannelResult.unavailable();
    } on PlatformException catch (error) {
      return OverlayChannelResult(
        state: OverlayConnectionState.error,
        ok: false,
        code: error.code.isEmpty ? 'platform_error' : error.code,
        message: error.message ?? 'overlay 通道调用失败',
      );
    } on Object catch (error) {
      return OverlayChannelResult.failure('channel_error', '$error');
    }
  }

  @override
  Future<OverlayChannelResult> connect(String profileId) async {
    if (!isValidProfileId(profileId)) {
      return OverlayChannelResult.failure(
        'invalid_profile_id',
        'profileId 为空或包含不支持的字符',
      );
    }
    // Only the identifier crosses the channel; key material stays in the
    // platform Keychain.
    return _invoke('connect', <String, Object?>{'profileId': profileId});
  }

  @override
  Future<OverlayChannelResult> disconnect() => _invoke('disconnect');

  @override
  Future<OverlayChannelResult> status() => _invoke('status');

  @override
  Future<OverlayChannelResult> provision(String profileId) async {
    if (!isValidProfileId(profileId)) {
      return OverlayChannelResult.failure(
        'invalid_profile_id',
        'profileId 为空或包含不支持的字符',
      );
    }
    // Only profileId: the native host reads the trusted bootstrap / trust
    // anchor and performs registration + session itself. No token or key
    // is ever passed from Dart.
    final result = await _invoke('provision', <String, Object?>{
      'profileId': profileId,
    });
    if (!result.channelAvailable) return result;
    // The contract requires `configured` on provision; if it is missing or
    // not a bool, treat as not configured rather than assuming success.
    return result;
  }
}
