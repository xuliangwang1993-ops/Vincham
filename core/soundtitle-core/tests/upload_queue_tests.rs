use std::collections::HashMap;
use std::fs;
use std::os::unix::fs::{symlink, PermissionsExt};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicI64, AtomicU64, Ordering};
use std::sync::{Arc, Barrier, Mutex};
use std::thread;

use rusqlite::{params, Connection};
use sha2::{Digest, Sha256};
use soundtitle_core::error::{SoundTitleError, SoundTitleErrorCode};
use soundtitle_core::upload_queue::{
    QueueClock, RemoteObjectInfo, RetryPolicy, SqliteUploadQueue, StorageAdapter,
    StorageAdapterConfig, StorageAdapterRegistry, StorageBackend, UploadJob, UploadMetadata,
    UploadQueue, UploadStatus,
};

static DIR_COUNTER: AtomicU64 = AtomicU64::new(0);

fn test_error() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::Internal,
        message: "test assertion failed".to_owned(),
        retryable: false,
    }
}

fn adapter_error() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::StorageFailure,
        message: "injected adapter failure".to_owned(),
        retryable: true,
    }
}

fn unique_dir(label: &str) -> Result<PathBuf, SoundTitleError> {
    let counter = DIR_COUNTER.fetch_add(1, Ordering::SeqCst);
    let nanos = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|duration| duration.as_nanos())
        .unwrap_or(0);
    let path = std::env::temp_dir().join(format!(
        "soundtitle-t4a-{label}-{}-{counter}-{nanos}",
        std::process::id()
    ));
    fs::create_dir_all(&path).map_err(|_| test_error())?;
    Ok(path)
}

fn cleanup(base: &Path) -> Result<(), SoundTitleError> {
    if base.exists() {
        fs::remove_dir_all(base).map_err(|_| test_error())?;
    }
    Ok(())
}

fn write_file(path: &Path, bytes: &[u8]) -> Result<(), SoundTitleError> {
    fs::write(path, bytes).map_err(|_| test_error())
}

fn read_file(path: &Path) -> Result<Vec<u8>, SoundTitleError> {
    fs::read(path).map_err(|_| test_error())
}

fn sha256_hex(bytes: &[u8]) -> String {
    let digest = Sha256::digest(bytes);
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let mut output = String::with_capacity(digest.len().saturating_mul(2));
    for byte in digest {
        output.push(char::from(HEX[usize::from(byte >> 4)]));
        output.push(char::from(HEX[usize::from(byte & 0x0f)]));
    }
    output
}

fn metadata_for(content: &[u8]) -> UploadMetadata {
    UploadMetadata {
        recording_id: "recording-1".to_owned(),
        created_at_ms: 1_700_000_000_000,
        duration_ms: 1_500,
        sample_rate: 48_000,
        channels: 1,
        sha256: sha256_hex(content),
        content_type: "audio/wav".to_owned(),
    }
}

fn make_job(
    job_id: &str,
    backend: StorageBackend,
    object_key: &str,
    path: &Path,
    content: &[u8],
) -> UploadJob {
    UploadJob {
        job_id: job_id.to_owned(),
        backend,
        object_key: object_key.to_owned(),
        local_path: path.to_string_lossy().into_owned(),
        metadata: metadata_for(content),
        offset_bytes: 0,
        total_bytes: u64::try_from(content.len()).unwrap_or(u64::MAX),
        attempt: 0,
    }
}

fn status_name(status: &UploadStatus) -> &'static str {
    match status {
        UploadStatus::Queued => "queued",
        UploadStatus::Uploading => "uploading",
        UploadStatus::Paused => "paused",
        UploadStatus::Completed => "completed",
        UploadStatus::Failed => "failed",
    }
}

fn assert_status(actual: &UploadStatus, expected: &UploadStatus) -> Result<(), SoundTitleError> {
    if status_name(actual) == status_name(expected) {
        Ok(())
    } else {
        Err(test_error())
    }
}

fn assert_error_code<T>(
    result: Result<T, SoundTitleError>,
    code: SoundTitleErrorCode,
) -> Result<SoundTitleError, SoundTitleError> {
    match result {
        Err(error) if error.code == code => Ok(error),
        _ => Err(test_error()),
    }
}

struct ManualClock {
    now: AtomicI64,
}

impl ManualClock {
    fn new(now: i64) -> Self {
        Self {
            now: AtomicI64::new(now),
        }
    }

    fn set(&self, now: i64) {
        self.now.store(now, Ordering::SeqCst);
    }

    fn advance(&self, delta: i64) {
        let current = self.now.load(Ordering::SeqCst);
        self.now
            .store(current.saturating_add(delta), Ordering::SeqCst);
    }
}

impl QueueClock for ManualClock {
    fn now_ms(&self) -> i64 {
        self.now.load(Ordering::SeqCst)
    }
}

struct MemoryAdapter {
    backend: StorageBackend,
    objects: Mutex<HashMap<String, Vec<u8>>>,
    fail_uploads: AtomicBool,
    bad_offset: Mutex<Option<u64>>,
    wrong_metadata: AtomicBool,
}

impl MemoryAdapter {
    fn new(backend: StorageBackend) -> Self {
        Self {
            backend,
            objects: Mutex::new(HashMap::new()),
            fail_uploads: AtomicBool::new(false),
            bad_offset: Mutex::new(None),
            wrong_metadata: AtomicBool::new(false),
        }
    }

    fn stored(&self, key: &str) -> Result<Option<Vec<u8>>, SoundTitleError> {
        let objects = self.objects.lock().map_err(|_| adapter_error())?;
        Ok(objects.get(key).cloned())
    }

    fn mutate_remote(&self, key: &str) -> Result<(), SoundTitleError> {
        let mut objects = self.objects.lock().map_err(|_| adapter_error())?;
        let Some(bytes) = objects.get_mut(key) else {
            return Err(adapter_error());
        };
        if let Some(first) = bytes.first_mut() {
            *first ^= 0xff;
        } else {
            bytes.push(1);
        }
        Ok(())
    }

    fn set_fail_uploads(&self, fail: bool) {
        self.fail_uploads.store(fail, Ordering::SeqCst);
    }

    fn set_bad_offset(&self, offset: Option<u64>) -> Result<(), SoundTitleError> {
        let mut slot = self.bad_offset.lock().map_err(|_| adapter_error())?;
        *slot = offset;
        Ok(())
    }

    fn set_wrong_metadata(&self, wrong: bool) {
        self.wrong_metadata.store(wrong, Ordering::SeqCst);
    }
}

impl StorageAdapter for MemoryAdapter {
    fn backend(&self) -> StorageBackend {
        self.backend.clone()
    }

    fn upload_chunk(
        &self,
        job: &UploadJob,
        offset_bytes: u64,
        data: &[u8],
    ) -> Result<u64, SoundTitleError> {
        if self.fail_uploads.load(Ordering::SeqCst) {
            return Err(adapter_error());
        }
        if let Some(offset) = *self.bad_offset.lock().map_err(|_| adapter_error())? {
            return Ok(offset);
        }
        let mut objects = self.objects.lock().map_err(|_| adapter_error())?;
        let entry = objects.entry(job.object_key.clone()).or_default();
        let start = usize::try_from(offset_bytes).map_err(|_| adapter_error())?;
        let end = start.checked_add(data.len()).ok_or_else(adapter_error)?;
        if entry.len() < end {
            entry.resize(end, 0);
        }
        entry[start..end].copy_from_slice(data);
        u64::try_from(end).map_err(|_| adapter_error())
    }

    fn verify_object(&self, job: &UploadJob) -> Result<RemoteObjectInfo, SoundTitleError> {
        let objects = self.objects.lock().map_err(|_| adapter_error())?;
        let bytes = objects.get(&job.object_key).ok_or_else(adapter_error)?;
        let wrong = self.wrong_metadata.load(Ordering::SeqCst);
        Ok(RemoteObjectInfo {
            object_key: job.object_key.clone(),
            sha256: sha256_hex(bytes),
            size_bytes: u64::try_from(bytes.len()).map_err(|_| adapter_error())?,
            recording_id: job.metadata.recording_id.clone(),
            created_at_ms: job.metadata.created_at_ms,
            duration_ms: job.metadata.duration_ms,
            sample_rate: job.metadata.sample_rate,
            channels: if wrong {
                job.metadata.channels.wrapping_add(1)
            } else {
                job.metadata.channels
            },
            content_type: job.metadata.content_type.clone(),
        })
    }
}

fn registry_for(
    backend: StorageBackend,
    adapter: Arc<MemoryAdapter>,
) -> Result<StorageAdapterRegistry, SoundTitleError> {
    let mut registry = StorageAdapterRegistry::new();
    let config = StorageAdapterConfig::new(backend, "test-bucket");
    registry.register(config, adapter)?;
    Ok(registry)
}

fn test_policy() -> RetryPolicy {
    RetryPolicy {
        max_attempts: 3,
        base_delay_ms: 1_000,
        max_delay_ms: 4_000,
    }
}

#[test]
fn enqueue_is_idempotent_and_rejects_invalid_jobs() -> Result<(), SoundTitleError> {
    let base = unique_dir("enqueue")?;
    let db_root = base.join("queue");
    let source = base.join("recording.bin");
    let content = b"hello-idempotent-upload";
    write_file(&source, content)?;

    let adapter = Arc::new(MemoryAdapter::new(StorageBackend::S3));
    let registry = registry_for(StorageBackend::S3, Arc::clone(&adapter))?;
    let clock = Arc::new(ManualClock::new(10_000));
    let mut queue = SqliteUploadQueue::open_with_clock(&db_root, registry, test_policy(), clock)?;

    let first_job = make_job("job-1", StorageBackend::S3, "obj-1", &source, content);
    assert_eq!(queue.enqueue_job(first_job.clone())?, "job-1");
    assert_eq!(
        UploadQueue::enqueue(&mut queue, first_job.clone())?,
        "job-1"
    );

    let record = queue.get_job("job-1")?.ok_or_else(test_error)?;
    assert_status(&record.status, &UploadStatus::Queued)?;
    assert_eq!(record.job.offset_bytes, 0);
    assert_eq!(record.job.attempt, 0);
    assert!(!record.verified);

    let mut conflict = first_job.clone();
    conflict.object_key = "obj-2".to_owned();
    let conflict_error = assert_error_code(
        queue.enqueue_job(conflict),
        SoundTitleErrorCode::QueueFailure,
    )?;
    assert!(!conflict_error.retryable);

    let mut bad_offset = first_job.clone();
    bad_offset.job_id = "job-bad-offset".to_owned();
    bad_offset.offset_bytes = bad_offset.total_bytes + 1;
    assert_error_code(
        queue.enqueue_job(bad_offset),
        SoundTitleErrorCode::InvalidInput,
    )?;

    let mut bad_sha = first_job.clone();
    bad_sha.job_id = "job-bad-sha".to_owned();
    bad_sha.metadata.sha256 = "not-a-digest".to_owned();
    assert_error_code(
        queue.enqueue_job(bad_sha),
        SoundTitleErrorCode::InvalidInput,
    )?;

    let mut empty_id = first_job.clone();
    empty_id.job_id = " ".to_owned();
    assert_error_code(
        queue.enqueue_job(empty_id),
        SoundTitleErrorCode::InvalidInput,
    )?;

    let mut empty_path = first_job.clone();
    empty_path.job_id = "job-empty-path".to_owned();
    empty_path.local_path = String::new();
    assert_error_code(
        queue.enqueue_job(empty_path),
        SoundTitleErrorCode::InvalidInput,
    )?;

    let record = queue.get_job("job-1")?.ok_or_else(test_error)?;
    assert_eq!(record.job.object_key, "obj-1");
    assert_error_code(
        queue.status_of("missing-job"),
        SoundTitleErrorCode::QueueFailure,
    )?;
    cleanup(&base)?;
    Ok(())
}

#[test]
fn persists_progress_status_and_completion_across_reopen() -> Result<(), SoundTitleError> {
    let base = unique_dir("reopen")?;
    let db_root = base.join("queue");
    let source = base.join("recording.bin");
    let marker = b"RAW_AUDIO_MARKER_never_in_queue_db";
    let mut content = b"resumable audio bytes ".to_vec();
    content.extend_from_slice(marker);
    content.extend_from_slice(b" tail");
    write_file(&source, &content)?;
    let total = u64::try_from(content.len()).map_err(|_| test_error())?;

    let adapter = Arc::new(MemoryAdapter::new(StorageBackend::S3));
    let clock = Arc::new(ManualClock::new(20_000));
    let policy = test_policy();
    let mut queue = SqliteUploadQueue::open_with_clock(
        &db_root,
        registry_for(StorageBackend::S3, Arc::clone(&adapter))?,
        policy,
        Arc::clone(&clock),
    )?;
    let job = make_job(
        "job-persist",
        StorageBackend::S3,
        "obj-persist",
        &source,
        &content,
    );
    assert_eq!(queue.enqueue_job(job)?, "job-persist");
    assert_status(&queue.resume_job("job-persist")?, &UploadStatus::Uploading)?;
    assert_eq!(queue.upload_next_chunk("job-persist", 10)?, 10);
    assert_status(&queue.pause("job-persist")?, &UploadStatus::Paused)?;
    drop(queue);

    let mut queue = SqliteUploadQueue::open_with_clock(
        &db_root,
        registry_for(StorageBackend::S3, Arc::clone(&adapter))?,
        policy,
        Arc::clone(&clock),
    )?;
    let record = queue.get_job("job-persist")?.ok_or_else(test_error)?;
    assert_status(&record.status, &UploadStatus::Paused)?;
    assert_eq!(record.job.offset_bytes, 10);
    assert_status(&queue.resume_job("job-persist")?, &UploadStatus::Uploading)?;
    let mut offset = 10_u64;
    while offset < total {
        let next = queue.upload_next_chunk("job-persist", 17)?;
        assert!(next >= offset);
        assert!(next <= total);
        offset = next;
    }
    assert_eq!(offset, total);
    assert_status(
        &queue.finalize_upload("job-persist")?,
        &UploadStatus::Completed,
    )?;
    let record = queue.get_job("job-persist")?.ok_or_else(test_error)?;
    assert!(record.verified);
    let stored = adapter.stored("obj-persist")?.ok_or_else(test_error)?;
    assert_eq!(stored, content);
    let db_path = queue.database_path().to_path_buf();
    drop(queue);

    let db_bytes = read_file(&db_path)?;
    assert!(!db_bytes
        .windows(marker.len())
        .any(|window| window == marker));

    let queue = SqliteUploadQueue::open_with_clock(
        &db_root,
        registry_for(StorageBackend::S3, Arc::clone(&adapter))?,
        policy,
        Arc::clone(&clock),
    )?;
    assert_status(
        &UploadQueue::status(&queue, "job-persist")?,
        &UploadStatus::Completed,
    )?;
    let record = queue.get_job("job-persist")?.ok_or_else(test_error)?;
    assert!(record.verified);
    assert_eq!(record.job.offset_bytes, total);
    assert_eq!(
        fs::metadata(&db_root)
            .map_err(|_| test_error())?
            .permissions()
            .mode()
            & 0o777,
        0o700
    );
    assert_eq!(
        fs::metadata(queue.database_path())
            .map_err(|_| test_error())?
            .permissions()
            .mode()
            & 0o777,
        0o600
    );
    cleanup(&base)?;
    Ok(())
}

#[test]
fn enforces_exact_transitions_and_monotonic_offsets() -> Result<(), SoundTitleError> {
    let base = unique_dir("transitions")?;
    let db_root = base.join("queue");
    let source = base.join("recording.bin");
    let content = b"0123456789abcdef0123456789abcdef";
    write_file(&source, content)?;
    let total = u64::try_from(content.len()).map_err(|_| test_error())?;
    let adapter = Arc::new(MemoryAdapter::new(StorageBackend::S3));
    let clock = Arc::new(ManualClock::new(50_000));
    let mut queue = SqliteUploadQueue::open_with_clock(
        &db_root,
        registry_for(StorageBackend::S3, Arc::clone(&adapter))?,
        test_policy(),
        clock,
    )?;
    let job = make_job("job-t", StorageBackend::S3, "obj-t", &source, content);
    queue.enqueue_job(job)?;

    assert_error_code(queue.pause("job-t"), SoundTitleErrorCode::InvalidInput)?;
    assert_error_code(
        queue.record_progress("job-t", 1),
        SoundTitleErrorCode::InvalidInput,
    )?;
    assert_error_code(
        queue.upload_next_chunk("job-t", 8),
        SoundTitleErrorCode::InvalidInput,
    )?;
    assert_status(&queue.resume_job("job-t")?, &UploadStatus::Uploading)?;
    assert_error_code(queue.resume_job("job-t"), SoundTitleErrorCode::InvalidInput)?;
    assert_eq!(queue.upload_next_chunk("job-t", 8)?, 8);
    queue.record_progress("job-t", 8)?;
    assert_error_code(
        queue.record_progress("job-t", 7),
        SoundTitleErrorCode::InvalidInput,
    )?;
    assert_error_code(
        queue.record_progress("job-t", total + 1),
        SoundTitleErrorCode::InvalidInput,
    )?;
    let record = queue.get_job("job-t")?.ok_or_else(test_error)?;
    assert_eq!(record.job.offset_bytes, 8);
    assert_error_code(
        queue.finalize_upload("job-t"),
        SoundTitleErrorCode::InvalidInput,
    )?;
    let record = queue.get_job("job-t")?.ok_or_else(test_error)?;
    assert_status(&record.status, &UploadStatus::Uploading)?;
    assert!(!record.verified);
    assert_status(&queue.pause("job-t")?, &UploadStatus::Paused)?;
    assert_error_code(
        queue.record_progress("job-t", 16),
        SoundTitleErrorCode::InvalidInput,
    )?;
    assert_error_code(
        queue.upload_next_chunk("job-t", 8),
        SoundTitleErrorCode::InvalidInput,
    )?;
    assert_status(&queue.resume_job("job-t")?, &UploadStatus::Uploading)?;
    let mut offset = 8_u64;
    while offset < total {
        offset = queue.upload_next_chunk("job-t", 8)?;
    }
    assert_eq!(offset, total);
    assert_status(&queue.finalize_upload("job-t")?, &UploadStatus::Completed)?;
    assert_error_code(queue.resume_job("job-t"), SoundTitleErrorCode::InvalidInput)?;
    assert_error_code(queue.pause("job-t"), SoundTitleErrorCode::InvalidInput)?;
    assert_error_code(
        queue.record_failure("job-t"),
        SoundTitleErrorCode::InvalidInput,
    )?;
    assert_error_code(
        queue.finalize_upload("job-t"),
        SoundTitleErrorCode::InvalidInput,
    )?;
    let record = queue.get_job("job-t")?.ok_or_else(test_error)?;
    assert_status(&record.status, &UploadStatus::Completed)?;
    assert!(record.verified);
    cleanup(&base)?;
    Ok(())
}

#[test]
fn rejects_non_monotonic_and_out_of_bounds_adapter_offsets() -> Result<(), SoundTitleError> {
    let base = unique_dir("offsets")?;
    let db_root = base.join("queue");
    let source = base.join("recording.bin");
    let content = b"0123456789abcdefghijklmnopqrstuvwxyz";
    write_file(&source, content)?;
    let total = u64::try_from(content.len()).map_err(|_| test_error())?;
    let adapter = Arc::new(MemoryAdapter::new(StorageBackend::S3));
    let clock = Arc::new(ManualClock::new(60_000));
    let mut queue = SqliteUploadQueue::open_with_clock(
        &db_root,
        registry_for(StorageBackend::S3, Arc::clone(&adapter))?,
        test_policy(),
        Arc::clone(&clock),
    )?;
    let job = make_job(
        "job-offset",
        StorageBackend::S3,
        "obj-offset",
        &source,
        content,
    );
    queue.enqueue_job(job)?;
    queue.resume_job("job-offset")?;
    assert_eq!(queue.upload_next_chunk("job-offset", 8)?, 8);

    adapter.set_bad_offset(Some(4))?;
    let backward = assert_error_code(
        queue.upload_next_chunk("job-offset", 8),
        SoundTitleErrorCode::StorageFailure,
    )?;
    assert!(backward.retryable);
    let record = queue.get_job("job-offset")?.ok_or_else(test_error)?;
    assert_eq!(record.job.offset_bytes, 8);
    assert_eq!(record.job.attempt, 1);
    assert_status(&record.status, &UploadStatus::Failed)?;
    assert!(!record.verified);

    clock.advance(1_000);
    adapter.set_bad_offset(Some(total + 1))?;
    queue.resume_job("job-offset")?;
    let beyond = assert_error_code(
        queue.upload_next_chunk("job-offset", 8),
        SoundTitleErrorCode::StorageFailure,
    )?;
    assert!(beyond.retryable);
    let record = queue.get_job("job-offset")?.ok_or_else(test_error)?;
    assert_eq!(record.job.offset_bytes, 8);
    assert_eq!(record.job.attempt, 2);
    assert_status(&record.status, &UploadStatus::Failed)?;
    assert_eq!(queue.purge_completed_jobs()?, 0);
    assert!(source.exists());

    adapter.set_bad_offset(None)?;
    clock.advance(2_000);
    queue.resume_job("job-offset")?;
    assert_eq!(queue.upload_next_chunk("job-offset", 64)?, total);
    cleanup(&base)?;
    Ok(())
}

#[test]
fn retry_backoff_is_exponential_capped_and_stops_at_max_attempts() -> Result<(), SoundTitleError> {
    let base = unique_dir("retry")?;
    let db_root = base.join("queue");
    let source = base.join("recording.bin");
    let content = b"retry payload 1234567890";
    write_file(&source, content)?;
    let adapter = Arc::new(MemoryAdapter::new(StorageBackend::S3));
    let clock = Arc::new(ManualClock::new(100_000));
    let policy = RetryPolicy {
        max_attempts: 4,
        base_delay_ms: 1_000,
        max_delay_ms: 3_000,
    };
    let mut queue = SqliteUploadQueue::open_with_clock(
        &db_root,
        registry_for(StorageBackend::S3, Arc::clone(&adapter))?,
        policy,
        Arc::clone(&clock),
    )?;
    let job = make_job("job-r", StorageBackend::S3, "obj-r", &source, content);
    queue.enqueue_job(job)?;
    queue.resume_job("job-r")?;
    queue.record_progress("job-r", 4)?;

    let first = queue.record_failure("job-r")?;
    assert_status(&first.status, &UploadStatus::Failed)?;
    assert_eq!(first.attempt, 1);
    assert_eq!(first.next_retry_ms, Some(101_000));
    let early = assert_error_code(queue.resume_job("job-r"), SoundTitleErrorCode::QueueFailure)?;
    assert!(early.retryable);
    let record = queue.get_job("job-r")?.ok_or_else(test_error)?;
    assert_eq!(record.job.offset_bytes, 4);
    assert_eq!(record.last_error_code.as_deref(), Some("upload_failed"));
    assert_status(&record.status, &UploadStatus::Failed)?;

    clock.set(101_000);
    queue.resume_job("job-r")?;
    let second = queue.record_failure("job-r")?;
    assert_eq!(second.attempt, 2);
    assert_eq!(second.next_retry_ms, Some(103_000));

    clock.set(103_000);
    queue.resume_job("job-r")?;
    let third = queue.record_failure("job-r")?;
    assert_eq!(third.attempt, 3);
    assert_eq!(third.next_retry_ms, Some(106_000));

    clock.set(106_000);
    queue.resume_job("job-r")?;
    let fourth = queue.record_failure("job-r")?;
    assert_eq!(fourth.attempt, 4);
    assert_eq!(fourth.next_retry_ms, None);
    assert_status(&fourth.status, &UploadStatus::Failed)?;
    let exhausted =
        assert_error_code(queue.resume_job("job-r"), SoundTitleErrorCode::QueueFailure)?;
    assert!(!exhausted.retryable);
    let record = queue.get_job("job-r")?.ok_or_else(test_error)?;
    assert_eq!(record.job.attempt, 4);
    assert_eq!(record.job.offset_bytes, 4);
    assert_status(&record.status, &UploadStatus::Failed)?;
    cleanup(&base)?;
    Ok(())
}

#[test]
fn finalize_verifies_local_and_remote_digest_and_metadata() -> Result<(), SoundTitleError> {
    let base = unique_dir("finalize")?;
    let db_root = base.join("queue");
    let source_a = base.join("a.bin");
    let source_b = base.join("b.bin");
    let source_c = base.join("c.bin");
    let content = b"verified digest content with marker SENSITIVE_RAW_BYTES";
    write_file(&source_a, content)?;
    write_file(&source_b, content)?;
    write_file(&source_c, content)?;
    let adapter = Arc::new(MemoryAdapter::new(StorageBackend::S3));
    let clock = Arc::new(ManualClock::new(70_000));
    let mut queue = SqliteUploadQueue::open_with_clock(
        &db_root,
        registry_for(StorageBackend::S3, Arc::clone(&adapter))?,
        test_policy(),
        clock,
    )?;

    queue.enqueue_job(make_job(
        "job-a",
        StorageBackend::S3,
        "obj-a",
        &source_a,
        content,
    ))?;
    queue.resume_job("job-a")?;
    queue.upload_next_chunk("job-a", 1024)?;
    let tampered = vec![b'x'; content.len()];
    write_file(&source_a, &tampered)?;
    assert_error_code(
        queue.finalize_upload("job-a"),
        SoundTitleErrorCode::StorageFailure,
    )?;
    let record = queue.get_job("job-a")?.ok_or_else(test_error)?;
    assert_status(&record.status, &UploadStatus::Uploading)?;
    assert!(!record.verified);
    assert_eq!(queue.purge_completed_jobs()?, 0);
    assert!(source_a.exists());
    write_file(&source_a, content)?;
    assert_status(&queue.finalize_upload("job-a")?, &UploadStatus::Completed)?;

    queue.enqueue_job(make_job(
        "job-b",
        StorageBackend::S3,
        "obj-b",
        &source_b,
        content,
    ))?;
    queue.resume_job("job-b")?;
    queue.upload_next_chunk("job-b", 1024)?;
    adapter.mutate_remote("obj-b")?;
    let remote_error = assert_error_code(
        queue.finalize_upload("job-b"),
        SoundTitleErrorCode::StorageFailure,
    )?;
    assert!(!remote_error.message.contains("SENSITIVE_RAW_BYTES"));
    let record = queue.get_job("job-b")?.ok_or_else(test_error)?;
    assert_status(&record.status, &UploadStatus::Uploading)?;
    assert!(!record.verified);
    assert!(source_b.exists());

    queue.enqueue_job(make_job(
        "job-c",
        StorageBackend::S3,
        "obj-c",
        &source_c,
        content,
    ))?;
    queue.resume_job("job-c")?;
    queue.upload_next_chunk("job-c", 1024)?;
    adapter.set_wrong_metadata(true);
    assert_error_code(
        queue.finalize_upload("job-c"),
        SoundTitleErrorCode::StorageFailure,
    )?;
    adapter.set_wrong_metadata(false);
    let record = queue.get_job("job-c")?.ok_or_else(test_error)?;
    assert_status(&record.status, &UploadStatus::Uploading)?;
    assert!(!record.verified);
    assert!(source_c.exists());
    assert_status(&queue.finalize_upload("job-c")?, &UploadStatus::Completed)?;
    cleanup(&base)?;
    Ok(())
}

#[test]
fn purge_deletes_only_completed_verified_sources() -> Result<(), SoundTitleError> {
    let base = unique_dir("purge")?;
    let db_root = base.join("queue");
    let content = b"purge test content 1234567890";
    let queued_src = base.join("queued.bin");
    let uploading_src = base.join("uploading.bin");
    let failed_src = base.join("failed.bin");
    let completed_src = base.join("completed.bin");
    for path in [&queued_src, &uploading_src, &failed_src, &completed_src] {
        write_file(path.as_path(), content)?;
    }
    let adapter = Arc::new(MemoryAdapter::new(StorageBackend::S3));
    let clock = Arc::new(ManualClock::new(80_000));
    let policy = RetryPolicy {
        max_attempts: 1,
        base_delay_ms: 1_000,
        max_delay_ms: 1_000,
    };
    let mut queue = SqliteUploadQueue::open_with_clock(
        &db_root,
        registry_for(StorageBackend::S3, Arc::clone(&adapter))?,
        policy,
        clock,
    )?;
    queue.enqueue_job(make_job(
        "job-queued",
        StorageBackend::S3,
        "k1",
        &queued_src,
        content,
    ))?;
    queue.enqueue_job(make_job(
        "job-uploading",
        StorageBackend::S3,
        "k2",
        &uploading_src,
        content,
    ))?;
    queue.resume_job("job-uploading")?;
    queue.enqueue_job(make_job(
        "job-failed",
        StorageBackend::S3,
        "k3",
        &failed_src,
        content,
    ))?;
    queue.resume_job("job-failed")?;
    queue.record_failure("job-failed")?;
    queue.enqueue_job(make_job(
        "job-completed",
        StorageBackend::S3,
        "k4",
        &completed_src,
        content,
    ))?;
    queue.resume_job("job-completed")?;
    queue.upload_next_chunk("job-completed", 1024)?;
    queue.finalize_upload("job-completed")?;
    let completed = queue.get_job("job-completed")?.ok_or_else(test_error)?;
    assert!(completed.verified);

    assert_eq!(queue.purge_completed_jobs()?, 1);
    assert!(!completed_src.exists());
    assert!(queued_src.exists());
    assert!(uploading_src.exists());
    assert!(failed_src.exists());
    assert!(queue.get_job("job-completed")?.is_none());
    let queued = queue.get_job("job-queued")?.ok_or_else(test_error)?;
    assert_status(&queued.status, &UploadStatus::Queued)?;
    let uploading = queue.get_job("job-uploading")?.ok_or_else(test_error)?;
    assert_status(&uploading.status, &UploadStatus::Uploading)?;
    let failed = queue.get_job("job-failed")?.ok_or_else(test_error)?;
    assert_status(&failed.status, &UploadStatus::Failed)?;
    assert_eq!(queue.purge_completed_jobs()?, 0);
    assert!(queued_src.exists());
    assert!(uploading_src.exists());
    assert!(failed_src.exists());
    cleanup(&base)?;
    Ok(())
}

#[test]
fn resume_uses_selected_adapter_and_rejects_unsupported_backends() -> Result<(), SoundTitleError> {
    let base = unique_dir("backend")?;
    let db_root = base.join("queue");
    let source = base.join("recording.bin");
    let content = b"backend selection content";
    write_file(&source, content)?;
    let adapter = Arc::new(MemoryAdapter::new(StorageBackend::S3));
    let dyn_adapter: Arc<dyn StorageAdapter> = Arc::clone(&adapter) as Arc<dyn StorageAdapter>;
    let mut registry = StorageAdapterRegistry::new();
    let mut config = StorageAdapterConfig::new(StorageBackend::S3, "bucket-marker-value");
    config.endpoint = Some("https://endpoint-marker.invalid".to_owned());
    registry.register(config, Arc::clone(&dyn_adapter))?;

    assert_error_code(
        registry.register(
            StorageAdapterConfig::new(StorageBackend::S3, "bucket-2"),
            Arc::clone(&dyn_adapter),
        ),
        SoundTitleErrorCode::InvalidInput,
    )?;
    assert_error_code(
        registry.register(
            StorageAdapterConfig::new(StorageBackend::R2, "bucket-2"),
            Arc::clone(&dyn_adapter),
        ),
        SoundTitleErrorCode::InvalidInput,
    )?;
    assert_error_code(
        registry.register(
            StorageAdapterConfig::new(StorageBackend::S3, " "),
            Arc::clone(&dyn_adapter),
        ),
        SoundTitleErrorCode::InvalidInput,
    )?;
    let mut empty_endpoint = StorageAdapterConfig::new(StorageBackend::S3, "bucket-3");
    empty_endpoint.endpoint = Some(" ".to_owned());
    assert_error_code(
        registry.register(empty_endpoint, Arc::clone(&dyn_adapter)),
        SoundTitleErrorCode::InvalidInput,
    )?;

    let clock = Arc::new(ManualClock::new(90_000));
    let mut queue = SqliteUploadQueue::open_with_clock(&db_root, registry, test_policy(), clock)?;
    queue.enqueue_job(make_job(
        "job-s3",
        StorageBackend::S3,
        "obj-s3",
        &source,
        content,
    ))?;
    queue.enqueue_job(make_job(
        "job-r2",
        StorageBackend::R2,
        "obj-r2",
        &source,
        content,
    ))?;
    queue.enqueue_job(make_job(
        "job-shared",
        StorageBackend::SharedDirectory,
        "obj-shared",
        &source,
        content,
    ))?;

    let r2_error = assert_error_code(
        queue.resume_job("job-r2"),
        SoundTitleErrorCode::StorageFailure,
    )?;
    assert!(!r2_error.retryable);
    let shared_error = assert_error_code(
        queue.resume_job("job-shared"),
        SoundTitleErrorCode::StorageFailure,
    )?;
    assert!(!shared_error.retryable);
    let r2_record = queue.get_job("job-r2")?.ok_or_else(test_error)?;
    assert_status(&r2_record.status, &UploadStatus::Queued)?;
    assert_eq!(r2_record.job.offset_bytes, 0);
    assert_eq!(r2_record.job.attempt, 0);

    queue.resume_job("job-s3")?;
    queue.upload_next_chunk("job-s3", 1024)?;
    queue.finalize_upload("job-s3")?;
    let db_bytes = read_file(queue.database_path())?;
    assert!(!db_bytes
        .windows(b"bucket-marker-value".len())
        .any(|window| window == b"bucket-marker-value"));
    assert!(!db_bytes
        .windows(b"endpoint-marker".len())
        .any(|window| window == b"endpoint-marker"));
    cleanup(&base)?;
    Ok(())
}

#[test]
fn concurrent_enqueues_are_idempotent_and_single_row() -> Result<(), SoundTitleError> {
    let base = unique_dir("concurrent")?;
    let db_root = base.join("queue");
    let source = base.join("recording.bin");
    let content = b"concurrent enqueue content";
    write_file(&source, content)?;
    let adapter = Arc::new(MemoryAdapter::new(StorageBackend::S3));
    let clock = Arc::new(ManualClock::new(110_000));
    let policy = test_policy();
    let job = make_job(
        "job-concurrent",
        StorageBackend::S3,
        "obj-c",
        &source,
        content,
    );

    let mut queues = Vec::new();
    for _ in 0..8 {
        let registry = registry_for(StorageBackend::S3, Arc::clone(&adapter))?;
        queues.push(SqliteUploadQueue::open_with_clock(
            &db_root,
            registry,
            policy,
            Arc::clone(&clock),
        )?);
    }
    let barrier = Arc::new(Barrier::new(8));
    let mut handles = Vec::new();
    for mut queue in queues {
        let job = job.clone();
        let barrier = Arc::clone(&barrier);
        handles.push(thread::spawn(move || {
            barrier.wait();
            queue.enqueue_job(job)
        }));
    }
    for handle in handles {
        let result = handle.join().map_err(|_| test_error())?;
        assert_eq!(result?, "job-concurrent");
    }

    let registry = registry_for(StorageBackend::S3, Arc::clone(&adapter))?;
    let queue = SqliteUploadQueue::open_with_clock(&db_root, registry, policy, clock)?;
    let record = queue.get_job("job-concurrent")?.ok_or_else(test_error)?;
    assert_status(&record.status, &UploadStatus::Queued)?;
    assert_eq!(record.job.offset_bytes, 0);
    let connection =
        Connection::open(db_root.join("upload_queue.sqlite3")).map_err(|_| test_error())?;
    let count: i64 = connection
        .query_row(
            "SELECT COUNT(*) FROM upload_jobs WHERE job_id = ?1",
            params!["job-concurrent"],
            |row| row.get(0),
        )
        .map_err(|_| test_error())?;
    assert_eq!(count, 1);
    cleanup(&base)?;
    Ok(())
}

#[test]
fn db_root_is_private_and_unsafe_paths_are_rejected() -> Result<(), SoundTitleError> {
    let base = unique_dir("perm")?;
    let db_root = base.join("nested").join("queue");
    let adapter = Arc::new(MemoryAdapter::new(StorageBackend::S3));
    let policy = test_policy();
    let clock = Arc::new(ManualClock::new(120_000));
    let queue = SqliteUploadQueue::open_with_clock(
        &db_root,
        registry_for(StorageBackend::S3, Arc::clone(&adapter))?,
        policy,
        Arc::clone(&clock),
    )?;
    assert_eq!(
        fs::metadata(&db_root)
            .map_err(|_| test_error())?
            .permissions()
            .mode()
            & 0o777,
        0o700
    );
    assert_eq!(
        fs::metadata(queue.database_path())
            .map_err(|_| test_error())?
            .permissions()
            .mode()
            & 0o777,
        0o600
    );
    drop(queue);

    fs::set_permissions(&db_root, fs::Permissions::from_mode(0o755)).map_err(|_| test_error())?;
    fs::set_permissions(
        db_root.join("upload_queue.sqlite3"),
        fs::Permissions::from_mode(0o644),
    )
    .map_err(|_| test_error())?;
    let queue = SqliteUploadQueue::open_with_clock(
        &db_root,
        registry_for(StorageBackend::S3, Arc::clone(&adapter))?,
        policy,
        Arc::clone(&clock),
    )?;
    assert_eq!(
        fs::metadata(&db_root)
            .map_err(|_| test_error())?
            .permissions()
            .mode()
            & 0o777,
        0o700
    );
    assert_eq!(
        fs::metadata(queue.database_path())
            .map_err(|_| test_error())?
            .permissions()
            .mode()
            & 0o777,
        0o600
    );
    drop(queue);

    let relative = SqliteUploadQueue::open_with_clock(
        Path::new("relative-upload-queue"),
        registry_for(StorageBackend::S3, Arc::clone(&adapter))?,
        policy,
        Arc::clone(&clock),
    );
    assert_error_code(relative, SoundTitleErrorCode::InvalidInput)?;

    let real_dir = base.join("real");
    fs::create_dir_all(&real_dir).map_err(|_| test_error())?;
    let link_dir = base.join("link");
    symlink(&real_dir, &link_dir).map_err(|_| test_error())?;
    let linked = SqliteUploadQueue::open_with_clock(
        &link_dir,
        registry_for(StorageBackend::S3, Arc::clone(&adapter))?,
        policy,
        Arc::clone(&clock),
    );
    assert_error_code(linked, SoundTitleErrorCode::InvalidInput)?;

    let file_root = base.join("not-a-dir");
    write_file(&file_root, b"x")?;
    let file_result = SqliteUploadQueue::open_with_clock(
        &file_root,
        registry_for(StorageBackend::S3, Arc::clone(&adapter))?,
        policy,
        Arc::clone(&clock),
    );
    assert_error_code(file_result, SoundTitleErrorCode::InvalidInput)?;

    let bad_policy = SqliteUploadQueue::open_with_clock(
        base.join("bad-policy"),
        registry_for(StorageBackend::S3, Arc::clone(&adapter))?,
        RetryPolicy {
            max_attempts: 0,
            base_delay_ms: 10,
            max_delay_ms: 10,
        },
        Arc::clone(&clock),
    );
    assert_error_code(bad_policy, SoundTitleErrorCode::InvalidInput)?;

    let symlink_db_root = base.join("symlink-db");
    fs::create_dir_all(&symlink_db_root).map_err(|_| test_error())?;
    let target = base.join("target.sqlite3");
    write_file(&target, b"")?;
    symlink(&target, symlink_db_root.join("upload_queue.sqlite3")).map_err(|_| test_error())?;
    let symlink_db = SqliteUploadQueue::open_with_clock(
        &symlink_db_root,
        registry_for(StorageBackend::S3, Arc::clone(&adapter))?,
        policy,
        Arc::clone(&clock),
    );
    assert_error_code(symlink_db, SoundTitleErrorCode::InvalidInput)?;
    cleanup(&base)?;
    Ok(())
}

#[test]
fn adapter_failure_schedules_retry_without_advancing_offset() -> Result<(), SoundTitleError> {
    let base = unique_dir("adapter-fail")?;
    let db_root = base.join("queue");
    let source = base.join("recording.bin");
    let content = b"adapter failure payload";
    write_file(&source, content)?;
    let adapter = Arc::new(MemoryAdapter::new(StorageBackend::S3));
    adapter.set_fail_uploads(true);
    let clock = Arc::new(ManualClock::new(130_000));
    let policy = test_policy();
    let mut queue = SqliteUploadQueue::open_with_clock(
        &db_root,
        registry_for(StorageBackend::S3, Arc::clone(&adapter))?,
        policy,
        Arc::clone(&clock),
    )?;
    queue.enqueue_job(make_job(
        "job-fail",
        StorageBackend::S3,
        "obj-fail",
        &source,
        content,
    ))?;
    queue.resume_job("job-fail")?;
    let error = assert_error_code(
        queue.upload_next_chunk("job-fail", 8),
        SoundTitleErrorCode::StorageFailure,
    )?;
    assert!(error.retryable);
    let record = queue.get_job("job-fail")?.ok_or_else(test_error)?;
    assert_status(&record.status, &UploadStatus::Failed)?;
    assert_eq!(record.job.offset_bytes, 0);
    assert_eq!(record.job.attempt, 1);
    assert_eq!(record.next_retry_ms, Some(131_000));
    assert!(!record.verified);
    assert!(source.exists());
    let early = assert_error_code(
        queue.resume_job("job-fail"),
        SoundTitleErrorCode::QueueFailure,
    )?;
    assert!(early.retryable);
    adapter.set_fail_uploads(false);
    clock.advance(1_000);
    queue.resume_job("job-fail")?;
    assert_eq!(queue.upload_next_chunk("job-fail", 8)?, 8);
    cleanup(&base)?;
    Ok(())
}
