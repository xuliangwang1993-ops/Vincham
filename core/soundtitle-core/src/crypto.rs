use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct EncryptedVoiceprint {
    pub key_id: String,
    pub nonce_b64: String,
    pub ciphertext_b64: String,
    pub aad_b64: String,
    pub algorithm: String, // "AES-256-GCM"
    pub created_at_ms: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SemanticPasswordHash {
    pub salt_b64: String,
    pub hash_b64: String,
    pub n: u64,
    pub r: u32,
    pub p: u32,
    pub algorithm: String, // "scrypt"
}

pub trait CryptoVault: Send + Sync {
    fn encrypt_voiceprint(
        &self,
        key_id: &str,
        vector: &[u8],
        aad: &[u8],
    ) -> Result<EncryptedVoiceprint, crate::error::SoundTitleError>;

    fn verify_voiceprint(
        &self,
        encrypted: &EncryptedVoiceprint,
        vector: &[u8],
    ) -> Result<bool, crate::error::SoundTitleError>;

    fn hash_semantic_password(
        &self,
        password: &str,
    ) -> Result<SemanticPasswordHash, crate::error::SoundTitleError>;

    fn verify_semantic_password(
        &self,
        password: &str,
        hash: &SemanticPasswordHash,
    ) -> Result<bool, crate::error::SoundTitleError>;
}
