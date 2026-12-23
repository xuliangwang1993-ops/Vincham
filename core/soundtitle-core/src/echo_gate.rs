use std::sync::Mutex;

use base64::{engine::general_purpose::STANDARD, Engine as _};
use serde::{Deserialize, Serialize};
use zeroize::Zeroizing;

use crate::error::{SoundTitleError, SoundTitleErrorCode};

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
pub enum FrameDisposition {
    VoiceprintEligible,
    SemanticOnly,
    Discard,
}

impl std::fmt::Debug for EchoGateFrame {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("EchoGateFrame([redacted])")
    }
}

#[derive(Clone, Serialize, Deserialize)]
pub struct EchoGateFrame {
    pub session_id: String,
    pub pcm16le_b64: String,
    pub timestamp_ms: i64,
    pub aec_residual_db: f32,
    pub echo_probability: f32,
    pub speech_probability: f32,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct EchoGateResult {
    pub disposition: FrameDisposition,
    pub semantic_interrupt: bool,
    pub echo_probability: f32,
    pub reason: String,
}

pub trait EchoGate: Send + Sync {
    fn classify_frame(
        &self,
        frame: EchoGateFrame,
    ) -> Result<EchoGateResult, crate::error::SoundTitleError>;
}

// Fixed frame contract: 48 kHz, mono, 10 ms PCM16LE.
const SAMPLE_RATE_HZ: usize = 48_000;
const FRAME_DURATION_MS: usize = 10;
const SAMPLES_PER_FRAME: usize = SAMPLE_RATE_HZ * FRAME_DURATION_MS / 1_000;
const PCM_FRAME_BYTES: usize = SAMPLES_PER_FRAME * 2;
const PCM_BASE64_LEN: usize = PCM_FRAME_BYTES / 3 * 4;

// Provisional thresholds; pending real-device calibration.
const SILENCE_RMS_DBFS: f32 = -55.0;
const SPEECH_PROBABILITY_MIN: f32 = 0.6;
const ECHO_PROBABILITY_DISCARD: f32 = 0.85;
const ECHO_PROBABILITY_INTERRUPT: f32 = 0.1;
const AEC_RESIDUAL_DBFS_INTERRUPT: f32 = -45.0;

const REASON_SILENCE: &str = "silence";
const REASON_LOW_SPEECH: &str = "low_speech_probability";
const REASON_ECHO_CONTAMINATION: &str = "echo_contamination";
const REASON_SEMANTIC_ONLY: &str = "semantic_only_echo_risk";
const REASON_VOICEPRINT_CANDIDATE: &str = "voiceprint_candidate_not_authorization";

struct EchoGateState {
    last_timestamp_ms: Option<i64>,
}

pub struct PcmEchoGate {
    session_id: String,
    state: Mutex<EchoGateState>,
}

impl PcmEchoGate {
    pub fn new(session_id: impl Into<String>) -> Result<Self, SoundTitleError> {
        let session_id = session_id.into();
        if session_id.trim().is_empty() {
            return Err(invalid_frame("echo gate session must not be empty"));
        }
        Ok(Self {
            session_id,
            state: Mutex::new(EchoGateState {
                last_timestamp_ms: None,
            }),
        })
    }
}

impl EchoGate for PcmEchoGate {
    fn classify_frame(&self, frame: EchoGateFrame) -> Result<EchoGateResult, SoundTitleError> {
        let EchoGateFrame {
            session_id,
            pcm16le_b64,
            timestamp_ms,
            aec_residual_db,
            echo_probability,
            speech_probability,
        } = frame;
        let encoded = Zeroizing::new(pcm16le_b64);
        if session_id != self.session_id {
            return Err(invalid_frame("echo gate session mismatch"));
        }
        if timestamp_ms < 0 {
            return Err(invalid_frame("echo gate timestamp must be non-negative"));
        }
        validate_metrics(aec_residual_db, echo_probability, speech_probability)?;

        let rms_db = {
            let pcm = decode_pcm(encoded.as_str())?;
            rms_dbfs(&pcm)
        };

        {
            let mut state = self
                .state
                .lock()
                .map_err(|_| invalid_frame("echo gate state unavailable"))?;
            if state
                .last_timestamp_ms
                .is_some_and(|last| timestamp_ms <= last)
            {
                return Err(invalid_frame("echo gate timestamp must strictly increase"));
            }
            state.last_timestamp_ms = Some(timestamp_ms);
        }

        if rms_db < SILENCE_RMS_DBFS {
            return Ok(discard(echo_probability, REASON_SILENCE));
        }
        if speech_probability < SPEECH_PROBABILITY_MIN {
            return Ok(discard(echo_probability, REASON_LOW_SPEECH));
        }
        if echo_probability >= ECHO_PROBABILITY_DISCARD {
            return Ok(discard(echo_probability, REASON_ECHO_CONTAMINATION));
        }
        if echo_probability >= ECHO_PROBABILITY_INTERRUPT
            || aec_residual_db >= AEC_RESIDUAL_DBFS_INTERRUPT
        {
            return Ok(EchoGateResult {
                disposition: FrameDisposition::SemanticOnly,
                semantic_interrupt: true,
                echo_probability,
                reason: REASON_SEMANTIC_ONLY.to_owned(),
            });
        }
        Ok(EchoGateResult {
            disposition: FrameDisposition::VoiceprintEligible,
            semantic_interrupt: false,
            echo_probability,
            reason: REASON_VOICEPRINT_CANDIDATE.to_owned(),
        })
    }
}

fn validate_metrics(
    aec_residual_db: f32,
    echo_probability: f32,
    speech_probability: f32,
) -> Result<(), SoundTitleError> {
    if !aec_residual_db.is_finite()
        || !echo_probability.is_finite()
        || !speech_probability.is_finite()
    {
        return Err(invalid_frame("echo gate metrics must be finite"));
    }
    if !(0.0..=1.0).contains(&echo_probability) || !(0.0..=1.0).contains(&speech_probability) {
        return Err(invalid_frame("echo gate probability out of range"));
    }
    Ok(())
}

fn decode_pcm(encoded: &str) -> Result<Zeroizing<Vec<u8>>, SoundTitleError> {
    if encoded.len() != PCM_BASE64_LEN {
        return Err(invalid_frame("invalid pcm16le frame encoding"));
    }
    let mut decoded = Zeroizing::new(vec![0u8; PCM_FRAME_BYTES]);
    let written = STANDARD
        .decode_slice(encoded.as_bytes(), decoded.as_mut_slice())
        .map_err(|_| invalid_frame("invalid pcm16le frame encoding"))?;
    if written != PCM_FRAME_BYTES {
        return Err(invalid_frame("invalid pcm16le frame length"));
    }
    Ok(decoded)
}

fn rms_dbfs(pcm: &[u8]) -> f32 {
    let mut sum_squares = 0.0_f64;
    let mut sample_count = 0_u32;
    let (pairs, _remainder) = pcm.as_chunks::<2>();
    for pair in pairs {
        let sample = f64::from(i16::from_le_bytes(*pair)) / 32_768.0;
        sum_squares += sample * sample;
        sample_count = sample_count.saturating_add(1);
    }
    if sample_count == 0 {
        return f32::NEG_INFINITY;
    }
    let mean_square = sum_squares / f64::from(sample_count);
    if mean_square <= 0.0 {
        return f32::NEG_INFINITY;
    }
    (20.0 * mean_square.sqrt().log10()) as f32
}

fn discard(echo_probability: f32, reason: &str) -> EchoGateResult {
    EchoGateResult {
        disposition: FrameDisposition::Discard,
        semantic_interrupt: false,
        echo_probability,
        reason: reason.to_owned(),
    }
}

fn invalid_frame(message: &str) -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::InvalidInput,
        message: message.to_owned(),
        retryable: false,
    }
}
