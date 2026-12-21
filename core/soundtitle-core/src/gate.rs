use crate::key_state::KeyColor;
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub enum AgentTransport {
    Mcp,
    LocalIpc,
    RestWebhook,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct GateChallengeRequest {
    pub protocol_version: String, // "1.0"
    pub agent_id: String,
    pub operation: String,
    pub risk_level: u8,
    pub transport: AgentTransport,
    pub nonce: String,
    pub issued_at_ms: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct GateChallenge {
    pub protocol_version: String, // "1.0"
    pub challenge_id: String,
    pub agent_id: String,
    pub operation: String,
    pub nonce: String,
    pub expires_at_ms: i64,
    pub required_key: KeyColor,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct GateVerificationRequest {
    pub protocol_version: String, // "1.0"
    pub challenge_id: String,
    pub semantic_password: String,
    pub voiceprint_vector_b64: String,
    pub audio_session_id: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct GateToken {
    pub protocol_version: String, // "1.0"
    pub token: String,
    pub challenge_id: String,
    pub agent_id: String,
    pub operation: String,
    pub issued_at_ms: i64,
    pub expires_at_ms: i64,
    pub nonce: String,
    pub mac_algorithm: String, // "HMAC-SHA256"
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct GateDecision {
    pub allowed: bool,
    pub reason_code: String,
    pub token: Option<GateToken>,
    pub audit_event_id: String,
}

pub trait AgentGate: Send + Sync {
    fn issue_challenge(
        &mut self,
        request: GateChallengeRequest,
    ) -> Result<GateChallenge, crate::error::SoundTitleError>;

    fn verify_and_issue(
        &mut self,
        request: GateVerificationRequest,
    ) -> Result<GateDecision, crate::error::SoundTitleError>;

    fn revoke_token(&mut self, token: &str) -> Result<(), crate::error::SoundTitleError>;
}
