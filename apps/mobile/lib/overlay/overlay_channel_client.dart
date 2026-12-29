import 'package:flutter/services.dart';

import 'overlay_channel.dart';

/// Client for the shared `vincham/overlay` platform channel.
///
/// Contract with iOS (`OverlayChannel.swift`):
/// - `connect` takes a map containing only `profileId` (never a private key);
/// - `disconnect` and `status` take no arguments;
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
}
