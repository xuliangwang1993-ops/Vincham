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

/// Typed Dart facade for the locked Rust FFI contract.
/// Does not bypass Rust policy or claim an enrollment/authentication succeeded.
abstract final class StBridge {
  static Future<void> initialize({
    required String storagePath,
    required String deviceId,
  }) => SoundTitleBridge.init().then(
    (_) => api.coreInitialize(storagePath: storagePath, deviceId: deviceId),
  );

  static Future<KeyStatus> getKeyStatus() => api.getKeyStatus();
  static Future<List<McpAgentRegistration>> mcpListAgents() =>
      api.mcpListAgents();
  static Future<List<McpToolDefinition>> mcpToolDefinitions() =>
      api.mcpToolDefinitions();
  static Future<void> mcpRegisterAgent(McpAgentRegistration registration) =>
      api.mcpRegisterAgent(registration: registration);
  static Future<bool> mcpUnregisterAgent(String agentId) =>
      api.mcpUnregisterAgent(agentId: agentId);
  static Future<KeyStatus> suspendKey() => api.suspendKey();
  static Future<KeyStatus> revokeKey() => api.revokeKey();
  static Future<GateReadiness> getGateReadiness() => api.getGateReadiness();
  static Future<EnrollmentRound> startEnrollment(String phraseId) =>
      api.startEnrollment(phraseId: phraseId);
  static Future<KeyStatus> submitEnrollmentRound(
    EnrollmentRound round,
    String vectorB64,
  ) => api.submitEnrollmentRound(round: round, vectorB64: vectorB64);
  static Future<void> updateSemanticPassword(String password) =>
      api.updateSemanticPassword(password: password);
  static Future<GateChallenge> issueGateChallenge(
    GateChallengeRequest request,
  ) => api.issueGateChallenge(request: request);
  static Future<GateDecision> verifyGate(GateVerificationRequest request) =>
      api.verifyGate(request: request);
  static Future<EchoGateResult> classifyEchoFrame(EchoGateFrame frame) =>
      api.classifyEchoFrame(frame: frame);
  static Future<String> enqueueRecording(UploadJob job) =>
      api.enqueueRecording(job: job);
  static Future<UploadStatus> getUploadStatus(String jobId) =>
      api.getUploadStatus(jobId: jobId);
  static Future<PostProcessJob> submitPostProcess(PostProcessRequest request) =>
      api.submitPostProcess(request: request);
  static Future<bool> verifyAuditChain() => api.verifyAuditChain();
  static Future<String> exportAuditJsonl() => api.exportAuditJsonl();

  /// Read-only, paginated view of the newest audit events.
  static Future<List<AuditEvent>> getAuditTail({
    int limit = 50,
    String? cursor,
  }) => api.getAuditTail(limit: BigInt.from(limit), cursor: cursor);
  static Future<TotpPolicyStatus> getTotpPolicyStatus() =>
      api.getTotpPolicyStatus();

  static Future<TotpVaultStatus> openTotpVault(String deviceKeyB64) =>
      api.totpOpenVault(deviceKeyB64: deviceKeyB64);
  static Future<TotpAccountSummary> totpImportAccount(String uri) =>
      api.totpImportAccount(uri: uri);
  static Future<List<TotpAccountSummary>> totpListAccounts() =>
      api.totpListAccounts();
  static Future<TotpCode> totpShowCode(String accountId) =>
      api.totpShowCode(accountId: accountId);
  static Future<TotpReadResult> totpHearDigit(String accountId, int digit) =>
      api.totpHearDigit(accountId: accountId, digit: digit);
  static Future<void> totpRemoveAccount(String accountId) =>
      api.totpRemoveAccount(accountId: accountId);

  // ---- microphone handoff (docs/gate-mic-handoff.md) ----
  static Future<String> micHandoffState() => api.micHandoffState();
  static Future<String?> micHandoffOwner() => api.micHandoffOwner();
  static Future<void> micHandoffRequest(String agentId) =>
      api.micHandoffRequest(agentId: agentId, micHandoff: true);
  static Future<void> micHandoffBeginListening() =>
      api.micHandoffBeginListening();
  static Future<String> micHandoffFinish() => api.micHandoffFinish();
  static Future<void> micHandoffAcknowledgeReturn() =>
      api.micHandoffAcknowledgeReturn();
  static Future<String?> micHandoffCancel() => api.micHandoffCancel();
  static Future<String?> micHandoffResolveReturn({
    required String handoffOwner,
    required List<String> bridgedAgents,
    String? voicePick,
  }) => api.micHandoffResolveReturn(
    handoffOwner: handoffOwner,
    bridgedAgents: bridgedAgents,
    voicePick: voicePick,
  );
}
