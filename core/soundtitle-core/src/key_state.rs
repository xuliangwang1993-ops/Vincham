use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
pub enum KeyColor {
    Red,
    Green,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
pub enum KeyState {
    Unregistered,
    RedDayOne,
    GreenActive,
    Suspended,
    Revoked,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct KeyStatus {
    pub color: KeyColor,
    pub state: KeyState,
    pub enrollment_round: u8,
    pub required_rounds: u8,
    pub can_gate_agent: bool,
    pub can_passive_enroll: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct EnrollmentRound {
    pub round: u8,
    pub phrase_id: String,
    pub semantic_verified: bool,
    pub voice_verified: bool,
    pub echo_clean: bool,
    pub completed_at_ms: i64,
}
