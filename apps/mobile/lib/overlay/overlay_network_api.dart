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

/// A device the local user is authorized to reach, derived from active ACLs.
///
/// `list_acls` is the only no-session Gate call that names peers. It carries
/// device ids and services but no virtual IP / online flag, so those stay
/// null unless a real device session is available (not yet exposed to Dart).
class OverlayAuthorizedDevice {
  const OverlayAuthorizedDevice({
    required this.deviceId,
    this.virtualIp = '',
    this.online,
    this.allowsSsh = false,
    this.aclIds = const [],
    this.services = const [],
  });

  final String deviceId;
  final String virtualIp;
  final bool? online;
  final bool allowsSsh;
  final List<String> aclIds;
  final List<String> services;

  String get label => deviceId;

  /// True when the active ACL allows at least one SSH grant.
  bool get allowsAnySsh => allowsSsh;
}

/// Snapshot loaded from the Gate network control plane.
class OverlayNetworkSnapshot {
  const OverlayNetworkSnapshot({
    required this.status,
    required this.acls,
    required this.devices,
  });

  final OverlayNetworkStatus status;
  final List<OverlayAcl> acls;
  final List<OverlayAuthorizedDevice> devices;
}

/// Thin client for the backend `gate_network` operations.
///
/// Reuses the same `/v1/call` endpoint as [RemoteCore]. Only two no-session
/// calls are made: `gate_network_status` and `list_acls`. It deliberately does
/// NOT call `relay_state` (that would expose the whole Gate view without a
/// device session) and does NOT call `discover` because Dart has no real
/// device-session entry yet. Every value shown comes from these responses.
class OverlayNetworkApi {
  OverlayNetworkApi({this.client, Uri? baseUri})
    : _baseUri = baseUri ?? Uri.parse(RemoteCore.baseUrl);

  final http.Client? client;
  final Uri _baseUri;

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

  Future<Object?> _network(String networkOp) async {
    final body = await _call('gate_network', {
      'request': {'protocol': kGateNetworkProtocol, 'op': networkOp},
    });
    return _unwrapResult(body);
  }

  /// Reads `gate_network_status` and `list_acls`.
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
    final rawAcls = await _network('list_acls');
    final acls = <OverlayAcl>[
      if (rawAcls is List)
        for (final item in rawAcls)
          if (item is Map) OverlayAcl.fromJson(Map<String, dynamic>.from(item)),
    ];

    final active = acls.where((a) => a.active).toList();
    final aclIdsByDevice = <String, List<String>>{};
    final servicesByDevice = <String, Set<String>>{};
    final sshAllowed = <String, bool>{};

    for (final acl in active) {
      final target = acl.toDeviceId;
      if (target.isEmpty) continue;
      aclIdsByDevice.putIfAbsent(target, () => []).add(acl.aclId);
      servicesByDevice.putIfAbsent(target, () => <String>{}).add(acl.service);
      sshAllowed[target] = (sshAllowed[target] ?? false) || acl.allowsSsh;
    }

    final devices = <OverlayAuthorizedDevice>[];
    for (final entry in aclIdsByDevice.entries) {
      final services = servicesByDevice[entry.key]!.toList()..sort();
      devices.add(
        OverlayAuthorizedDevice(
          deviceId: entry.key,
          allowsSsh: sshAllowed[entry.key] ?? false,
          aclIds: entry.value,
          services: services,
        ),
      );
    }
    devices.sort((a, b) => a.label.compareTo(b.label));

    return OverlayNetworkSnapshot(status: status, acls: acls, devices: devices);
  }
}
