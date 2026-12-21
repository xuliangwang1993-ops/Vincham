use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[repr(u16)]
pub enum SoundTitleErrorCode {
    InvalidInput = 1001,
    CryptoFailure = 1002,
    KeyNotReady = 1003,
    RedKeyRestricted = 1004,
    VoiceRejected = 1005,
    SemanticPasswordRejected = 1006,
    ChallengeExpired = 1007,
    ChallengeReplay = 1008,
    EchoContamination = 1009,
    AuditChainInvalid = 1010,
    QueueFailure = 1011,
    StorageFailure = 1012,
    ProviderFailure = 1013,
    PermissionDenied = 1014,
    Internal = 1999,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct SoundTitleError {
    pub code: SoundTitleErrorCode,
    pub message: String,
    pub retryable: bool,
}
