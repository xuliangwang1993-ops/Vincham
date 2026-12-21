use std::sync::Arc;
use std::sync::{Mutex, OnceLock};

use zeroize::Zeroize;

use crate::crypto::AesGcmCryptoVault;
use crate::echo_gate::{EchoGateFrame, EchoGateResult};
use crate::error::{SoundTitleError, SoundTitleErrorCode};
use crate::gate::{
    AgentGate, GateChallenge, GateChallengeRequest, GateDecision, GateVerificationRequest,
    SoundTitleGate,
};
use crate::key_state::{EnrollmentRound, KeyStateMachine, KeyStatus};
use crate::post_process::{PostProcessJob, PostProcessRequest};
use crate::upload_queue::{UploadJob, UploadStatus};

const VOICEPRINT_KEY_ID: &str = "voiceprint-primary";

struct CoreState {
    gate: SoundTitleGate,
    _storage_path: String,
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

fn with_core<T>(
    operation: impl FnOnce(&mut SoundTitleGate) -> Result<T, SoundTitleError>,
) -> Result<T, SoundTitleError> {
    let slot = CORE_STATE.get_or_init(|| Mutex::new(None));
    let mut guard = slot.lock().map_err(|_| core_unavailable())?;
    let state = guard.as_mut().ok_or_else(core_unavailable)?;
    operation(&mut state.gate)
}

pub fn core_initialize(storage_path: String, device_id: String) -> Result<(), SoundTitleError> {
    if storage_path.trim().is_empty() || device_id.trim().is_empty() {
        return Err(invalid_input());
    }

    let mut vault_key = crate::gate::generate_secret_key()?;
    let vault: Arc<dyn crate::crypto::CryptoVault> =
        Arc::new(AesGcmCryptoVault::in_memory(VOICEPRINT_KEY_ID, vault_key));
    vault_key.zeroize();

    let mut key_state = KeyStateMachine::new();
    let _ = key_state.activate_day_one()?;
    let mut gate = SoundTitleGate::ephemeral(vault, key_state)?;
    gate.configure_enrollment_context(VOICEPRINT_KEY_ID, &device_id)?;
    gate.set_audio_session_id(&device_id)?;

    let slot = CORE_STATE.get_or_init(|| Mutex::new(None));
    let mut guard = slot.lock().map_err(|_| core_unavailable())?;
    *guard = Some(CoreState {
        gate,
        _storage_path: storage_path,
    });
    Ok(())
}

pub fn get_key_status() -> Result<KeyStatus, SoundTitleError> {
    with_core(|gate| Ok(gate.key_status()))
}

pub fn start_enrollment(phrase_id: String) -> Result<EnrollmentRound, SoundTitleError> {
    with_core(|gate| gate.start_enrollment(&phrase_id))
}

pub fn submit_enrollment_round(
    round: EnrollmentRound,
    mut vector_b64: String,
) -> Result<KeyStatus, SoundTitleError> {
    let result = with_core(|gate| gate.submit_enrollment_round_with_vector(&round, &vector_b64));
    vector_b64.zeroize();
    result
}

pub fn update_semantic_password(mut password: String) -> Result<(), SoundTitleError> {
    let result = with_core(|gate| gate.update_semantic_password(&password));
    password.zeroize();
    result
}

pub fn issue_gate_challenge(
    request: GateChallengeRequest,
) -> Result<GateChallenge, SoundTitleError> {
    with_core(|gate| gate.issue_challenge(request))
}

pub fn verify_gate(request: GateVerificationRequest) -> Result<GateDecision, SoundTitleError> {
    with_core(|gate| gate.verify_and_issue(request))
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
    with_core(|gate| gate.audit_is_valid())
}
