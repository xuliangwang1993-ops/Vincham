import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'incoming_verification.dart';

class PortStepUpChallenge {
  const PortStepUpChallenge({
    required this.stepupId,
    required this.challengeCode,
    required this.remainingSeconds,
  });

  final String stepupId;
  final String challengeCode;
  final int remainingSeconds;

  factory PortStepUpChallenge.fromJson(Map<String, dynamic> json) =>
      PortStepUpChallenge(
        stepupId: (json['stepup_id'] as String?) ?? '',
        challengeCode: (json['challenge_code'] as String?) ?? '',
        remainingSeconds: (json['remaining_seconds'] as num?)?.toInt() ?? 120,
      );
}

class PortDriftInfo {
  const PortDriftInfo({
    required this.driftScore,
    required this.threshold,
    required this.stepupRequired,
    required this.reasons,
  });

  final double driftScore;
  final double threshold;
  final bool stepupRequired;
  final List<String> reasons;

  factory PortDriftInfo.fromJson(Map<String, dynamic> json) => PortDriftInfo(
    driftScore: (json['drift_score'] as num?)?.toDouble() ?? 0.0,
    threshold: (json['threshold'] as num?)?.toDouble() ?? 50.0,
    stepupRequired: json['stepup_required'] == true,
    reasons: ((json['reasons'] as List<dynamic>?) ?? const [])
        .map((e) => e.toString())
        .toList(),
  );
}

class PortVerifyResult {
  const PortVerifyResult({
    required this.ok,
    required this.unlocked,
    required this.status,
    required this.codeOk,
    required this.codeReason,
    required this.sttText,
    required this.extractedDigits,
    required this.verifiedCode,
    required this.voiceprintOk,
    required this.voiceprintCode,
    required this.voiceprintReason,
    this.voiceprintScore,
    this.padResult = 'unavailable',
    this.stepupRequired = false,
    this.stepup,
    this.drift,
    this.fedIntoEnrolment = false,
    this.auditRecordHash = '',
    this.auditSeq = 0,
    this.returnUrl = '',
  });

  final bool ok;
  final bool unlocked;
  final String status;
  final bool codeOk;
  final String codeReason;
  final String sttText;
  final String extractedDigits;
  final String verifiedCode;
  final bool voiceprintOk;
  final String voiceprintCode;
  final String voiceprintReason;
  final double? voiceprintScore;
  final String padResult;
  final bool stepupRequired;
  final PortStepUpChallenge? stepup;
  final PortDriftInfo? drift;
  final bool fedIntoEnrolment;
  final String auditRecordHash;
  final int auditSeq;
  final String returnUrl;

  factory PortVerifyResult.fromJson(Map<String, dynamic> json) {
    final autoEnroll = json['auto_enroll'] as Map<String, dynamic>?;
    final stepupJson = json['stepup'] as Map<String, dynamic>?;
    final driftJson = json['drift'] as Map<String, dynamic>?;
    return PortVerifyResult(
      ok: json['ok'] == true,
      unlocked: json['unlocked'] == true,
      status:
          (json['status'] as String?) ??
          (json['ok'] == true ? 'allow' : 'deny'),
      codeOk: json['code_ok'] == true,
      codeReason: (json['code_reason'] as String?) ?? '',
      sttText: (json['stt_text'] as String?) ?? '',
      extractedDigits: (json['extracted_digits'] as String?) ?? '',
      verifiedCode: (json['verified_code'] as String?) ?? '',
      voiceprintOk: json['voiceprint_ok'] == true,
      voiceprintCode: (json['voiceprint_code'] as String?) ?? '',
      voiceprintReason: (json['voiceprint_reason'] as String?) ?? '',
      voiceprintScore: (json['voiceprint_score'] as num?)?.toDouble(),
      padResult: (json['pad_result'] as String?) ?? 'unavailable',
      stepupRequired: json['stepup_required'] == true,
      stepup: stepupJson == null
          ? null
          : PortStepUpChallenge.fromJson(stepupJson),
      drift: driftJson == null ? null : PortDriftInfo.fromJson(driftJson),
      fedIntoEnrolment: autoEnroll?['enrolled'] == true,
      auditRecordHash: (json['audit_record_hash'] as String?) ?? '',
      auditSeq: (json['audit_seq'] as num?)?.toInt() ?? 0,
      returnUrl: (json['return_url'] as String?) ?? '',
    );
  }
}

class PortKeyStatus {
  const PortKeyStatus({
    required this.stage,
    required this.maturityScore,
    required this.isGreen,
    required this.shadowMode,
    required this.usableAsPassCredential,
    this.yellowDaysElapsed = 0.0,
    this.yellowDaysRequired = 7,
    this.yellowAgreeCount = 0,
    this.yellowAgreeRequired = 15,
  });

  final String stage; // 'red' | 'yellow' | 'green'
  final double maturityScore; // 0.0 .. 1.0
  final bool isGreen;
  final bool shadowMode;
  final bool usableAsPassCredential;
  final double yellowDaysElapsed;
  final int yellowDaysRequired;
  final int yellowAgreeCount;
  final int yellowAgreeRequired;

  factory PortKeyStatus.fromJson(Map<String, dynamic> json) {
    final yp = (json['yellow_progress'] as Map<String, dynamic>?) ?? const {};
    return PortKeyStatus(
      stage: (json['stage'] as String?) ?? 'red',
      maturityScore: ((json['maturity_score'] as num?)?.toDouble() ?? 0.0)
          .clamp(0.0, 1.0),
      isGreen: json['is_green'] == true,
      shadowMode: json['shadow_mode'] == true,
      usableAsPassCredential: json['usable_as_pass_credential'] == true,
      yellowDaysElapsed: (yp['days_elapsed'] as num?)?.toDouble() ?? 0.0,
      yellowDaysRequired: (yp['days_required'] as num?)?.toInt() ?? 7,
      yellowAgreeCount: (yp['agree_count'] as num?)?.toInt() ?? 0,
      yellowAgreeRequired: (yp['agree_required'] as num?)?.toInt() ?? 15,
    );
  }
}

class BehaviouralSignalsPayload {
  const BehaviouralSignalsPayload({
    required this.deviceId,
    this.coarseLocation = '',
    this.localHour,
    this.timeToStartMs,
  });

  final String deviceId;
  final String coarseLocation;
  final int? localHour;
  final int? timeToStartMs;
}

/// Client for the Sydney Vultr Port backend (https://omb.x-connect.ai/port).
/// Never embeds access tokens; authenticates via user passcode -> signed session token.
class PortBackendClient {
  PortBackendClient({
    String? baseUrl,
    http.Client? httpClient,
    String? sessionToken,
  }) : baseUrl = (baseUrl ?? defaultBaseUrl).replaceAll(RegExp(r'/+$'), ''),
       _http = httpClient ?? http.Client(),
       _sessionToken = sessionToken ?? '';

  static const String defaultBaseUrl = 'https://omb.x-connect.ai/port';

  final String baseUrl;
  final http.Client _http;
  String _sessionToken;

  String get sessionToken => _sessionToken;
  bool get isAuthenticated => _sessionToken.isNotEmpty;

  void setSessionToken(String token) {
    _sessionToken = token.trim();
  }

  Map<String, String> _authHeaders() => {
    if (_sessionToken.isNotEmpty) 'Authorization': 'Bearer $_sessionToken',
  };

  /// Logs in with the user-entered passcode and stores the signed session token.
  Future<({bool ok, String message, String sessionToken})> login(
    String passcode,
  ) async {
    final resp = await _http.post(
      Uri.parse('$baseUrl/api/auth/login'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({'passcode': passcode.trim()}),
    );
    final data = _decodeJson(resp.body);
    if (resp.statusCode == 200 && data['ok'] == true) {
      final tok = (data['session_token'] as String?) ?? '';
      _sessionToken = tok;
      return (ok: true, message: '已登录 Vincham Port', sessionToken: tok);
    }
    return (
      ok: false,
      message: (data['message'] as String?) ?? '登录失败 (HTTP ${resp.statusCode})',
      sessionToken: '',
    );
  }

  Future<Map<String, dynamic>> getVoiceprintStatus() async {
    final resp = await _http.get(
      Uri.parse('$baseUrl/api/voiceprint/status'),
      headers: _authHeaders(),
    );
    return _decodeJson(resp.body);
  }

  Future<({bool ok, String message})> enrollVoiceprint(
    Uint8List wavBytes, {
    String filename = 'port-enroll.wav',
  }) async {
    final req = http.MultipartRequest(
      'POST',
      Uri.parse('$baseUrl/api/voiceprint/enroll'),
    );
    req.headers.addAll(_authHeaders());
    req.files.add(
      http.MultipartFile.fromBytes('audio', wavBytes, filename: filename),
    );
    final streamed = await _http.send(req);
    final body = await streamed.stream.bytesToString();
    final data = _decodeJson(body);
    if ((streamed.statusCode == 200 || streamed.statusCode == 201) &&
        data['ok'] == true) {
      return (ok: true, message: '声纹登记成功');
    }
    return (
      ok: false,
      message:
          (data['error'] as String?) ??
          (data['message'] as String?) ??
          '声纹登记失败 (HTTP ${streamed.statusCode})',
    );
  }

  Future<PortVerifyResult> verifyIncoming({
    required Uint8List audioBytes,
    required String expectedCode,
    required IncomingVerificationSource source,
    String sourceApp = '',
    String returnUrl = '',
    BehaviouralSignalsPayload? signals,
    String? stepupId,
    bool stepupConfirmed = false,
    String filename = 'port-verify.wav',
  }) async {
    final req = http.MultipartRequest(
      'POST',
      Uri.parse('$baseUrl/api/verify/incoming'),
    );
    req.headers.addAll(_authHeaders());
    req.fields['expected_code'] = expectedCode.trim();
    req.fields['source'] = source.apiKey;
    if (sourceApp.isNotEmpty) req.fields['source_app'] = sourceApp;
    if (returnUrl.isNotEmpty) req.fields['return_url'] = returnUrl;
    if (signals != null) {
      if (signals.deviceId.isNotEmpty) {
        req.fields['device_id'] = signals.deviceId;
      }
      if (signals.coarseLocation.isNotEmpty) {
        req.fields['coarse_location'] = signals.coarseLocation;
      }
      if (signals.localHour != null) {
        req.fields['local_hour'] = signals.localHour.toString();
      }
      if (signals.timeToStartMs != null) {
        req.fields['time_to_start_ms'] = signals.timeToStartMs.toString();
      }
    }
    if (stepupId != null && stepupId.isNotEmpty) {
      req.fields['stepup_id'] = stepupId;
      req.fields['stepup_confirmed'] = stepupConfirmed ? 'true' : 'false';
    }
    req.files.add(
      http.MultipartFile.fromBytes('audio', audioBytes, filename: filename),
    );

    final streamed = await _http.send(req);
    final body = await streamed.stream.bytesToString();
    final data = _decodeJson(body);
    if (streamed.statusCode == 401) {
      return const PortVerifyResult(
        ok: false,
        unlocked: false,
        status: 'unauthorized',
        codeOk: false,
        codeReason: '请先使用访问口令登录 Vincham Port',
        sttText: '',
        extractedDigits: '',
        verifiedCode: '',
        voiceprintOk: false,
        voiceprintCode: 'unauthorized',
        voiceprintReason: '未登录或会话已过期',
      );
    }
    return PortVerifyResult.fromJson(data);
  }

  Future<bool> syncGateVerifier({
    required String salt,
    required String hash,
    required int iterations,
    required int phraseLength,
    required double threshold,
    required List<String> deletionHashes,
  }) => _writeVerifier({
    'salt': salt,
    'hash': hash,
    'iterations': iterations,
    'phrase_length': phraseLength,
    'fuzzy_threshold': threshold,
    'deletion_hashes': deletionHashes,
  });

  Future<bool> clearGateVerifier() => _writeVerifier(null);

  Future<bool> _writeVerifier(Map<String, Object>? body) async {
    if (!isAuthenticated) return false;
    final uri = Uri.parse('$baseUrl/api/lock/passphrase');
    final session = _sessionToken;
    final request = body == null
        ? _http.delete(uri, headers: _authHeaders())
        : _http.post(
            uri,
            headers: {..._authHeaders(), 'Content-Type': 'application/json'},
            body: jsonEncode(body),
          );
    final response = await request.timeout(const Duration(seconds: 12));
    if (session != _sessionToken || response.statusCode != 200) return false;
    final data = _decodeJson(response.body);
    return data['ok'] == true && data['configured'] == (body != null);
  }

  Future<PortKeyStatus> getKeyStatus() async {
    final resp = await _http.get(
      Uri.parse('$baseUrl/api/key/status'),
      headers: _authHeaders(),
    );
    return PortKeyStatus.fromJson(_decodeJson(resp.body));
  }

  Future<Map<String, dynamic>> verifyAuditChain() async {
    final resp = await _http.get(
      Uri.parse('$baseUrl/api/audit/verify-chain'),
      headers: _authHeaders(),
    );
    return _decodeJson(resp.body);
  }

  Map<String, dynamic> _decodeJson(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) return decoded;
    } on FormatException {
      // Fall through to empty map.
    }
    return <String, dynamic>{};
  }
}
