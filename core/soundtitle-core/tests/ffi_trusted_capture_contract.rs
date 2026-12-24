use base64::engine::general_purpose::STANDARD;
use base64::Engine as _;
use soundtitle_core::error::{SoundTitleError, SoundTitleErrorCode};
use soundtitle_core::ffi;
use soundtitle_core::gate::{AgentTransport, GateChallengeRequest, GateVerificationRequest};
use soundtitle_core::key_state::EnrollmentRound;

const PASSWORD_MARKER: &str = "trusted-bridge-password-marker-7f3a9c";
const RAW_VECTOR_MARKER: &str = "RAW_VOICEPRINT_VECTOR_MARKER_9c4e";

fn test_failure() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::Internal,
        message: "test assertion failed".to_owned(),
        retryable: false,
    }
}

fn assert_fail_closed(error: SoundTitleError, vector_b64: &str) -> Result<(), SoundTitleError> {
    assert_eq!(error.code, SoundTitleErrorCode::PermissionDenied);
    assert!(!error.retryable);
    assert_eq!(
        error.message,
        "ffi requires trusted capture and secure storage"
    );
    let rendered = format!("{:?}", error);
    assert!(!rendered.contains(PASSWORD_MARKER));
    assert!(!rendered.contains(RAW_VECTOR_MARKER));
    assert!(!rendered.contains(vector_b64));
    Ok(())
}

#[test]
fn ffi_trusted_entries_fail_closed_without_leaking_raw_vector() -> Result<(), SoundTitleError> {
    let root = std::env::temp_dir().join(format!(
        "soundtitle-ffi-trusted-contract-{}",
        std::process::id()
    ));
    if root.exists() {
        std::fs::remove_dir_all(&root).map_err(|_| test_failure())?;
    }
    let path = root.to_string_lossy().into_owned();
    ffi::core_initialize(path, "owner-device-0001".to_owned())?;

    let vector_b64 = STANDARD.encode(RAW_VECTOR_MARKER.as_bytes());
    let round = EnrollmentRound {
        round: 1,
        phrase_id: "phrase-trusted-contract".to_owned(),
        semantic_verified: true,
        voice_verified: true,
        echo_clean: true,
        completed_at_ms: 1_700_000_000_000,
    };
    let challenge = GateChallengeRequest {
        protocol_version: "1.0".to_owned(),
        agent_id: "agent-trusted-contract".to_owned(),
        operation: "denoise".to_owned(),
        risk_level: 3,
        transport: AgentTransport::LocalIpc,
        nonce: "trusted-bridge-nonce-0001".to_owned(),
        issued_at_ms: 1_700_000_000_000,
        mic_handoff: false,
    };
    let verification = GateVerificationRequest {
        protocol_version: "1.0".to_owned(),
        challenge_id: "challenge-trusted-contract-0001".to_owned(),
        semantic_password: PASSWORD_MARKER.to_owned(),
        voiceprint_vector_b64: vector_b64.clone(),
        audio_session_id: "audio-session-trusted-0001".to_owned(),
    };

    match ffi::start_enrollment(round.phrase_id.clone()) {
        Err(error) => assert_fail_closed(error, &vector_b64)?,
        Ok(_) => return Err(test_failure()),
    }
    match ffi::submit_enrollment_round(round, vector_b64.clone()) {
        Err(error) => assert_fail_closed(error, &vector_b64)?,
        Ok(_) => return Err(test_failure()),
    }
    match ffi::update_semantic_password(PASSWORD_MARKER.to_owned()) {
        Err(error) => assert_fail_closed(error, &vector_b64)?,
        Ok(_) => return Err(test_failure()),
    }
    match ffi::issue_gate_challenge(challenge) {
        Err(error) => assert_fail_closed(error, &vector_b64)?,
        Ok(_) => return Err(test_failure()),
    }
    match ffi::verify_gate(verification) {
        Err(error) => assert_fail_closed(error, &vector_b64)?,
        Ok(_) => return Err(test_failure()),
    }

    let events = ffi::get_audit_tail(16, None)?;
    assert_eq!(events.len(), 6);
    assert_eq!(events[0].event_type, "core.initialize");
    let expected = [
        "enrollment.start",
        "enrollment.round",
        "enrollment.password",
        "gate.challenge",
        "gate.verify",
    ];
    for (event, event_type) in events[1..].iter().zip(expected.iter()) {
        assert_eq!(event.event_type, *event_type);
        assert_eq!(event.actor, "ffi");
        assert_eq!(event.outcome, "rejected");
        let rendered = format!("{:?}", event);
        assert!(!rendered.contains(PASSWORD_MARKER));
        assert!(!rendered.contains(RAW_VECTOR_MARKER));
        assert!(!rendered.contains(&vector_b64));
    }
    assert!(ffi::verify_audit_chain()?);

    let _ = std::fs::remove_dir_all(&root);
    Ok(())
}
