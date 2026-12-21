use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AuditEvent {
    pub event_id: String,
    pub event_type: String,
    pub actor: String,
    pub outcome: String,
    pub timestamp_ms: i64,
    pub payload_sha256: String,
    pub previous_hash: String,
    pub event_hash: String,
}

pub trait AuditChain: Send + Sync {
    fn append(
        &mut self,
        event_type: &str,
        actor: &str,
        outcome: &str,
        payload: &[u8],
    ) -> Result<AuditEvent, crate::error::SoundTitleError>;

    fn verify(&self) -> Result<bool, crate::error::SoundTitleError>;

    fn export_jsonl(&self) -> Result<String, crate::error::SoundTitleError>;
}
