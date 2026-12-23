use std::sync::Arc;
use std::sync::{Mutex, OnceLock};

use zeroize::Zeroize;

use crate::audit::{AuditChain, SqliteAuditChain};
use crate::crypto::AesGcmCryptoVault;
use crate::echo_gate::{EchoGateFrame, EchoGateResult};
use crate::error::{SoundTitleError, SoundTitleErrorCode};
use crate::gate::{
    GateChallenge, GateChallengeRequest, GateDecision, GateVerificationRequest, SoundTitleGate,
};
use crate::key_state::{EnrollmentRound, KeyStateMachine, KeyStatus};
use crate::post_process::{PostProcessJob, PostProcessRequest};
use crate::upload_queue::{UploadJob, UploadStatus};

const VOICEPRINT_KEY_ID: &str = "voiceprint-primary";

struct CoreState {
    gate: SoundTitleGate,
    audit: SqliteAuditChain,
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

fn reject_ffi_operation<T>(event_type: &str) -> Result<T, SoundTitleError> {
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

    *guard = Some(CoreState { gate, audit });
    Ok(())
}

pub fn get_key_status() -> Result<KeyStatus, SoundTitleError> {
    with_core(|gate| Ok(gate.key_status()))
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
