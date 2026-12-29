import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:http/http.dart' as http;

import '../port/port_session_store.dart';

/// Client for the Gate Hub mic-arbitration registry.
///
/// The browser build never holds the Gate Hub bearer token. It calls a
/// same-origin, access-protected reverse proxy (nginx "/port-app/hub/") which
/// injects the token server-side. Native builds may pass [bearerToken]
/// explicitly; it is never logged.
class GateHubClient {
  GateHubClient({
    this._client,
    Uri? baseUri,
    this.bearerToken,
    this.tokenProvider,
  }) : baseUri = baseUri ?? defaultBaseUri();

  final http.Client? _client;
  final Uri baseUri;
  final String? bearerToken;

  /// Optional dynamic bearer token provider (defaults to [PortSessionStore] on
  /// native platforms so requests to /gatehub/ carry the signed Port session).
  final String? Function()? tokenProvider;

  /// Same-origin Basic-auth proxy on web (/port-app/hub/); direct /gatehub/
  /// with Port session Bearer auth on native platforms (PC / Android / iOS).
  static Uri defaultBaseUri() {
    const override = String.fromEnvironment('PORT_HUB_BASE');
    if (override.isNotEmpty) return Uri.parse(override);
    final base = Uri.base;
    if (base.scheme == 'http' || base.scheme == 'https') {
      return base.resolve('hub/');
    }
    return Uri.parse('https://omb.x-connect.ai/gatehub/');
  }

  String? _effectiveToken() {
    if (bearerToken != null && bearerToken!.isNotEmpty) return bearerToken;
    final dynamicTok = tokenProvider?.call();
    if (dynamicTok != null && dynamicTok.isNotEmpty) return dynamicTok;
    if (!kIsWeb) {
      final sessionTok = PortSessionStore.instance.token;
      if (sessionTok.isNotEmpty) return sessionTok;
    }
    return null;
  }

  Map<String, String> _headers({bool json = false}) {
    final tok = _effectiveToken();
    return {
      'Accept': 'application/json',
      if (json) 'Content-Type': 'application/json',
      if (tok != null && tok.isNotEmpty) 'Authorization': 'Bearer $tok',
    };
  }

  Future<Map<String, dynamic>> _get(
    String path, [
    Map<String, String>? q,
  ]) async {
    final client = _client ?? http.Client();
    try {
      final uri = baseUri.resolve(path).replace(queryParameters: q);
      final res = await client
          .get(uri, headers: _headers())
          .timeout(const Duration(seconds: 12));
      return _decode(res);
    } finally {
      if (_client == null) client.close();
    }
  }

  Future<Map<String, dynamic>> _post(
    String path,
    Map<String, dynamic> body,
  ) async {
    final client = _client ?? http.Client();
    try {
      final res = await client
          .post(
            baseUri.resolve(path),
            headers: _headers(json: true),
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 30));
      return _decode(res);
    } finally {
      if (_client == null) client.close();
    }
  }

  Map<String, dynamic> _decode(http.Response res) {
    if (res.statusCode == 401 || res.statusCode == 403) {
      throw GateHubException(
        'Gate Hub 未授权（HTTP ${res.statusCode}）：'
        '请先登录 Port 会话后再访问 Gate Hub 服务列表与麦克风状态。',
        statusCode: res.statusCode,
      );
    }
    Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(res.bodyBytes));
    } on Object {
      throw GateHubException('Gate Hub 返回了无法解析的内容（HTTP ${res.statusCode}）');
    }
    if (decoded is! Map) {
      throw GateHubException('Gate Hub 返回格式异常（HTTP ${res.statusCode}）');
    }
    final map = Map<String, dynamic>.from(decoded);
    if (res.statusCode == 423) {
      final msg = _str(map['message']);
      throw GateHubException(
        msg.isEmpty ? 'Gate 声音锁已锁定，请先念口令解锁' : msg,
        statusCode: 423,
        locked: true,
      );
    }
    if (res.statusCode >= 500) {
      throw GateHubException(
        'Gate Hub 出错（HTTP ${res.statusCode}）',
        statusCode: res.statusCode,
      );
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw GateHubException('Gate Hub 请求失败', statusCode: res.statusCode);
    }
    return map;
  }

  Future<MicState> fetchMic() async => MicState.fromJson(await _get('api/mic'));

  Future<List<HubApp>> fetchApps() async {
    final json = await _get('api/apps');
    final raw = json['apps'];
    if (raw is! List) return const [];
    return [
      for (final item in raw)
        if (item is Map) HubApp.fromJson(Map<String, dynamic>.from(item)),
    ];
  }

  Future<List<CatalogService>> fetchCatalog([String query = '']) async {
    final json = await _get(
      'api/catalog',
      query.trim().isEmpty ? null : {'q': query.trim()},
    );
    final raw = json['services'];
    if (raw is! List) return const [];
    return [
      for (final item in raw)
        if (item is Map)
          CatalogService.fromJson(Map<String, dynamic>.from(item)),
    ];
  }

  Future<HubActionResult> assignMic(String appId) async =>
      HubActionResult.fromJson(
        await _post('api/mic/assign', {'app_id': appId}),
      );

  Future<HubActionResult> reclaimMic() async =>
      HubActionResult.fromJson(await _post('api/mic/reclaim', const {}));

  Future<HubActionResult> resolveVoice(String text) async =>
      HubActionResult.fromJson(
        await _post('api/voice/resolve', {'text': text}),
      );

  /// Registers/probes a catalog service or custom URL in the Gate Hub registry.
  Future<HubActionResult> connect(Map<String, dynamic> body) async =>
      HubActionResult.fromJson(await _post('api/connect', body));

  /// Reads the server-side Gate voice lock state.
  Future<GateHubLockState> fetchLockState() async =>
      GateHubLockState.fromJson(await _get('api/lock'));

  /// Engages the server-side Gate voice lock (blocks bridge/voice/mic assign).
  Future<GateHubLockState> engageLock({
    String reason = 'manual',
    String deviceId = '',
  }) async => GateHubLockState.fromJson(
    await _post('api/lock', {
      'reason': reason,
      if (deviceId.isNotEmpty) 'device_id': deviceId,
    }),
  );

  /// Releases the server-side Gate voice lock using a Port-signed unlock grant.
  Future<GateHubLockState> releaseLock({
    required String unlockGrant,
    String deviceId = '',
  }) async => GateHubLockState.fromJson(
    await _post('api/unlock', {
      'unlock_grant': unlockGrant,
      if (deviceId.isNotEmpty) 'device_id': deviceId,
    }),
  );
}

class GateHubLockState {
  const GateHubLockState({
    required this.locked,
    this.reason = '',
    this.deviceId = '',
    this.lockedAt = '',
    this.unlockedAt = '',
    this.unlockVpStatus = '',
    this.message = '',
  });

  final bool locked;
  final String reason;
  final String deviceId;
  final String lockedAt;
  final String unlockedAt;
  final String unlockVpStatus;
  final String message;

  factory GateHubLockState.fromJson(Map<String, dynamic> j) => GateHubLockState(
    locked: j['ok'] != true || j['locked'] != false,
    reason: _str(j['reason']),
    deviceId: _str(j['device_id']),
    lockedAt: _str(j['locked_at']),
    unlockedAt: _str(j['unlocked_at']),
    unlockVpStatus: _str(j['unlock_vp_status']),
    message: _str(j['message']),
  );
}

class GateHubException implements Exception {
  const GateHubException(
    this.message, {
    this.statusCode = 0,
    this.locked = false,
  });
  final String message;
  final int statusCode;
  final bool locked;
  @override
  String toString() => message;
}

String _str(Object? v) => v is String ? v : (v == null ? '' : '$v');

class MicCandidate {
  const MicCandidate({
    required this.id,
    required this.name,
    required this.kind,
    required this.status,
    required this.lastHeartbeat,
  });

  final String id;
  final String name;
  final String kind;
  final String status;
  final String lastHeartbeat;

  factory MicCandidate.fromJson(Map<String, dynamic> j) => MicCandidate(
    id: _str(j['id']),
    name: _str(j['name']),
    kind: _str(j['kind']),
    status: _str(j['status']),
    lastHeartbeat: _str(j['last_heartbeat']),
  );
}

class MicState {
  const MicState({
    required this.holderId,
    required this.holderName,
    required this.holderUpdatedAt,
    required this.candidates,
  });

  final String holderId;
  final String holderName;
  final String holderUpdatedAt;
  final List<MicCandidate> candidates;

  factory MicState.fromJson(Map<String, dynamic> j) {
    final holder = j['holder'] is Map
        ? Map<String, dynamic>.from(j['holder'] as Map)
        : const <String, dynamic>{};
    final raw = j['candidates'];
    return MicState(
      holderId: _str(holder['id']),
      holderName: _str(holder['name']),
      holderUpdatedAt: _str(holder['updated_at']),
      candidates: [
        if (raw is List)
          for (final c in raw)
            if (c is Map) MicCandidate.fromJson(Map<String, dynamic>.from(c)),
      ],
    );
  }
}

class HubPage {
  const HubPage({required this.name, required this.url});
  final String name;
  final String url;
}

class HubApp {
  const HubApp({
    required this.id,
    required this.name,
    required this.kind,
    required this.url,
    required this.pages,
    required this.micCapable,
    required this.status,
    required this.online,
    required this.lastError,
    required this.lastHeartbeat,
    required this.updatedAt,
  });

  final String id;
  final String name;
  final String kind;
  final String url;
  final List<HubPage> pages;
  final bool micCapable;
  final String status;
  final bool online;
  final String lastError;
  final String lastHeartbeat;
  final String updatedAt;

  factory HubApp.fromJson(Map<String, dynamic> j) {
    final pages = j['pages'];
    return HubApp(
      id: _str(j['id']),
      name: _str(j['name']),
      kind: _str(j['kind']),
      url: _str(j['url']),
      pages: [
        if (pages is List)
          for (final p in pages)
            if (p is Map) HubPage(name: _str(p['name']), url: _str(p['url'])),
      ],
      micCapable: j['mic_capable'] == true,
      status: _str(j['status']),
      online: j['online'] == true || j['status'] == 'connected',
      lastError: _str(j['last_error']),
      lastHeartbeat: _str(j['last_heartbeat']),
      updatedAt: _str(j['updated_at']),
    );
  }
}

class CatalogService {
  const CatalogService({
    required this.id,
    required this.name,
    required this.kind,
    required this.category,
    required this.summary,
    required this.url,
    required this.micCapable,
    required this.connected,
    required this.status,
  });

  final String id;
  final String name;
  final String kind;
  final String category;
  final String summary;
  final String url;
  final bool micCapable;
  final bool connected;
  final String status;

  factory CatalogService.fromJson(Map<String, dynamic> j) => CatalogService(
    id: _str(j['id']),
    name: _str(j['name']),
    kind: _str(j['kind']),
    category: _str(j['category']).isEmpty ? '其他' : _str(j['category']),
    summary: _str(j['summary']),
    url: _str(j['url']),
    micCapable: j['mic_capable'] == true,
    connected: j['connected'] == true,
    status: _str(j['status']),
  );
}

class HubActionResult {
  const HubActionResult({
    required this.ok,
    required this.message,
    this.action = '',
    this.url = '',
    this.holderId = '',
    this.status = '',
  });

  final bool ok;
  final String message;
  final String action;
  final String url;
  final String holderId;
  final String status;

  factory HubActionResult.fromJson(Map<String, dynamic> j) {
    final holder = j['holder'] is Map
        ? Map<String, dynamic>.from(j['holder'] as Map)
        : const <String, dynamic>{};
    final app = j['app'] is Map
        ? Map<String, dynamic>.from(j['app'] as Map)
        : const <String, dynamic>{};
    final message = _str(j['message']).isNotEmpty
        ? _str(j['message'])
        : _str(j['error']);
    return HubActionResult(
      ok: j['ok'] == true,
      message: message,
      action: _str(j['action']),
      url: _str(j['url']),
      holderId: _str(holder['id']),
      status: _str(app['status']).isNotEmpty
          ? _str(app['status'])
          : _str(j['status']),
    );
  }
}
