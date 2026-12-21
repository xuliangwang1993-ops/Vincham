use serde::{Deserialize, Serialize};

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
