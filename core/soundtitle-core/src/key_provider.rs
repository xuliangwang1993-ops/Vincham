#![allow(dead_code)]
//! Private platform key provider abstraction (Engineering Errata E4).
//!
//! Only private traits and private implementations live here. Public FFI signatures
//! are never modified by this module.

use std::collections::HashMap;
use std::sync::Mutex;

use sha2::{Digest, Sha256};
use zeroize::Zeroizing;

use crate::error::{SoundTitleError, SoundTitleErrorCode};

pub(crate) trait SecretProvider: Send + Sync {
    fn is_available(&self) -> bool;
    fn derive_key(&self, purpose: &str) -> Result<Zeroizing<[u8; 32]>, SoundTitleError>;
}

/// Platform-injected secret provider backed by a 32-byte master key unwrapped from
/// Android Keystore / iOS Keychain (or an in-memory test key).
///
/// Key material is held in `Zeroizing<[u8; 32]>` and derived per purpose via SHA-256
/// domain separation so voiceprint encryption and Gate token HMAC never share raw key bytes.
pub(crate) struct InMemorySecretProvider {
    master_key: Zeroizing<[u8; 32]>,
    derived_cache: Mutex<HashMap<String, Zeroizing<[u8; 32]>>>,
}

impl InMemorySecretProvider {
    pub(crate) fn from_master_key(mut master_key: [u8; 32]) -> Result<Self, SoundTitleError> {
        if master_key.iter().all(|&b| b == 0) {
            return Err(provider_unavailable());
        }
        let wrapped = Zeroizing::new(master_key);
        master_key.fill(0);
        Ok(Self {
            master_key: wrapped,
            derived_cache: Mutex::new(HashMap::new()),
        })
    }
}

impl SecretProvider for InMemorySecretProvider {
    fn is_available(&self) -> bool {
        true
    }

    fn derive_key(&self, purpose: &str) -> Result<Zeroizing<[u8; 32]>, SoundTitleError> {
        if purpose.trim().is_empty() {
            return Err(provider_unavailable());
        }
        let mut cache = self
            .derived_cache
            .lock()
            .map_err(|_| provider_unavailable())?;
        if let Some(existing) = cache.get(purpose) {
            return Ok(existing.clone());
        }
        let mut hasher = Sha256::new();
        hasher.update(b"soundtitle.secret_provider.v1:");
        hasher.update(purpose.as_bytes());
        hasher.update(b":");
        hasher.update(self.master_key.as_slice());
        let digest = hasher.finalize();
        let mut derived = [0u8; 32];
        derived.copy_from_slice(&digest);
        let wrapped = Zeroizing::new(derived);
        cache.insert(purpose.to_owned(), wrapped.clone());
        Ok(wrapped)
    }
}

#[allow(dead_code)]
pub(crate) struct UnavailableSecretProvider;

impl SecretProvider for UnavailableSecretProvider {
    fn is_available(&self) -> bool {
        false
    }

    fn derive_key(&self, _purpose: &str) -> Result<Zeroizing<[u8; 32]>, SoundTitleError> {
        Err(provider_unavailable())
    }
}

fn provider_unavailable() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::PermissionDenied,
        message: "ffi requires trusted capture and secure storage".to_owned(),
        retryable: false,
    }
}
