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

/// One device entry returned by `overlayProfiles({profileId})`.
///
/// Only non-secret display fields are carried: ids, names, virtual IP,
/// online / revoked flags, SSH availability and ACL ids. Private keys and
/// session credentials never come back in this map.
class OverlayDeviceSummary {
  const OverlayDeviceSummary({
    required this.deviceId,
    this.displayName = '',
    this.virtualIp = '',
    this.online,
    this.revoked = false,
    this.allowsSsh,
    this.sshPort,
    this.aclIds = const [],
    this.isCurrentDevice = false,
  });

  final String deviceId;
  final String displayName;
  final String virtualIp;
  final bool? online;
  final bool revoked;

  /// true: SSH authorized; false: not authorized; null: unknown (未上报).
  final bool? allowsSsh;
  final int? sshPort;
  final List<String> aclIds;

  /// True when this entry is the profile's own device on this host (the only
  /// device `revokeCurrentProfile` is allowed to revoke).
  final bool isCurrentDevice;

  String get label => displayName.trim().isEmpty ? deviceId : displayName;

  /// Human text for the IP; unknown IP is explicitly 「未上报」.
  String get ipText => virtualIp.trim().isEmpty ? '未上报' : virtualIp;

  /// Human text for the SSH endpoint; unknown port or IP is 「未上报」.
  String get sshText {
    if (allowsSsh == false) return '未授权';
    if (allowsSsh == null) return '未上报';
    if (virtualIp.trim().isEmpty || sshPort == null || sshPort == 0) {
      return '未上报';
    }
    return '$virtualIp:$sshPort';
  }

  factory OverlayDeviceSummary.fromMap(Object? raw) {
    if (raw is! Map) {
      return const OverlayDeviceSummary(deviceId: '');
    }
    final m = Map<String, dynamic>.from(raw);
    String strOf(Object? v) => v is String ? v : (v == null ? '' : '$v');
    var ip = strOf(m['virtualIp']).isNotEmpty
        ? strOf(m['virtualIp'])
        : strOf(m['virtual_ip']);
    final ipCandidate = m['ip'];
    final ipValue = ip.isNotEmpty
        ? ip
        : (ipCandidate is String ? ipCandidate : '');
    ip = ipValue;
    final name = strOf(m['displayName']).isNotEmpty
        ? strOf(m['displayName'])
        : (strOf(m['display_name']).isNotEmpty
              ? strOf(m['display_name'])
              : strOf(m['display']));
    final services = m['services'];
    bool? allowsSsh;
    if (m['allowsSsh'] is bool) {
      allowsSsh = m['allowsSsh'] as bool;
    } else if (m['allows_ssh'] is bool) {
      allowsSsh = m['allows_ssh'] as bool;
    }
    int? sshPort = m['sshPort'] is num
        ? (m['sshPort'] as num).toInt()
        : (m['ssh_port'] is num ? (m['ssh_port'] as num).toInt() : null);
    if (services is List) {
      for (final s in services) {
        if (s is Map) {
          final proto = '${s['protocol'] ?? s['name'] ?? ''}';
          final port = s['port'];
          if (proto == 'ssh' || '${s['name'] ?? ''}'.startsWith('ssh')) {
            allowsSsh = true;
            if (port is num && (sshPort == null || sshPort == 0)) {
              sshPort = port.toInt();
            }
          }
        } else if (s.toString() == 'ssh') {
          allowsSsh = true;
        }
      }
    }
    final aclRaw = m['aclIds'] ?? m['acl_ids'];
    final aclIds = <String>[
      if (aclRaw is List)
        for (final a in aclRaw) '$a',
    ];
    final online = m['online'] is bool ? m['online'] as bool : null;
    return OverlayDeviceSummary(
      deviceId: strOf(m['deviceId']).isNotEmpty
          ? strOf(m['deviceId'])
          : strOf(m['device_id']),
      displayName: name,
      virtualIp: ip,
      online: online,
      revoked: m['revoked'] == true,
      allowsSsh: allowsSsh,
      sshPort: sshPort,
      aclIds: aclIds,
      isCurrentDevice:
          m['isCurrentDevice'] == true ||
          m['is_current_device'] == true ||
          m['self'] == true ||
          m['isSelf'] == true ||
          m['current'] == true,
    );
  }
}

/// Result of one `vincham/overlay` channel call.
///
/// [channelAvailable] is false when the platform has no `vincham/overlay`
/// handler. In that case [state] is always [OverlayConnectionState.error] and
/// [code] is `channel_unavailable`; the UI must never treat it as connected.
///
/// [configured] / [devices] are populated from `provision` and
/// `overlayProfiles` responses. `revokeCurrentProfile` uses the same map
/// fields (it may return the refreshed profile state).
class OverlayChannelResult {
  const OverlayChannelResult({
    required this.state,
    required this.ok,
    this.code = '',
    this.message = '',
    this.profileId = '',
    this.configured,
    this.devices,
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

  /// `provision` / `overlayProfiles`: whether a valid profile is stored natively.
  final bool? configured;

  /// Present only when the channel response actually included `devices`.
  final List<OverlayDeviceSummary>? devices;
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
    final rawDevices = map['devices'];
    final devices = rawDevices is List
        ? <OverlayDeviceSummary>[
            for (final d in rawDevices)
              if (d is Map) OverlayDeviceSummary.fromMap(d),
          ].where((d) => d.deviceId.isNotEmpty).toList()
        : null;
    return OverlayChannelResult(
      state: state,
      ok: ok,
      code: code,
      message: message,
      profileId: profileId,
      configured: configured,
      devices: devices,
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
