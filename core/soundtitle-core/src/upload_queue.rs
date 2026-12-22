use std::collections::HashMap;
use std::fs::{self, DirBuilder, File};
use std::io::{ErrorKind, Read, Seek, SeekFrom};
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt, PermissionsExt};
use std::path::{Component, Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use rusqlite::{params, Connection, OpenFlags, OptionalExtension, TransactionBehavior};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use zeroize::Zeroizing;

use crate::error::{SoundTitleError, SoundTitleErrorCode};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub enum StorageBackend {
    S3,
    R2,
    SupabaseStorage,
    SharedDirectory,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct UploadMetadata {
    pub recording_id: String,
    pub created_at_ms: i64,
    pub duration_ms: u64,
    pub sample_rate: u32,
    pub channels: u8,
    pub sha256: String,
    pub content_type: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct UploadJob {
    pub job_id: String,
    pub backend: StorageBackend,
    pub object_key: String,
    pub local_path: String,
    pub metadata: UploadMetadata,
    pub offset_bytes: u64,
    pub total_bytes: u64,
    pub attempt: u32,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub enum UploadStatus {
    Queued,
    Uploading,
    Paused,
    Completed,
    Failed,
}

pub trait UploadQueue: Send + Sync {
    fn enqueue(&mut self, job: UploadJob) -> Result<String, crate::error::SoundTitleError>;

    fn resume(&mut self, job_id: &str) -> Result<UploadStatus, crate::error::SoundTitleError>;

    fn status(&self, job_id: &str) -> Result<UploadStatus, crate::error::SoundTitleError>;

    fn purge_completed(&mut self) -> Result<u64, crate::error::SoundTitleError>;
}

const DB_FILE_NAME: &str = "upload_queue.sqlite3";
const MAX_CHUNK_BYTES: usize = 8 * 1024 * 1024;
const LAST_ERROR_UPLOAD_FAILED: &str = "upload_failed";

const SCHEMA_SQL: &str = "
CREATE TABLE IF NOT EXISTS upload_jobs (
    job_id TEXT PRIMARY KEY NOT NULL,
    backend TEXT NOT NULL CHECK (backend IN ('S3', 'R2', 'SupabaseStorage', 'SharedDirectory')),
    object_key TEXT NOT NULL,
    local_path TEXT NOT NULL,
    metadata_json TEXT NOT NULL,
    offset_bytes INTEGER NOT NULL CHECK (offset_bytes >= 0),
    total_bytes INTEGER NOT NULL CHECK (total_bytes >= 0),
    attempt INTEGER NOT NULL CHECK (attempt >= 0),
    status TEXT NOT NULL CHECK (status IN ('queued', 'uploading', 'paused', 'completed', 'failed')),
    verified INTEGER NOT NULL DEFAULT 0 CHECK (verified IN (0, 1)),
    next_retry_ms INTEGER,
    last_error_code TEXT,
    created_at_ms INTEGER NOT NULL,
    updated_at_ms INTEGER NOT NULL,
    CHECK (offset_bytes <= total_bytes),
    CHECK (status <> 'completed' OR verified = 1)
);
CREATE INDEX IF NOT EXISTS idx_upload_jobs_status ON upload_jobs(status);
";

/// Persisted upload job state without credential material.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct UploadJobRecord {
    pub job: UploadJob,
    pub status: UploadStatus,
    pub verified: bool,
    pub next_retry_ms: Option<i64>,
    pub last_error_code: Option<String>,
}

/// Explicit non-secret adapter configuration injected by the platform layer.
///
/// Credentials are intentionally absent: the queue never accepts or persists access keys.
#[derive(Debug, Clone)]
pub struct StorageAdapterConfig {
    pub backend: StorageBackend,
    pub bucket: String,
    pub endpoint: Option<String>,
    pub region: Option<String>,
}

impl StorageAdapterConfig {
    pub fn new(backend: StorageBackend, bucket: impl Into<String>) -> Self {
        Self {
            backend,
            bucket: bucket.into(),
            endpoint: None,
            region: None,
        }
    }
}

/// Remote object verification data returned by an injected storage adapter.
#[derive(Debug, Clone)]
pub struct RemoteObjectInfo {
    pub object_key: String,
    pub sha256: String,
    pub size_bytes: u64,
    pub recording_id: String,
    pub created_at_ms: i64,
    pub duration_ms: u64,
    pub sample_rate: u32,
    pub channels: u8,
    pub content_type: String,
}

/// Storage adapter boundary. Keys live only inside the platform adapter, never in the queue DB.
pub trait StorageAdapter: Send + Sync {
    fn backend(&self) -> StorageBackend;

    /// Uploads `data` starting at `offset_bytes` and returns the committed byte offset.
    fn upload_chunk(
        &self,
        job: &UploadJob,
        offset_bytes: u64,
        data: &[u8],
    ) -> Result<u64, SoundTitleError>;

    /// Reads back stored object verification data for the completed object.
    fn verify_object(&self, job: &UploadJob) -> Result<RemoteObjectInfo, SoundTitleError>;
}

/// Registry of explicitly configured storage adapters, selected by backend.
#[derive(Default)]
pub struct StorageAdapterRegistry {
    adapters: HashMap<&'static str, Arc<dyn StorageAdapter>>,
}

impl StorageAdapterRegistry {
    pub fn new() -> Self {
        Self {
            adapters: HashMap::new(),
        }
    }

    pub fn register(
        &mut self,
        config: StorageAdapterConfig,
        adapter: Arc<dyn StorageAdapter>,
    ) -> Result<(), SoundTitleError> {
        let tag = backend_tag(&config.backend);
        if config.bucket.trim().is_empty() {
            return Err(invalid_input("storage adapter config requires a bucket"));
        }
        if config
            .endpoint
            .as_deref()
            .is_some_and(|value| value.trim().is_empty())
        {
            return Err(invalid_input("storage adapter endpoint must not be empty"));
        }
        if config
            .region
            .as_deref()
            .is_some_and(|value| value.trim().is_empty())
        {
            return Err(invalid_input("storage adapter region must not be empty"));
        }
        if backend_tag(&adapter.backend()) != tag {
            return Err(invalid_input("storage adapter config backend mismatch"));
        }
        if self.adapters.contains_key(tag) {
            return Err(invalid_input(
                "storage adapter already registered for backend",
            ));
        }
        self.adapters.insert(tag, adapter);
        Ok(())
    }

    pub fn adapter_for(&self, backend: &StorageBackend) -> Option<Arc<dyn StorageAdapter>> {
        self.adapters.get(backend_tag(backend)).cloned()
    }
}

/// Retry policy with exponential backoff capped at `max_delay_ms`.
#[derive(Debug, Clone, Copy)]
pub struct RetryPolicy {
    pub max_attempts: u32,
    pub base_delay_ms: u64,
    pub max_delay_ms: u64,
}

impl Default for RetryPolicy {
    fn default() -> Self {
        Self {
            max_attempts: 5,
            base_delay_ms: 1_000,
            max_delay_ms: 300_000,
        }
    }
}

impl RetryPolicy {
    fn validate(&self) -> Result<(), SoundTitleError> {
        if self.max_attempts == 0
            || self.base_delay_ms == 0
            || self.max_delay_ms < self.base_delay_ms
            || self.max_delay_ms > i64::MAX as u64
        {
            return Err(invalid_input("invalid upload retry policy"));
        }
        Ok(())
    }

    fn delay_for_attempt(&self, attempt: u32) -> u64 {
        let exponent = attempt.saturating_sub(1).min(62);
        let multiplier = 1_u64 << exponent;
        self.base_delay_ms
            .saturating_mul(multiplier)
            .min(self.max_delay_ms)
    }
}

/// Injectable clock for deterministic retry scheduling.
pub trait QueueClock: Send + Sync {
    fn now_ms(&self) -> i64;
}

#[derive(Debug, Default)]
pub struct SystemClock;

impl QueueClock for SystemClock {
    fn now_ms(&self) -> i64 {
        match SystemTime::now().duration_since(UNIX_EPOCH) {
            Ok(duration) => match i64::try_from(duration.as_millis()) {
                Ok(millis) => millis,
                Err(_) => i64::MAX,
            },
            Err(_) => 0,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RetryState {
    pub status: UploadStatus,
    pub attempt: u32,
    pub next_retry_ms: Option<i64>,
}

/// Durable SQLite-backed upload queue.
pub struct SqliteUploadQueue {
    db_path: PathBuf,
    connection: Mutex<Connection>,
    adapters: StorageAdapterRegistry,
    policy: RetryPolicy,
    clock: Arc<dyn QueueClock>,
}

impl SqliteUploadQueue {
    pub fn open(
        root: impl AsRef<Path>,
        adapters: StorageAdapterRegistry,
        policy: RetryPolicy,
    ) -> Result<Self, SoundTitleError> {
        Self::open_with_clock(root, adapters, policy, Arc::new(SystemClock))
    }

    pub fn open_with_clock<C: QueueClock + 'static>(
        root: impl AsRef<Path>,
        adapters: StorageAdapterRegistry,
        policy: RetryPolicy,
        clock: Arc<C>,
    ) -> Result<Self, SoundTitleError> {
        let clock: Arc<dyn QueueClock> = clock;
        policy.validate()?;
        let root = root.as_ref();
        validate_root_path(root)?;
        prepare_root_directory(root)?;
        let db_path = root.join(DB_FILE_NAME);
        prepare_database_file(&db_path)?;

        let mut connection = Connection::open_with_flags(
            &db_path,
            OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_CREATE,
        )
        .map_err(map_db_error)?;
        connection
            .busy_timeout(Duration::from_secs(5))
            .map_err(map_db_error)?;
        connection
            .execute_batch(
                "PRAGMA journal_mode = DELETE; PRAGMA synchronous = FULL; PRAGMA foreign_keys = ON;",
            )
            .map_err(map_db_error)?;

        {
            let tx = connection
                .transaction_with_behavior(TransactionBehavior::Immediate)
                .map_err(map_db_error)?;
            tx.execute_batch(SCHEMA_SQL).map_err(map_db_error)?;
            tx.commit().map_err(map_db_error)?;
        }

        verify_private_file(&db_path)?;
        fs::set_permissions(&db_path, fs::Permissions::from_mode(0o600))
            .map_err(|_| storage_failure("upload queue permissions failed"))?;

        Ok(Self {
            db_path,
            connection: Mutex::new(connection),
            adapters,
            policy,
            clock,
        })
    }

    pub fn database_path(&self) -> &Path {
        &self.db_path
    }

    pub fn enqueue_job(&mut self, job: UploadJob) -> Result<String, SoundTitleError> {
        validate_job(&job, self.policy.max_attempts)?;
        let now = self.clock.now_ms();
        let backend = backend_tag(&job.backend);
        let metadata_json = serde_json::to_string(&job.metadata)
            .map_err(|_| invalid_input("invalid upload metadata"))?;
        let total_bytes = i64::try_from(job.total_bytes)
            .map_err(|_| invalid_input("upload size exceeds storage bounds"))?;
        let offset_bytes = i64::try_from(job.offset_bytes)
            .map_err(|_| invalid_input("upload offset exceeds storage bounds"))?;
        let attempt = i64::from(job.attempt);

        let mut connection = self.lock_connection()?;
        let tx = connection
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(map_db_error)?;

        if let Some(existing) = load_record(&tx, &job.job_id)? {
            if same_job_identity(&existing.job, &job) {
                tx.commit().map_err(map_db_error)?;
                return Ok(existing.job.job_id);
            }
            return Err(queue_failure("upload job id conflict"));
        }

        tx.execute(
            "INSERT INTO upload_jobs (
                job_id, backend, object_key, local_path, metadata_json,
                offset_bytes, total_bytes, attempt, status, verified,
                next_retry_ms, last_error_code, created_at_ms, updated_at_ms
            ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, 'queued', 0, NULL, NULL, ?9, ?9)",
            params![
                job.job_id,
                backend,
                job.object_key,
                job.local_path,
                metadata_json,
                offset_bytes,
                total_bytes,
                attempt,
                now,
            ],
        )
        .map_err(map_db_error)?;
        tx.commit().map_err(map_db_error)?;
        Ok(job.job_id)
    }

    pub fn get_job(&self, job_id: &str) -> Result<Option<UploadJobRecord>, SoundTitleError> {
        let connection = self.lock_connection()?;
        load_record(&connection, job_id)
    }

    pub fn status_of(&self, job_id: &str) -> Result<UploadStatus, SoundTitleError> {
        match self.get_job(job_id)? {
            Some(record) => Ok(record.status),
            None => Err(queue_failure("upload job not found")),
        }
    }

    pub fn resume_job(&mut self, job_id: &str) -> Result<UploadStatus, SoundTitleError> {
        let now = self.clock.now_ms();
        let mut connection = self.lock_connection()?;
        let tx = connection
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(map_db_error)?;
        let record = load_required(&tx, job_id)?;

        if self.adapters.adapter_for(&record.job.backend).is_none() {
            return Err(storage_failure("storage adapter unavailable for backend"));
        }

        ensure_transition(&record.status, &UploadStatus::Uploading)?;
        match record.status {
            UploadStatus::Queued | UploadStatus::Paused => {}
            UploadStatus::Failed => {
                if record.job.attempt >= self.policy.max_attempts {
                    return Err(queue_failure("upload retry limit reached"));
                }
                if let Some(next_retry_ms) = record.next_retry_ms {
                    if next_retry_ms > now {
                        return Err(queue_failure_retryable(
                            "upload retry backoff not elapsed",
                            true,
                        ));
                    }
                }
            }
            UploadStatus::Uploading | UploadStatus::Completed => {
                return Err(invalid_input("invalid upload state transition"));
            }
        }

        let previous_status = status_tag(&record.status);
        let changed = tx
            .execute(
                "UPDATE upload_jobs
                 SET status = 'uploading', next_retry_ms = NULL, updated_at_ms = ?1
                 WHERE job_id = ?2 AND status = ?3",
                params![now, job_id, previous_status],
            )
            .map_err(map_db_error)?;
        if changed != 1 {
            return Err(queue_failure("upload job state changed"));
        }
        tx.commit().map_err(map_db_error)?;
        Ok(UploadStatus::Uploading)
    }

    pub fn pause(&mut self, job_id: &str) -> Result<UploadStatus, SoundTitleError> {
        let now = self.clock.now_ms();
        let mut connection = self.lock_connection()?;
        let tx = connection
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(map_db_error)?;
        let record = load_required(&tx, job_id)?;
        ensure_transition(&record.status, &UploadStatus::Paused)?;
        let changed = tx
            .execute(
                "UPDATE upload_jobs
                 SET status = 'paused', updated_at_ms = ?1
                 WHERE job_id = ?2 AND status = 'uploading'",
                params![now, job_id],
            )
            .map_err(map_db_error)?;
        if changed != 1 {
            return Err(queue_failure("upload job state changed"));
        }
        tx.commit().map_err(map_db_error)?;
        Ok(UploadStatus::Paused)
    }

    pub fn record_progress(
        &mut self,
        job_id: &str,
        offset_bytes: u64,
    ) -> Result<(), SoundTitleError> {
        let now = self.clock.now_ms();
        let mut connection = self.lock_connection()?;
        let tx = connection
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(map_db_error)?;
        let record = load_required(&tx, job_id)?;
        if !matches!(record.status, UploadStatus::Uploading) {
            return Err(invalid_input("invalid upload state transition"));
        }
        if !(record.job.offset_bytes..=record.job.total_bytes).contains(&offset_bytes) {
            return Err(invalid_input("upload offset out of range"));
        }
        let offset =
            i64::try_from(offset_bytes).map_err(|_| invalid_input("upload offset out of range"))?;
        let changed = tx
            .execute(
                "UPDATE upload_jobs
                 SET offset_bytes = ?1, updated_at_ms = ?2
                 WHERE job_id = ?3 AND status = 'uploading' AND offset_bytes <= ?1",
                params![offset, now, job_id],
            )
            .map_err(map_db_error)?;
        if changed != 1 {
            return Err(queue_failure("upload job state changed"));
        }
        tx.commit().map_err(map_db_error)?;
        Ok(())
    }

    pub fn upload_next_chunk(
        &mut self,
        job_id: &str,
        max_chunk_bytes: usize,
    ) -> Result<u64, SoundTitleError> {
        if max_chunk_bytes == 0 {
            return Err(invalid_input("upload chunk size must be positive"));
        }

        let (job, adapter, start_offset) = {
            let connection = self.lock_connection()?;
            let record = load_required(&connection, job_id)?;
            if !matches!(record.status, UploadStatus::Uploading) {
                return Err(invalid_input("invalid upload state transition"));
            }
            let adapter = self
                .adapters
                .adapter_for(&record.job.backend)
                .ok_or_else(|| storage_failure("storage adapter unavailable for backend"))?;
            let start_offset = record.job.offset_bytes;
            if start_offset >= record.job.total_bytes {
                return Ok(start_offset);
            }
            (record.job, adapter, start_offset)
        };

        let remaining = job.total_bytes.saturating_sub(start_offset);
        let requested = match u64::try_from(max_chunk_bytes) {
            Ok(value) => value,
            Err(_) => u64::MAX,
        };
        let chunk_len = remaining.min(requested).min(MAX_CHUNK_BYTES as u64);
        let chunk_len = usize::try_from(chunk_len)
            .map_err(|_| invalid_input("upload chunk size out of range"))?;
        let mut buffer = Zeroizing::new(vec![0_u8; chunk_len]);

        let read_result =
            read_source_chunk(&job.local_path, job.total_bytes, start_offset, &mut buffer);
        if read_result.is_err() {
            return Err(self.record_transfer_failure(job_id));
        }

        let committed = match adapter.upload_chunk(&job, start_offset, buffer.as_slice()) {
            Ok(offset) => offset,
            Err(_) => return Err(self.record_transfer_failure(job_id)),
        };
        if committed < start_offset || committed > job.total_bytes {
            return Err(self.record_transfer_failure(job_id));
        }

        let now = self.clock.now_ms();
        let start =
            i64::try_from(start_offset).map_err(|_| invalid_input("upload offset out of range"))?;
        let committed_i64 =
            i64::try_from(committed).map_err(|_| invalid_input("upload offset out of range"))?;
        let mut connection = self.lock_connection()?;
        let tx = connection
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(map_db_error)?;
        let record = load_required(&tx, job_id)?;
        if !matches!(record.status, UploadStatus::Uploading)
            || record.job.offset_bytes != start_offset
        {
            return Err(queue_failure("upload job state changed"));
        }
        let changed = tx
            .execute(
                "UPDATE upload_jobs
                 SET offset_bytes = ?1, updated_at_ms = ?2
                 WHERE job_id = ?3 AND status = 'uploading' AND offset_bytes = ?4",
                params![committed_i64, now, job_id, start],
            )
            .map_err(map_db_error)?;
        if changed != 1 {
            return Err(queue_failure("upload job state changed"));
        }
        tx.commit().map_err(map_db_error)?;
        Ok(committed)
    }

    pub fn record_failure(&mut self, job_id: &str) -> Result<RetryState, SoundTitleError> {
        let now = self.clock.now_ms();
        let mut connection = self.lock_connection()?;
        let tx = connection
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(map_db_error)?;
        let record = load_required(&tx, job_id)?;
        ensure_transition(&record.status, &UploadStatus::Failed)?;

        let next_attempt = record.job.attempt.saturating_add(1);
        let (next_retry_ms, status) = if next_attempt >= self.policy.max_attempts {
            (None, UploadStatus::Failed)
        } else {
            let delay = self.policy.delay_for_attempt(next_attempt);
            let delay_i64 = match i64::try_from(delay) {
                Ok(value) => value,
                Err(_) => i64::MAX,
            };
            (Some(now.saturating_add(delay_i64)), UploadStatus::Failed)
        };

        let attempt_i64 = i64::from(next_attempt);
        let changed = tx
            .execute(
                "UPDATE upload_jobs
                 SET status = 'failed', attempt = ?1, next_retry_ms = ?2,
                     last_error_code = ?3, updated_at_ms = ?4
                 WHERE job_id = ?5 AND status = 'uploading'",
                params![
                    attempt_i64,
                    next_retry_ms,
                    LAST_ERROR_UPLOAD_FAILED,
                    now,
                    job_id
                ],
            )
            .map_err(map_db_error)?;
        if changed != 1 {
            return Err(queue_failure("upload job state changed"));
        }
        tx.commit().map_err(map_db_error)?;
        Ok(RetryState {
            status,
            attempt: next_attempt,
            next_retry_ms,
        })
    }

    pub fn finalize_upload(&mut self, job_id: &str) -> Result<UploadStatus, SoundTitleError> {
        let (job, adapter) = {
            let connection = self.lock_connection()?;
            let record = load_required(&connection, job_id)?;
            ensure_transition(&record.status, &UploadStatus::Completed)?;
            let adapter = self
                .adapters
                .adapter_for(&record.job.backend)
                .ok_or_else(|| storage_failure("storage adapter unavailable for backend"))?;
            if record.job.offset_bytes != record.job.total_bytes {
                return Err(invalid_input("upload incomplete"));
            }
            (record.job, adapter)
        };

        let (local_sha256, local_size) = hash_local_file(&job.local_path)
            .map_err(|_| storage_failure("upload source unavailable"))?;
        if local_size != job.total_bytes || !sha256_matches(&local_sha256, &job.metadata.sha256) {
            return Err(storage_failure("upload digest mismatch"));
        }

        let remote = adapter
            .verify_object(&job)
            .map_err(|_| storage_failure("storage verification failed"))?;
        if remote.size_bytes != job.total_bytes
            || !sha256_matches(&remote.sha256, &job.metadata.sha256)
        {
            return Err(storage_failure("upload digest mismatch"));
        }
        if !remote_metadata_matches(&remote, &job) {
            return Err(storage_failure("upload metadata mismatch"));
        }

        let now = self.clock.now_ms();
        let mut connection = self.lock_connection()?;
        let tx = connection
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(map_db_error)?;
        let record = load_required(&tx, job_id)?;
        ensure_transition(&record.status, &UploadStatus::Completed)?;
        if record.job.offset_bytes != record.job.total_bytes || record.verified {
            return Err(queue_failure("upload job state changed"));
        }
        let changed = tx
            .execute(
                "UPDATE upload_jobs
                 SET status = 'completed', verified = 1, next_retry_ms = NULL,
                     last_error_code = NULL, updated_at_ms = ?1
                 WHERE job_id = ?2 AND status = 'uploading' AND verified = 0
                   AND offset_bytes = total_bytes",
                params![now, job_id],
            )
            .map_err(map_db_error)?;
        if changed != 1 {
            return Err(queue_failure("upload job state changed"));
        }
        tx.commit().map_err(map_db_error)?;
        Ok(UploadStatus::Completed)
    }

    pub fn purge_completed_jobs(&mut self) -> Result<u64, SoundTitleError> {
        let mut connection = self.lock_connection()?;
        let tx = connection
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(map_db_error)?;

        let completed: Vec<(String, String)> = {
            let mut statement = tx
                .prepare(
                    "SELECT job_id, local_path FROM upload_jobs
                     WHERE status = 'completed' AND verified = 1",
                )
                .map_err(map_db_error)?;
            let mapped = statement
                .query_map([], |row| Ok((row.get(0)?, row.get(1)?)))
                .map_err(map_db_error)?;
            let mut rows = Vec::new();
            for item in mapped {
                rows.push(item.map_err(map_db_error)?);
            }
            rows
        };

        let mut purged = 0_u64;
        for (job_id, local_path) in completed {
            match fs::remove_file(&local_path) {
                Ok(()) => {}
                Err(error) if error.kind() == ErrorKind::NotFound => {}
                Err(_) => return Err(storage_failure("upload source cleanup failed")),
            }
            let deleted = tx
                .execute(
                    "DELETE FROM upload_jobs
                     WHERE job_id = ?1 AND status = 'completed' AND verified = 1",
                    params![job_id],
                )
                .map_err(map_db_error)?;
            if deleted != 1 {
                return Err(queue_failure("upload job state changed"));
            }
            let deleted_u64 = match u64::try_from(deleted) {
                Ok(value) => value,
                Err(_) => return Err(queue_failure("upload queue data invalid")),
            };
            purged = purged.saturating_add(deleted_u64);
        }
        tx.commit().map_err(map_db_error)?;
        Ok(purged)
    }

    fn lock_connection(&self) -> Result<MutexGuard<'_, Connection>, SoundTitleError> {
        self.connection
            .lock()
            .map_err(|_| queue_failure("upload queue unavailable"))
    }

    fn record_transfer_failure(&mut self, job_id: &str) -> SoundTitleError {
        match self.record_failure(job_id) {
            Ok(state) => {
                storage_failure_retryable("storage transfer failed", state.next_retry_ms.is_some())
            }
            Err(error) => error,
        }
    }
}

impl UploadQueue for SqliteUploadQueue {
    fn enqueue(&mut self, job: UploadJob) -> Result<String, SoundTitleError> {
        self.enqueue_job(job)
    }

    fn resume(&mut self, job_id: &str) -> Result<UploadStatus, SoundTitleError> {
        self.resume_job(job_id)
    }

    fn status(&self, job_id: &str) -> Result<UploadStatus, SoundTitleError> {
        self.status_of(job_id)
    }

    fn purge_completed(&mut self) -> Result<u64, SoundTitleError> {
        self.purge_completed_jobs()
    }
}

struct RawRow {
    job_id: String,
    backend: String,
    object_key: String,
    local_path: String,
    metadata_json: String,
    offset_bytes: i64,
    total_bytes: i64,
    attempt: i64,
    status: String,
    verified: i64,
    next_retry_ms: Option<i64>,
    last_error_code: Option<String>,
}

fn load_record(
    connection: &Connection,
    job_id: &str,
) -> Result<Option<UploadJobRecord>, SoundTitleError> {
    let raw = connection
        .query_row(
            "SELECT job_id, backend, object_key, local_path, metadata_json,
                    offset_bytes, total_bytes, attempt, status, verified,
                    next_retry_ms, last_error_code
             FROM upload_jobs WHERE job_id = ?1",
            params![job_id],
            |row| {
                Ok(RawRow {
                    job_id: row.get(0)?,
                    backend: row.get(1)?,
                    object_key: row.get(2)?,
                    local_path: row.get(3)?,
                    metadata_json: row.get(4)?,
                    offset_bytes: row.get(5)?,
                    total_bytes: row.get(6)?,
                    attempt: row.get(7)?,
                    status: row.get(8)?,
                    verified: row.get(9)?,
                    next_retry_ms: row.get(10)?,
                    last_error_code: row.get(11)?,
                })
            },
        )
        .optional()
        .map_err(map_db_error)?;
    match raw {
        Some(row) => parse_row(row).map(Some),
        None => Ok(None),
    }
}

fn load_required(
    connection: &Connection,
    job_id: &str,
) -> Result<UploadJobRecord, SoundTitleError> {
    load_record(connection, job_id)?.ok_or_else(|| queue_failure("upload job not found"))
}

fn parse_row(row: RawRow) -> Result<UploadJobRecord, SoundTitleError> {
    let backend = parse_backend(&row.backend)?;
    let status = parse_status(&row.status)?;
    let metadata: UploadMetadata = serde_json::from_str(&row.metadata_json)
        .map_err(|_| queue_failure("upload queue data invalid"))?;
    let offset_bytes =
        u64::try_from(row.offset_bytes).map_err(|_| queue_failure("upload queue data invalid"))?;
    let total_bytes =
        u64::try_from(row.total_bytes).map_err(|_| queue_failure("upload queue data invalid"))?;
    let attempt =
        u32::try_from(row.attempt).map_err(|_| queue_failure("upload queue data invalid"))?;
    let verified = match row.verified {
        0 => false,
        1 => true,
        _ => return Err(queue_failure("upload queue data invalid")),
    };
    Ok(UploadJobRecord {
        job: UploadJob {
            job_id: row.job_id,
            backend,
            object_key: row.object_key,
            local_path: row.local_path,
            metadata,
            offset_bytes,
            total_bytes,
            attempt,
        },
        status,
        verified,
        next_retry_ms: row.next_retry_ms,
        last_error_code: row.last_error_code,
    })
}

fn validate_job(job: &UploadJob, max_attempts: u32) -> Result<(), SoundTitleError> {
    if !is_safe_identifier(&job.job_id)
        || !is_safe_identifier(&job.object_key)
        || !is_safe_path_string(&job.local_path)
        || !is_safe_identifier(&job.metadata.recording_id)
        || !is_safe_identifier(&job.metadata.content_type)
    {
        return Err(invalid_input("invalid upload job"));
    }
    if !is_sha256_hex(&job.metadata.sha256) {
        return Err(invalid_input("invalid upload digest"));
    }
    if job.offset_bytes > job.total_bytes || job.total_bytes > i64::MAX as u64 {
        return Err(invalid_input("upload offset out of range"));
    }
    if job.attempt > max_attempts {
        return Err(invalid_input("invalid upload attempt"));
    }
    Ok(())
}

fn is_safe_identifier(value: &str) -> bool {
    !value.trim().is_empty() && !value.contains('\0')
}

fn is_safe_path_string(value: &str) -> bool {
    !value.trim().is_empty() && !value.contains('\0')
}

fn is_sha256_hex(value: &str) -> bool {
    value.len() == 64 && value.bytes().all(|byte| byte.is_ascii_hexdigit())
}

fn same_job_identity(existing: &UploadJob, incoming: &UploadJob) -> bool {
    backend_tag(&existing.backend) == backend_tag(&incoming.backend)
        && existing.object_key == incoming.object_key
        && existing.local_path == incoming.local_path
        && existing.total_bytes == incoming.total_bytes
        && existing.metadata.recording_id == incoming.metadata.recording_id
        && existing.metadata.created_at_ms == incoming.metadata.created_at_ms
        && existing.metadata.duration_ms == incoming.metadata.duration_ms
        && existing.metadata.sample_rate == incoming.metadata.sample_rate
        && existing.metadata.channels == incoming.metadata.channels
        && existing
            .metadata
            .sha256
            .eq_ignore_ascii_case(&incoming.metadata.sha256)
        && existing.metadata.content_type == incoming.metadata.content_type
}

fn ensure_transition(from: &UploadStatus, to: &UploadStatus) -> Result<(), SoundTitleError> {
    let allowed = matches!(
        (from, to),
        (UploadStatus::Queued, UploadStatus::Uploading)
            | (UploadStatus::Uploading, UploadStatus::Paused)
            | (UploadStatus::Uploading, UploadStatus::Failed)
            | (UploadStatus::Uploading, UploadStatus::Completed)
            | (UploadStatus::Paused, UploadStatus::Uploading)
            | (UploadStatus::Failed, UploadStatus::Uploading)
    );
    if allowed {
        Ok(())
    } else {
        Err(invalid_input("invalid upload state transition"))
    }
}

fn backend_tag(backend: &StorageBackend) -> &'static str {
    match backend {
        StorageBackend::S3 => "S3",
        StorageBackend::R2 => "R2",
        StorageBackend::SupabaseStorage => "SupabaseStorage",
        StorageBackend::SharedDirectory => "SharedDirectory",
    }
}

fn parse_backend(value: &str) -> Result<StorageBackend, SoundTitleError> {
    match value {
        "S3" => Ok(StorageBackend::S3),
        "R2" => Ok(StorageBackend::R2),
        "SupabaseStorage" => Ok(StorageBackend::SupabaseStorage),
        "SharedDirectory" => Ok(StorageBackend::SharedDirectory),
        _ => Err(queue_failure("upload queue data invalid")),
    }
}

fn status_tag(status: &UploadStatus) -> &'static str {
    match status {
        UploadStatus::Queued => "queued",
        UploadStatus::Uploading => "uploading",
        UploadStatus::Paused => "paused",
        UploadStatus::Completed => "completed",
        UploadStatus::Failed => "failed",
    }
}

fn parse_status(value: &str) -> Result<UploadStatus, SoundTitleError> {
    match value {
        "queued" => Ok(UploadStatus::Queued),
        "uploading" => Ok(UploadStatus::Uploading),
        "paused" => Ok(UploadStatus::Paused),
        "completed" => Ok(UploadStatus::Completed),
        "failed" => Ok(UploadStatus::Failed),
        _ => Err(queue_failure("upload queue data invalid")),
    }
}

fn read_source_chunk(
    local_path: &str,
    expected_total_bytes: u64,
    start_offset: u64,
    buffer: &mut [u8],
) -> Result<(), SoundTitleError> {
    let mut file =
        File::open(local_path).map_err(|_| storage_failure("upload source unavailable"))?;
    let metadata = file
        .metadata()
        .map_err(|_| storage_failure("upload source unavailable"))?;
    if metadata.len() != expected_total_bytes {
        return Err(storage_failure("upload source unavailable"));
    }
    file.seek(SeekFrom::Start(start_offset))
        .map_err(|_| storage_failure("upload source unavailable"))?;
    file.read_exact(buffer)
        .map_err(|_| storage_failure("upload source unavailable"))?;
    Ok(())
}

fn hash_local_file(local_path: &str) -> Result<(String, u64), SoundTitleError> {
    let mut file =
        File::open(local_path).map_err(|_| storage_failure("upload source unavailable"))?;
    let mut hasher = Sha256::new();
    let mut buffer = [0_u8; 64 * 1024];
    let mut total = 0_u64;
    loop {
        let read = file
            .read(&mut buffer)
            .map_err(|_| storage_failure("upload source unavailable"))?;
        if read == 0 {
            break;
        }
        hasher.update(&buffer[..read]);
        let read_u64 = match u64::try_from(read) {
            Ok(value) => value,
            Err(_) => return Err(storage_failure("upload source unavailable")),
        };
        total = total
            .checked_add(read_u64)
            .ok_or_else(|| storage_failure("upload source unavailable"))?;
    }
    let digest = hasher.finalize();
    Ok((hex_lower(digest.as_slice()), total))
}

fn hex_lower(bytes: &[u8]) -> String {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let mut output = String::with_capacity(bytes.len().saturating_mul(2));
    for byte in bytes {
        output.push(char::from(HEX[usize::from(byte >> 4)]));
        output.push(char::from(HEX[usize::from(byte & 0x0f)]));
    }
    output
}

fn sha256_matches(actual: &str, expected: &str) -> bool {
    is_sha256_hex(actual) && actual.eq_ignore_ascii_case(expected)
}

fn remote_metadata_matches(remote: &RemoteObjectInfo, job: &UploadJob) -> bool {
    let metadata = &job.metadata;
    remote.object_key == job.object_key
        && remote.recording_id == metadata.recording_id
        && remote.created_at_ms == metadata.created_at_ms
        && remote.duration_ms == metadata.duration_ms
        && remote.sample_rate == metadata.sample_rate
        && remote.channels == metadata.channels
        && remote.content_type == metadata.content_type
}

fn validate_root_path(root: &Path) -> Result<(), SoundTitleError> {
    if root.as_os_str().is_empty() || !root.is_absolute() {
        return Err(invalid_input("upload queue root must be an absolute path"));
    }
    for component in root.components() {
        if matches!(component, Component::ParentDir) {
            return Err(invalid_input("upload queue root must be a controlled path"));
        }
    }
    Ok(())
}

fn prepare_root_directory(root: &Path) -> Result<(), SoundTitleError> {
    match fs::symlink_metadata(root) {
        Ok(metadata) => {
            if metadata.file_type().is_symlink() || !metadata.is_dir() {
                return Err(invalid_input("upload queue root must be a real directory"));
            }
        }
        Err(error) if error.kind() == ErrorKind::NotFound => {
            DirBuilder::new()
                .recursive(true)
                .mode(0o700)
                .create(root)
                .map_err(|_| queue_failure("upload queue root creation failed"))?;
            let metadata = fs::symlink_metadata(root)
                .map_err(|_| queue_failure("upload queue root unavailable"))?;
            if metadata.file_type().is_symlink() || !metadata.is_dir() {
                return Err(invalid_input("upload queue root must be a real directory"));
            }
        }
        Err(_) => return Err(queue_failure("upload queue root unavailable")),
    }
    fs::set_permissions(root, fs::Permissions::from_mode(0o700))
        .map_err(|_| queue_failure("upload queue permissions failed"))?;
    Ok(())
}

fn prepare_database_file(db_path: &Path) -> Result<(), SoundTitleError> {
    if let Ok(metadata) = fs::symlink_metadata(db_path) {
        if metadata.file_type().is_symlink() || !metadata.is_file() {
            return Err(invalid_input(
                "upload queue database must be a regular file",
            ));
        }
    } else {
        let _file = fs::OpenOptions::new()
            .write(true)
            .create(true)
            .truncate(false)
            .mode(0o600)
            .open(db_path)
            .map_err(|_| queue_failure("upload queue database creation failed"))?;
    }
    Ok(())
}

fn verify_private_file(db_path: &Path) -> Result<(), SoundTitleError> {
    let metadata = fs::symlink_metadata(db_path)
        .map_err(|_| queue_failure("upload queue database unavailable"))?;
    if metadata.file_type().is_symlink() || !metadata.is_file() {
        return Err(invalid_input(
            "upload queue database must be a regular file",
        ));
    }
    Ok(())
}

fn invalid_input(message: &str) -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::InvalidInput,
        message: message.to_owned(),
        retryable: false,
    }
}

fn queue_failure(message: &str) -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::QueueFailure,
        message: message.to_owned(),
        retryable: false,
    }
}

fn queue_failure_retryable(message: &str, retryable: bool) -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::QueueFailure,
        message: message.to_owned(),
        retryable,
    }
}

fn storage_failure(message: &str) -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::StorageFailure,
        message: message.to_owned(),
        retryable: false,
    }
}

fn storage_failure_retryable(message: &str, retryable: bool) -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::StorageFailure,
        message: message.to_owned(),
        retryable,
    }
}

fn map_db_error(_: rusqlite::Error) -> SoundTitleError {
    queue_failure("upload queue storage failure")
}
