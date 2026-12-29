import 'package:flutter/foundation.dart' show kIsWeb;

import 'generated/audit.dart';
import 'generated/echo_gate.dart';
import 'generated/ffi.dart' as api;
import 'generated/frb_generated.dart';
import 'generated/gate.dart';
import 'generated/key_state.dart';
import 'generated/mcp_hub.dart';
import 'generated/post_process.dart';
import 'generated/totp_vault.dart';
import 'generated/upload_queue.dart';
import 'native_lib_loader.dart';
import 'remote_core.dart';

/// Typed Dart facade for the locked Rust FFI contract.
/// Does not bypass Rust policy or claim an enrollment/authentication succeeded.
abstract final class StBridge {
  /// Compile-time override to force backend TOTP/core fallback instead of local Rust FFI:
  /// `--dart-define=VINCHAM_USE_REMOTE_CORE=true`.
  static const bool forceRemoteCore = bool.fromEnvironment(
    'VINCHAM_USE_REMOTE_CORE',
    defaultValue: false,
  );

  static bool _usingRemoteCore = kIsWeb || forceRemoteCore;

  /// True when StBridge is routing calls through [RemoteCore] instead of local FFI.
  static bool get usingRemoteCore => _usingRemoteCore;

  static Future<void> initialize({
    required String storagePath,
    required String deviceId,
  }) async {
    if (_usingRemoteCore) {
      // Web or explicit remote-core mode: backend initialises the native core.
      await RemoteCore.call('initialize');
      return;
    }
    try {
      await SoundTitleBridge.init(
        externalLibrary: loadBundledNativeLibrary(),
      );
      await api.coreInitialize(storagePath: storagePath, deviceId: deviceId);
    } on Object {
      // If the native Rust DLL/so is unavailable (e.g. desktop build without
      // soundtitle_core.dll), fall back to the backend core cleanly.
      _usingRemoteCore = true;
      await RemoteCore.call('initialize');
    }
  }

  static Future<KeyStatus> getKeyStatus() => _usingRemoteCore
      ? RemoteCore.call('get_key_status').then(RemoteCore.keyStatus)
      : api.getKeyStatus();
  static Future<List<McpAgentRegistration>> mcpListAgents() => _usingRemoteCore
      ? RemoteCore.call('mcp_list_agents').then(
          (v) => [for (final a in v as List) RemoteCore.agent(a)],
        )
      : api.mcpListAgents();
  static Future<List<McpToolDefinition>> mcpToolDefinitions() {
    if (_usingRemoteCore) {
      // Opaque FRB handle type; not used by the UI.
      throw UnsupportedError('mcpToolDefinitions is not exposed over the web backend');
    }
    return api.mcpToolDefinitions();
  }
  static Future<void> mcpRegisterAgent(McpAgentRegistration registration) =>
      _usingRemoteCore
      ? RemoteCore.call('mcp_register_agent', {
          'registration': RemoteCore.agentJson(registration),
        }).then((_) {})
      : api.mcpRegisterAgent(registration: registration);
  static Future<bool> mcpUnregisterAgent(String agentId) => _usingRemoteCore
      ? RemoteCore.call('mcp_unregister_agent', {
          'agent_id': agentId,
        }).then((v) => v == true)
      : api.mcpUnregisterAgent(agentId: agentId);
  static Future<KeyStatus> suspendKey() => _usingRemoteCore
      ? RemoteCore.call('suspend_key').then(RemoteCore.keyStatus)
      : api.suspendKey();
  static Future<KeyStatus> revokeKey() => _usingRemoteCore
      ? RemoteCore.call('revoke_key').then(RemoteCore.keyStatus)
      : api.revokeKey();
  static Future<GateReadiness> getGateReadiness() => _usingRemoteCore
      ? RemoteCore.call('get_gate_readiness').then(RemoteCore.readiness)
      : api.getGateReadiness();
  static Future<EnrollmentRound> startEnrollment(String phraseId) => _usingRemoteCore
      ? RemoteCore.call('start_enrollment', {
          'phrase_id': phraseId,
        }).then(RemoteCore.enrollmentRound)
      : api.startEnrollment(phraseId: phraseId);
  static Future<KeyStatus> submitEnrollmentRound(
    EnrollmentRound round,
    String vectorB64,
  ) => _usingRemoteCore
      ? RemoteCore.call('submit_enrollment_round', {
          'round': RemoteCore.enrollmentRoundJson(round),
          'vector_b64': vectorB64,
        }).then(RemoteCore.keyStatus)
      : api.submitEnrollmentRound(round: round, vectorB64: vectorB64);
  static Future<void> updateSemanticPassword(String password) => _usingRemoteCore
      ? RemoteCore.call('update_semantic_password', {
          'password': password,
        }).then((_) {})
      : api.updateSemanticPassword(password: password);
  static Future<GateChallenge> issueGateChallenge(
    GateChallengeRequest request,
  ) => _usingRemoteCore
      ? RemoteCore.call('issue_gate_challenge', {
          'request': RemoteCore.challengeRequestJson(request),
        }).then(RemoteCore.challenge)
      : api.issueGateChallenge(request: request);
  static Future<GateDecision> verifyGate(GateVerificationRequest request) =>
      _usingRemoteCore
      ? RemoteCore.call('verify_gate', {
          'request': RemoteCore.verificationJson(request),
        }).then(RemoteCore.decision)
      : api.verifyGate(request: request);
  static Future<EchoGateResult> classifyEchoFrame(EchoGateFrame frame) => _usingRemoteCore
      ? RemoteCore.call('classify_echo_frame', {
          'frame': RemoteCore.echoFrameJson(frame),
        }).then(RemoteCore.echoResult)
      : api.classifyEchoFrame(frame: frame);
  static Future<String> enqueueRecording(UploadJob job) => _usingRemoteCore
      ? RemoteCore.call('enqueue_recording', {
          'job': RemoteCore.uploadJobJson(job),
        }).then((v) => v as String)
      : api.enqueueRecording(job: job);
  static Future<UploadStatus> getUploadStatus(String jobId) => _usingRemoteCore
      ? RemoteCore.call('get_upload_status', {
          'job_id': jobId,
        }).then(RemoteCore.uploadStatus)
      : api.getUploadStatus(jobId: jobId);
  static Future<PostProcessJob> submitPostProcess(PostProcessRequest request) =>
      _usingRemoteCore
      ? RemoteCore.call('submit_post_process').then((_) {
          // Unreachable on success: the core entry point returns an error.
          throw StateError('post-process result cannot be decoded on web');
        })
      : api.submitPostProcess(request: request);
  static Future<bool> verifyAuditChain() => _usingRemoteCore
      ? RemoteCore.call('verify_audit_chain').then((v) => v == true)
      : api.verifyAuditChain();
  static Future<String> exportAuditJsonl() => _usingRemoteCore
      ? RemoteCore.call('export_audit_jsonl').then((v) => v as String)
      : api.exportAuditJsonl();

  /// Read-only, paginated view of the newest audit events.
  static Future<List<AuditEvent>> getAuditTail({
    int limit = 50,
    String? cursor,
  }) => _usingRemoteCore
      ? RemoteCore.call('get_audit_tail', {
          'limit': limit,
          'cursor': cursor,
        }).then((v) => [for (final e in v as List) RemoteCore.auditEvent(e)])
      : api.getAuditTail(limit: BigInt.from(limit), cursor: cursor);
  static Future<TotpPolicyStatus> getTotpPolicyStatus() => _usingRemoteCore
      ? RemoteCore.call('get_totp_policy_status').then(RemoteCore.policy)
      : api.getTotpPolicyStatus();

  static Future<TotpVaultStatus> openTotpVault(String deviceKeyB64) => _usingRemoteCore
      ? RemoteCore.call('totp_vault_status').then(RemoteCore.vaultStatus)
      : api.totpOpenVault(deviceKeyB64: deviceKeyB64);
  static Future<TotpAccountSummary> totpImportAccount(String uri) => _usingRemoteCore
      ? RemoteCore.call('totp_import_account', {
          'uri': uri,
        }).then(RemoteCore.totpAccount)
      : api.totpImportAccount(uri: uri);
  static Future<List<TotpAccountSummary>> totpListAccounts() => _usingRemoteCore
      ? RemoteCore.call('totp_list_accounts').then(
          (v) => [for (final a in v as List) RemoteCore.totpAccount(a)],
        )
      : api.totpListAccounts();
  static Future<TotpCode> totpShowCode(String accountId) => _usingRemoteCore
      ? RemoteCore.call('totp_show_code', {
          'account_id': accountId,
        }).then(RemoteCore.totpCode)
      : api.totpShowCode(accountId: accountId);
  static Future<TotpReadResult> totpHearDigit(String accountId, int digit) =>
      _usingRemoteCore
      ? RemoteCore.call('totp_hear_digit', {
          'account_id': accountId,
          'digit': digit,
        }).then(RemoteCore.totpRead)
      : api.totpHearDigit(accountId: accountId, digit: digit);
  static Future<void> totpRemoveAccount(String accountId) => _usingRemoteCore
      ? RemoteCore.call('totp_remove_account', {
          'account_id': accountId,
        }).then((_) {})
      : api.totpRemoveAccount(accountId: accountId);

  // ---- microphone handoff (docs/gate-mic-handoff.md) ----
  static Future<String> micHandoffState() => _usingRemoteCore
      ? RemoteCore.call('mic_handoff_state').then((v) => v as String)
      : api.micHandoffState();
  static Future<String?> micHandoffOwner() => _usingRemoteCore
      ? RemoteCore.call('mic_handoff_owner').then((v) => v as String?)
      : api.micHandoffOwner();
  static Future<void> micHandoffRequest(String agentId) => _usingRemoteCore
      ? RemoteCore.call('mic_handoff_request', {
          'agent_id': agentId,
        }).then((_) {})
      : api.micHandoffRequest(agentId: agentId, micHandoff: true);
  static Future<void> micHandoffBeginListening() => _usingRemoteCore
      ? RemoteCore.call('mic_handoff_begin_listening').then((_) {})
      : api.micHandoffBeginListening();
  static Future<String> micHandoffFinish() => _usingRemoteCore
      ? RemoteCore.call('mic_handoff_finish').then((v) => v as String)
      : api.micHandoffFinish();
  static Future<void> micHandoffAcknowledgeReturn() => _usingRemoteCore
      ? RemoteCore.call('mic_handoff_acknowledge_return').then((_) {})
      : api.micHandoffAcknowledgeReturn();
  static Future<String?> micHandoffCancel() => _usingRemoteCore
      ? RemoteCore.call('mic_handoff_cancel').then((v) => v as String?)
      : api.micHandoffCancel();
  static Future<String?> micHandoffResolveReturn({
    required String handoffOwner,
    required List<String> bridgedAgents,
    String? voicePick,
  }) => _usingRemoteCore
      ? RemoteCore.call('mic_handoff_resolve_return', {
          'handoff_owner': handoffOwner,
          'bridged_agents': bridgedAgents,
          'voice_pick': voicePick,
        }).then((v) => v as String?)
      : api.micHandoffResolveReturn(
          handoffOwner: handoffOwner,
          bridgedAgents: bridgedAgents,
          voicePick: voicePick,
        );
}
