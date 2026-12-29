import 'package:flutter/services.dart';

import 'overlay_channel.dart';

/// Client for the shared `vincham/overlay` platform channel.
///
/// Fixed contract with iOS:
/// - `connect({profileId})` connects using the natively stored profile;
/// - `disconnect` and `status` take no arguments;
/// - `provision({profileId})` returns `state` plus `configured` (bool);
/// - `overlayProfiles({profileId})` returns `configured`, `state`, `devices`
///   (display-only device info; no secrets, no credentials in Dart);
/// - `revokeCurrentProfile({profileId, deviceId})` revokes the specified device
///   for this profile (the native side checks it is the profile's own device
///   and owns the device session).
///
/// Dart never passes enrollment tokens, private keys or session credentials.
/// A missing plugin collapses to [OverlayChannelResult.unavailable] and is
/// never reported as connected.
abstract class OverlayChannel {
  Future<OverlayChannelResult> connect(String profileId);
  Future<OverlayChannelResult> disconnect();
  Future<OverlayChannelResult> status();
  Future<OverlayChannelResult> provision(String profileId);
  Future<OverlayChannelResult> overlayProfiles(String profileId);
  Future<OverlayChannelResult> revokeCurrentProfile(
    String profileId,
    String deviceId,
  );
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

  static bool isValidDeviceId(String value) =>
      value.trim().isNotEmpty && value.length <= 128;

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
    return _invoke('provision', <String, Object?>{'profileId': profileId});
  }

  @override
  Future<OverlayChannelResult> overlayProfiles(String profileId) async {
    if (!isValidProfileId(profileId)) {
      return OverlayChannelResult.failure(
        'invalid_profile_id',
        'profileId 为空或包含不支持的字符',
      );
    }
    return _invoke('overlayProfiles', <String, Object?>{
      'profileId': profileId,
    });
  }

  @override
  Future<OverlayChannelResult> revokeCurrentProfile(
    String profileId,
    String deviceId,
  ) async {
    if (!isValidProfileId(profileId)) {
      return OverlayChannelResult.failure(
        'invalid_profile_id',
        'profileId 为空或包含不支持的字符',
      );
    }
    if (!isValidDeviceId(deviceId)) {
      return OverlayChannelResult.failure(
        'invalid_device_id',
        'deviceId 为空或过长',
      );
    }
    return _invoke('revokeCurrentProfile', <String, Object?>{
      'profileId': profileId,
      'deviceId': deviceId,
    });
  }
}
