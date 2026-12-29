import 'dart:convert';

import 'package:http/http.dart' as http;

/// Client for the Gate Hub mic-arbitration registry.
///
/// The browser build never holds the Gate Hub bearer token. It calls a
/// same-origin, access-protected reverse proxy (nginx "/port-app/hub/") which
/// injects the token server-side. Native builds may pass [bearerToken]
/// explicitly; it is never logged.
class GateHubClient {
  GateHubClient({this._client, Uri? baseUri, this.bearerToken})
    : baseUri = baseUri ?? defaultBaseUri();

  final http.Client? _client;
  final Uri baseUri;
  final String? bearerToken;

  /// Same-origin proxy path on web; the public deployment URL elsewhere.
  static Uri defaultBaseUri() {
    const override = String.fromEnvironment('PORT_HUB_BASE');
    if (override.isNotEmpty) return Uri.parse(override);
    final base = Uri.base;
    if (base.scheme == 'http' || base.scheme == 'https') {
      return base.resolve('hub/');
    }
    return Uri.parse('https://omb.x-connect.ai/port-app/hub/');
  }

  Map<String, String> _headers({bool json = false}) => {
    'Accept': 'application/json',
    if (json) 'Content-Type': 'application/json',
    if (bearerToken != null && bearerToken!.isNotEmpty)
      'Authorization': 'Bearer $bearerToken',
  };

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
        'Gate Hub 未连接（HTTP ${res.statusCode} 未授权）：'
        '原生客户端访问 Gate Hub 被拒绝，服务列表和麦克风状态暂不可用。',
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
    if (res.statusCode >= 500) {
      throw GateHubException('Gate Hub 出错（HTTP ${res.statusCode}）');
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
}

class GateHubException implements Exception {
  const GateHubException(this.message);
  final String message;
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
