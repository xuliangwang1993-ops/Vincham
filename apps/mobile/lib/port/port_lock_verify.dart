import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// Result of POST /api/lock/verify on the Port backend.
class PortLockVerifyResult {
  const PortLockVerifyResult({
    required this.httpStatus,
    required this.ok,
    required this.sttOk,
    required this.transcript,
    required this.sttError,
    required this.voiceprintStatus,
    required this.voiceprintCode,
    required this.voiceprintReason,
    this.voiceprintScore,
    this.padResult = 'unavailable',
    this.padFlagged = false,
    this.message = '',
    this.auditSeq = 0,
    this.unlockGrant = '',
    this.unlockGrantVpStatus = '',
  });

  final int httpStatus;
  final bool ok;
  final bool sttOk;
  final String transcript;
  final String sttError;

  /// 'matched' | 'mismatched' | 'unavailable'
  final String voiceprintStatus;
  final String voiceprintCode;
  final String voiceprintReason;
  final double? voiceprintScore;
  final String padResult;
  final bool padFlagged;
  final String message;
  final int auditSeq;

  /// Short-lived HMAC-signed unlock grant issued by Port /api/lock/verify.
  final String unlockGrant;
  final String unlockGrantVpStatus;

  bool get unauthorized => httpStatus == 401;
  bool get rateLimited => httpStatus == 429;

  factory PortLockVerifyResult.failure(int status, String message) =>
      PortLockVerifyResult(
        httpStatus: status,
        ok: false,
        sttOk: false,
        transcript: '',
        sttError: message,
        voiceprintStatus: 'unavailable',
        voiceprintCode: status == 401 ? 'unauthorized' : '',
        voiceprintReason: message,
        message: message,
      );

  factory PortLockVerifyResult.fromJson(int status, Map<String, dynamic> j) {
    var vp = (j['voiceprint_status'] as String?) ?? 'unavailable';
    if (vp != 'matched' && vp != 'mismatched') vp = 'unavailable';
    // Defence in depth: a "matched" without voiceprint_ok is not trusted.
    if (vp == 'matched' && j['voiceprint_ok'] != true) vp = 'unavailable';
    if (j['pad_flagged'] == true) vp = 'mismatched';
    return PortLockVerifyResult(
      httpStatus: status,
      ok: j['ok'] == true,
      sttOk: j['stt_ok'] == true,
      transcript: (j['transcript'] as String?) ?? '',
      sttError: (j['stt_error'] as String?) ?? '',
      voiceprintStatus: vp,
      voiceprintCode: (j['voiceprint_code'] as String?) ?? '',
      voiceprintReason: (j['voiceprint_reason'] as String?) ?? '',
      voiceprintScore: (j['voiceprint_score'] as num?)?.toDouble(),
      padResult: (j['pad_result'] as String?) ?? 'unavailable',
      padFlagged: j['pad_flagged'] == true,
      message: (j['message'] as String?) ?? '',
      auditSeq: (j['audit_seq'] as num?)?.toInt() ?? 0,
      unlockGrant: (j['unlock_grant'] as String?) ?? '',
      unlockGrantVpStatus: (j['unlock_grant_vp_status'] as String?) ?? '',
    );
  }
}

/// Uploads one spoken-passphrase recording to the Port backend, which runs
/// speech-to-text and the SpeechBrain voiceprint / anti-spoof check.
Future<PortLockVerifyResult> postLockVerify({
  required http.Client httpClient,
  required String baseUrl,
  required String sessionToken,
  required Uint8List wavBytes,
  String purpose = 'unlock',
  String platform = '',
  Duration timeout = const Duration(seconds: 90),
}) async {
  if (sessionToken.isEmpty) {
    return PortLockVerifyResult.failure(401, '未登录 Port');
  }
  try {
    final req = http.MultipartRequest(
      'POST',
      Uri.parse('${baseUrl.replaceAll(RegExp(r'/+$'), '')}/api/lock/verify'),
    );
    req.headers['Authorization'] = 'Bearer $sessionToken';
    req.fields['purpose'] = purpose;
    if (platform.isNotEmpty) req.fields['platform'] = platform;
    req.files.add(
      http.MultipartFile.fromBytes(
        'audio',
        wavBytes,
        filename: 'gate-lock.wav',
      ),
    );
    final streamed = await httpClient.send(req).timeout(timeout);
    final body = await streamed.stream.bytesToString();
    Map<String, dynamic> data = {};
    try {
      final d = jsonDecode(body);
      if (d is Map<String, dynamic>) data = d;
    } on FormatException {
      // keep empty
    }
    if (streamed.statusCode == 401) {
      return PortLockVerifyResult.failure(401, 'Port 登录已过期，请重新登录');
    }
    if (streamed.statusCode == 429) {
      return PortLockVerifyResult.failure(429, '请求过于频繁，请稍后再试');
    }
    if (streamed.statusCode != 200) {
      return PortLockVerifyResult.failure(
        streamed.statusCode,
        (data['message'] as String?) ??
            'Port 后端错误 (HTTP ${streamed.statusCode})',
      );
    }
    return PortLockVerifyResult.fromJson(streamed.statusCode, data);
  } on Object {
    return PortLockVerifyResult.failure(0, '无法连接 Port 后端');
  }
}
