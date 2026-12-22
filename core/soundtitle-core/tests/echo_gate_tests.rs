use std::sync::{Arc, Barrier};
use std::thread;

use base64::{engine::general_purpose::STANDARD, Engine as _};
use soundtitle_core::echo_gate::{
    EchoGate, EchoGateFrame, EchoGateResult, FrameDisposition, PcmEchoGate,
};
use soundtitle_core::error::{SoundTitleError, SoundTitleErrorCode};

const SESSION_ID: &str = "echo-session-primary";
const SAMPLE_COUNT: usize = 480;
const PCM_BYTES: usize = 960;
const BASE64_LEN: usize = 1_280;
const START_MS: i64 = 1_700_000_000_000;

fn test_failure() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::Internal,
        message: "test assertion failed".to_owned(),
        retryable: false,
    }
}

fn pcm_bytes(amplitude: i16) -> Vec<u8> {
    let mut bytes = Vec::with_capacity(PCM_BYTES);
    for _ in 0..SAMPLE_COUNT {
        bytes.extend_from_slice(&amplitude.to_le_bytes());
    }
    bytes
}

fn pcm_b64(amplitude: i16) -> String {
    let encoded = STANDARD.encode(pcm_bytes(amplitude));
    assert_eq!(encoded.len(), BASE64_LEN);
    encoded
}

fn frame(
    session_id: &str,
    timestamp_ms: i64,
    amplitude: i16,
    aec_residual_db: f32,
    echo_probability: f32,
    speech_probability: f32,
) -> EchoGateFrame {
    EchoGateFrame {
        session_id: session_id.to_owned(),
        pcm16le_b64: pcm_b64(amplitude),
        timestamp_ms,
        aec_residual_db,
        echo_probability,
        speech_probability,
    }
}

fn clean_frame(timestamp_ms: i64) -> EchoGateFrame {
    frame(SESSION_ID, timestamp_ms, 1_000, -60.0, 0.05, 0.9)
}

fn new_gate() -> Result<PcmEchoGate, SoundTitleError> {
    PcmEchoGate::new(SESSION_ID)
}

fn assert_invalid(result: Result<EchoGateResult, SoundTitleError>) -> Result<(), SoundTitleError> {
    match result {
        Err(error) => {
            assert_eq!(error.code, SoundTitleErrorCode::InvalidInput);
            assert!(!error.retryable);
            Ok(())
        }
        Ok(_) => Err(test_failure()),
    }
}

#[test]
fn clean_frame_is_voiceprint_candidate_not_authorization() -> Result<(), SoundTitleError> {
    let gate = new_gate()?;
    let result = gate.classify_frame(clean_frame(START_MS))?;
    assert_eq!(result.disposition, FrameDisposition::VoiceprintEligible);
    assert!(!result.semantic_interrupt);
    assert_eq!(result.echo_probability, 0.05);
    assert_eq!(result.reason, "voiceprint_candidate_not_authorization");

    let boundary =
        gate.classify_frame(frame(SESSION_ID, START_MS + 10, 1_000, -45.01, 0.0999, 0.6))?;
    assert_eq!(boundary.disposition, FrameDisposition::VoiceprintEligible);
    assert!(!boundary.semantic_interrupt);
    Ok(())
}

#[test]
fn semantic_only_at_echo_and_residual_thresholds() -> Result<(), SoundTitleError> {
    let gate = new_gate()?;
    let cases = [
        (0.1_f32, -60.0_f32, 0.9_f32),
        (0.05, -45.0, 0.9),
        (0.849, -60.0, 0.9),
        (0.05, -44.99, 0.9),
        (0.1, -60.0, 0.6),
    ];
    for (index, (echo_probability, residual_db, speech_probability)) in
        cases.into_iter().enumerate()
    {
        let timestamp_ms = START_MS + (index as i64) * 10;
        let result = gate.classify_frame(frame(
            SESSION_ID,
            timestamp_ms,
            1_000,
            residual_db,
            echo_probability,
            speech_probability,
        ))?;
        assert_eq!(result.disposition, FrameDisposition::SemanticOnly);
        assert!(result.semantic_interrupt);
        assert_eq!(result.echo_probability, echo_probability);
        assert_eq!(result.reason, "semantic_only_echo_risk");
    }
    Ok(())
}

#[test]
fn discard_at_silence_low_speech_and_severe_echo() -> Result<(), SoundTitleError> {
    let gate = new_gate()?;

    let silence = gate.classify_frame(frame(SESSION_ID, START_MS, 0, -60.0, 0.05, 0.9))?;
    assert_eq!(silence.disposition, FrameDisposition::Discard);
    assert!(!silence.semantic_interrupt);
    assert_eq!(silence.reason, "silence");

    let below_threshold =
        gate.classify_frame(frame(SESSION_ID, START_MS + 10, 58, -60.0, 0.05, 0.9))?;
    assert_eq!(below_threshold.disposition, FrameDisposition::Discard);
    assert_eq!(below_threshold.reason, "silence");

    let above_threshold =
        gate.classify_frame(frame(SESSION_ID, START_MS + 20, 59, -60.0, 0.05, 0.9))?;
    assert_eq!(
        above_threshold.disposition,
        FrameDisposition::VoiceprintEligible
    );

    let low_speech =
        gate.classify_frame(frame(SESSION_ID, START_MS + 30, 1_000, -60.0, 0.0, 0.599))?;
    assert_eq!(low_speech.disposition, FrameDisposition::Discard);
    assert!(!low_speech.semantic_interrupt);
    assert_eq!(low_speech.reason, "low_speech_probability");

    let speech_boundary =
        gate.classify_frame(frame(SESSION_ID, START_MS + 40, 1_000, -60.0, 0.0, 0.6))?;
    assert_eq!(
        speech_boundary.disposition,
        FrameDisposition::VoiceprintEligible
    );

    let severe_echo =
        gate.classify_frame(frame(SESSION_ID, START_MS + 50, 1_000, -60.0, 0.85, 0.9))?;
    assert_eq!(severe_echo.disposition, FrameDisposition::Discard);
    assert!(!severe_echo.semantic_interrupt);
    assert_eq!(severe_echo.reason, "echo_contamination");

    let maximum_echo =
        gate.classify_frame(frame(SESSION_ID, START_MS + 60, 1_000, -30.0, 1.0, 0.9))?;
    assert_eq!(maximum_echo.disposition, FrameDisposition::Discard);
    assert_eq!(maximum_echo.reason, "echo_contamination");
    Ok(())
}

#[test]
fn rejects_non_finite_and_out_of_range_metrics() -> Result<(), SoundTitleError> {
    let gate = new_gate()?;
    let mut timestamp_ms = START_MS;

    for value in [f32::NAN, f32::INFINITY, f32::NEG_INFINITY] {
        for field in 0..3_u8 {
            let mut candidate = clean_frame(timestamp_ms);
            timestamp_ms += 10;
            match field {
                0 => candidate.aec_residual_db = value,
                1 => candidate.echo_probability = value,
                _ => candidate.speech_probability = value,
            }
            assert_invalid(gate.classify_frame(candidate))?;
        }
    }

    for value in [-0.01_f32, 1.01_f32, f32::MIN, f32::MAX] {
        let mut echo = clean_frame(timestamp_ms);
        timestamp_ms += 10;
        echo.echo_probability = value;
        assert_invalid(gate.classify_frame(echo))?;

        let mut speech = clean_frame(timestamp_ms);
        timestamp_ms += 10;
        speech.speech_probability = value;
        assert_invalid(gate.classify_frame(speech))?;
    }

    let zero_probabilities =
        gate.classify_frame(frame(SESSION_ID, timestamp_ms, 1_000, -60.0, 0.0, 1.0))?;
    assert_eq!(
        zero_probabilities.disposition,
        FrameDisposition::VoiceprintEligible
    );
    Ok(())
}

#[test]
fn rejects_abnormal_frames_and_wrong_session_without_advancing_timestamp(
) -> Result<(), SoundTitleError> {
    match PcmEchoGate::new("") {
        Err(error) => assert_eq!(error.code, SoundTitleErrorCode::InvalidInput),
        Ok(_) => return Err(test_failure()),
    }
    match PcmEchoGate::new("   ") {
        Err(error) => assert_eq!(error.code, SoundTitleErrorCode::InvalidInput),
        Ok(_) => return Err(test_failure()),
    }

    let gate = new_gate()?;
    assert_invalid(gate.classify_frame(frame("other-session", START_MS, 1_000, -60.0, 0.05, 0.9)))?;
    let accepted_after_wrong_session = gate.classify_frame(clean_frame(START_MS))?;
    assert_eq!(
        accepted_after_wrong_session.disposition,
        FrameDisposition::VoiceprintEligible
    );

    assert_invalid(gate.classify_frame(frame("", START_MS + 10, 1_000, -60.0, 0.05, 0.9)))?;

    let mut short_pcm = clean_frame(START_MS + 10);
    let _ = short_pcm.pcm16le_b64.pop();
    assert_invalid(gate.classify_frame(short_pcm))?;

    let mut invalid_base64 = clean_frame(START_MS + 10);
    invalid_base64.pcm16le_b64 = "!".repeat(BASE64_LEN);
    assert_invalid(gate.classify_frame(invalid_base64))?;

    let mut padded_short_pcm = clean_frame(START_MS + 10);
    let encoded_958_bytes = STANDARD.encode(vec![0_u8; 958]);
    assert_eq!(encoded_958_bytes.len(), BASE64_LEN);
    padded_short_pcm.pcm16le_b64 = encoded_958_bytes;
    assert_invalid(gate.classify_frame(padded_short_pcm))?;

    let accepted_after_invalid_frames = gate.classify_frame(clean_frame(START_MS + 10))?;
    assert_eq!(
        accepted_after_invalid_frames.disposition,
        FrameDisposition::VoiceprintEligible
    );

    let negative_timestamp_gate = new_gate()?;
    assert_invalid(negative_timestamp_gate.classify_frame(clean_frame(-1)))?;
    let zero_timestamp = negative_timestamp_gate.classify_frame(clean_frame(0))?;
    assert_eq!(
        zero_timestamp.disposition,
        FrameDisposition::VoiceprintEligible
    );
    Ok(())
}

#[test]
fn rejects_duplicate_and_out_of_order_timestamps() -> Result<(), SoundTitleError> {
    let gate = new_gate()?;
    let first = gate.classify_frame(clean_frame(1_000))?;
    assert_eq!(first.disposition, FrameDisposition::VoiceprintEligible);

    assert_invalid(gate.classify_frame(clean_frame(1_000)))?;
    assert_invalid(gate.classify_frame(clean_frame(999)))?;
    assert_invalid(gate.classify_frame(clean_frame(-1)))?;

    let mut invalid_metrics = clean_frame(1_001);
    invalid_metrics.speech_probability = f32::NAN;
    assert_invalid(gate.classify_frame(invalid_metrics))?;

    let next = gate.classify_frame(clean_frame(1_001))?;
    assert_eq!(next.disposition, FrameDisposition::VoiceprintEligible);

    let discarded = gate.classify_frame(frame(SESSION_ID, 1_002, 0, -60.0, 0.05, 0.9))?;
    assert_eq!(discarded.disposition, FrameDisposition::Discard);
    assert_invalid(gate.classify_frame(clean_frame(1_002)))?;

    let final_frame = gate.classify_frame(clean_frame(1_003))?;
    assert_eq!(
        final_frame.disposition,
        FrameDisposition::VoiceprintEligible
    );
    Ok(())
}

#[test]
fn pcm_echo_gate_is_send_sync_and_usable_as_trait_object() -> Result<(), SoundTitleError> {
    fn assert_send_sync<T: Send + Sync>() {}

    assert_send_sync::<PcmEchoGate>();
    let gate: Arc<dyn EchoGate> = Arc::new(new_gate()?);
    let result = gate.classify_frame(clean_frame(START_MS))?;
    assert_eq!(result.disposition, FrameDisposition::VoiceprintEligible);
    Ok(())
}

#[test]
fn concurrent_identical_frames_are_classified_exactly_once() -> Result<(), SoundTitleError> {
    let gate = Arc::new(new_gate()?);
    let barrier = Arc::new(Barrier::new(8));
    let identical_frame = clean_frame(START_MS);
    let mut handles = Vec::new();

    for _ in 0..8 {
        let gate = Arc::clone(&gate);
        let barrier = Arc::clone(&barrier);
        let frame = identical_frame.clone();
        handles.push(thread::spawn(move || {
            barrier.wait();
            gate.classify_frame(frame)
        }));
    }

    let mut classified_count = 0_usize;
    for handle in handles {
        match handle.join() {
            Ok(Ok(result)) => {
                assert_eq!(result.disposition, FrameDisposition::VoiceprintEligible);
                classified_count += 1;
            }
            Ok(Err(error)) => assert_eq!(error.code, SoundTitleErrorCode::InvalidInput),
            Err(_) => return Err(test_failure()),
        }
    }
    assert_eq!(classified_count, 1);

    let next = gate.classify_frame(clean_frame(START_MS + 10))?;
    assert_eq!(next.disposition, FrameDisposition::VoiceprintEligible);
    Ok(())
}

#[test]
fn results_and_errors_do_not_leak_raw_audio() -> Result<(), SoundTitleError> {
    let gate = new_gate()?;

    let voiced = frame(SESSION_ID, START_MS, 1_234, -60.0, 0.05, 0.9);
    let voiced_pcm = voiced.pcm16le_b64.clone();
    let voiced_result = gate.classify_frame(voiced)?;
    assert!(!format!("{:?}", voiced_result).contains(&voiced_pcm));
    assert!(!voiced_result.reason.contains(&voiced_pcm));
    assert!(!voiced_result.reason.contains("pcm16le"));

    let silence = frame(SESSION_ID, START_MS + 10, 0, -60.0, 0.05, 0.9);
    let silence_pcm = silence.pcm16le_b64.clone();
    let silence_result = gate.classify_frame(silence)?;
    assert_eq!(silence_result.disposition, FrameDisposition::Discard);
    assert!(!format!("{:?}", silence_result).contains(&silence_pcm));

    let wrong_session = frame("other-session", START_MS + 20, 1_234, -60.0, 0.05, 0.9);
    let wrong_session_pcm = wrong_session.pcm16le_b64.clone();
    match gate.classify_frame(wrong_session) {
        Err(error) => {
            assert_eq!(error.code, SoundTitleErrorCode::InvalidInput);
            assert!(!format!("{:?}", error).contains(&wrong_session_pcm));
            assert!(!error.message.contains(&wrong_session_pcm));
        }
        Ok(_) => return Err(test_failure()),
    }

    let mut malformed = clean_frame(START_MS + 20);
    malformed.pcm16le_b64 = "!".repeat(BASE64_LEN);
    match gate.classify_frame(malformed) {
        Err(error) => {
            assert_eq!(error.code, SoundTitleErrorCode::InvalidInput);
            assert!(!error.message.contains("!!!!"));
        }
        Ok(_) => return Err(test_failure()),
    }
    Ok(())
}

#[test]
fn debug_omits_session_and_pcm() {
    let frame = clean_frame(START_MS);
    assert_eq!(format!("{frame:?}"), "EchoGateFrame([redacted])");
}
