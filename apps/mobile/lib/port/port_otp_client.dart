import 'dart:convert';

import 'package:http/http.dart' as http;

/// One waiting verification code, as listed by GET /api/otp/pending
/// (sender and times only; the code itself is never included).
class OtpPendingItem {
  const OtpPendingItem({
    required this.senderLabel,
    required this.receivedAt,
    required this.expiresAt,
  });

  final String senderLabel;
  final DateTime? receivedAt;
  final DateTime? expiresAt;

  factory OtpPendingItem.fromJson(Map<String, dynamic> j) => OtpPendingItem(
    senderLabel: (j['sender_label'] as String?) ?? '未知发件人',
    receivedAt: DateTime.tryParse((j['received_at'] as String?) ?? ''),
    expiresAt: DateTime.tryParse((j['expires_at'] as String?) ?? ''),
  );
}

class OtpPendingResult {
  const OtpPendingResult({
    required this.httpStatus,
    required this.ok,
    this.count = 0,
    this.locked = false,
    this.items = const <OtpPendingItem>[],
    this.message = '',
  });

  final int httpStatus;
  final bool ok;
  final int count;
  final bool locked;
  final List<OtpPendingItem> items;
  final String message;

  bool get unauthorized => httpStatus == 401;
}

/// One verification code released by GET /api/otp/latest.
class OtpCodeItem {
  const OtpCodeItem({
    required this.code,
    required this.senderLabel,
    required this.receivedAt,
  });

  final String code;
  final String senderLabel;
  final DateTime? receivedAt;

  factory OtpCodeItem.fromJson(Map<String, dynamic> j) => OtpCodeItem(
    code: (j['code'] as String?) ?? '',
    senderLabel: (j['sender_label'] as String?) ?? '未知发件人',
    receivedAt: DateTime.tryParse((j['received_at'] as String?) ?? ''),
  );
}

class OtpLatestResult {
  const OtpLatestResult({
    required this.httpStatus,
    required this.ok,
    this.items = const <OtpCodeItem>[],
    this.error = '',
    this.message = '',
  });

  final int httpStatus;
  final bool ok;
  final List<OtpCodeItem> items;
  final String error;
  final String message;

  bool get locked => httpStatus == 423;

  /// Oldest first, as returned by the backend.
  OtpCodeItem? get first => items.isEmpty ? null : items.first;
}

/// Client for the Port OTP inbox (codes forwarded by the iPhone Shortcut).
class PortOtpClient {
  PortOtpClient({http.Client? httpClient, String? baseUrl})
    : _http = httpClient ?? http.Client(),
      baseUrl = (baseUrl ?? defaultBaseUrl).replaceAll(RegExp(r'/+$'), '');

  static const String defaultBaseUrl = 'https://omb.x-connect.ai/port';

  final http.Client _http;
  final String baseUrl;

  static Map<String, dynamic> _decode(String body) {
    try {
      final d = jsonDecode(body);
      if (d is Map<String, dynamic>) return d;
    } on FormatException {
      // fall through
    }
    return <String, dynamic>{};
  }

  Future<OtpPendingResult> pending(String sessionToken) async {
    if (sessionToken.isEmpty) {
      return const OtpPendingResult(httpStatus: 401, ok: false, message: '未登录 Port');
    }
    try {
      final res = await _http
          .get(
            Uri.parse('$baseUrl/api/otp/pending'),
            headers: {'Authorization': 'Bearer $sessionToken'},
          )
          .timeout(const Duration(seconds: 10));
      final j = _decode(res.body);
      final items = ((j['items'] as List<dynamic>?) ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(OtpPendingItem.fromJson)
          .toList();
      return OtpPendingResult(
        httpStatus: res.statusCode,
        ok: res.statusCode == 200 && j['ok'] == true,
        count: (j['count'] as num?)?.toInt() ?? items.length,
        locked: j['locked'] == true,
        items: items,
        message: (j['message'] as String?) ?? '',
      );
    } on Object {
      return const OtpPendingResult(httpStatus: 0, ok: false, message: '无法连接 Port 后端');
    }
  }

  /// Reads (and deletes) the queued codes. Needs the Port session and a fresh,
  /// unused unlock grant from POST /api/lock/verify.
  Future<OtpLatestResult> latest(String sessionToken, String unlockGrant) async {
    if (sessionToken.isEmpty) {
      return const OtpLatestResult(httpStatus: 401, ok: false, error: 'unauthorized', message: '未登录 Port');
    }
    if (unlockGrant.isEmpty) {
      return const OtpLatestResult(httpStatus: 403, ok: false, error: 'unlock_grant_required', message: '需要先朗读口令');
    }
    try {
      final res = await _http
          .get(
            Uri.parse('$baseUrl/api/otp/latest'),
            headers: {
              'Authorization': 'Bearer $sessionToken',
              'X-Unlock-Grant': unlockGrant,
            },
          )
          .timeout(const Duration(seconds: 15));
      final j = _decode(res.body);
      final items = ((j['items'] as List<dynamic>?) ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(OtpCodeItem.fromJson)
          .where((e) => e.code.isNotEmpty)
          .toList();
      return OtpLatestResult(
        httpStatus: res.statusCode,
        ok: res.statusCode == 200 && j['ok'] == true,
        items: items,
        error: (j['error'] as String?) ?? '',
        message: (j['message'] as String?) ?? '',
      );
    } on Object {
      return const OtpLatestResult(httpStatus: 0, ok: false, error: 'network', message: '无法连接 Port 后端');
    }
  }
}
