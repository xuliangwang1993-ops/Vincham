use std::collections::HashMap;
use std::sync::Arc;
use std::time::{SystemTime, UNIX_EPOCH};

use aes_gcm::{
    aead::{Aead, KeyInit, Payload},
    Aes256Gcm, Nonce,
};
use base64::{engine::general_purpose::STANDARD, Engine as _};
use rand::rngs::OsRng;
use rand::RngCore;
use scrypt::Params;
use serde::{Deserialize, Serialize};
use subtle::ConstantTimeEq;
use zeroize::{Zeroize, Zeroizing};

use crate::error::{SoundTitleError, SoundTitleErrorCode};

pub(crate) trait SecretProvider: Send + Sync {
    fn get_key(&self, key_id: &str) -> Result<Zeroizing<[u8; 32]>, SoundTitleError>;
}

#[derive(Default)]
struct MemorySecretProvider {
    keys: HashMap<String, [u8; 32]>,
}

impl MemorySecretProvider {
    fn insert(&mut self, key_id: impl Into<String>, key: [u8; 32]) {
        self.keys.insert(key_id.into(), key);
    }
}

impl SecretProvider for MemorySecretProvider {
    fn get_key(&self, key_id: &str) -> Result<Zeroizing<[u8; 32]>, SoundTitleError> {
        match self.keys.get(key_id) {
            Some(key) => Ok(Zeroizing::new(*key)),
            None => Err(SoundTitleError {
                code: SoundTitleErrorCode::KeyNotReady,
                message: "required credential is unavailable".to_owned(),
                retryable: false,
            }),
        }
    }
}

impl Drop for MemorySecretProvider {
    fn drop(&mut self) {
        for key in self.keys.values_mut() {
            key.zeroize();
        }
    }
}

const VOICEPRINT_ALGORITHM: &str = "AES-256-GCM";
const SCRYPT_ALGORITHM: &str = "scrypt";
const NONCE_LEN: usize = 12;
const SALT_LEN: usize = 16;
const SCRYPT_OUT_LEN: usize = 32;
const SCRYPT_LOG_N: u8 = 15;
const SCRYPT_N: u64 = 1u64 << SCRYPT_LOG_N;
const SCRYPT_R: u32 = 8;
const SCRYPT_P: u32 = 1;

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

pub struct AesGcmCryptoVault {
    provider: Arc<dyn SecretProvider>,
}

impl AesGcmCryptoVault {
    pub fn in_memory(key_id: impl Into<String>, key: [u8; 32]) -> Self {
        let mut provider = MemorySecretProvider::default();
        provider.insert(key_id, key);
        Self::with_secret_provider(Arc::new(provider))
    }

    pub(crate) fn with_secret_provider(provider: Arc<dyn SecretProvider>) -> Self {
        Self { provider }
    }
}

impl CryptoVault for AesGcmCryptoVault {
    fn encrypt_voiceprint(
        &self,
        key_id: &str,
        vector: &[u8],
        aad: &[u8],
    ) -> Result<EncryptedVoiceprint, SoundTitleError> {
        if key_id.trim().is_empty() || vector.is_empty() || aad.is_empty() {
            return Err(invalid_input());
        }

        let key = self.provider.get_key(key_id)?;
        let cipher = Aes256Gcm::new_from_slice(&key[..]).map_err(|_| cryptographic_failure())?;
        let nonce_bytes = secure_random::<NONCE_LEN>()?;
        let nonce = Nonce::from_slice(&nonce_bytes);
        let ciphertext = cipher
            .encrypt(nonce, Payload { msg: vector, aad })
            .map_err(|_| cryptographic_failure())?;

        Ok(EncryptedVoiceprint {
            key_id: key_id.to_owned(),
            nonce_b64: STANDARD.encode(nonce_bytes),
            ciphertext_b64: STANDARD.encode(ciphertext),
            aad_b64: STANDARD.encode(aad),
            algorithm: VOICEPRINT_ALGORITHM.to_owned(),
            created_at_ms: current_time_ms(),
        })
    }

    fn verify_voiceprint(
        &self,
        encrypted: &EncryptedVoiceprint,
        vector: &[u8],
    ) -> Result<bool, SoundTitleError> {
        if vector.is_empty() {
            return Err(invalid_input());
        }
        if encrypted.key_id.trim().is_empty()
            || encrypted.algorithm != VOICEPRINT_ALGORITHM
            || encrypted.nonce_b64.is_empty()
            || encrypted.ciphertext_b64.is_empty()
            || encrypted.aad_b64.is_empty()
        {
            return Err(cryptographic_failure());
        }

        let nonce_bytes = decode_base64(&encrypted.nonce_b64)?;
        if nonce_bytes.len() != NONCE_LEN {
            return Err(cryptographic_failure());
        }
        let ciphertext = decode_base64(&encrypted.ciphertext_b64)?;
        if ciphertext.is_empty() {
            return Err(cryptographic_failure());
        }
        let aad = decode_base64(&encrypted.aad_b64)?;
        let key = self.provider.get_key(&encrypted.key_id)?;
        let cipher = Aes256Gcm::new_from_slice(&key[..]).map_err(|_| cryptographic_failure())?;
        let nonce = Nonce::from_slice(&nonce_bytes);

        match cipher.decrypt(
            nonce,
            Payload {
                msg: &ciphertext,
                aad: &aad,
            },
        ) {
            Ok(mut plaintext) => {
                let matches =
                    plaintext.len() == vector.len() && bool::from(plaintext.ct_eq(vector));
                plaintext.zeroize();
                Ok(matches)
            }
            Err(_) => Ok(false),
        }
    }

    fn hash_semantic_password(
        &self,
        password: &str,
    ) -> Result<SemanticPasswordHash, SoundTitleError> {
        if password.is_empty() {
            return Err(invalid_input());
        }

        let salt = secure_random::<SALT_LEN>()?;
        let params = scrypt_params()?;
        let mut output = [0u8; SCRYPT_OUT_LEN];
        if scrypt::scrypt(password.as_bytes(), &salt, &params, &mut output).is_err() {
            output.zeroize();
            return Err(cryptographic_failure());
        }
        let hash_b64 = STANDARD.encode(output);
        output.zeroize();

        Ok(SemanticPasswordHash {
            salt_b64: STANDARD.encode(salt),
            hash_b64,
            n: SCRYPT_N,
            r: SCRYPT_R,
            p: SCRYPT_P,
            algorithm: SCRYPT_ALGORITHM.to_owned(),
        })
    }

    fn verify_semantic_password(
        &self,
        password: &str,
        hash: &SemanticPasswordHash,
    ) -> Result<bool, SoundTitleError> {
        if password.is_empty() {
            return Err(invalid_input());
        }
        if hash.algorithm != SCRYPT_ALGORITHM
            || hash.n != SCRYPT_N
            || hash.r != SCRYPT_R
            || hash.p != SCRYPT_P
        {
            return Err(cryptographic_failure());
        }

        let salt = decode_base64(&hash.salt_b64)?;
        if salt.len() != SALT_LEN {
            return Err(cryptographic_failure());
        }
        let mut expected = decode_base64(&hash.hash_b64)?;
        if expected.len() != SCRYPT_OUT_LEN {
            expected.zeroize();
            return Err(cryptographic_failure());
        }

        let params = scrypt_params()?;
        let mut actual = [0u8; SCRYPT_OUT_LEN];
        if scrypt::scrypt(password.as_bytes(), &salt, &params, &mut actual).is_err() {
            actual.zeroize();
            expected.zeroize();
            return Err(cryptographic_failure());
        }

        let matches = bool::from(actual.as_slice().ct_eq(expected.as_slice()));
        actual.zeroize();
        expected.zeroize();
        Ok(matches)
    }
}

fn invalid_input() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::InvalidInput,
        message: "invalid input".to_owned(),
        retryable: false,
    }
}

fn cryptographic_failure() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::CryptoFailure,
        message: "cryptographic operation failed".to_owned(),
        retryable: false,
    }
}

fn decode_base64(value: &str) -> Result<Vec<u8>, SoundTitleError> {
    STANDARD.decode(value).map_err(|_| cryptographic_failure())
}

fn secure_random<const N: usize>() -> Result<[u8; N], SoundTitleError> {
    let mut bytes = [0u8; N];
    let mut rng = OsRng;
    rng.try_fill_bytes(&mut bytes)
        .map_err(|_| cryptographic_failure())?;
    Ok(bytes)
}

fn scrypt_params() -> Result<Params, SoundTitleError> {
    Params::new(SCRYPT_LOG_N, SCRYPT_R, SCRYPT_P, SCRYPT_OUT_LEN)
        .map_err(|_| cryptographic_failure())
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
