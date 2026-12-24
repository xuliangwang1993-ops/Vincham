use std::sync::Arc;

use base64::{engine::general_purpose::STANDARD, Engine as _};
use hmac::{Hmac, Mac};
use sha2::{Digest, Sha256};
use soundtitle_core::audit::AuditEvent;
use soundtitle_core::crypto::{AesGcmCryptoVault, CryptoVault};
use soundtitle_core::error::{SoundTitleError, SoundTitleErrorCode};
use soundtitle_core::ffi;
use soundtitle_core::gate::{
    AgentGate, AgentTransport, GateChallengeRequest, GateCredentials, GateDecision, GateToken,
    GateVerificationRequest, ManualClock, SoundTitleGate,
};
use soundtitle_core::key_state::{EnrollmentRound, KeyColor, KeyState, KeyStateMachine};

const VOICEPRINT_KEY_ID: &str = "test-voiceprint-key";
const VOICEPRINT_KEY: [u8; 32] = [0x5a; 32];
const TOKEN_KEY: [u8; 32] = [0x42; 32];
const AAD: &[u8] = b"test-device:voiceprint-context";
const PASSWORD: &str = "correct semantic password 7319";
const VECTOR: &[u8] = b"voiceprint-vector-8426";
const SESSION_ID: &str = "audio-session-9537";
const ENROLL_PHRASE: &str = "enroll-phrase-primary";
const CLOCK_START: i64 = 1_700_000_000_000;

type HmacSha256 = Hmac<Sha256>;

fn test_failure() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::Internal,
        message: "test assertion failed".to_owned(),
        retryable: false,
    }
}

fn hex_encode(bytes: &[u8]) -> String {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let mut output = String::new();
    for &byte in bytes {
        output.push(HEX[(byte >> 4) as usize] as char);
        output.push(HEX[(byte & 0x0f) as usize] as char);
    }
    output
}

fn sha256_hex(data: &[u8]) -> String {
    let digest = Sha256::digest(data);
    hex_encode(digest.as_slice())
}

fn vector_b64() -> String {
    STANDARD.encode(VECTOR)
}

fn setup(now_ms: i64) -> Result<(SoundTitleGate, Arc<ManualClock>), SoundTitleError> {
    let vault = AesGcmCryptoVault::in_memory(VOICEPRINT_KEY_ID, VOICEPRINT_KEY);
    let password_hash = vault.hash_semantic_password(PASSWORD)?;
    let encrypted_voiceprint = vault.encrypt_voiceprint(VOICEPRINT_KEY_ID, VECTOR, AAD)?;
    let vault: Arc<dyn CryptoVault> = Arc::new(vault);

    let mut key_state = KeyStateMachine::new();
    let _ = key_state.activate_day_one()?;
    let clock = Arc::new(ManualClock::new(now_ms));
    let mut gate = SoundTitleGate::with_clock(vault, key_state, TOKEN_KEY, clock.clone());
    gate.configure_credentials(GateCredentials {
        semantic_password_hash: password_hash,
        encrypted_voiceprint,
        expected_audio_session_id: SESSION_ID.to_owned(),
    })?;
    gate.configure_enrollment_context(VOICEPRINT_KEY_ID, "test-device-id")?;
    Ok((gate, clock))
}

fn request(
    agent_id: &str,
    operation: &str,
    risk_level: u8,
    nonce: &str,
    issued_at_ms: i64,
) -> GateChallengeRequest {
    GateChallengeRequest {
        protocol_version: "1.0".to_owned(),
        agent_id: agent_id.to_owned(),
        operation: operation.to_owned(),
        risk_level,
        transport: AgentTransport::LocalIpc,
        nonce: nonce.to_owned(),
        issued_at_ms,
        mic_handoff: false,
    }
}

fn verification(
    challenge_id: &str,
    password: &str,
    vector_b64_value: &str,
    audio_session_id: &str,
) -> GateVerificationRequest {
    GateVerificationRequest {
        protocol_version: "1.0".to_owned(),
        challenge_id: challenge_id.to_owned(),
        semantic_password: password.to_owned(),
        voiceprint_vector_b64: vector_b64_value.to_owned(),
        audio_session_id: audio_session_id.to_owned(),
    }
}

fn valid_round(template: &EnrollmentRound, round: u8) -> EnrollmentRound {
    EnrollmentRound {
        round,
        phrase_id: template.phrase_id.clone(),
        semantic_verified: true,
        voice_verified: true,
        echo_clean: true,
        completed_at_ms: CLOCK_START + i64::from(round) * 1_000,
    }
}

fn last_event(gate: &SoundTitleGate) -> &AuditEvent {
    let events = gate.audit_events();
    assert!(!events.is_empty(), "audit chain must contain an event");
    &events[events.len() - 1]
}

fn assert_last_rejection(gate: &SoundTitleGate, reason_code: &str, actor: &str) {
    let event = last_event(gate);
    assert_eq!(event.outcome, "rejected");
    assert_eq!(event.actor, actor);
    assert_eq!(event.payload_sha256, sha256_hex(reason_code.as_bytes()));
}

fn assert_last_event_matches(gate: &SoundTitleGate, decision: &GateDecision) {
    let event = last_event(gate);
    assert_eq!(event.event_id, decision.audit_event_id);
}

fn token_from(decision: &GateDecision) -> Result<GateToken, SoundTitleError> {
    match &decision.token {
        Some(token) => Ok(token.clone()),
        None => Err(test_failure()),
    }
}

fn upgrade_to_green(gate: &mut SoundTitleGate) -> Result<(), SoundTitleError> {
    let template = gate.start_enrollment(ENROLL_PHRASE)?;
    let vector = vector_b64();
    for round_number in 1..=5 {
        let round = valid_round(&template, round_number);
        let _ = gate.submit_enrollment_round_with_vector(&round, &vector)?;
    }
    Ok(())
}

fn push_canonical_field(bytes: &mut Vec<u8>, value: &[u8]) {
    bytes.extend_from_slice(&(value.len() as u64).to_be_bytes());
    bytes.extend_from_slice(value);
}

fn canonical_token_bytes(token: &GateToken) -> Vec<u8> {
    let mut bytes = Vec::new();
    push_canonical_field(&mut bytes, b"soundtitle.gate.token.v1");
    push_canonical_field(&mut bytes, token.protocol_version.as_bytes());
    push_canonical_field(&mut bytes, token.challenge_id.as_bytes());
    push_canonical_field(&mut bytes, token.agent_id.as_bytes());
    push_canonical_field(&mut bytes, token.operation.as_bytes());
    bytes.extend_from_slice(&token.issued_at_ms.to_be_bytes());
    bytes.extend_from_slice(&token.expires_at_ms.to_be_bytes());
    push_canonical_field(&mut bytes, token.nonce.as_bytes());
    push_canonical_field(&mut bytes, token.mac_algorithm.as_bytes());
    bytes
}

fn expected_token_mac(token: &GateToken) -> Result<String, SoundTitleError> {
    let mut mac = HmacSha256::new_from_slice(&TOKEN_KEY).map_err(|_| test_failure())?;
    mac.update(&canonical_token_bytes(token));
    let result = mac.finalize().into_bytes();
    Ok(hex_encode(result.as_slice()))
}

#[test]
fn red_key_allows_low_risk_and_rejects_high_risk_with_audit() -> Result<(), SoundTitleError> {
    let (mut gate, _clock) = setup(CLOCK_START)?;
    let status = gate.key_status();
    assert_eq!(status.state, KeyState::RedDayOne);
    assert_eq!(status.color, KeyColor::Red);
    assert!(status.can_gate_agent);

    let low_risk = request(
        "agent-low",
        "denoise",
        6,
        "request-nonce-low-0001",
        CLOCK_START,
    );
    let challenge = gate.issue_challenge(low_risk)?;
    assert_eq!(challenge.protocol_version, "1.0");
    assert_eq!(challenge.agent_id, "agent-low");
    assert_eq!(challenge.operation, "denoise");
    assert_eq!(challenge.required_key, KeyColor::Red);
    assert!(challenge.challenge_id.len() >= 16);
    assert!(challenge.nonce.len() >= 16);
    assert!(challenge.expires_at_ms > CLOCK_START);
    assert!(challenge.expires_at_ms - CLOCK_START <= 300_000);
    assert!(gate.audit_is_valid()?);

    let decision = gate.verify_and_issue(verification(
        &challenge.challenge_id,
        PASSWORD,
        &vector_b64(),
        SESSION_ID,
    ))?;
    assert!(decision.allowed);
    assert_eq!(decision.reason_code, "allowed");
    assert!(decision.token.is_some());
    assert!(!decision.audit_event_id.is_empty());
    assert_last_event_matches(&gate, &decision);
    assert_eq!(last_event(&gate).outcome, "allowed");
    assert!(gate.audit_is_valid()?);

    let event_count = gate.audit_events().len();
    let high_risk = request(
        "agent-high",
        "spectral_rescue",
        7,
        "request-nonce-high-0001",
        CLOCK_START,
    );
    let error = match gate.issue_challenge(high_risk) {
        Ok(_) => return Err(test_failure()),
        Err(error) => error,
    };
    assert_eq!(error.code, SoundTitleErrorCode::RedKeyRestricted);
    assert!(!error.retryable);
    assert_eq!(gate.audit_events().len(), event_count + 1);
    assert_last_rejection(&gate, "red_key_restricted", "agent-high");
    assert!(gate.audit_is_valid()?);
    Ok(())
}

#[test]
fn five_complete_rounds_upgrade_green_and_enable_high_risk() -> Result<(), SoundTitleError> {
    let (mut gate, _clock) = setup(CLOCK_START)?;
    let template = gate.start_enrollment(ENROLL_PHRASE)?;
    let vector = vector_b64();

    for round_number in 1..=5 {
        let round = valid_round(&template, round_number);
        let status = gate.submit_enrollment_round_with_vector(&round, &vector)?;
        assert_eq!(status.enrollment_round, round_number);
        assert!(status.can_gate_agent);
        if round_number < 5 {
            assert_eq!(status.state, KeyState::RedDayOne);
            assert_eq!(status.color, KeyColor::Red);
            assert!(!status.can_passive_enroll);
        } else {
            assert_eq!(status.state, KeyState::GreenActive);
            assert_eq!(status.color, KeyColor::Green);
            assert!(status.can_passive_enroll);
        }
    }
    assert!(gate.audit_is_valid()?);

    let high_risk = request(
        "agent-high",
        "spectral_rescue",
        7,
        "request-nonce-high-0002",
        CLOCK_START,
    );
    let challenge = gate.issue_challenge(high_risk)?;
    assert_eq!(challenge.required_key, KeyColor::Green);
    let decision = gate.verify_and_issue(verification(
        &challenge.challenge_id,
        PASSWORD,
        &vector_b64(),
        SESSION_ID,
    ))?;
    assert!(decision.allowed);
    assert_eq!(decision.reason_code, "allowed");
    assert!(decision.token.is_some());
    assert!(gate.audit_is_valid()?);
    Ok(())
}

#[test]
fn incomplete_skipped_and_duplicate_enrollment_rounds_are_audited() -> Result<(), SoundTitleError> {
    let (mut gate, _clock) = setup(CLOCK_START)?;
    let template = gate.start_enrollment(ENROLL_PHRASE)?;
    let vector = vector_b64();

    let mut incomplete = valid_round(&template, 1);
    incomplete.semantic_verified = false;
    match gate.submit_enrollment_round_with_vector(&incomplete, &vector) {
        Err(error) => assert_eq!(error.code, SoundTitleErrorCode::SemanticPasswordRejected),
        Ok(_) => return Err(test_failure()),
    }
    assert_eq!(gate.key_status().enrollment_round, 0);
    assert_last_rejection(&gate, "semantic_password_rejected", "system");

    let skipped = valid_round(&template, 2);
    match gate.submit_enrollment_round_with_vector(&skipped, &vector) {
        Err(error) => assert_eq!(error.code, SoundTitleErrorCode::InvalidInput),
        Ok(_) => return Err(test_failure()),
    }
    assert_eq!(gate.key_status().enrollment_round, 0);
    assert_last_rejection(&gate, "invalid_enrollment", "system");

    let first = valid_round(&template, 1);
    let status = gate.submit_enrollment_round_with_vector(&first, &vector)?;
    assert_eq!(status.enrollment_round, 1);

    let duplicate = valid_round(&template, 1);
    match gate.submit_enrollment_round_with_vector(&duplicate, &vector) {
        Err(error) => assert_eq!(error.code, SoundTitleErrorCode::InvalidInput),
        Ok(_) => return Err(test_failure()),
    }
    assert_eq!(gate.key_status().enrollment_round, 1);
    assert_last_rejection(&gate, "invalid_enrollment", "system");
    assert!(gate.audit_is_valid()?);
    Ok(())
}

#[test]
fn wrong_semantic_password_rejects_even_with_correct_voiceprint() -> Result<(), SoundTitleError> {
    let (mut gate, _clock) = setup(CLOCK_START)?;
    let challenge = gate.issue_challenge(request(
        "agent-password",
        "denoise",
        3,
        "request-nonce-password-0001",
        CLOCK_START,
    ))?;
    let wrong_password = "wrong-sensitive-password-1648";
    let decision = gate.verify_and_issue(verification(
        &challenge.challenge_id,
        wrong_password,
        &vector_b64(),
        SESSION_ID,
    ))?;
    assert!(!decision.allowed);
    assert_eq!(decision.reason_code, "semantic_password_rejected");
    assert!(decision.token.is_none());
    assert!(!decision.audit_event_id.is_empty());
    assert_last_event_matches(&gate, &decision);
    assert_last_rejection(&gate, "semantic_password_rejected", "agent-password");
    assert!(!format!("{:?}", decision).contains(wrong_password));
    assert!(gate.audit_is_valid()?);
    Ok(())
}

#[test]
fn wrong_voiceprint_rejects_even_with_correct_semantic_password() -> Result<(), SoundTitleError> {
    let (mut gate, _clock) = setup(CLOCK_START)?;
    let challenge = gate.issue_challenge(request(
        "agent-voice",
        "denoise",
        3,
        "request-nonce-voice-0001",
        CLOCK_START,
    ))?;
    let wrong_vector = STANDARD.encode(b"different-voiceprint-vector");
    let decision = gate.verify_and_issue(verification(
        &challenge.challenge_id,
        PASSWORD,
        &wrong_vector,
        SESSION_ID,
    ))?;
    assert!(!decision.allowed);
    assert_eq!(decision.reason_code, "voiceprint_rejected");
    assert!(decision.token.is_none());
    assert_last_event_matches(&gate, &decision);
    assert_last_rejection(&gate, "voiceprint_rejected", "agent-voice");
    assert!(!format!("{:?}", decision).contains(&wrong_vector));
    assert!(gate.audit_is_valid()?);

    let malformed_challenge = gate.issue_challenge(request(
        "agent-voice",
        "denoise",
        3,
        "request-nonce-voice-0002",
        CLOCK_START,
    ))?;
    let malformed_decision = gate.verify_and_issue(verification(
        &malformed_challenge.challenge_id,
        PASSWORD,
        "not-valid-base64!!!",
        SESSION_ID,
    ))?;
    assert!(!malformed_decision.allowed);
    assert_eq!(malformed_decision.reason_code, "voiceprint_rejected");
    assert!(gate.audit_is_valid()?);
    Ok(())
}

#[test]
fn bystander_interruption_or_session_mismatch_is_rejected() -> Result<(), SoundTitleError> {
    let (mut gate, _clock) = setup(CLOCK_START)?;
    let challenge = gate.issue_challenge(request(
        "agent-bystander",
        "denoise",
        3,
        "request-nonce-bystander-0001",
        CLOCK_START,
    ))?;
    let decision = gate.verify_and_issue(verification(
        &challenge.challenge_id,
        PASSWORD,
        &vector_b64(),
        "bystander-audio-session-0001",
    ))?;
    assert!(!decision.allowed);
    assert_eq!(decision.reason_code, "audio_session_mismatch");
    assert!(decision.token.is_none());
    assert_last_event_matches(&gate, &decision);
    assert_last_rejection(&gate, "audio_session_mismatch", "agent-bystander");
    assert!(gate.audit_is_valid()?);
    Ok(())
}

#[test]
fn expired_challenge_is_rejected_and_audited() -> Result<(), SoundTitleError> {
    let (mut gate, clock) = setup(CLOCK_START)?;
    let challenge = gate.issue_challenge(request(
        "agent-expired",
        "denoise",
        3,
        "request-nonce-expired-0001",
        CLOCK_START,
    ))?;
    assert!(challenge.expires_at_ms > CLOCK_START);
    assert!(challenge.expires_at_ms - CLOCK_START <= 300_000);

    clock.set(challenge.expires_at_ms);
    let decision = gate.verify_and_issue(verification(
        &challenge.challenge_id,
        PASSWORD,
        &vector_b64(),
        SESSION_ID,
    ))?;
    assert!(!decision.allowed);
    assert_eq!(decision.reason_code, "challenge_expired");
    assert!(decision.token.is_none());
    assert_last_event_matches(&gate, &decision);
    assert_last_rejection(&gate, "challenge_expired", "agent-expired");
    assert!(gate.audit_is_valid()?);
    Ok(())
}

#[test]
fn replayed_challenge_is_rejected_and_audited() -> Result<(), SoundTitleError> {
    let (mut gate, _clock) = setup(CLOCK_START)?;
    let challenge = gate.issue_challenge(request(
        "agent-replay",
        "denoise",
        3,
        "request-nonce-replay-0001",
        CLOCK_START,
    ))?;
    let request = verification(&challenge.challenge_id, PASSWORD, &vector_b64(), SESSION_ID);
    let first = gate.verify_and_issue(request.clone())?;
    assert!(first.allowed);
    assert!(first.token.is_some());
    let event_count = gate.audit_events().len();

    let replay = gate.verify_and_issue(request)?;
    assert!(!replay.allowed);
    assert_eq!(replay.reason_code, "challenge_replay");
    assert!(replay.token.is_none());
    assert_eq!(gate.audit_events().len(), event_count + 1);
    assert_last_event_matches(&gate, &replay);
    assert_last_rejection(&gate, "challenge_replay", "agent-replay");
    assert!(gate.audit_is_valid()?);
    Ok(())
}

#[test]
fn token_is_short_lived_hmac_verified_and_operation_bound() -> Result<(), SoundTitleError> {
    let (mut gate, clock) = setup(CLOCK_START)?;
    let challenge = gate.issue_challenge(request(
        "agent-token",
        "denoise",
        5,
        "request-nonce-token-0001",
        CLOCK_START,
    ))?;
    let decision = gate.verify_and_issue(verification(
        &challenge.challenge_id,
        PASSWORD,
        &vector_b64(),
        SESSION_ID,
    ))?;
    assert!(decision.allowed);
    let token = token_from(&decision)?;

    assert_eq!(token.protocol_version, "1.0");
    assert_eq!(token.challenge_id, challenge.challenge_id);
    assert_eq!(token.agent_id, "agent-token");
    assert_eq!(token.operation, "denoise");
    assert_eq!(token.nonce, challenge.nonce);
    assert_eq!(token.mac_algorithm, "HMAC-SHA256");
    assert_eq!(token.issued_at_ms, CLOCK_START);
    assert!(token.expires_at_ms > token.issued_at_ms);
    assert!(token.expires_at_ms - token.issued_at_ms <= 300_000);
    assert_eq!(token.token.len(), 64);
    assert_eq!(token.token, expected_token_mac(&token)?);
    assert!(gate.verify_token(&token)?);
    assert!(gate.verify_token_for(&token, "agent-token", "denoise")?);
    assert!(!gate.verify_token_for(&token, "agent-token", "voice_isolation")?);
    assert!(!gate.verify_token_for(&token, "other-agent", "denoise")?);

    let mut tampered_operation = token.clone();
    tampered_operation.operation = "voice_isolation".to_owned();
    assert!(!gate.verify_token(&tampered_operation)?);

    let mut tampered_nonce = token.clone();
    tampered_nonce.nonce = "tampered-nonce-0001".to_owned();
    assert!(!gate.verify_token(&tampered_nonce)?);

    let mut tampered_agent = token.clone();
    tampered_agent.agent_id = "other-agent".to_owned();
    assert!(!gate.verify_token(&tampered_agent)?);

    let mut tampered_mac = token.clone();
    let replacement = if tampered_mac.token.starts_with('0') {
        "1"
    } else {
        "0"
    };
    tampered_mac.token = format!("{}{}", replacement, &tampered_mac.token[1..]);
    assert!(!gate.verify_token(&tampered_mac)?);

    clock.advance(300_001);
    assert!(!gate.verify_token(&token)?);
    assert!(gate.audit_is_valid()?);
    Ok(())
}

#[test]
fn revoked_token_is_rejected_and_audit_chain_is_valid() -> Result<(), SoundTitleError> {
    let (mut gate, _clock) = setup(CLOCK_START)?;
    let challenge = gate.issue_challenge(request(
        "agent-revoke",
        "denoise",
        4,
        "request-nonce-revoke-0001",
        CLOCK_START,
    ))?;
    let decision = gate.verify_and_issue(verification(
        &challenge.challenge_id,
        PASSWORD,
        &vector_b64(),
        SESSION_ID,
    ))?;
    let token = token_from(&decision)?;
    assert!(gate.verify_token(&token)?);

    gate.revoke_token(&token.token)?;
    assert!(!gate.verify_token(&token)?);
    assert_eq!(last_event(&gate).outcome, "revoked");

    let event_count = gate.audit_events().len();
    assert!(!gate.consume_token_for(&token, "agent-revoke", "denoise")?);
    assert_eq!(gate.audit_events().len(), event_count + 1);
    assert_last_rejection(&gate, "token_revoked", "agent-revoke");
    assert!(!gate.verify_token(&token)?);

    match gate.revoke_token("   ") {
        Err(error) => assert_eq!(error.code, SoundTitleErrorCode::InvalidInput),
        Ok(_) => return Err(test_failure()),
    }
    assert_last_rejection(&gate, "invalid_token", "unknown");
    assert!(gate.audit_is_valid()?);
    Ok(())
}

#[test]
fn invalid_requests_and_inactive_keys_are_rejected_with_stable_codes() -> Result<(), SoundTitleError>
{
    let (mut gate, _clock) = setup(CLOCK_START)?;

    let invalid = request("", "denoise", 2, "short", CLOCK_START);
    match gate.issue_challenge(invalid) {
        Err(error) => assert_eq!(error.code, SoundTitleErrorCode::InvalidInput),
        Ok(_) => return Err(test_failure()),
    }
    assert_last_rejection(&gate, "invalid_request", "unknown");

    let unknown = gate.verify_and_issue(verification(
        "missing-challenge-id-0001",
        PASSWORD,
        &vector_b64(),
        SESSION_ID,
    ))?;
    assert!(!unknown.allowed);
    assert_eq!(unknown.reason_code, "challenge_not_found");
    assert!(unknown.token.is_none());
    assert_last_rejection(&gate, "challenge_not_found", "unknown");

    let suspended = gate.suspend_key()?;
    assert_eq!(suspended.state, KeyState::Suspended);
    assert!(!suspended.can_gate_agent);
    match gate.issue_challenge(request(
        "agent-suspended",
        "denoise",
        2,
        "request-nonce-suspended-0001",
        CLOCK_START,
    )) {
        Err(error) => assert_eq!(error.code, SoundTitleErrorCode::PermissionDenied),
        Ok(_) => return Err(test_failure()),
    }
    assert_last_rejection(&gate, "key_suspended", "agent-suspended");

    let revoked = gate.revoke_key()?;
    assert_eq!(revoked.state, KeyState::Revoked);
    match gate.issue_challenge(request(
        "agent-revoked",
        "denoise",
        2,
        "request-nonce-revoked-0001",
        CLOCK_START,
    )) {
        Err(error) => assert_eq!(error.code, SoundTitleErrorCode::PermissionDenied),
        Ok(_) => return Err(test_failure()),
    }
    assert_last_rejection(&gate, "key_revoked", "agent-revoked");
    assert!(gate.audit_is_valid()?);
    Ok(())
}

#[test]
fn non_denoise_operations_and_underreported_risk_force_green() -> Result<(), SoundTitleError> {
    let (mut gate, _clock) = setup(CLOCK_START)?;

    for (index, operation) in ["voice_isolation", "spectral_rescue", "custom"]
        .iter()
        .enumerate()
    {
        let event_count = gate.audit_events().len();
        let nonce = format!("request-nonce-underreport-{index:04}");
        match gate.issue_challenge(request("agent-risk", operation, 0, &nonce, CLOCK_START)) {
            Err(error) => assert_eq!(error.code, SoundTitleErrorCode::RedKeyRestricted),
            Ok(_) => return Err(test_failure()),
        }
        assert_eq!(gate.audit_events().len(), event_count + 1);
        assert_last_rejection(&gate, "red_key_restricted", "agent-risk");
    }

    let event_count = gate.audit_events().len();
    match gate.issue_challenge(request(
        "agent-risk",
        "denoise",
        7,
        "request-nonce-denoise-high-0001",
        CLOCK_START,
    )) {
        Err(error) => assert_eq!(error.code, SoundTitleErrorCode::RedKeyRestricted),
        Ok(_) => return Err(test_failure()),
    }
    assert_eq!(gate.audit_events().len(), event_count + 1);
    assert_last_rejection(&gate, "red_key_restricted", "agent-risk");
    assert!(gate.audit_is_valid()?);

    upgrade_to_green(&mut gate)?;
    for (index, operation) in ["voice_isolation", "spectral_rescue", "custom"]
        .iter()
        .enumerate()
    {
        let nonce = format!("request-nonce-green-{index:04}");
        let challenge =
            gate.issue_challenge(request("agent-risk", operation, 0, &nonce, CLOCK_START))?;
        assert_eq!(challenge.required_key, KeyColor::Green);
    }
    let high_denoise = gate.issue_challenge(request(
        "agent-risk",
        "denoise",
        7,
        "request-nonce-green-denoise-high-0001",
        CLOCK_START,
    ))?;
    assert_eq!(high_denoise.required_key, KeyColor::Green);
    let low_denoise = gate.issue_challenge(request(
        "agent-risk",
        "denoise",
        6,
        "request-nonce-green-denoise-low-0001",
        CLOCK_START,
    ))?;
    assert_eq!(low_denoise.required_key, KeyColor::Red);
    assert!(gate.audit_is_valid()?);
    Ok(())
}

#[test]
fn consume_token_for_is_single_use_bound_and_audited() -> Result<(), SoundTitleError> {
    let (mut gate, _clock) = setup(CLOCK_START)?;
    let challenge = gate.issue_challenge(request(
        "agent-consume",
        "denoise",
        3,
        "request-nonce-consume-0001",
        CLOCK_START,
    ))?;
    let decision = gate.verify_and_issue(verification(
        &challenge.challenge_id,
        PASSWORD,
        &vector_b64(),
        SESSION_ID,
    ))?;
    let token = token_from(&decision)?;

    assert!(!gate.consume_token_for(&token, "other-agent", "denoise")?);
    assert_last_rejection(&gate, "token_binding_mismatch", "other-agent");
    assert!(gate.verify_token(&token)?);

    assert!(!gate.consume_token_for(&token, "agent-consume", "voice_isolation")?);
    assert_last_rejection(&gate, "token_binding_mismatch", "agent-consume");
    assert!(gate.verify_token(&token)?);

    assert!(gate.consume_token_for(&token, "agent-consume", "denoise")?);
    let consumed_event = last_event(&gate);
    assert_eq!(consumed_event.event_type, "gate.token");
    assert_eq!(consumed_event.actor, "agent-consume");
    assert_eq!(consumed_event.outcome, "consumed");
    assert_eq!(consumed_event.payload_sha256, sha256_hex(b"token_consumed"));
    assert!(!gate.verify_token(&token)?);
    assert!(!gate.verify_token_for(&token, "agent-consume", "denoise")?);

    let event_count = gate.audit_events().len();
    assert!(!gate.consume_token_for(&token, "agent-consume", "denoise")?);
    assert_eq!(gate.audit_events().len(), event_count + 1);
    assert_last_rejection(&gate, "token_consumed", "agent-consume");
    assert!(gate.audit_is_valid()?);
    Ok(())
}

#[test]
fn suspended_or_revoked_key_invalidates_issued_tokens() -> Result<(), SoundTitleError> {
    let (mut gate, _clock) = setup(CLOCK_START)?;
    let challenge = gate.issue_challenge(request(
        "agent-key-state",
        "denoise",
        3,
        "request-nonce-key-state-0001",
        CLOCK_START,
    ))?;
    let decision = gate.verify_and_issue(verification(
        &challenge.challenge_id,
        PASSWORD,
        &vector_b64(),
        SESSION_ID,
    ))?;
    let token = token_from(&decision)?;
    assert!(gate.verify_token(&token)?);

    let _ = gate.suspend_key()?;
    assert!(!gate.verify_token(&token)?);
    assert!(!gate.verify_token_for(&token, "agent-key-state", "denoise")?);
    assert!(!gate.consume_token_for(&token, "agent-key-state", "denoise")?);
    assert_last_rejection(&gate, "key_suspended", "agent-key-state");

    let _ = gate.revoke_key()?;
    assert!(!gate.verify_token(&token)?);
    assert!(!gate.consume_token_for(&token, "agent-key-state", "denoise")?);
    assert_last_rejection(&gate, "key_revoked", "agent-key-state");
    assert!(gate.audit_is_valid()?);
    Ok(())
}

#[test]
fn ffi_rejects_untrusted_enrollment_authorization_and_password_without_state_change(
) -> Result<(), SoundTitleError> {
    let audit_root =
        std::env::temp_dir().join(format!("soundtitle-ffi-test-{}", std::process::id()));
    let audit_path = audit_root.to_string_lossy().into_owned();
    ffi::core_initialize(audit_path, SESSION_ID.to_owned())?;
    let initial = ffi::get_key_status()?;
    assert_eq!(initial.state, KeyState::RedDayOne);
    assert_eq!(initial.color, KeyColor::Red);
    assert_eq!(initial.enrollment_round, 0);
    assert!(initial.can_gate_agent);
    assert!(!initial.can_passive_enroll);

    match ffi::core_initialize(
        "memory://soundtitle-other".to_owned(),
        "other-device-id".to_owned(),
    ) {
        Err(error) => assert_eq!(error.code, SoundTitleErrorCode::InvalidInput),
        Ok(_) => return Err(test_failure()),
    }
    let after_duplicate = ffi::get_key_status()?;
    assert_eq!(after_duplicate.state, KeyState::RedDayOne);
    assert_eq!(after_duplicate.color, KeyColor::Red);
    assert_eq!(after_duplicate.enrollment_round, 0);

    let untrusted_password = "ffi-secret-password-5571";
    match ffi::update_semantic_password(untrusted_password.to_owned()) {
        Err(error) => {
            assert_eq!(error.code, SoundTitleErrorCode::PermissionDenied);
            assert!(!format!("{:?}", error).contains(untrusted_password));
        }
        Ok(_) => return Err(test_failure()),
    }

    match ffi::start_enrollment(ENROLL_PHRASE.to_owned()) {
        Err(error) => assert_eq!(error.code, SoundTitleErrorCode::PermissionDenied),
        Ok(_) => return Err(test_failure()),
    }

    let claimed_round = EnrollmentRound {
        round: 1,
        phrase_id: ENROLL_PHRASE.to_owned(),
        semantic_verified: true,
        voice_verified: true,
        echo_clean: true,
        completed_at_ms: CLOCK_START,
    };
    let vector = vector_b64();
    match ffi::submit_enrollment_round(claimed_round, vector.clone()) {
        Err(error) => {
            assert_eq!(error.code, SoundTitleErrorCode::PermissionDenied);
            assert!(!format!("{:?}", error).contains(&vector));
        }
        Ok(_) => return Err(test_failure()),
    }

    match ffi::issue_gate_challenge(request(
        "agent-ffi",
        "denoise",
        3,
        "request-nonce-ffi-0001",
        CLOCK_START,
    )) {
        Err(error) => assert_eq!(error.code, SoundTitleErrorCode::PermissionDenied),
        Ok(_) => return Err(test_failure()),
    }

    match ffi::verify_gate(verification(
        "challenge-ffi-0001",
        PASSWORD,
        &vector,
        SESSION_ID,
    )) {
        Err(error) => {
            assert_eq!(error.code, SoundTitleErrorCode::PermissionDenied);
            assert!(!format!("{:?}", error).contains(PASSWORD));
            assert!(!format!("{:?}", error).contains(&vector));
        }
        Ok(_) => return Err(test_failure()),
    }

    let final_status = ffi::get_key_status()?;
    assert_eq!(final_status.state, KeyState::RedDayOne);
    assert_eq!(final_status.color, KeyColor::Red);
    assert_eq!(final_status.enrollment_round, 0);
    assert!(final_status.can_gate_agent);
    assert!(!final_status.can_passive_enroll);
    assert!(ffi::verify_audit_chain()?);
    let _ = std::fs::remove_dir_all(audit_root);
    Ok(())
}
