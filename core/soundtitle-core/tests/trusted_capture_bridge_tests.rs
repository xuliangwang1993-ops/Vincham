use std::f64::consts::PI;

use base64::engine::general_purpose::STANDARD;
use base64::Engine as _;
use soundtitle_core::capture_bridge::{
    LocalSampleStore, TrustedCaptureSession, CAPTURE_QUANTIZATION_BITS, CAPTURE_SAMPLE_RATE_HZ,
    EMBEDDING_DIM,
};
use soundtitle_core::echo_gate::{EchoGateFrame, FrameDisposition};
use soundtitle_core::error::{SoundTitleError, SoundTitleErrorCode};

fn synth_voiced_frame_b64(freq_hz: f64, amplitude: f64) -> String {
    let mut bytes = Vec::with_capacity(960);
    for i in 0..480 {
        let t = (i as f64) / f64::from(CAPTURE_SAMPLE_RATE_HZ);
        let v = (2.0 * PI * freq_hz * t).sin() * amplitude
            + (2.0 * PI * (freq_hz * 2.0) * t).sin() * (amplitude * 0.4);
        let s = (v.clamp(-1.0, 1.0) * 32767.0) as i16;
        bytes.extend_from_slice(&s.to_le_bytes());
    }
    STANDARD.encode(bytes)
}

fn synth_silence_frame_b64() -> String {
    let bytes = vec![0u8; 960];
    STANDARD.encode(bytes)
}

#[test]
fn capture_session_extracts_embedding_and_metrics_from_eligible_frames_only(
) -> Result<(), SoundTitleError> {
    let mut session = TrustedCaptureSession::start(
        "android_native_audio_record",
        "phrase-round-1",
        CAPTURE_SAMPLE_RATE_HZ,
        CAPTURE_QUANTIZATION_BITS,
    )?;
    let sid = session.session_id().to_owned();
    assert!(sid.starts_with("cap-"));

    let voiced_b64 = synth_voiced_frame_b64(220.0, 0.35);
    let silence_b64 = synth_silence_frame_b64();

    // 20 silence frames -> Discard
    for i in 0..20 {
        let res = session.ingest_frame(EchoGateFrame {
            session_id: sid.clone(),
            pcm16le_b64: silence_b64.clone(),
            timestamp_ms: i * 10,
            aec_residual_db: -65.0,
            echo_probability: 0.01,
            speech_probability: 0.05,
        })?;
        assert_eq!(res.disposition, FrameDisposition::Discard);
    }

    // 60 clean voiced frames -> VoiceprintEligible
    for i in 20..80 {
        let res = session.ingest_frame(EchoGateFrame {
            session_id: sid.clone(),
            pcm16le_b64: voiced_b64.clone(),
            timestamp_ms: i * 10,
            aec_residual_db: -55.0,
            echo_probability: 0.02,
            speech_probability: 0.92,
        })?;
        assert_eq!(res.disposition, FrameDisposition::VoiceprintEligible);
    }

    // 5 semantic-only frames (moderate echo risk) -> SemanticOnly (never enters voiceprint)
    for i in 80..85 {
        let res = session.ingest_frame(EchoGateFrame {
            session_id: sid.clone(),
            pcm16le_b64: voiced_b64.clone(),
            timestamp_ms: i * 10,
            aec_residual_db: -40.0,
            echo_probability: 0.25,
            speech_probability: 0.85,
        })?;
        assert_eq!(res.disposition, FrameDisposition::SemanticOnly);
        assert!(res.semantic_interrupt);
    }

    let finalized = session.finalize(1_767_225_600_000)?;
    let sample = &finalized.summary.sample;
    assert_eq!(sample.embedding.len(), EMBEDDING_DIM);
    assert!((sample.duration_s - 0.85).abs() < 1e-6);
    assert!((sample.voiced_s - 0.65).abs() < 1e-6);
    assert!(sample.snr_db > 10.0);
    assert_eq!(sample.source, "android_native_audio_record");
    assert_eq!(sample.prompt_id, "phrase-round-1");
    assert_eq!(sample.original_sample_rate_hz, 48_000);
    assert_eq!(sample.quantization_bits, 16);
    assert!(sample.vad_result.passed);
    assert_eq!(sample.vad_result.total_frames, 85);
    assert_eq!(sample.vad_result.voiceprint_eligible_frames, 60);
    assert_eq!(sample.vad_result.semantic_only_frames, 5);
    assert_eq!(sample.vad_result.discarded_frames, 20);
    assert!(finalized.summary.echo_clean);
    assert!(finalized.summary.voice_verified);

    // Persist and read back from LocalSampleStore
    let root = std::env::temp_dir().join(format!("soundtitle-sample-store-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&root);
    let store = LocalSampleStore::open(&root)?;
    let row_id = store.insert(&sid, sample)?;
    assert!(row_id >= 1);
    let rows = store.list()?;
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].prompt_id, "phrase-round-1");
    assert_eq!(rows[0].original_sample_rate_hz, 48_000);
    assert_eq!(rows[0].quantization_bits, 16);
    assert_eq!(rows[0].embedding.len(), EMBEDDING_DIM);
    let _ = std::fs::remove_dir_all(&root);
    Ok(())
}

#[test]
fn non_monotonic_timestamp_aborts_capture_session() -> Result<(), SoundTitleError> {
    let mut session = TrustedCaptureSession::start(
        "android_native_audio_record",
        "phrase-mono",
        CAPTURE_SAMPLE_RATE_HZ,
        CAPTURE_QUANTIZATION_BITS,
    )?;
    let sid = session.session_id().to_owned();
    let voiced_b64 = synth_voiced_frame_b64(240.0, 0.3);

    session.ingest_frame(EchoGateFrame {
        session_id: sid.clone(),
        pcm16le_b64: voiced_b64.clone(),
        timestamp_ms: 100,
        aec_residual_db: -55.0,
        echo_probability: 0.01,
        speech_probability: 0.9,
    })?;

    let err = session
        .ingest_frame(EchoGateFrame {
            session_id: sid,
            pcm16le_b64: voiced_b64,
            timestamp_ms: 100,
            aec_residual_db: -55.0,
            echo_probability: 0.01,
            speech_probability: 0.9,
        })
        .unwrap_err();
    assert_eq!(err.code, SoundTitleErrorCode::InvalidInput);
    assert!(session.finalize(1_767_225_600_000).is_err());
    Ok(())
}

#[cfg(feature = "trusted-capture-bridge")]
#[test]
fn trusted_capture_bridge_enforces_provider_and_completes_five_rounds_and_gate(
) -> Result<(), SoundTitleError> {
    use soundtitle_core::ffi;
    use soundtitle_core::gate::{AgentTransport, GateChallengeRequest, GateVerificationRequest};
    use soundtitle_core::key_state::KeyState;

    let root = std::env::temp_dir().join(format!(
        "soundtitle-trusted-bridge-e2e-{}",
        std::process::id()
    ));
    let _ = std::fs::remove_dir_all(&root);
    ffi::core_initialize(
        root.to_string_lossy().into_owned(),
        "device-trusted-01".to_owned(),
    )?;

    // 1. Before SecretProvider is injected, trusted FFI still fails closed!
    let pre_readiness = ffi::get_gate_readiness()?;
    assert!(!pre_readiness.transport_ready);
    assert!(!pre_readiness.capture_ready);
    let err = ffi::start_enrollment("round-1".to_owned()).unwrap_err();
    assert_eq!(err.code, SoundTitleErrorCode::PermissionDenied);

    // 2. Inject platform SecretProvider and enable transport
    ffi::native_inject_secret_provider([0x42u8; 32])?;
    let ready_no_cap = ffi::native_set_transport_ready(true)?;
    assert!(ready_no_cap.transport_ready);
    assert!(!ready_no_cap.capture_ready);

    // 3. Run 5 real trusted capture rounds to upgrade Red -> Green
    let voiced_b64 = synth_voiced_frame_b64(210.0, 0.35);
    let silence_b64 = synth_silence_frame_b64();
    for round_num in 1..=5u8 {
        let prompt_id = "soundtitle-enroll-v1".to_owned();
        let sid = ffi::native_begin_capture_session(
            "android_native_audio_record",
            &prompt_id,
            CAPTURE_SAMPLE_RATE_HZ,
            CAPTURE_QUANTIZATION_BITS,
        )?;
        let readiness = ffi::get_gate_readiness()?;
        assert!(readiness.transport_ready);
        assert!(readiness.capture_ready);

        let started = ffi::start_enrollment(prompt_id.clone())?;
        assert_eq!(started.round, round_num);

        for i in 0..10 {
            ffi::native_ingest_pcm_frame(EchoGateFrame {
                session_id: sid.clone(),
                pcm16le_b64: silence_b64.clone(),
                timestamp_ms: i * 10,
                aec_residual_db: -65.0,
                echo_probability: 0.01,
                speech_probability: 0.05,
            })?;
        }
        for i in 10..70 {
            ffi::native_ingest_pcm_frame(EchoGateFrame {
                session_id: sid.clone(),
                pcm16le_b64: voiced_b64.clone(),
                timestamp_ms: i * 10,
                aec_residual_db: -55.0,
                echo_probability: 0.02,
                speech_probability: 0.92,
            })?;
        }

        let res = ffi::native_finish_enrollment_capture(round_num, true)?;
        assert!(res.echo_clean);
        assert!(res.voice_verified);
        assert_eq!(res.sample.original_sample_rate_hz, 48_000);
        assert_eq!(res.sample.quantization_bits, 16);
        assert!(res.sample.vad_result.passed);
        assert_eq!(res.key_status.enrollment_round, round_num);
        if round_num < 5 {
            assert_eq!(res.key_status.state, KeyState::RedDayOne);
        } else {
            assert_eq!(res.key_status.state, KeyState::GreenActive);
        }
        // Session closed after round finishes
        assert!(!ffi::get_gate_readiness()?.capture_ready);
    }

    let stored = ffi::native_list_local_samples()?;
    assert_eq!(stored.len(), 5);

    // 4. Semantic password + Gate challenge/verify with Core-bound audio_session_id
    ffi::update_semantic_password("voice-lock-passphrase-2026".to_owned())?;
    let verify_sid = ffi::native_begin_capture_session(
        "android_native_audio_record",
        "gate-verify",
        CAPTURE_SAMPLE_RATE_HZ,
        CAPTURE_QUANTIZATION_BITS,
    )?;

    let challenge = ffi::issue_gate_challenge(GateChallengeRequest {
        protocol_version: "1.0".to_owned(),
        agent_id: "agent-local-01".to_owned(),
        operation: "denoise".to_owned(),
        risk_level: 1,
        transport: AgentTransport::LocalIpc,
        nonce: "trusted-bridge-nonce-1234567890".to_owned(),
        issued_at_ms: 1_767_225_600_000,
        mic_handoff: false,
    })?;

    // Mismatched audio_session_id must be rejected!
    let mismatch = ffi::verify_gate(GateVerificationRequest {
        protocol_version: "1.0".to_owned(),
        challenge_id: challenge.challenge_id.clone(),
        semantic_password: "voice-lock-passphrase-2026".to_owned(),
        voiceprint_vector_b64: STANDARD.encode([1u8; 32]),
        audio_session_id: "forged-session-id".to_owned(),
    });
    assert!(mismatch.is_err());

    // Matching session_id with the enrolled embedding succeeds!
    let mut raw_emb = Vec::with_capacity(EMBEDDING_DIM * 4);
    for &v in &stored[4].embedding {
        raw_emb.extend_from_slice(&v.to_le_bytes());
    }
    let decision = ffi::verify_gate(GateVerificationRequest {
        protocol_version: "1.0".to_owned(),
        challenge_id: challenge.challenge_id,
        semantic_password: "voice-lock-passphrase-2026".to_owned(),
        voiceprint_vector_b64: STANDARD.encode(&raw_emb),
        audio_session_id: verify_sid,
    })?;
    assert!(decision.allowed);
    assert!(decision.token.is_some());

    ffi::native_abort_capture_session("done")?;
    assert!(ffi::verify_audit_chain()?);
    let _ = std::fs::remove_dir_all(&root);
    Ok(())
}
