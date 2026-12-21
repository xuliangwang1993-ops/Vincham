use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
pub enum FrameDisposition {
    VoiceprintEligible,
    SemanticOnly,
    Discard,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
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
