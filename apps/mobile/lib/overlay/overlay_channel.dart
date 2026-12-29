/// Connection state reported by the iOS overlay channel.
///
/// Mirrors the `state` field of the `vincham/overlay` method channel response:
/// `disconnected`, `connecting`, `connected`, `disconnecting`, `error`.
/// Unknown or missing values collapse to [error] so the UI never shows a
/// connected state that the platform did not report.
enum OverlayConnectionState {
  disconnected,
  connecting,
  connected,
  disconnecting,
  error;

  static OverlayConnectionState parse(Object? raw) {
    switch (raw) {
      case 'disconnected':
        return OverlayConnectionState.disconnected;
      case 'connecting':
        return OverlayConnectionState.connecting;
      case 'connected':
        return OverlayConnectionState.connected;
      case 'disconnecting':
        return OverlayConnectionState.disconnecting;
      default:
        return OverlayConnectionState.error;
    }
  }

  String get label => switch (this) {
    OverlayConnectionState.disconnected => '未连接',
    OverlayConnectionState.connecting => '正在连接…',
    OverlayConnectionState.connected => '已连接',
    OverlayConnectionState.disconnecting => '正在断开…',
    OverlayConnectionState.error => '连接错误',
  };
}

/// Result of one `vincham/overlay` channel call.
///
/// [channelAvailable] is false when the platform has no `vincham/overlay`
/// handler (for example on Linux, Android or web in this build). In that case
/// [state] is always [OverlayConnectionState.error] and [code] is
/// `channel_unavailable`; the UI must not treat it as connected.
///
/// [configured] is only present on `provision` responses: true only when a
/// currently valid, correctly signed profile for the profileId is stored in
/// the native Keychain. Null means the channel did not report it.
class OverlayChannelResult {
  const OverlayChannelResult({
    required this.state,
    required this.ok,
    this.code = '',
    this.message = '',
    this.profileId = '',
    this.configured,
    this.channelAvailable = true,
  });

  factory OverlayChannelResult.unavailable([
    String reason = '当前平台未接入 overlay 通道',
  ]) => OverlayChannelResult(
    state: OverlayConnectionState.error,
    ok: false,
    code: 'channel_unavailable',
    message: reason,
    configured: false,
    channelAvailable: false,
  );

  factory OverlayChannelResult.failure(String code, String reason) =>
      OverlayChannelResult(
        state: OverlayConnectionState.error,
        ok: false,
        code: code,
        message: reason,
      );

  final OverlayConnectionState state;
  final bool ok;
  final String code;
  final String message;
  final String profileId;

  /// `provision` only: whether a valid signed profile is stored natively.
  final bool? configured;
  final bool channelAvailable;

  bool get isConnected =>
      ok && channelAvailable && state == OverlayConnectionState.connected;

  factory OverlayChannelResult.fromMap(Object? raw) {
    if (raw is! Map) {
      return const OverlayChannelResult(
        state: OverlayConnectionState.error,
        ok: false,
        code: 'invalid_response',
        message: 'overlay 通道返回格式无效',
      );
    }
    final map = Map<String, dynamic>.from(raw);
    final state = OverlayConnectionState.parse(map['state']);
    final ok = map['ok'] == true;
    final code = map['code'] is String ? map['code'] as String : '';
    final message = map['message'] is String ? map['message'] as String : '';
    final profileId = map['profileId'] is String
        ? map['profileId'] as String
        : '';
    final configured = map['configured'] is bool
        ? map['configured'] as bool
        : null;
    return OverlayChannelResult(
      state: state,
      ok: ok,
      code: code,
      message: message,
      profileId: profileId,
      configured: configured,
    );
  }
}

/// Stored overlay profile reference.
///
/// Only the `profileId` (an identifier pre-provisioned by the trusted native
/// host / pinned trust anchor) is kept here. The signed WireGuard profile,
/// device keys and device session live in the iOS Keychain / App Group
/// bootstrap and never pass through Dart.
class OverlayProfileConfig {
  const OverlayProfileConfig({required this.profileId, this.displayName = ''});

  final String profileId;
  final String displayName;

  bool get isValid => profileId.trim().isNotEmpty;

  factory OverlayProfileConfig.fromJson(Map<String, dynamic> json) =>
      OverlayProfileConfig(
        profileId: (json['profileId'] as String?)?.trim() ?? '',
        displayName: (json['displayName'] as String?)?.trim() ?? '',
      );

  Map<String, Object?> toJson() => {
    'profileId': profileId,
    if (displayName.isNotEmpty) 'displayName': displayName,
  };
}
