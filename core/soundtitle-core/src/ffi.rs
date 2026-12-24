use std::path::PathBuf;
use std::sync::Arc;
use std::sync::{Mutex, OnceLock};
use std::time::{SystemTime, UNIX_EPOCH};

use base64::engine::general_purpose::STANDARD;
use base64::Engine as _;

use zeroize::Zeroize;

use crate::audit::{AuditChain, AuditEvent, SqliteAuditChain};
use crate::crypto::AesGcmCryptoVault;
use crate::echo_gate::{EchoGateFrame, EchoGateResult};
use crate::error::{SoundTitleError, SoundTitleErrorCode};
use crate::gate::{
    GateChallenge, GateChallengeRequest, GateDecision, GateReadiness, GateVerificationRequest,
    SoundTitleGate,
};
use crate::key_state::{EnrollmentRound, KeyStateMachine, KeyStatus};
use crate::mcp_hub::{McpAgentRegistration, McpHub, McpToolDefinition};
use crate::mic_handoff::{MicHandoff, VoiceCommand};
use crate::post_process::{PostProcessJob, PostProcessRequest};
use crate::totp_vault::{
    TotpAccountSummary, TotpCode, TotpPolicyStatus, TotpReadResult, TotpVault, TotpVaultStatus,
};
use crate::upload_queue::{UploadJob, UploadStatus};

const VOICEPRINT_KEY_ID: &str = "voiceprint-primary";

// Fail-closed contract marker: no trusted native capture/secure-storage bridge is wired yet.
// See docs/capture-bridge.md for the minimum bridge protocol and the compile-time/platform
// admission conditions required before the trusted FFI entries can stop rejecting.
// This constant is private and must not change runtime behavior.
const TRUSTED_CAPTURE_BRIDGE_REQUIRED: bool = true;

struct CoreState {
    gate: SoundTitleGate,
    audit: SqliteAuditChain,
    storage_root: PathBuf,
    device_id: String,
    totp: Option<TotpVault>,
    mcp_hub: McpHub,
    mic_handoff: MicHandoff,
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

// Keep the trusted-bridge contract marker compiled in without changing the fail-closed behavior.
// While TRUSTED_CAPTURE_BRIDGE_REQUIRED is true, every trusted FFI entry is rejected here and
// can never be bypassed by UI-supplied vectors, sessions, or readiness flags.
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
    let _ = phrase_id;
    reject_ffi_operation("enrollment.start")
}

pub fn submit_enrollment_round(
    round: EnrollmentRound,
    mut vector_b64: String,
) -> Result<KeyStatus, SoundTitleError> {
    let _ = round;
    let result = reject_ffi_operation("enrollment.round");
    vector_b64.zeroize();
    result
}

pub fn update_semantic_password(mut password: String) -> Result<(), SoundTitleError> {
    let result = reject_ffi_operation("enrollment.password");
    password.zeroize();
    result
}

pub fn issue_gate_challenge(
    request: GateChallengeRequest,
) -> Result<GateChallenge, SoundTitleError> {
    let _ = request;
    reject_ffi_operation("gate.challenge")
}

pub fn verify_gate(request: GateVerificationRequest) -> Result<GateDecision, SoundTitleError> {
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

pub fn classify_echo_frame(frame: EchoGateFrame) -> Result<EchoGateResult, SoundTitleError> {
    let _ = frame;
    Err(core_unavailable())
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
