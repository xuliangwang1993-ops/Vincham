use std::collections::HashSet;
use std::time::{SystemTime, UNIX_EPOCH};

use rand::rngs::OsRng;
use rand::RngCore;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::error::{SoundTitleError, SoundTitleErrorCode};

const GENESIS_HASH: &str = "0000000000000000000000000000000000000000000000000000000000000000";
const HASH_DOMAIN: &[u8] = b"soundtitle.audit.event.v1";
const SHA256_HEX_LEN: usize = 64;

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

pub struct InMemoryAuditChain {
    events: Vec<AuditEvent>,
}

impl InMemoryAuditChain {
    pub fn new() -> Self {
        Self { events: Vec::new() }
    }

    pub fn from_events(events: Vec<AuditEvent>) -> Self {
        Self { events }
    }

    pub fn restore(events: Vec<AuditEvent>) -> Result<Self, SoundTitleError> {
        let chain = Self::from_events(events);
        if chain.verify()? {
            Ok(chain)
        } else {
            Err(audit_chain_invalid())
        }
    }

    pub fn events(&self) -> &[AuditEvent] {
        &self.events
    }
}

impl Default for InMemoryAuditChain {
    fn default() -> Self {
        Self::new()
    }
}

impl AuditChain for InMemoryAuditChain {
    fn append(
        &mut self,
        event_type: &str,
        actor: &str,
        outcome: &str,
        payload: &[u8],
    ) -> Result<AuditEvent, SoundTitleError> {
        if event_type.trim().is_empty() || actor.trim().is_empty() || outcome.trim().is_empty() {
            return Err(invalid_input());
        }

        let event_id = generate_event_id()?;
        let previous_hash = match self.events.last() {
            Some(last) => last.event_hash.clone(),
            None => GENESIS_HASH.to_owned(),
        };
        let mut event = AuditEvent {
            event_id,
            event_type: event_type.to_owned(),
            actor: actor.to_owned(),
            outcome: outcome.to_owned(),
            timestamp_ms: current_time_ms(),
            payload_sha256: sha256_hex(payload),
            previous_hash,
            event_hash: String::new(),
        };
        event.event_hash = compute_event_hash(&event);
        self.events.push(event.clone());
        Ok(event)
    }

    fn verify(&self) -> Result<bool, SoundTitleError> {
        Ok(verify_events(&self.events))
    }

    fn export_jsonl(&self) -> Result<String, SoundTitleError> {
        let mut output = String::new();
        for event in &self.events {
            let line = serde_json::to_string(event).map_err(|_| export_failure())?;
            output.push_str(&line);
            output.push('\n');
        }
        Ok(output)
    }
}

fn verify_events(events: &[AuditEvent]) -> bool {
    let mut expected_previous = GENESIS_HASH;
    let mut seen_event_ids = HashSet::with_capacity(events.len());

    for event in events {
        if event.previous_hash.as_str() != expected_previous {
            return false;
        }
        if event.event_id.trim().is_empty()
            || event.event_type.trim().is_empty()
            || event.actor.trim().is_empty()
            || event.outcome.trim().is_empty()
        {
            return false;
        }
        if !is_sha256_hex(&event.payload_sha256) || !is_sha256_hex(&event.event_hash) {
            return false;
        }
        if !seen_event_ids.insert(event.event_id.as_str()) {
            return false;
        }
        if compute_event_hash(event) != event.event_hash {
            return false;
        }
        expected_previous = event.event_hash.as_str();
    }

    true
}

fn canonical_event_bytes(event: &AuditEvent) -> Vec<u8> {
    let mut bytes = Vec::new();
    // Fixed field order: domain, event_id, event_type, actor, outcome,
    // timestamp_ms, payload_sha256, previous_hash.
    push_canonical_field(&mut bytes, HASH_DOMAIN);
    push_canonical_field(&mut bytes, event.event_id.as_bytes());
    push_canonical_field(&mut bytes, event.event_type.as_bytes());
    push_canonical_field(&mut bytes, event.actor.as_bytes());
    push_canonical_field(&mut bytes, event.outcome.as_bytes());
    bytes.extend_from_slice(&event.timestamp_ms.to_be_bytes());
    push_canonical_field(&mut bytes, event.payload_sha256.as_bytes());
    push_canonical_field(&mut bytes, event.previous_hash.as_bytes());
    bytes
}

fn push_canonical_field(bytes: &mut Vec<u8>, value: &[u8]) {
    bytes.extend_from_slice(&(value.len() as u64).to_be_bytes());
    bytes.extend_from_slice(value);
}

fn compute_event_hash(event: &AuditEvent) -> String {
    sha256_hex(&canonical_event_bytes(event))
}

fn sha256_hex(data: &[u8]) -> String {
    let digest = Sha256::digest(data);
    hex_encode(digest.as_slice())
}

fn generate_event_id() -> Result<String, SoundTitleError> {
    let mut random = [0u8; 16];
    let mut rng = OsRng;
    rng.try_fill_bytes(&mut random)
        .map_err(|_| audit_operation_failed())?;
    let mut event_id = String::with_capacity(4 + random.len() * 2);
    event_id.push_str("evt_");
    event_id.push_str(&hex_encode(&random));
    Ok(event_id)
}

fn hex_encode(bytes: &[u8]) -> String {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let mut output = String::with_capacity(bytes.len() * 2);
    for &byte in bytes {
        output.push(HEX[(byte >> 4) as usize] as char);
        output.push(HEX[(byte & 0x0f) as usize] as char);
    }
    output
}

fn is_sha256_hex(value: &str) -> bool {
    value.len() == SHA256_HEX_LEN
        && value
            .bytes()
            .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte))
}

fn current_time_ms() -> i64 {
    match SystemTime::now().duration_since(UNIX_EPOCH) {
        Ok(duration) => {
            let millis = duration.as_millis();
            if millis > i64::MAX as u128 {
                i64::MAX
            } else {
                millis as i64
            }
        }
        Err(_) => 0,
    }
}

fn invalid_input() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::InvalidInput,
        message: "invalid audit event input".to_owned(),
        retryable: false,
    }
}

fn audit_chain_invalid() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::AuditChainInvalid,
        message: "audit chain verification failed".to_owned(),
        retryable: false,
    }
}

fn audit_operation_failed() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::Internal,
        message: "audit operation failed".to_owned(),
        retryable: false,
    }
}

fn export_failure() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::Internal,
        message: "audit export failed".to_owned(),
        retryable: false,
    }
}
