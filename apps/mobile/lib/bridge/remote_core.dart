import 'dart:convert';

import 'package:http/http.dart' as http;

import '../util/platform_int.dart';
import '../util/platform_int_from.dart';
import 'generated/audit.dart';
import 'generated/echo_gate.dart';
import 'generated/error.dart';
import 'generated/gate.dart';
import 'generated/key_state.dart';
import 'generated/mcp_hub.dart';
import 'generated/totp_vault.dart';
import 'generated/upload_queue.dart';

/// HTTP client for the localhost Vultr backend that runs the native Rust core.
///
/// Used only by the web build, where the Rust core cannot be loaded as wasm.
/// Every result comes from the backend's call into `soundtitle_core::ffi`;
/// core errors are rethrown as [SoundTitleError] so existing UI handling applies.
abstract final class RemoteCore {
  /// Override at build time with --dart-define=VINCHAM_BACKEND=http://127.0.0.1:8766
  static const String baseUrl = String.fromEnvironment(
    'VINCHAM_BACKEND',
    defaultValue: 'http://127.0.0.1:8766',
  );

  static Future<dynamic> call(
    String op, [
    Map<String, dynamic> args = const <String, dynamic>{},
  ]) async {
    final http.Response response;
    try {
      response = await http
          .post(
            Uri.parse('$baseUrl/v1/call'),
            headers: const {'content-type': 'application/json'},
            body: jsonEncode({'op': op, 'args': args}),
          )
          .timeout(const Duration(seconds: 20));
    } on Object catch (error) {
      throw StateError('后台核心连接失败（$baseUrl）：$error');
    }
    if (response.statusCode != 200) {
      throw StateError('后台核心返回 HTTP ${response.statusCode}');
    }
    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    if (decoded is! Map<String, dynamic>) {
      throw StateError('后台核心返回格式错误');
    }
    if (decoded['ok'] == true) return decoded['result'];
    final error = decoded['error'];
    if (error is Map<String, dynamic>) {
      throw SoundTitleError(
        code: errorCode(error['code']),
        message: '${error['message'] ?? ''}',
        retryable: error['retryable'] == true,
      );
    }
    throw StateError('后台核心返回错误');
  }

  static SoundTitleErrorCode errorCode(Object? name) => switch (name) {
    'InvalidInput' => SoundTitleErrorCode.invalidInput,
    'CryptoFailure' => SoundTitleErrorCode.cryptoFailure,
    'KeyNotReady' => SoundTitleErrorCode.keyNotReady,
    'RedKeyRestricted' => SoundTitleErrorCode.redKeyRestricted,
    'VoiceRejected' => SoundTitleErrorCode.voiceRejected,
    'SemanticPasswordRejected' => SoundTitleErrorCode.semanticPasswordRejected,
    'ChallengeExpired' => SoundTitleErrorCode.challengeExpired,
    'ChallengeReplay' => SoundTitleErrorCode.challengeReplay,
    'EchoContamination' => SoundTitleErrorCode.echoContamination,
    'AuditChainInvalid' => SoundTitleErrorCode.auditChainInvalid,
    'QueueFailure' => SoundTitleErrorCode.queueFailure,
    'StorageFailure' => SoundTitleErrorCode.storageFailure,
    'ProviderFailure' => SoundTitleErrorCode.providerFailure,
    'PermissionDenied' => SoundTitleErrorCode.permissionDenied,
    _ => SoundTitleErrorCode.internal,
  };

  static Map<String, dynamic> map(dynamic value) =>
      Map<String, dynamic>.from(value as Map);

  static int i(dynamic value) => (value as num).toInt();

  static KeyColor keyColor(dynamic value) =>
      value == 'Green' ? KeyColor.green : KeyColor.red;

  static KeyState keyState(dynamic value) => switch (value) {
    'Unregistered' => KeyState.unregistered,
    'RedDayOne' => KeyState.redDayOne,
    'GreenActive' => KeyState.greenActive,
    'Suspended' => KeyState.suspended,
    'Revoked' => KeyState.revoked,
    _ => throw StateError('未知钥匙状态：$value'),
  };

  static String keyStateName(KeyState state) => switch (state) {
    KeyState.unregistered => 'Unregistered',
    KeyState.redDayOne => 'RedDayOne',
    KeyState.greenActive => 'GreenActive',
    KeyState.suspended => 'Suspended',
    KeyState.revoked => 'Revoked',
  };

  static KeyStatus keyStatus(dynamic value) {
    final m = map(value);
    return KeyStatus(
      color: keyColor(m['color']),
      state: keyState(m['state']),
      enrollmentRound: i(m['enrollment_round']),
      requiredRounds: i(m['required_rounds']),
      canGateAgent: m['can_gate_agent'] == true,
      canPassiveEnroll: m['can_passive_enroll'] == true,
    );
  }

  static GateReadiness readiness(dynamic value) {
    final m = map(value);
    return GateReadiness(
      transportReady: m['transport_ready'] == true,
      captureReady: m['capture_ready'] == true,
      activeChallenges: i(m['active_challenges']),
      activeTokens: i(m['active_tokens']),
      lowRiskDenoiseAllowed: m['low_risk_denoise_allowed'] == true,
      greenOperationsAllowed: m['green_operations_allowed'] == true,
    );
  }

  static EnrollmentRound enrollmentRound(dynamic value) {
    final m = map(value);
    return EnrollmentRound(
      round: i(m['round']),
      phraseId: m['phrase_id'] as String,
      semanticVerified: m['semantic_verified'] == true,
      voiceVerified: m['voice_verified'] == true,
      echoClean: m['echo_clean'] == true,
      completedAtMs: platformInt64FromInt(i(m['completed_at_ms'])),
    );
  }

  static Map<String, dynamic> enrollmentRoundJson(EnrollmentRound r) => {
    'round': r.round,
    'phrase_id': r.phraseId,
    'semantic_verified': r.semanticVerified,
    'voice_verified': r.voiceVerified,
    'echo_clean': r.echoClean,
    'completed_at_ms': platformInt64ToInt(r.completedAtMs),
  };

  static String transportName(AgentTransport t) => switch (t) {
    AgentTransport.mcp => 'Mcp',
    AgentTransport.localIpc => 'LocalIpc',
    AgentTransport.restWebhook => 'RestWebhook',
  };

  static Map<String, dynamic> challengeRequestJson(GateChallengeRequest r) => {
    'protocol_version': r.protocolVersion,
    'agent_id': r.agentId,
    'operation': r.operation,
    'risk_level': r.riskLevel,
    'transport': transportName(r.transport),
    'nonce': r.nonce,
    'issued_at_ms': platformInt64ToInt(r.issuedAtMs),
    'mic_handoff': r.micHandoff,
  };

  static GateChallenge challenge(dynamic value) {
    final m = map(value);
    return GateChallenge(
      protocolVersion: m['protocol_version'] as String,
      challengeId: m['challenge_id'] as String,
      agentId: m['agent_id'] as String,
      operation: m['operation'] as String,
      nonce: m['nonce'] as String,
      expiresAtMs: platformInt64FromInt(i(m['expires_at_ms'])),
      requiredKey: keyColor(m['required_key']),
    );
  }

  static Map<String, dynamic> verificationJson(GateVerificationRequest r) => {
    'protocol_version': r.protocolVersion,
    'challenge_id': r.challengeId,
    'semantic_password': r.semanticPassword,
    'voiceprint_vector_b64': r.voiceprintVectorB64,
    'audio_session_id': r.audioSessionId,
  };

  static GateDecision decision(dynamic value) {
    final m = map(value);
    final token = m['token'];
    return GateDecision(
      allowed: m['allowed'] == true,
      reasonCode: m['reason_code'] as String,
      token: token == null ? null : gateToken(token),
      auditEventId: m['audit_event_id'] as String,
    );
  }

  static GateToken gateToken(dynamic value) {
    final m = map(value);
    return GateToken(
      protocolVersion: m['protocol_version'] as String,
      token: m['token'] as String,
      challengeId: m['challenge_id'] as String,
      agentId: m['agent_id'] as String,
      operation: m['operation'] as String,
      issuedAtMs: platformInt64FromInt(i(m['issued_at_ms'])),
      expiresAtMs: platformInt64FromInt(i(m['expires_at_ms'])),
      nonce: m['nonce'] as String,
      macAlgorithm: m['mac_algorithm'] as String,
    );
  }

  static Map<String, dynamic> echoFrameJson(EchoGateFrame f) => {
    'session_id': f.sessionId,
    'pcm16le_b64': f.pcm16LeB64,
    'timestamp_ms': platformInt64ToInt(f.timestampMs),
    'aec_residual_db': f.aecResidualDb,
    'echo_probability': f.echoProbability,
    'speech_probability': f.speechProbability,
  };

  static EchoGateResult echoResult(dynamic value) {
    final m = map(value);
    return EchoGateResult(
      disposition: switch (m['disposition']) {
        'VoiceprintEligible' => FrameDisposition.voiceprintEligible,
        'SemanticOnly' => FrameDisposition.semanticOnly,
        _ => FrameDisposition.discard,
      },
      semanticInterrupt: m['semantic_interrupt'] == true,
      echoProbability: (m['echo_probability'] as num).toDouble(),
      reason: m['reason'] as String,
    );
  }

  static Map<String, dynamic> uploadJobJson(UploadJob j) => {
    'job_id': j.jobId,
    'backend': switch (j.backend) {
      StorageBackend.s3 => 'S3',
      StorageBackend.r2 => 'R2',
      StorageBackend.supabaseStorage => 'SupabaseStorage',
      StorageBackend.sharedDirectory => 'SharedDirectory',
    },
    'object_key': j.objectKey,
    'local_path': j.localPath,
    'metadata': {
      'recording_id': j.metadata.recordingId,
      'created_at_ms': platformInt64ToInt(j.metadata.createdAtMs),
      'duration_ms': j.metadata.durationMs.toInt(),
      'sample_rate': j.metadata.sampleRate,
      'channels': j.metadata.channels,
      'sha256': j.metadata.sha256,
      'content_type': j.metadata.contentType,
    },
    'offset_bytes': j.offsetBytes.toInt(),
    'total_bytes': j.totalBytes.toInt(),
    'attempt': j.attempt,
  };

  static UploadStatus uploadStatus(dynamic value) => switch (value) {
    'Queued' => UploadStatus.queued,
    'Uploading' => UploadStatus.uploading,
    'Paused' => UploadStatus.paused,
    'Completed' => UploadStatus.completed,
    _ => UploadStatus.failed,
  };

  static AuditEvent auditEvent(dynamic value) {
    final m = map(value);
    return AuditEvent(
      eventId: m['event_id'] as String,
      eventType: m['event_type'] as String,
      actor: m['actor'] as String,
      outcome: m['outcome'] as String,
      timestampMs: platformInt64FromInt(i(m['timestamp_ms'])),
      payloadSha256: m['payload_sha256'] as String,
      previousHash: m['previous_hash'] as String,
      eventHash: m['event_hash'] as String,
    );
  }

  static TotpAccountSummary totpAccount(dynamic value) {
    final m = map(value);
    return TotpAccountSummary(
      accountId: m['account_id'] as String,
      issuer: m['issuer'] as String,
      label: m['label'] as String,
      algorithm: m['algorithm'] as String,
      digits: i(m['digits']),
      periodMs: platformInt64FromInt(i(m['period_ms'])),
    );
  }

  static TotpCode totpCode(dynamic value) {
    final m = map(value);
    return TotpCode(
      accountId: m['account_id'] as String,
      code: m['code'] as String,
      remainingMs: platformInt64FromInt(i(m['remaining_ms'])),
    );
  }

  static TotpReadResult totpRead(dynamic value) {
    final m = map(value);
    return TotpReadResult(
      accountId: m['account_id'] as String,
      status: m['status'] as String,
      matched: i(m['matched']),
    );
  }

  static TotpVaultStatus vaultStatus(dynamic value) =>
      TotpVaultStatus(accountCount: i(map(value)['account_count']));

  static TotpPolicyStatus policy(dynamic value) {
    final m = map(value);
    return TotpPolicyStatus(
      vaultOpen: m['vault_open'] == true,
      accountCount: i(m['account_count']),
      redKeyRequiresBiometric: m['red_key_requires_biometric'] == true,
      greenKeyRequiresVoiceprint: m['green_key_requires_voiceprint'] == true,
      productionAuthorizationEnabled:
          m['production_authorization_enabled'] == true,
    );
  }

  static McpAgentRegistration agent(dynamic value) {
    final m = map(value);
    return McpAgentRegistration(
      agentId: m['agent_id'] as String,
      displayName: m['display_name'] as String?,
      transport: m['transport'] as String,
      online: m['online'] == true,
      micHandoff: m['mic_handoff'] == true,
      voiceControl: [
        for (final v in (m['voice_control'] as List? ?? const [])) v as String,
      ],
    );
  }

  static Map<String, dynamic> agentJson(McpAgentRegistration a) => {
    'agent_id': a.agentId,
    'display_name': a.displayName,
    'transport': a.transport,
    'online': a.online,
    'mic_handoff': a.micHandoff,
    'voice_control': a.voiceControl,
  };

}
