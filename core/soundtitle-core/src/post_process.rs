use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PostProcessRequest {
    pub protocol_version: String, // "1.0"
    pub recording_id: String,
    pub input_object_key: String,
    pub output_object_key: String,
    pub provider: String,
    pub operation: String,
    pub parameters: serde_json::Value,
    pub callback_url: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub enum PostProcessState {
    Submitted,
    Running,
    Succeeded,
    Failed,
    Cancelled,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PostProcessJob {
    pub job_id: String,
    pub provider: String,
    pub operation: String,
    pub state: PostProcessState,
    pub progress: u8,
    pub output_object_key: Option<String>,
    pub error_code: Option<String>,
    pub updated_at_ms: i64,
}

pub trait PostProcessProvider: Send + Sync {
    fn submit(
        &self,
        request: PostProcessRequest,
    ) -> Result<PostProcessJob, crate::error::SoundTitleError>;

    fn poll(&self, job_id: &str) -> Result<PostProcessJob, crate::error::SoundTitleError>;

    fn cancel(&self, job_id: &str) -> Result<(), crate::error::SoundTitleError>;
}

pub trait TrueSpectralClient: PostProcessProvider {}
