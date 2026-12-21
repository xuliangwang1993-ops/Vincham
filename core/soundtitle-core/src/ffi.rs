use crate::echo_gate::{EchoGateFrame, EchoGateResult};
use crate::error::{SoundTitleError, SoundTitleErrorCode};
use crate::gate::{GateChallenge, GateChallengeRequest, GateDecision, GateVerificationRequest};
use crate::key_state::{EnrollmentRound, KeyStatus};
use crate::post_process::{PostProcessJob, PostProcessRequest};
use crate::upload_queue::{UploadJob, UploadStatus};

fn core_unavailable() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::Internal,
        message: "SoundTitle core is not initialized".to_owned(),
        retryable: false,
    }
}

pub fn core_initialize(storage_path: String, device_id: String) -> Result<(), SoundTitleError> {
    let _ = (storage_path, device_id);
    Err(core_unavailable())
}

pub fn get_key_status() -> Result<KeyStatus, SoundTitleError> {
    Err(core_unavailable())
}

pub fn start_enrollment(phrase_id: String) -> Result<EnrollmentRound, SoundTitleError> {
    let _ = phrase_id;
    Err(core_unavailable())
}

pub fn submit_enrollment_round(
    round: EnrollmentRound,
    vector_b64: String,
) -> Result<KeyStatus, SoundTitleError> {
    let _ = (round, vector_b64);
    Err(core_unavailable())
}

pub fn update_semantic_password(password: String) -> Result<(), SoundTitleError> {
    let _ = password;
    Err(core_unavailable())
}

pub fn issue_gate_challenge(
    request: GateChallengeRequest,
) -> Result<GateChallenge, SoundTitleError> {
    let _ = request;
    Err(core_unavailable())
}

pub fn verify_gate(request: GateVerificationRequest) -> Result<GateDecision, SoundTitleError> {
    let _ = request;
    Err(core_unavailable())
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
    Err(core_unavailable())
}
