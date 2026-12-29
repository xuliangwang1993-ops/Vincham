import 'dart:convert';

import 'package:http/http.dart' as http;

import '../bridge/remote_core.dart';

/// Protocol string required by `gate_network` requests (`gate_network.rs`).
const String kGateNetworkProtocol = 'vincham.gate-network.v1';

/// Failure returned by the Gate network control plane.
class OverlayApiException implements Exception {
  const OverlayApiException(this.code, this.message);
  final String code;
  final String message;
  @override
  String toString() => message.isEmpty ? code : '$code: $message';
}

/// Network control-plane status (`gate_network_status` / `network_status`).
class OverlayNetworkStatus {
  const OverlayNetworkStatus({
    required this.connection,
    required this.enabled,
    required this.virtualCidr,
    required this.virtualGateway,
    required this.deviceCount,
    required this.onlineDevices,
    required this.revokedDevices,
    required this.aclCount,
  });

  /// `open` or `closed` (Gate connection state).
  final String connection;
  final bool enabled;
  final String virtualCidr;
  final String virtualGateway;
  final int deviceCount;
  final int onlineDevices;
  final int revokedDevices;
  final int aclCount;

  bool get gateOpen => connection == 'open';

  static int _int(Object? v) => v is num ? v.toInt() : 0;
  static String _str(Object? v) => v is String ? v : '';

  factory OverlayNetworkStatus.fromJson(Map<String, dynamic> j) =>
      OverlayNetworkStatus(
        connection: _str(j['connection']),
        enabled: j['enabled'] == true,
        virtualCidr: _str(j['virtual_cidr']),
        virtualGateway: _str(j['virtual_gateway']),
        deviceCount: _int(j['devices']),
        onlineDevices: _int(j['online_devices']),
        revokedDevices: _int(j['revoked_devices']),
        aclCount: _int(j['acls']),
      );
}

/// One ACL grant (`AclView`).
class OverlayAcl {
  const OverlayAcl({
    required this.aclId,
    required this.fromDeviceId,
    required this.toDeviceId,
    required this.service,
    required this.expired,
    required this.revoked,
    this.expiresAtMs,
  });

  final String aclId;
  final String fromDeviceId;
  final String toDeviceId;
  final String service;
  final bool expired;
  final bool revoked;
  final int? expiresAtMs;

  bool get active => !expired && !revoked;
  bool get allowsSsh => service == 'ssh' || service == '*';

  factory OverlayAcl.fromJson(Map<String, dynamic> j) => OverlayAcl(
    aclId: (j['acl_id'] ?? '').toString(),
    fromDeviceId: (j['from_device_id'] ?? '').toString(),
    toDeviceId: (j['to_device_id'] ?? '').toString(),
    service: (j['service'] ?? '').toString(),
    expired: j['expired'] == true,
    revoked: j['revoked'] == true,
    expiresAtMs: j['expires_at_ms'] is num
        ? (j['expires_at_ms'] as num).toInt()
        : null,
  );
}

class OverlayService {
  const OverlayService({
    required this.name,
    required this.protocol,
    required this.port,
  });

  final String name;
  final String protocol;
  final int port;

  bool get isSsh => protocol == 'ssh';

  factory OverlayService.fromJson(Map<String, dynamic> j) => OverlayService(
    name: (j['name'] ?? '').toString(),
    protocol: (j['protocol'] ?? '').toString(),
    port: j['port'] is num ? (j['port'] as num).toInt() : 0,
  );
}

/// A device visible to the signed-in device through ACL grants (`discover`).
class OverlayDiscoveredDevice {
  const OverlayDiscoveredDevice({
    required this.deviceId,
    required this.displayName,
    required this.kind,
    required this.virtualIp,
    required this.online,
    required this.services,
  });

  final String deviceId;
  final String displayName;
  final String kind;
  final String virtualIp;
  final bool online;
  final List<OverlayService> services;

  factory OverlayDiscoveredDevice.fromJson(Map<String, dynamic> j) =>
      OverlayDiscoveredDevice(
        deviceId: (j['device_id'] ?? '').toString(),
        displayName: (j['display_name'] ?? '').toString(),
        kind: (j['kind'] ?? '').toString(),
        virtualIp: (j['virtual_ip'] ?? '').toString(),
        online: j['online'] == true,
        services: [
          if (j['services'] is List)
            for (final s in j['services'] as List)
              if (s is Map)
                OverlayService.fromJson(Map<String, dynamic>.from(s)),
        ],
      );
}

/// Device session required by `discover` / `resolve` / ACL mutations.
///
/// Held in memory only; never persisted or logged.
class OverlayDeviceSession {
  const OverlayDeviceSession({
    required this.deviceId,
    required this.sessionCredential,
  });
  final String deviceId;
  final String sessionCredential;
}

/// A device the user is authorized to reach (derived from active ACLs).
class OverlayAuthorizedDevice {
  const OverlayAuthorizedDevice({
    required this.deviceId,
    this.displayName = '',
    this.virtualIp = '',
    this.online,
    this.services = const [],
    this.allowsSsh = false,
    this.aclIds = const [],
  });

  final String deviceId;
  final String displayName;
  final String virtualIp;
  final bool? online;
  final List<OverlayService> services;
  final bool allowsSsh;
  final List<String> aclIds;

  String get label => displayName.trim().isEmpty ? deviceId : displayName;

  /// SSH endpoint from reported services, or null when not reported.
  OverlayService? get sshService {
    for (final s in services) {
      if (s.isSsh) return s;
    }
    return null;
  }

  /// SSH port when known; null when the device has not reported services.
  int? get sshPort => sshService?.port;
}

/// Snapshot loaded from the Gate network control plane.
class OverlayNetworkSnapshot {
  const OverlayNetworkSnapshot({
    required this.status,
    required this.acls,
    required this.devices,
    this.devicesFromDiscovery = false,
    this.note = '',
  });

  final OverlayNetworkStatus status;
  final List<OverlayAcl> acls;
  final List<OverlayAuthorizedDevice> devices;

  /// True when [devices] includes `discover` data (IP / SSH port / online).
  final bool devicesFromDiscovery;

  /// Extra explanation shown in the UI (for example discovery was denied).
  final String note;
}

/// Thin client for the backend `gate_network` operations.
///
/// Reuses the same `/v1/call` endpoint as [RemoteCore]; every value shown in
/// the UI comes from these responses. Failures are raised, never turned into
/// a fake connected/authorized state.
class OverlayNetworkApi {
  OverlayNetworkApi({this.client, Uri? baseUri, this.session})
    : _baseUri = baseUri ?? Uri.parse(RemoteCore.baseUrl);

  final http.Client? client;
  final Uri _baseUri;

  /// Optional in-memory device session for `discover` / ACL changes.
  final OverlayDeviceSession? session;

  Future<Map<String, dynamic>> _call(
    String op,
    Map<String, dynamic> args,
  ) async {
    final client = this.client ?? http.Client();
    try {
      final res = await client
          .post(
            _baseUri.resolve('/v1/call'),
            headers: const {'content-type': 'application/json'},
            body: jsonEncode({'op': op, 'args': args}),
          )
          .timeout(const Duration(seconds: 12));
      if (res.statusCode != 200) {
        throw OverlayApiException(
          'http_${res.statusCode}',
          'Gate 后端返回 HTTP ${res.statusCode}',
        );
      }
      final decoded = jsonDecode(utf8.decode(res.bodyBytes));
      if (decoded is! Map) {
        throw const OverlayApiException('invalid_response', 'Gate 后端返回格式无效');
      }
      return Map<String, dynamic>.from(decoded);
    } on OverlayApiException {
      rethrow;
    } on Object catch (error) {
      throw OverlayApiException('backend_unreachable', 'Gate 后端不可达：$error');
    } finally {
      if (this.client == null) client.close();
    }
  }

  /// Returns the JSON `result` value (object or list) or throws.
  Object? _unwrapResult(Map<String, dynamic> body) {
    if (body['ok'] == true && body.containsKey('result')) {
      return body['result'];
    }
    final reason = body['reason']?.toString() ?? '';
    final message = body['message']?.toString() ?? '';
    final error = body['error'];
    if (error is Map) {
      throw OverlayApiException(
        error['code']?.toString() ?? 'backend_error',
        error['message']?.toString() ?? 'Gate 后端返回错误',
      );
    }
    throw OverlayApiException(
      reason.isEmpty ? 'gate_network_failed' : reason,
      message.isEmpty ? 'gate_network 返回失败' : message,
    );
  }

  Future<Object?> _network(
    String networkOp,
    Map<String, dynamic> fields,
  ) async {
    final body = await _call('gate_network', {
      'request': {'protocol': kGateNetworkProtocol, 'op': networkOp, ...fields},
    });
    return _unwrapResult(body);
  }

  /// Reads `gate_network_status` plus `list_acls`, and enriches devices with
  /// `discover` when an in-memory [session] is available.
  Future<OverlayNetworkSnapshot> load() async {
    final statusBody = await _call('gate_network_status', const {});
    final statusRaw = _unwrapResult(statusBody);
    if (statusRaw is! Map) {
      throw const OverlayApiException(
        'invalid_response',
        'gate_network_status 返回格式无效',
      );
    }
    final status = OverlayNetworkStatus.fromJson(
      Map<String, dynamic>.from(statusRaw),
    );

    // `list_acls` returns a JSON array directly in `result`.
    final rawAcls = await _network('list_acls', const {});
    final acls = <OverlayAcl>[
      if (rawAcls is List)
        for (final item in rawAcls)
          if (item is Map) OverlayAcl.fromJson(Map<String, dynamic>.from(item)),
    ];

    final active = acls.where((a) => a.active).toList();

    var discovered = <OverlayDiscoveredDevice>[];
    var discoveredOk = false;
    var note = '';

    final s = session;
    if (s != null && s.deviceId.isNotEmpty && s.sessionCredential.isNotEmpty) {
      try {
        final raw = await _network('discover', {
          'device_id': s.deviceId,
          'session_credential': s.sessionCredential,
        });
        if (raw is List) {
          discovered = [
            for (final item in raw)
              if (item is Map)
                OverlayDiscoveredDevice.fromJson(
                  Map<String, dynamic>.from(item),
                ),
          ];
          discoveredOk = true;
        }
      } on OverlayApiException catch (e) {
        note = '设备发现不可用（${e.code}）';
      }
    }

    final byId = {for (final d in discovered) d.deviceId: d};
    final deviceIds = <String>{};
    final aclIdsByDevice = <String, List<String>>{};
    final sshAllowed = <String, bool>{};

    for (final acl in active) {
      final target = acl.toDeviceId;
      if (target.isEmpty) continue;
      deviceIds.add(target);
      aclIdsByDevice.putIfAbsent(target, () => []).add(acl.aclId);
      sshAllowed[target] = (sshAllowed[target] ?? false) || acl.allowsSsh;
    }
    for (final d in discovered) {
      deviceIds.add(d.deviceId);
    }

    final devices = <OverlayAuthorizedDevice>[];
    for (final id in deviceIds) {
      final d = byId[id];
      devices.add(
        OverlayAuthorizedDevice(
          deviceId: id,
          displayName: d?.displayName ?? '',
          virtualIp: d?.virtualIp ?? '',
          online: d?.online,
          services: d?.services ?? const [],
          allowsSsh: sshAllowed[id] ?? false,
          aclIds: aclIdsByDevice[id] ?? const [],
        ),
      );
    }
    devices.sort((a, b) => a.label.compareTo(b.label));

    return OverlayNetworkSnapshot(
      status: status,
      acls: acls,
      devices: devices,
      devicesFromDiscovery: discoveredOk,
      note: note,
    );
  }

  /// Revokes one ACL grant. Callers must confirm with the user first.
  Future<void> revokeAcl(String aclId) async {
    final s = session;
    if (s == null) {
      throw const OverlayApiException('session_missing', '未配置设备会话，无法修改授权');
    }
    await _network('revoke_acl', {
      'device_id': s.deviceId,
      'session_credential': s.sessionCredential,
      'acl_id': aclId,
    });
  }
}
