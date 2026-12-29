use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, MutexGuard};
use std::time::Duration;

use rusqlite::{params, Connection, OpenFlags, OptionalExtension, TransactionBehavior};
use std::fs;
#[cfg(unix)]
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt, PermissionsExt};
use std::time::{SystemTime, UNIX_EPOCH};

use rand::rngs::OsRng;
use rand::RngCore;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::error::{SoundTitleError, SoundTitleErrorCode};

const GENESIS_HASH: &str = "0000000000000000000000000000000000000000000000000000000000000000";
const HASH_DOMAIN: &[u8] = b"soundtitle.audit.event.v1";
const SHA256_HEX_LEN: usize = 64;
const MAX_AUDIT_TAIL_LIMIT: usize = 256;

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

        let mut event = make_event(&self.events, event_type, actor, outcome, payload)?;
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

const AUDIT_DB_FILE: &str = "soundtitle_audit.sqlite3";
const AUDIT_SCHEMA: &str = "CREATE TABLE IF NOT EXISTS audit_events ( event_id TEXT PRIMARY KEY NOT NULL, sequence INTEGER NOT NULL UNIQUE, event_json TEXT NOT NULL, event_hash TEXT NOT NULL);";

/// SQLite-backed event chain. Hash-chain consistency is verified at open and append.
/// The database does not provide an external secure rollback anchor.
pub struct SqliteAuditChain {
    db_path: PathBuf,
    connection: Mutex<Connection>,
}

impl SqliteAuditChain {
    pub fn open(root: impl AsRef<Path>) -> Result<Self, SoundTitleError> {
        let root = root.as_ref();
        if !root.is_absolute() || root.as_os_str().is_empty() {
            return Err(invalid_input());
        }
        if root
            .components()
            .any(|c| matches!(c, std::path::Component::ParentDir))
        {
            return Err(invalid_input());
        }
        match fs::symlink_metadata(root) {
            Ok(meta) if meta.file_type().is_symlink() || !meta.is_dir() => {
                return Err(invalid_input())
            }
            Ok(_) => {}
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
                let mut builder = fs::DirBuilder::new();
                builder.recursive(true);
                #[cfg(unix)]
                builder.mode(0o700);
                builder.create(root).map_err(|_| audit_storage_failure())?;
            }
            Err(_) => return Err(audit_storage_failure()),
        }
        let root_meta = fs::symlink_metadata(root).map_err(|_| audit_storage_failure())?;
        if root_meta.file_type().is_symlink() || !root_meta.is_dir() {
            return Err(invalid_input());
        }
        #[cfg(unix)]
        fs::set_permissions(root, fs::Permissions::from_mode(0o700))
            .map_err(|_| audit_storage_failure())?;
        let db_path = root.join(AUDIT_DB_FILE);
        match fs::symlink_metadata(&db_path) {
            Ok(meta) if meta.file_type().is_symlink() || !meta.is_file() => {
                return Err(invalid_input())
            }
            Ok(_) => {}
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
                let mut options = fs::OpenOptions::new();
                options.write(true).create_new(true);
                #[cfg(unix)]
                options.mode(0o600);
                options
                    .open(&db_path)
                    .map_err(|_| audit_storage_failure())?;
            }
            Err(_) => return Err(audit_storage_failure()),
        }
        let connection = Connection::open_with_flags(
            &db_path,
            OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_CREATE,
        )
        .map_err(|_| audit_storage_failure())?;
        connection
            .busy_timeout(Duration::from_secs(5))
            .map_err(|_| audit_storage_failure())?;
        connection
            .execute_batch(
                "PRAGMA journal_mode=DELETE; PRAGMA synchronous=FULL; PRAGMA foreign_keys=ON;",
            )
            .map_err(|_| audit_storage_failure())?;
        connection
            .execute_batch(AUDIT_SCHEMA)
            .map_err(|_| audit_storage_failure())?;
        #[cfg(unix)]
        fs::set_permissions(&db_path, fs::Permissions::from_mode(0o600))
            .map_err(|_| audit_storage_failure())?;
        let chain = Self {
            db_path,
            connection: Mutex::new(connection),
        };
        if !chain.verify()? {
            return Err(audit_chain_invalid());
        }
        Ok(chain)
    }

    pub fn database_path(&self) -> &Path {
        &self.db_path
    }

    pub fn events(&self) -> Result<Vec<AuditEvent>, SoundTitleError> {
        let connection = self.lock()?;
        let mut statement = connection
            .prepare("SELECT event_json FROM audit_events ORDER BY sequence")
            .map_err(|_| audit_storage_failure())?;
        let rows = statement
            .query_map([], |row| row.get::<_, String>(0))
            .map_err(|_| audit_storage_failure())?;
        let mut events = Vec::new();
        for row in rows {
            let json = row.map_err(|_| audit_storage_failure())?;
            events.push(serde_json::from_str(&json).map_err(|_| audit_chain_invalid())?);
        }
        Ok(events)
    }

    /// Returns up to `limit` most recent events in chronological order.
    /// When `cursor` is an existing `event_id`, only strictly older events are returned.
    /// Read-only: verifies chain integrity before reading and never appends events.
    pub fn tail(
        &self,
        limit: usize,
        cursor: Option<&str>,
    ) -> Result<Vec<AuditEvent>, SoundTitleError> {
        if limit == 0 || limit > MAX_AUDIT_TAIL_LIMIT {
            return Err(invalid_input());
        }
        if !self.verify()? {
            return Err(audit_chain_invalid());
        }
        let connection = self.lock()?;
        let upper_bound = match cursor {
            None => None,
            Some(value) => {
                if !is_event_id(value) {
                    return Err(invalid_input());
                }
                let sequence: i64 = connection
                    .query_row(
                        "SELECT sequence FROM audit_events WHERE event_id=?1",
                        params![value],
                        |row| row.get(0),
                    )
                    .optional()
                    .map_err(|_| audit_storage_failure())?
                    .ok_or_else(invalid_input)?;
                Some(sequence)
            }
        };
        let sql_limit = i64::try_from(limit).map_err(|_| invalid_input())?;
        let mut events = match upper_bound {
            Some(sequence) => {
                let mut statement = connection
                    .prepare(
                        "SELECT event_json FROM audit_events WHERE sequence < ?1 ORDER BY sequence DESC LIMIT ?2",
                    )
                    .map_err(|_| audit_storage_failure())?;
                let rows = statement
                    .query_map(params![sequence, sql_limit], |row| row.get::<_, String>(0))
                    .map_err(|_| audit_storage_failure())?;
                let mut collected = Vec::new();
                for row in rows {
                    let json = row.map_err(|_| audit_storage_failure())?;
                    collected.push(serde_json::from_str(&json).map_err(|_| audit_chain_invalid())?);
                }
                collected
            }
            None => {
                let mut statement = connection
                    .prepare("SELECT event_json FROM audit_events ORDER BY sequence DESC LIMIT ?1")
                    .map_err(|_| audit_storage_failure())?;
                let rows = statement
                    .query_map(params![sql_limit], |row| row.get::<_, String>(0))
                    .map_err(|_| audit_storage_failure())?;
                let mut collected = Vec::new();
                for row in rows {
                    let json = row.map_err(|_| audit_storage_failure())?;
                    collected.push(serde_json::from_str(&json).map_err(|_| audit_chain_invalid())?);
                }
                collected
            }
        };
        events.reverse();
        Ok(events)
    }

    fn lock(&self) -> Result<MutexGuard<'_, Connection>, SoundTitleError> {
        self.connection.lock().map_err(|_| audit_storage_failure())
    }
}

impl AuditChain for SqliteAuditChain {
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
        let mut connection = self.lock()?;
        let tx = connection
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(|_| audit_storage_failure())?;
        let events = {
            let mut statement = tx
                .prepare("SELECT event_json FROM audit_events ORDER BY sequence")
                .map_err(|_| audit_storage_failure())?;
            let rows = statement
                .query_map([], |row| row.get::<_, String>(0))
                .map_err(|_| audit_storage_failure())?;
            let mut all = Vec::new();
            for row in rows {
                let json = row.map_err(|_| audit_storage_failure())?;
                all.push(
                    serde_json::from_str::<AuditEvent>(&json).map_err(|_| audit_chain_invalid())?,
                );
            }
            all
        };
        if !verify_events(&events) {
            return Err(audit_chain_invalid());
        }
        let mut event = make_event(&events, event_type, actor, outcome, payload)?;
        event.event_hash = compute_event_hash(&event);
        let json = serde_json::to_string(&event).map_err(|_| audit_storage_failure())?;
        let sequence = i64::try_from(events.len()).map_err(|_| audit_storage_failure())?;
        tx.execute("INSERT INTO audit_events(event_id, sequence, event_json, event_hash) VALUES (?1, ?2, ?3, ?4)",
            params![event.event_id, sequence, json, event.event_hash])
            .map_err(|_| audit_storage_failure())?;
        tx.commit().map_err(|_| audit_storage_failure())?;
        Ok(event)
    }

    fn verify(&self) -> Result<bool, SoundTitleError> {
        let events = self.events()?;
        let connection = self.lock()?;
        let row_count: i64 = connection
            .query_row("SELECT COUNT(*) FROM audit_events", [], |row| row.get(0))
            .map_err(|_| audit_storage_failure())?;
        let count = i64::try_from(events.len()).map_err(|_| audit_storage_failure())?;
        if row_count != count {
            return Ok(false);
        }
        for (index, event) in events.iter().enumerate() {
            let sequence: i64 = connection
                .query_row(
                    "SELECT sequence FROM audit_events WHERE event_id=?1",
                    params![event.event_id],
                    |row| row.get(0),
                )
                .optional()
                .map_err(|_| audit_storage_failure())?
                .ok_or_else(audit_chain_invalid)?;
            if sequence != i64::try_from(index).map_err(|_| audit_storage_failure())? {
                return Ok(false);
            }
            let stored_hash: String = connection
                .query_row(
                    "SELECT event_hash FROM audit_events WHERE event_id=?1",
                    params![event.event_id],
                    |row| row.get(0),
                )
                .map_err(|_| audit_storage_failure())?;
            if stored_hash != event.event_hash {
                return Ok(false);
            }
        }
        Ok(verify_events(&events))
    }

    fn export_jsonl(&self) -> Result<String, SoundTitleError> {
        let mut output = String::new();
        for event in self.events()? {
            let line = serde_json::to_string(&event).map_err(|_| audit_storage_failure())?;
            output.push_str(&line);
            output.push('\n');
        }
        Ok(output)
    }
}

fn make_event(
    events: &[AuditEvent],
    event_type: &str,
    actor: &str,
    outcome: &str,
    payload: &[u8],
) -> Result<AuditEvent, SoundTitleError> {
    let event_id = generate_event_id()?;
    let previous_hash = events
        .last()
        .map(|event| event.event_hash.clone())
        .unwrap_or_else(|| GENESIS_HASH.to_owned());
    Ok(AuditEvent {
        event_id,
        event_type: event_type.to_owned(),
        actor: actor.to_owned(),
        outcome: outcome.to_owned(),
        timestamp_ms: current_time_ms(),
        payload_sha256: sha256_hex(payload),
        previous_hash,
        event_hash: String::new(),
    })
}

fn audit_storage_failure() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::StorageFailure,
        message: "audit storage operation failed".to_owned(),
        retryable: true,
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

fn is_event_id(value: &str) -> bool {
    value.len() == 36
        && value.is_ascii()
        && value.starts_with("evt_")
        && value[4..]
            .bytes()
            .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte))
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
