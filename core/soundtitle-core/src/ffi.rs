use std::path::PathBuf;
use std::sync::Arc;
use std::sync::{Mutex, OnceLock};
use std::time::{SystemTime, UNIX_EPOCH};

use base64::engine::general_purpose::STANDARD;
use base64::Engine as _;
use zeroize::Zeroize;

use crate::audit::{AuditChain, AuditEvent, SqliteAuditChain};
#[cfg(feature = "trusted-capture-bridge")]
use crate::capture_bridge::{LocalSampleStore, TrustedCaptureSession, VoiceSampleRecord};
use crate::crypto::AesGcmCryptoVault;
use crate::echo_gate::{EchoGateFrame, EchoGateResult};
use crate::error::{SoundTitleError, SoundTitleErrorCode};
#[cfg(feature = "trusted-capture-bridge")]
use crate::gate::AgentGate;
use crate::gate::{
    GateChallenge, GateChallengeRequest, GateDecision, GateReadiness, GateVerificationRequest,
    SoundTitleGate,
};
#[cfg(feature = "trusted-capture-bridge")]
use crate::key_provider::{InMemorySecretProvider, SecretProvider};
use crate::key_state::{EnrollmentRound, KeyStateMachine, KeyStatus};
use crate::mcp_hub::{McpAgentRegistration, McpHub, McpToolDefinition};
use crate::mic_handoff::{MicHandoff, VoiceCommand};
use crate::post_process::{PostProcessJob, PostProcessRequest};
use crate::totp_vault::{
    TotpAccountSummary, TotpCode, TotpPolicyStatus, TotpReadResult, TotpVault, TotpVaultStatus,
};
use crate::upload_queue::{UploadJob, UploadStatus};

const VOICEPRINT_KEY_ID: &str = "voiceprint-primary";

// Fail-closed contract marker: default builds always keep this true so every trusted FFI entry
// rejects unconditionally. Only a compile-time `trusted-capture-bridge` build can accept trusted
// native inputs, and even then only after a platform SecretProvider and active capture session
// are bound inside Rust Core (see docs/capture-bridge.md).
#[cfg(not(feature = "trusted-capture-bridge"))]
const TRUSTED_CAPTURE_BRIDGE_REQUIRED: bool = true;
#[cfg(feature = "trusted-capture-bridge")]
const TRUSTED_CAPTURE_BRIDGE_REQUIRED: bool = false;

struct CoreState {
    gate: SoundTitleGate,
    audit: SqliteAuditChain,
    storage_root: PathBuf,
    device_id: String,
    totp: Option<TotpVault>,
    mcp_hub: McpHub,
    mic_handoff: MicHandoff,
    #[cfg(feature = "trusted-capture-bridge")]
    secret_provider: Option<Arc<dyn SecretProvider>>,
    #[cfg(feature = "trusted-capture-bridge")]
    capture_session: Option<TrustedCaptureSession>,
    #[cfg(feature = "trusted-capture-bridge")]
    transport_ready: bool,
    #[cfg(feature = "trusted-capture-bridge")]
    expected_enrollment_vector_sha256: Option<String>,
}

static CORE_STATE: OnceLock<Mutex<Option<CoreState>>> = OnceLock::new();

fn core_unavailable() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::Internal,
        message: "SoundTitle core is not initialized".to_owned(),
        retryable: false,
    }
}

fn invalid_input() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::InvalidInput,
        message: "invalid core initialization input".to_owned(),
        retryable: false,
    }
}

fn already_initialized() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::InvalidInput,
        message: "SoundTitle core is already initialized".to_owned(),
        retryable: false,
    }
}

fn ffi_untrusted() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::PermissionDenied,
        message: "ffi requires trusted capture and secure storage".to_owned(),
        retryable: false,
    }
}

fn with_core<T>(
    operation: impl FnOnce(&mut SoundTitleGate) -> Result<T, SoundTitleError>,
) -> Result<T, SoundTitleError> {
    let slot = CORE_STATE.get_or_init(|| Mutex::new(None));
    let mut guard = slot.lock().map_err(|_| core_unavailable())?;
    let state = guard.as_mut().ok_or_else(core_unavailable)?;
    operation(&mut state.gate)
}

fn with_core_state<T>(
    operation: impl FnOnce(&mut CoreState) -> Result<T, SoundTitleError>,
) -> Result<T, SoundTitleError> {
    let slot = CORE_STATE.get_or_init(|| Mutex::new(None));
    let mut guard = slot.lock().map_err(|_| core_unavailable())?;
    let state = guard.as_mut().ok_or_else(core_unavailable)?;
    operation(state)
}

#[cfg(not(feature = "trusted-capture-bridge"))]
fn reject_ffi_operation<T>(event_type: &str) -> Result<T, SoundTitleError> {
    let _ = TRUSTED_CAPTURE_BRIDGE_REQUIRED;
    let slot = CORE_STATE.get_or_init(|| Mutex::new(None));
    let mut guard = slot.lock().map_err(|_| core_unavailable())?;
    let state = guard.as_mut().ok_or_else(core_unavailable)?;
    state.audit.append(
        event_type,
        "ffi",
        "rejected",
        b"trusted_native_authorization_required",
    )?;
    Err(ffi_untrusted())
}

#[cfg(feature = "trusted-capture-bridge")]
fn require_trusted_provider(
    state: &mut CoreState,
    event_type: &str,
) -> Result<(), SoundTitleError> {
    if TRUSTED_CAPTURE_BRIDGE_REQUIRED {
        let _ = state.audit.append(
            event_type,
            "ffi",
            "rejected",
            b"trusted_native_authorization_required",
        );
        return Err(ffi_untrusted());
    }
    let provider_ok = state
        .secret_provider
        .as_ref()
        .is_some_and(|provider| provider.is_available());
    if !provider_ok {
        let _ = state.audit.append(
            event_type,
            "ffi",
            "rejected",
            b"trusted_native_authorization_required",
        );
        return Err(ffi_untrusted());
    }
    if !state.audit.verify()? {
        return Err(SoundTitleError {
            code: SoundTitleErrorCode::AuditChainInvalid,
            message: "audit chain verification failed".to_owned(),
            retryable: false,
        });
    }
    Ok(())
}

#[cfg(feature = "trusted-capture-bridge")]
fn sync_gate_readiness(state: &mut CoreState) {
    let provider_ok = state
        .secret_provider
        .as_ref()
        .is_some_and(|provider| provider.is_available());
    let transport_ready = provider_ok && state.transport_ready;
    let capture_ready = provider_ok && state.capture_session.is_some();
    state
        .gate
        .set_bridge_readiness(transport_ready, capture_ready);
}

pub fn core_initialize(storage_path: String, device_id: String) -> Result<(), SoundTitleError> {
    if storage_path.trim().is_empty() || device_id.trim().is_empty() {
        return Err(invalid_input());
    }

    let slot = CORE_STATE.get_or_init(|| Mutex::new(None));
    let mut guard = slot.lock().map_err(|_| core_unavailable())?;
    if guard.is_some() {
        return Err(already_initialized());
    }

    let mut audit = SqliteAuditChain::open(&storage_path)?;
    let existing_events = audit.events()?;
    if let Some(first) = existing_events.first() {
        if first.event_type != "core.initialize" || first.actor != device_id {
            return Err(SoundTitleError {
                code: SoundTitleErrorCode::PermissionDenied,
                message: "audit database belongs to a different installation".to_owned(),
                retryable: false,
            });
        }
    } else {
        let _ = audit.append("core.initialize", &device_id, "ready", b"core_initialized")?;
    }
    let mut vault_key = crate::gate::generate_secret_key()?;
    let vault: Arc<dyn crate::crypto::CryptoVault> =
        Arc::new(AesGcmCryptoVault::in_memory(VOICEPRINT_KEY_ID, vault_key));
    vault_key.zeroize();

    let mut key_state = KeyStateMachine::new();
    let _ = key_state.activate_day_one()?;
    let mut gate = SoundTitleGate::ephemeral(vault, key_state)?;
    gate.configure_enrollment_context(VOICEPRINT_KEY_ID, &device_id)?;

    *guard = Some(CoreState {
        gate,
        audit,
        storage_root: PathBuf::from(&storage_path),
        device_id: device_id.clone(),
        totp: None,
        mcp_hub: McpHub::new(),
        mic_handoff: MicHandoff::new(),
        #[cfg(feature = "trusted-capture-bridge")]
        secret_provider: None,
        #[cfg(feature = "trusted-capture-bridge")]
        capture_session: None,
        #[cfg(feature = "trusted-capture-bridge")]
        transport_ready: false,
        #[cfg(feature = "trusted-capture-bridge")]
        expected_enrollment_vector_sha256: None,
    });
    Ok(())
}

pub fn get_key_status() -> Result<KeyStatus, SoundTitleError> {
    with_core(|gate| Ok(gate.key_status()))
}

pub fn suspend_key() -> Result<KeyStatus, SoundTitleError> {
    with_core_state(|state| {
        let status = state.gate.suspend_key()?;
        let _ = state
            .audit
            .append("key.state", "ffi", "suspended", b"key_suspended");
        Ok(status)
    })
}

pub fn revoke_key() -> Result<KeyStatus, SoundTitleError> {
    with_core_state(|state| {
        let status = state.gate.revoke_key()?;
        let _ = state
            .audit
            .append("key.state", "ffi", "revoked", b"key_revoked");
        Ok(status)
    })
}

pub fn get_gate_readiness() -> Result<GateReadiness, SoundTitleError> {
    with_core(|gate| Ok(gate.read_readiness(now_ms())))
}

pub fn start_enrollment(phrase_id: String) -> Result<EnrollmentRound, SoundTitleError> {
    #[cfg(not(feature = "trusted-capture-bridge"))]
    {
        let _ = phrase_id;
        reject_ffi_operation("enrollment.start")
    }
    #[cfg(feature = "trusted-capture-bridge")]
    {
        with_core_state(|state| {
            require_trusted_provider(state, "enrollment.start")?;
            if state.capture_session.is_none() {
                let _ = state.audit.append(
                    "enrollment.start",
                    "ffi",
                    "rejected",
                    b"trusted_native_authorization_required",
                );
                return Err(ffi_untrusted());
            }
            let round = state.gate.start_enrollment(&phrase_id)?;
            let _ = state.audit.append(
                "enrollment.start",
                "native_bridge",
                "started",
                b"enrollment_started",
            )?;
            Ok(round)
        })
    }
}

pub fn submit_enrollment_round(
    round: EnrollmentRound,
    mut vector_b64: String,
) -> Result<KeyStatus, SoundTitleError> {
    #[cfg(not(feature = "trusted-capture-bridge"))]
    {
        let _ = round;
        let result = reject_ffi_operation("enrollment.round");
        vector_b64.zeroize();
        result
    }
    #[cfg(feature = "trusted-capture-bridge")]
    {
        let result = with_core_state(|state| {
            require_trusted_provider(state, "enrollment.round")?;
            let Some(expected_sha) = state.expected_enrollment_vector_sha256.take() else {
                let _ = state.audit.append(
                    "enrollment.round",
                    "ffi",
                    "rejected",
                    b"trusted_native_authorization_required",
                );
                return Err(ffi_untrusted());
            };
            let decoded = STANDARD
                .decode(vector_b64.trim())
                .map_err(|_| SoundTitleError {
                    code: SoundTitleErrorCode::VoiceRejected,
                    message: "invalid voiceprint vector encoding".to_owned(),
                    retryable: false,
                })?;
            let mut hasher = sha2::Sha256::new();
            use sha2::Digest as _;
            hasher.update(&decoded);
            let actual_sha = format!("{:x}", hasher.finalize());
            if actual_sha != expected_sha {
                let _ = state.audit.append(
                    "enrollment.round",
                    "ffi",
                    "rejected",
                    b"voiceprint_rejected",
                );
                return Err(SoundTitleError {
                    code: SoundTitleErrorCode::VoiceRejected,
                    message: "voiceprint vector did not originate from trusted capture session"
                        .to_owned(),
                    retryable: false,
                });
            }
            let status = state
                .gate
                .submit_enrollment_round_with_vector(&round, &vector_b64)?;
            let _ = state.audit.append(
                "enrollment.round",
                "native_bridge",
                "accepted",
                b"enrollment_round_accepted",
            )?;
            Ok(status)
        });
        vector_b64.zeroize();
        result
    }
}

pub fn update_semantic_password(mut password: String) -> Result<(), SoundTitleError> {
    #[cfg(not(feature = "trusted-capture-bridge"))]
    {
        let result = reject_ffi_operation("enrollment.password");
        password.zeroize();
        result
    }
    #[cfg(feature = "trusted-capture-bridge")]
    {
        let result = with_core_state(|state| {
            require_trusted_provider(state, "enrollment.password")?;
            state.gate.update_semantic_password(&password)?;
            let _ = state.audit.append(
                "enrollment.password",
                "native_bridge",
                "updated",
                b"semantic_password_updated",
            )?;
            Ok(())
        });
        password.zeroize();
        result
    }
}

pub fn issue_gate_challenge(
    request: GateChallengeRequest,
) -> Result<GateChallenge, SoundTitleError> {
    #[cfg(not(feature = "trusted-capture-bridge"))]
    {
        let _ = request;
        reject_ffi_operation("gate.challenge")
    }
    #[cfg(feature = "trusted-capture-bridge")]
    {
        with_core_state(|state| {
            require_trusted_provider(state, "gate.challenge")?;
            let readiness = state.gate.read_readiness(now_ms());
            if !readiness.transport_ready || !readiness.capture_ready {
                let _ = state.audit.append(
                    "gate.challenge",
                    "ffi",
                    "rejected",
                    b"trusted_native_authorization_required",
                );
                return Err(ffi_untrusted());
            }
            let agent_id = request.agent_id.clone();
            let challenge = state.gate.issue_challenge(request)?;
            let _ =
                state
                    .audit
                    .append("gate.challenge", &agent_id, "issued", b"challenge_issued")?;
            Ok(challenge)
        })
    }
}

pub fn verify_gate(request: GateVerificationRequest) -> Result<GateDecision, SoundTitleError> {
    #[cfg(not(feature = "trusted-capture-bridge"))]
    {
        let GateVerificationRequest {
            protocol_version,
            challenge_id,
            mut semantic_password,
            mut voiceprint_vector_b64,
            audio_session_id,
        } = request;
        let _ = (protocol_version, challenge_id, audio_session_id);
        let result = reject_ffi_operation("gate.verify");
        semantic_password.zeroize();
        voiceprint_vector_b64.zeroize();
        result
    }
    #[cfg(feature = "trusted-capture-bridge")]
    {
        let GateVerificationRequest {
            protocol_version,
            challenge_id,
            mut semantic_password,
            mut voiceprint_vector_b64,
            audio_session_id,
        } = request;
        let result = with_core_state(|state| {
            require_trusted_provider(state, "gate.verify")?;
            let readiness = state.gate.read_readiness(now_ms());
            if !readiness.transport_ready || !readiness.capture_ready {
                let _ = state.audit.append(
                    "gate.verify",
                    "ffi",
                    "rejected",
                    b"trusted_native_authorization_required",
                );
                return Err(ffi_untrusted());
            }
            let bound_session = state.gate.expected_audio_session_id().map(str::to_owned);
            if bound_session.as_deref() != Some(audio_session_id.as_str()) {
                let _ = state.audit.append(
                    "gate.verify",
                    "native_bridge",
                    "rejected",
                    b"audio_session_mismatch",
                );
                return Err(SoundTitleError {
                    code: SoundTitleErrorCode::InvalidInput,
                    message: "audio_session_id does not match core-bound trusted capture session"
                        .to_owned(),
                    retryable: false,
                });
            }
            let decision = state.gate.verify_and_issue(GateVerificationRequest {
                protocol_version,
                challenge_id,
                semantic_password: semantic_password.clone(),
                voiceprint_vector_b64: voiceprint_vector_b64.clone(),
                audio_session_id,
            })?;
            let outcome = if decision.allowed {
                "allowed"
            } else {
                "rejected"
            };
            let _ = state.audit.append(
                "gate.verify",
                "native_bridge",
                outcome,
                decision.reason_code.as_bytes(),
            )?;
            Ok(decision)
        });
        semantic_password.zeroize();
        voiceprint_vector_b64.zeroize();
        result
    }
}

pub fn classify_echo_frame(frame: EchoGateFrame) -> Result<EchoGateResult, SoundTitleError> {
    #[cfg(not(feature = "trusted-capture-bridge"))]
    {
        let _ = frame;
        Err(core_unavailable())
    }
    #[cfg(feature = "trusted-capture-bridge")]
    {
        with_core_state(|state| {
            let Some(session) = state.capture_session.as_mut() else {
                return Err(core_unavailable());
            };
            let res = session.ingest_frame(frame);
            if res.is_err() {
                state.capture_session = None;
                sync_gate_readiness(state);
            }
            res
        })
    }
}

pub fn enqueue_recording(job: UploadJob) -> Result<String, SoundTitleError> {
    let _ = job;
    Err(core_unavailable())
}

pub fn get_upload_status(job_id: String) -> Result<UploadStatus, SoundTitleError> {
    let _ = job_id;
    Err(core_unavailable())
}

pub fn submit_post_process(request: PostProcessRequest) -> Result<PostProcessJob, SoundTitleError> {
    let _ = request;
    Err(core_unavailable())
}

pub fn verify_audit_chain() -> Result<bool, SoundTitleError> {
    let slot = CORE_STATE.get_or_init(|| Mutex::new(None));
    let guard = slot.lock().map_err(|_| core_unavailable())?;
    let state = guard.as_ref().ok_or_else(core_unavailable)?;
    state.audit.verify()
}

/// Read-only paginated view of the newest audit events in chronological order.
/// `cursor` is the `event_id` of the oldest event already returned; `None` starts at the tail.
/// Never appends audit events and never opens the Gate or TOTP vault.
pub fn get_audit_tail(
    limit: usize,
    cursor: Option<String>,
) -> Result<Vec<AuditEvent>, SoundTitleError> {
    let slot = CORE_STATE.get_or_init(|| Mutex::new(None));
    let guard = slot.lock().map_err(|_| core_unavailable())?;
    let state = guard.as_ref().ok_or_else(core_unavailable)?;
    state.audit.tail(limit, cursor.as_deref())
}

/// Read-only JSONL export of the SQLite audit chain.
/// Verifies chain integrity before export, never appends events, and returns
/// only sanitized errors without raw payloads or secrets.
pub fn export_audit_jsonl() -> Result<String, SoundTitleError> {
    with_core_state(|state| {
        if !state.audit.verify()? {
            return Err(SoundTitleError {
                code: SoundTitleErrorCode::AuditChainInvalid,
                message: "audit chain verification failed".to_owned(),
                retryable: false,
            });
        }
        state.audit.export_jsonl()
    })
}

const TOTP_VAULT_KEY_ID: &str = "platform-vault-key-v1";

fn totp_unavailable() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::KeyNotReady,
        message: "totp vault is not unlocked".to_owned(),
        retryable: false,
    }
}

fn totp_invalid_key() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::InvalidInput,
        message: "invalid totp vault key".to_owned(),
        retryable: false,
    }
}

fn now_ms() -> i64 {
    let duration = match SystemTime::now().duration_since(UNIX_EPOCH) {
        Ok(duration) => duration,
        Err(_) => return 0,
    };
    i64::try_from(duration.as_millis()).unwrap_or(i64::MAX)
}

/// Unlocks the TOTP vault with the 32-byte key held by Keychain / Keystore.
pub fn totp_open_vault(mut device_key_b64: String) -> Result<TotpVaultStatus, SoundTitleError> {
    let decoded = STANDARD.decode(device_key_b64.trim());
    device_key_b64.zeroize();
    let mut bytes = decoded.map_err(|_| totp_invalid_key())?;
    if bytes.len() != 32 {
        bytes.zeroize();
        return Err(totp_invalid_key());
    }
    let mut key = [0u8; 32];
    key.copy_from_slice(&bytes);
    bytes.zeroize();
    let result = with_core_state(|state| {
        if state.totp.is_some() {
            return Err(SoundTitleError {
                code: SoundTitleErrorCode::InvalidInput,
                message: "totp vault is already open".to_owned(),
                retryable: false,
            });
        }
        let vault = TotpVault::open(
            &state.storage_root,
            &state.device_id,
            TOTP_VAULT_KEY_ID,
            &key,
        )?;
        let account_count = vault.account_count()?;
        state.totp = Some(vault);
        Ok(TotpVaultStatus { account_count })
    });
    key.zeroize();
    result
}

/// Read-only TOTP policy snapshot; never opens the vault or grants authorization.
pub fn get_totp_policy_status() -> Result<TotpPolicyStatus, SoundTitleError> {
    with_core_state(|state| {
        let account_count = match state.totp.as_ref() {
            Some(vault) => vault.account_count()?,
            None => 0,
        };
        Ok(TotpPolicyStatus {
            vault_open: state.totp.is_some(),
            account_count,
            red_key_requires_biometric: true,
            green_key_requires_voiceprint: true,
            production_authorization_enabled: false,
        })
    })
}

/// Stores a scanned `otpauth://` URI encrypted; the URI itself is wiped afterwards.
pub fn totp_import_account(mut uri: String) -> Result<TotpAccountSummary, SoundTitleError> {
    let result = with_core_state(|state| {
        state
            .totp
            .as_mut()
            .ok_or_else(totp_unavailable)?
            .import_account(&uri, now_ms())
    });
    uri.zeroize();
    result
}

pub fn totp_list_accounts() -> Result<Vec<TotpAccountSummary>, SoundTitleError> {
    with_core_state(|state| {
        state
            .totp
            .as_ref()
            .ok_or_else(totp_unavailable)?
            .list_accounts()
    })
}

pub fn totp_show_code(account_id: String) -> Result<TotpCode, SoundTitleError> {
    with_core_state(|state| {
        state
            .totp
            .as_mut()
            .ok_or_else(totp_unavailable)?
            .show_code(&account_id, now_ms())
    })
}

pub fn totp_hear_digit(account_id: String, digit: u8) -> Result<TotpReadResult, SoundTitleError> {
    with_core_state(|state| {
        state
            .totp
            .as_mut()
            .ok_or_else(totp_unavailable)?
            .hear(&account_id, digit, now_ms())
    })
}

pub fn totp_remove_account(account_id: String) -> Result<(), SoundTitleError> {
    with_core_state(|state| {
        state
            .totp
            .as_mut()
            .ok_or_else(totp_unavailable)?
            .remove_account(&account_id)
    })
}

/// Agents bridged through the MCP hub (the Gate panel list).
pub fn mcp_list_agents() -> Result<Vec<McpAgentRegistration>, SoundTitleError> {
    with_core_state(|state| Ok(state.mcp_hub.list()))
}

/// Register an MCP-bridged agent (called by the platform MCP transport).
pub fn mcp_register_agent(registration: McpAgentRegistration) -> Result<(), SoundTitleError> {
    with_core_state(|state| state.mcp_hub.register(registration))
}

/// Remove an agent from the MCP hub.
pub fn mcp_unregister_agent(agent_id: String) -> Result<bool, SoundTitleError> {
    with_core_state(|state| Ok(state.mcp_hub.unregister(&agent_id)))
}

/// Tools this MCP hub exposes to connected agents.
pub fn mcp_tool_definitions() -> Vec<McpToolDefinition> {
    crate::mcp_hub::mcp_tools()
}

/// Current microphone-handoff state name: idle / requested / listening / returning.
pub fn mic_handoff_state() -> Result<String, SoundTitleError> {
    with_core_state(|state| {
        Ok(match state.mic_handoff.state() {
            crate::mic_handoff::MicHandoffState::Idle => "idle",
            crate::mic_handoff::MicHandoffState::Requested { .. } => "requested",
            crate::mic_handoff::MicHandoffState::Listening { .. } => "listening",
            crate::mic_handoff::MicHandoffState::Returning { .. } => "returning",
        }
        .to_owned())
    })
}

/// Agent that currently holds (or is about to hold) the microphone.
pub fn mic_handoff_owner() -> Result<Option<String>, SoundTitleError> {
    with_core_state(|state| Ok(state.mic_handoff.owner().map(str::to_owned)))
}

/// A Gate agent hands its microphone to the voice lock.
pub fn mic_handoff_request(agent_id: String, mic_handoff: bool) -> Result<(), SoundTitleError> {
    with_core_state(|state| state.mic_handoff.request(&agent_id, mic_handoff))
}

/// The voice lock takes the microphone and starts listening.
pub fn mic_handoff_begin_listening() -> Result<(), SoundTitleError> {
    with_core_state(|state| state.mic_handoff.begin_listening())
}

/// Read-out finished; returns the agent that must get the microphone back.
pub fn mic_handoff_finish() -> Result<String, SoundTitleError> {
    with_core_state(|state| state.mic_handoff.finish())
}

/// The microphone was handed back; the cycle is over.
pub fn mic_handoff_acknowledge_return() -> Result<(), SoundTitleError> {
    with_core_state(|state| state.mic_handoff.acknowledge_return())
}

/// Abort the cycle; returns the agent that should get the microphone back.
pub fn mic_handoff_cancel() -> Result<Option<String>, SoundTitleError> {
    with_core_state(|state| Ok(state.mic_handoff.cancel()))
}

/// Decide who gets the microphone back after the read-out.
pub fn mic_handoff_resolve_return(
    handoff_owner: String,
    bridged_agents: Vec<String>,
    voice_pick: Option<String>,
) -> Option<String> {
    crate::mic_handoff::resolve_mic_return(&handoff_owner, &bridged_agents, voice_pick.as_deref())
}

/// Parse a voice command string (raise_to_front / handoff_to_background).
pub fn parse_voice_command(text: String) -> Option<VoiceCommand> {
    VoiceCommand::parse(&text)
}

// ---- Native-only Trusted Capture Bridge (compile-time gated; never exposed to Dart FRB) ----

#[cfg(feature = "trusted-capture-bridge")]
#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
pub struct TrustedEnrollmentCaptureResult {
    pub key_status: KeyStatus,
    pub sample: VoiceSampleRecord,
    pub echo_clean: bool,
    pub voice_verified: bool,
}

#[cfg(feature = "trusted-capture-bridge")]
pub fn native_inject_secret_provider(mut master_key: [u8; 32]) -> Result<(), SoundTitleError> {
    let provider = Arc::new(InMemorySecretProvider::from_master_key(master_key)?);
    master_key.zeroize();
    let voiceprint_key = provider.derive_key("voiceprint-aes-gcm-v1")?;
    let token_key = provider.derive_key("gate-token-hmac-v1")?;
    let vault: Arc<dyn crate::crypto::CryptoVault> = Arc::new(AesGcmCryptoVault::in_memory(
        VOICEPRINT_KEY_ID,
        *voiceprint_key,
    ));
    with_core_state(|state| {
        state.gate.replace_vault_and_token_key(vault, *token_key);
        state.secret_provider = Some(provider);
        sync_gate_readiness(state);
        let _ = state.audit.append(
            "bridge.secret_provider",
            "native_bridge",
            "injected",
            b"secret_provider_ready",
        )?;
        Ok(())
    })
}

#[cfg(feature = "trusted-capture-bridge")]
pub fn native_set_transport_ready(ready: bool) -> Result<GateReadiness, SoundTitleError> {
    with_core_state(|state| {
        state.transport_ready = ready;
        sync_gate_readiness(state);
        Ok(state.gate.read_readiness(now_ms()))
    })
}

#[cfg(feature = "trusted-capture-bridge")]
pub fn native_begin_capture_session(
    source: &str,
    prompt_id: &str,
    original_sample_rate_hz: u32,
    quantization_bits: u16,
) -> Result<String, SoundTitleError> {
    with_core_state(|state| {
        require_trusted_provider(state, "capture.session.start")?;
        let session = TrustedCaptureSession::start(
            source,
            prompt_id,
            original_sample_rate_hz,
            quantization_bits,
        )?;
        let session_id = session.session_id().to_owned();
        state.gate.set_audio_session_id(&session_id)?;
        state.capture_session = Some(session);
        state.expected_enrollment_vector_sha256 = None;
        sync_gate_readiness(state);
        let _ = state.audit.append(
            "capture.session.start",
            "native_bridge",
            "started",
            b"trusted_capture_session_started",
        )?;
        Ok(session_id)
    })
}

#[cfg(feature = "trusted-capture-bridge")]
pub fn native_ingest_pcm_frame(frame: EchoGateFrame) -> Result<EchoGateResult, SoundTitleError> {
    classify_echo_frame(frame)
}

#[cfg(feature = "trusted-capture-bridge")]
pub fn native_finish_enrollment_capture(
    round_number: u8,
    semantic_verified: bool,
) -> Result<TrustedEnrollmentCaptureResult, SoundTitleError> {
    with_core_state(|state| {
        require_trusted_provider(state, "enrollment.round")?;
        let Some(session) = state.capture_session.take() else {
            sync_gate_readiness(state);
            return Err(ffi_untrusted());
        };
        let prompt_id = session.prompt_id().to_owned();
        let finalized = match session.finalize(now_ms()) {
            Ok(f) => f,
            Err(err) => {
                sync_gate_readiness(state);
                let _ = state.audit.append(
                    "enrollment.round",
                    "native_bridge",
                    "rejected",
                    b"voiceprint_rejected",
                );
                return Err(err);
            }
        };

        let round = EnrollmentRound {
            round: round_number,
            phrase_id: prompt_id,
            semantic_verified,
            voice_verified: finalized.summary.voice_verified,
            echo_clean: finalized.summary.echo_clean,
            completed_at_ms: finalized.summary.sample.captured_at_ms,
        };

        let status = state
            .gate
            .submit_enrollment_round_with_vector(&round, finalized.vector_b64.as_str())?;

        let sample_store = LocalSampleStore::open(&state.storage_root)?;
        let _ = sample_store.insert(&finalized.summary.session_id, &finalized.summary.sample)?;

        state.expected_enrollment_vector_sha256 = None;
        sync_gate_readiness(state);
        let _ = state.audit.append(
            "enrollment.round",
            "native_bridge",
            "accepted",
            b"enrollment_round_accepted",
        )?;

        Ok(TrustedEnrollmentCaptureResult {
            key_status: status,
            sample: finalized.summary.sample,
            echo_clean: finalized.summary.echo_clean,
            voice_verified: finalized.summary.voice_verified,
        })
    })
}

#[cfg(feature = "trusted-capture-bridge")]
pub fn native_abort_capture_session(reason: &str) -> Result<(), SoundTitleError> {
    with_core_state(|state| {
        state.capture_session = None;
        state.expected_enrollment_vector_sha256 = None;
        sync_gate_readiness(state);
        let _ = state.audit.append(
            "capture.session.abort",
            "native_bridge",
            "aborted",
            reason.as_bytes(),
        )?;
        Ok(())
    })
}

#[cfg(feature = "trusted-capture-bridge")]
pub fn native_list_local_samples() -> Result<Vec<VoiceSampleRecord>, SoundTitleError> {
    with_core_state(|state| {
        let store = LocalSampleStore::open(&state.storage_root)?;
        store.list()
    })
}

// ---- C-ABI shims for Android JNA & iOS Swift native capture bridges ----

#[cfg(feature = "trusted-capture-bridge")]
mod native_c_abi {
    use std::ffi::{CStr, CString};
    use std::os::raw::c_char;

    use base64::engine::general_purpose::STANDARD;
    use zeroize::Zeroize;

    use super::*;

    fn to_c_json<T: serde::Serialize>(result: Result<T, SoundTitleError>) -> *mut c_char {
        let json = match result {
            Ok(data) => serde_json::json!({ "ok": true, "data": data }).to_string(),
            Err(err) => serde_json::json!({
                "ok": false,
                "code": format!("{:?}", err.code),
                "message": err.message,
                "retryable": err.retryable,
            })
            .to_string(),
        };
        CString::new(json)
            .unwrap_or_else(|_| {
                CString::new("{\"ok\":false,\"message\":\"serialization error\"}").unwrap()
            })
            .into_raw()
    }

    unsafe fn c_str_to_string(ptr: *const c_char) -> Option<String> {
        if ptr.is_null() {
            return None;
        }
        unsafe { CStr::from_ptr(ptr) }
            .to_str()
            .ok()
            .map(str::to_owned)
    }

    #[no_mangle]
    pub extern "C" fn st_native_bridge_available() -> i32 {
        1
    }

    #[no_mangle]
    pub extern "C" fn st_native_inject_secret_provider(key_b64: *const c_char) -> *mut c_char {
        let Some(mut encoded) = (unsafe { c_str_to_string(key_b64) }) else {
            return to_c_json::<()>(Err(invalid_input()));
        };
        let decoded = STANDARD.decode(encoded.trim());
        encoded.zeroize();
        let mut bytes = match decoded {
            Ok(b) if b.len() == 32 => b,
            _ => return to_c_json::<()>(Err(invalid_input())),
        };
        let mut key = [0u8; 32];
        key.copy_from_slice(&bytes);
        bytes.zeroize();
        let res = native_inject_secret_provider(key);
        key.zeroize();
        to_c_json(res)
    }

    #[no_mangle]
    pub extern "C" fn st_native_set_transport_ready(ready: i32) -> *mut c_char {
        to_c_json(native_set_transport_ready(ready != 0))
    }

    #[no_mangle]
    pub extern "C" fn st_native_begin_capture_session(
        source: *const c_char,
        prompt_id: *const c_char,
        original_sample_rate_hz: u32,
        quantization_bits: u16,
    ) -> *mut c_char {
        let (Some(src), Some(pid)) = (unsafe { c_str_to_string(source) }, unsafe {
            c_str_to_string(prompt_id)
        }) else {
            return to_c_json::<String>(Err(invalid_input()));
        };
        to_c_json(native_begin_capture_session(
            &src,
            &pid,
            original_sample_rate_hz,
            quantization_bits,
        ))
    }

    #[no_mangle]
    pub extern "C" fn st_native_ingest_pcm_frame(frame_json: *const c_char) -> *mut c_char {
        let Some(mut json) = (unsafe { c_str_to_string(frame_json) }) else {
            return to_c_json::<EchoGateResult>(Err(invalid_input()));
        };
        let parsed: Result<EchoGateFrame, _> = serde_json::from_str(&json);
        json.zeroize();
        match parsed {
            Ok(frame) => to_c_json(native_ingest_pcm_frame(frame)),
            Err(_) => to_c_json::<EchoGateResult>(Err(invalid_input())),
        }
    }

    #[no_mangle]
    pub extern "C" fn st_native_finish_enrollment_capture(
        round_number: u8,
        semantic_verified: i32,
    ) -> *mut c_char {
        to_c_json(native_finish_enrollment_capture(
            round_number,
            semantic_verified != 0,
        ))
    }

    #[no_mangle]
    pub extern "C" fn st_native_abort_capture_session(reason: *const c_char) -> *mut c_char {
        let reason_str = unsafe { c_str_to_string(reason) }.unwrap_or_else(|| "aborted".to_owned());
        to_c_json(native_abort_capture_session(&reason_str))
    }

    #[no_mangle]
    pub extern "C" fn st_native_free_string(ptr: *mut c_char) {
        if !ptr.is_null() {
            unsafe {
                let _ = CString::from_raw(ptr);
            }
        }
    }
}
