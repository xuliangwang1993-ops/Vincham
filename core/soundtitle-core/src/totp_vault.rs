//! Encrypted-at-rest store for TOTP accounts.
//!
//! Account secrets are sealed with AES-256-GCM under a 32-byte vault key that
//! is held only by the platform secure store (iOS Keychain / Android Keystore).
//! The vault key is never written to disk by this crate. Each sealed secret is
//! bound to the installation, the account id and its metadata through AAD, so
//! swapped rows, a foreign installation or a wrong key all fail closed.
//!
//! What this does not detect: deleting the whole database file, or rolling the
//! app's private data back to an older copy. That needs an external anchor.

use std::collections::HashMap;
use std::fs;
#[cfg(unix)]
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt, PermissionsExt};
use std::path::{Component, Path, PathBuf};
use std::time::Duration;

use aes_gcm::aead::{Aead, KeyInit, Payload};
use aes_gcm::{Aes256Gcm, Nonce};
use rand::rngs::OsRng;
use rand::RngCore;
use rusqlite::{params, Connection, OpenFlags, OptionalExtension, Row, TransactionBehavior};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use subtle::ConstantTimeEq;
use zeroize::Zeroizing;

use crate::error::{SoundTitleError, SoundTitleErrorCode};
use crate::totp::{OtpAlgorithm, ReadProgress, TotpAccount, TotpReader};

const TOTP_DB_FILE: &str = "soundtitle_totp.sqlite3";
const VAULT_VERSION: i64 = 1;
const NONCE_LEN: usize = 12;
const KEY_LEN: usize = 32;
const CHECK_PLAINTEXT: &[u8] = b"soundtitle.totp.vault.check.v1";
const DOMAIN_CHECK: &[u8] = b"soundtitle.totp.check.v1";
const DOMAIN_SECRET: &[u8] = b"soundtitle.totp.secret.v1";

const SCHEMA: &str = "CREATE TABLE IF NOT EXISTS totp_vault_meta ( \
    id INTEGER PRIMARY KEY CHECK (id = 1), \
    version INTEGER NOT NULL, \
    key_id TEXT NOT NULL, \
    install_hash TEXT NOT NULL, \
    check_nonce BLOB NOT NULL, \
    check_ciphertext BLOB NOT NULL); \
CREATE TABLE IF NOT EXISTS totp_accounts ( \
    account_id TEXT PRIMARY KEY NOT NULL, \
    issuer TEXT NOT NULL, \
    label TEXT NOT NULL, \
    algorithm TEXT NOT NULL, \
    digits INTEGER NOT NULL, \
    period_ms INTEGER NOT NULL, \
    secret_nonce BLOB NOT NULL, \
    secret_ciphertext BLOB NOT NULL, \
    created_at_ms INTEGER NOT NULL, \
    last_used_step INTEGER, \
    UNIQUE(issuer, label));";

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct TotpAccountSummary {
    pub account_id: String,
    pub issuer: String,
    pub label: String,
    pub algorithm: String,
    pub digits: u32,
    pub period_ms: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct TotpCode {
    pub account_id: String,
    pub code: String,
    pub remaining_ms: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct TotpReadResult {
    pub account_id: String,
    /// One of `matched`, `complete`, `mismatch`, `expired`.
    pub status: String,
    pub matched: u32,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct TotpVaultStatus {
    pub account_count: u32,
}

/// Read-only snapshot of the TOTP policy posture. No authorization is granted.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct TotpPolicyStatus {
    pub vault_open: bool,
    pub account_count: u32,
    pub red_key_requires_biometric: bool,
    pub green_key_requires_voiceprint: bool,
    pub production_authorization_enabled: bool,
}

pub struct TotpVault {
    connection: Connection,
    key: Zeroizing<[u8; KEY_LEN]>,
    key_id: String,
    install_hash: String,
    readers: HashMap<String, TotpReader>,
}

impl std::fmt::Debug for TotpVault {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("TotpVault([redacted])")
    }
}

struct StoredAccount {
    account_id: String,
    issuer: String,
    label: String,
    algorithm: String,
    digits: i64,
    period_ms: i64,
    nonce: Vec<u8>,
    ciphertext: Vec<u8>,
    last_used_step: Option<i64>,
}

impl TotpVault {
    /// Opens (or creates) the vault and proves the key matches it.
    pub fn open(
        root: &Path,
        device_id: &str,
        key_id: &str,
        key: &[u8; KEY_LEN],
    ) -> Result<Self, SoundTitleError> {
        if device_id.trim().is_empty() || key_id.trim().is_empty() {
            return Err(invalid("invalid totp vault identity"));
        }
        let db_path = prepare_db_path(root)?;
        let connection = Connection::open_with_flags(
            &db_path,
            OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_CREATE,
        )
        .map_err(|_| storage_failure())?;
        connection
            .busy_timeout(Duration::from_secs(5))
            .map_err(|_| storage_failure())?;
        connection
            .execute_batch(
                "PRAGMA journal_mode=DELETE; PRAGMA synchronous=FULL; PRAGMA foreign_keys=ON;",
            )
            .map_err(|_| storage_failure())?;
        connection
            .execute_batch(SCHEMA)
            .map_err(|_| storage_failure())?;
        #[cfg(unix)]
        fs::set_permissions(&db_path, fs::Permissions::from_mode(0o600))
            .map_err(|_| storage_failure())?;
        let mut vault = Self {
            connection,
            key: Zeroizing::new(*key),
            key_id: key_id.to_owned(),
            install_hash: install_hash(device_id),
            readers: HashMap::new(),
        };
        vault.ensure_meta()?;
        vault.verify_all_secrets()?;
        Ok(vault)
    }

    fn ensure_meta(&mut self) -> Result<(), SoundTitleError> {
        let existing = self
            .connection
            .query_row(
                "SELECT version, key_id, install_hash, check_nonce, check_ciphertext \
                 FROM totp_vault_meta WHERE id = 1",
                [],
                |row| {
                    Ok((
                        row.get::<_, i64>(0)?,
                        row.get::<_, String>(1)?,
                        row.get::<_, String>(2)?,
                        row.get::<_, Vec<u8>>(3)?,
                        row.get::<_, Vec<u8>>(4)?,
                    ))
                },
            )
            .optional()
            .map_err(|_| storage_failure())?;
        if let Some((version, key_id, stored_hash, nonce, ciphertext)) = existing {
            if version != VAULT_VERSION || key_id != self.key_id || stored_hash != self.install_hash
            {
                return Err(permission_denied(
                    "totp vault belongs to a different installation",
                ));
            }
            let aad = length_prefixed(&[
                DOMAIN_CHECK,
                self.install_hash.as_bytes(),
                self.key_id.as_bytes(),
            ]);
            let plaintext =
                unseal(&self.key, &nonce, &ciphertext, &aad).ok_or_else(key_mismatch)?;
            let matches = plaintext.len() == CHECK_PLAINTEXT.len()
                && bool::from(plaintext.ct_eq(CHECK_PLAINTEXT));
            if !matches {
                return Err(key_mismatch());
            }
            return Ok(());
        }
        let accounts: i64 = self
            .connection
            .query_row("SELECT COUNT(*) FROM totp_accounts", [], |row| row.get(0))
            .map_err(|_| storage_failure())?;
        if accounts != 0 {
            return Err(corrupt());
        }
        let aad = length_prefixed(&[
            DOMAIN_CHECK,
            self.install_hash.as_bytes(),
            self.key_id.as_bytes(),
        ]);
        let (nonce, ciphertext) = seal(&self.key, CHECK_PLAINTEXT, &aad)?;
        self.connection
            .execute(
                "INSERT INTO totp_vault_meta(id, version, key_id, install_hash, check_nonce, check_ciphertext) \
                 VALUES (1, ?1, ?2, ?3, ?4, ?5)",
                params![VAULT_VERSION, self.key_id, self.install_hash, nonce, ciphertext],
            )
            .map_err(|_| storage_failure())?;
        Ok(())
    }

    /// Every stored secret must still open; otherwise the vault is treated as damaged.
    fn verify_all_secrets(&self) -> Result<(), SoundTitleError> {
        let mut statement = self
            .connection
            .prepare(
                "SELECT account_id, issuer, label, algorithm, digits, period_ms, \
                 secret_nonce, secret_ciphertext, last_used_step FROM totp_accounts",
            )
            .map_err(|_| storage_failure())?;
        let rows = statement
            .query_map([], stored_from_row)
            .map_err(|_| storage_failure())?;
        for row in rows {
            let stored = row.map_err(|_| storage_failure())?;
            let _ = self.decrypt_account(&stored)?;
        }
        Ok(())
    }

    fn decrypt_account(&self, stored: &StoredAccount) -> Result<TotpAccount, SoundTitleError> {
        let algorithm = OtpAlgorithm::from_name(&stored.algorithm).ok_or_else(corrupt)?;
        let digits = u32::try_from(stored.digits).map_err(|_| corrupt())?;
        let aad = secret_aad(
            &self.install_hash,
            &stored.account_id,
            &stored.issuer,
            &stored.label,
            &stored.algorithm,
            stored.digits,
            stored.period_ms,
        );
        let secret =
            unseal(&self.key, &stored.nonce, &stored.ciphertext, &aad).ok_or_else(corrupt)?;
        TotpAccount::from_parts(
            stored.issuer.clone(),
            stored.label.clone(),
            secret,
            algorithm,
            digits,
            stored.period_ms,
        )
        .map_err(|_| corrupt())
    }

    fn load_account(&self, account_id: &str) -> Result<StoredAccount, SoundTitleError> {
        self.connection
            .query_row(
                "SELECT account_id, issuer, label, algorithm, digits, period_ms, \
                 secret_nonce, secret_ciphertext, last_used_step FROM totp_accounts \
                 WHERE account_id = ?1",
                params![account_id],
                stored_from_row,
            )
            .optional()
            .map_err(|_| storage_failure())?
            .ok_or_else(|| invalid("unknown totp account"))
    }

    pub fn account_count(&self) -> Result<u32, SoundTitleError> {
        let count: i64 = self
            .connection
            .query_row("SELECT COUNT(*) FROM totp_accounts", [], |row| row.get(0))
            .map_err(|_| storage_failure())?;
        u32::try_from(count).map_err(|_| storage_failure())
    }

    /// Imports an `otpauth://` URI. Importing the same issuer and label again
    /// replaces its secret with the new one and keeps the account id.
    pub fn import_account(
        &mut self,
        uri: &str,
        now_ms: i64,
    ) -> Result<TotpAccountSummary, SoundTitleError> {
        if now_ms < 0 {
            return Err(invalid("invalid clock value"));
        }
        let account = TotpAccount::from_otpauth_uri(uri)?;
        let existing: Option<String> = self
            .connection
            .query_row(
                "SELECT account_id FROM totp_accounts WHERE issuer = ?1 AND label = ?2",
                params![&account.issuer, &account.label],
                |row| row.get(0),
            )
            .optional()
            .map_err(|_| storage_failure())?;
        let account_id = existing.unwrap_or_default();
        if !account_id.is_empty() {
            let aad = secret_aad(
                &self.install_hash,
                &account_id,
                &account.issuer,
                &account.label,
                account.algorithm.name(),
                i64::from(account.digits),
                account.period_ms,
            );
            let (nonce, ciphertext) = seal(&self.key, account.secret.as_slice(), &aad)?;
            self.connection
                .execute(
                    "UPDATE totp_accounts SET algorithm = ?1, digits = ?2, period_ms = ?3, \
                     secret_nonce = ?4, secret_ciphertext = ?5, last_used_step = NULL \
                     WHERE account_id = ?6",
                    params![
                        account.algorithm.name(),
                        i64::from(account.digits),
                        account.period_ms,
                        nonce,
                        ciphertext,
                        &account_id
                    ],
                )
                .map_err(|_| storage_failure())?;
            self.readers.remove(&account_id);
            return Ok(summary_for(&account_id, &account));
        }
        let account_id = random_account_id()?;
        let aad = secret_aad(
            &self.install_hash,
            &account_id,
            &account.issuer,
            &account.label,
            account.algorithm.name(),
            i64::from(account.digits),
            account.period_ms,
        );
        let (nonce, ciphertext) = seal(&self.key, account.secret.as_slice(), &aad)?;
        let tx = self
            .connection
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(|_| storage_failure())?;
        tx.execute(
            "INSERT INTO totp_accounts(account_id, issuer, label, algorithm, digits, period_ms, \
             secret_nonce, secret_ciphertext, created_at_ms, last_used_step) \
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, NULL)",
            params![
                &account_id,
                &account.issuer,
                &account.label,
                account.algorithm.name(),
                i64::from(account.digits),
                account.period_ms,
                nonce,
                ciphertext,
                now_ms
            ],
        )
        .map_err(|_| storage_failure())?;
        tx.commit().map_err(|_| storage_failure())?;
        Ok(summary_for(&account_id, &account))
    }

    pub fn list_accounts(&self) -> Result<Vec<TotpAccountSummary>, SoundTitleError> {
        let mut statement = self
            .connection
            .prepare(
                "SELECT account_id, issuer, label, algorithm, digits, period_ms \
                 FROM totp_accounts ORDER BY created_at_ms, account_id",
            )
            .map_err(|_| storage_failure())?;
        let rows = statement
            .query_map([], |row| {
                Ok(TotpAccountSummary {
                    account_id: row.get(0)?,
                    issuer: row.get(1)?,
                    label: row.get(2)?,
                    algorithm: row.get(3)?,
                    digits: row.get(4)?,
                    period_ms: row.get(5)?,
                })
            })
            .map_err(|_| storage_failure())?;
        let mut accounts = Vec::new();
        for row in rows {
            accounts.push(row.map_err(|_| storage_failure())?);
        }
        Ok(accounts)
    }

    pub fn show_code(
        &mut self,
        account_id: &str,
        now_ms: i64,
    ) -> Result<TotpCode, SoundTitleError> {
        let stored = self.load_account(account_id)?;
        let account = self.decrypt_account(&stored)?;
        let mut reader = TotpReader::with_last_used_step(account, stored.last_used_step);
        let shown = reader.show(now_ms)?;
        self.readers.insert(account_id.to_owned(), reader);
        Ok(TotpCode {
            account_id: account_id.to_owned(),
            code: shown.code.to_string(),
            remaining_ms: shown.remaining_ms,
        })
    }

    pub fn hear(
        &mut self,
        account_id: &str,
        digit: u8,
        now_ms: i64,
    ) -> Result<TotpReadResult, SoundTitleError> {
        let (progress, step) = {
            let reader = self
                .readers
                .get_mut(account_id)
                .ok_or_else(|| invalid("no code is being read"))?;
            let progress = reader.hear(digit, now_ms)?;
            (progress, reader.last_used_step())
        };
        let (status, matched) = match progress {
            ReadProgress::Matched(matched) => (
                "matched",
                u32::try_from(matched).map_err(|_| invalid("invalid count"))?,
            ),
            ReadProgress::Complete => {
                self.readers.remove(account_id);
                if let Some(step) = step {
                    self.connection
                        .execute(
                            "UPDATE totp_accounts SET last_used_step = ?1 \
                             WHERE account_id = ?2 AND (last_used_step IS NULL OR last_used_step < ?1)",
                            params![step, account_id],
                        )
                        .map_err(|_| storage_failure())?;
                }
                ("complete", 0)
            }
            ReadProgress::Mismatch => {
                self.readers.remove(account_id);
                ("mismatch", 0)
            }
            ReadProgress::Expired => {
                self.readers.remove(account_id);
                ("expired", 0)
            }
        };
        Ok(TotpReadResult {
            account_id: account_id.to_owned(),
            status: status.to_owned(),
            matched,
        })
    }

    pub fn remove_account(&mut self, account_id: &str) -> Result<(), SoundTitleError> {
        let removed = self
            .connection
            .execute(
                "DELETE FROM totp_accounts WHERE account_id = ?1",
                params![account_id],
            )
            .map_err(|_| storage_failure())?;
        self.readers.remove(account_id);
        if removed == 0 {
            return Err(invalid("unknown totp account"));
        }
        Ok(())
    }
}

fn stored_from_row(row: &Row<'_>) -> rusqlite::Result<StoredAccount> {
    Ok(StoredAccount {
        account_id: row.get(0)?,
        issuer: row.get(1)?,
        label: row.get(2)?,
        algorithm: row.get(3)?,
        digits: row.get(4)?,
        period_ms: row.get(5)?,
        nonce: row.get(6)?,
        ciphertext: row.get(7)?,
        last_used_step: row.get(8)?,
    })
}

fn summary_for(account_id: &str, account: &TotpAccount) -> TotpAccountSummary {
    TotpAccountSummary {
        account_id: account_id.to_owned(),
        issuer: account.issuer.clone(),
        label: account.label.clone(),
        algorithm: account.algorithm.name().to_owned(),
        digits: account.digits,
        period_ms: account.period_ms,
    }
}

fn prepare_db_path(root: &Path) -> Result<PathBuf, SoundTitleError> {
    if !root.is_absolute() || root.as_os_str().is_empty() {
        return Err(invalid("totp vault path must be absolute"));
    }
    if root.components().any(|c| matches!(c, Component::ParentDir)) {
        return Err(invalid("totp vault path is not allowed"));
    }
    match fs::symlink_metadata(root) {
        Ok(meta) if meta.file_type().is_symlink() || !meta.is_dir() => {
            return Err(invalid("totp vault path is not a directory"));
        }
        Ok(_) => {}
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
            let mut builder = fs::DirBuilder::new();
            builder.recursive(true);
            #[cfg(unix)]
            builder.mode(0o700);
            builder.create(root).map_err(|_| storage_failure())?;
        }
        Err(_) => return Err(storage_failure()),
    }
    #[cfg(unix)]
    fs::set_permissions(root, fs::Permissions::from_mode(0o700)).map_err(|_| storage_failure())?;
    let db_path = root.join(TOTP_DB_FILE);
    match fs::symlink_metadata(&db_path) {
        Ok(meta) if meta.file_type().is_symlink() || !meta.is_file() => {
            return Err(invalid("totp vault file is not allowed"));
        }
        Ok(_) => {}
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
            let mut options = fs::OpenOptions::new();
            options.write(true).create_new(true);
            #[cfg(unix)]
            options.mode(0o600);
            options.open(&db_path).map_err(|_| storage_failure())?;
        }
        Err(_) => return Err(storage_failure()),
    }
    #[cfg(unix)]
    fs::set_permissions(&db_path, fs::Permissions::from_mode(0o600))
        .map_err(|_| storage_failure())?;
    Ok(db_path)
}

fn install_hash(device_id: &str) -> String {
    let mut hasher = Sha256::new();
    hasher.update(b"soundtitle.totp.install.v1");
    hasher.update([0u8]);
    hasher.update(device_id.as_bytes());
    hex(&hasher.finalize())
}

fn secret_aad(
    install_hash: &str,
    account_id: &str,
    issuer: &str,
    label: &str,
    algorithm: &str,
    digits: i64,
    period_ms: i64,
) -> Vec<u8> {
    length_prefixed(&[
        DOMAIN_SECRET,
        install_hash.as_bytes(),
        account_id.as_bytes(),
        issuer.as_bytes(),
        label.as_bytes(),
        algorithm.as_bytes(),
        &digits.to_be_bytes(),
        &period_ms.to_be_bytes(),
    ])
}

fn length_prefixed(parts: &[&[u8]]) -> Vec<u8> {
    let capacity: usize = parts.iter().map(|part| 4 + part.len()).sum();
    let mut out = Vec::with_capacity(capacity);
    for part in parts {
        out.extend_from_slice(&(part.len() as u32).to_be_bytes());
        out.extend_from_slice(part);
    }
    out
}

fn seal(
    key: &[u8; KEY_LEN],
    plaintext: &[u8],
    aad: &[u8],
) -> Result<(Vec<u8>, Vec<u8>), SoundTitleError> {
    let cipher = Aes256Gcm::new_from_slice(&key[..]).map_err(|_| crypto_failure())?;
    let mut nonce_bytes = [0u8; NONCE_LEN];
    let mut rng = OsRng;
    rng.try_fill_bytes(&mut nonce_bytes)
        .map_err(|_| crypto_failure())?;
    let ciphertext = cipher
        .encrypt(
            Nonce::from_slice(&nonce_bytes),
            Payload {
                msg: plaintext,
                aad,
            },
        )
        .map_err(|_| crypto_failure())?;
    Ok((nonce_bytes.to_vec(), ciphertext))
}

fn unseal(
    key: &[u8; KEY_LEN],
    nonce: &[u8],
    ciphertext: &[u8],
    aad: &[u8],
) -> Option<Zeroizing<Vec<u8>>> {
    if nonce.len() != NONCE_LEN || ciphertext.is_empty() {
        return None;
    }
    let cipher = Aes256Gcm::new_from_slice(&key[..]).ok()?;
    match cipher.decrypt(
        Nonce::from_slice(nonce),
        Payload {
            msg: ciphertext,
            aad,
        },
    ) {
        Ok(plaintext) => Some(Zeroizing::new(plaintext)),
        Err(_) => None,
    }
}

fn random_account_id() -> Result<String, SoundTitleError> {
    let mut bytes = [0u8; 16];
    let mut rng = OsRng;
    rng.try_fill_bytes(&mut bytes)
        .map_err(|_| crypto_failure())?;
    Ok(hex(&bytes))
}

fn hex(bytes: &[u8]) -> String {
    const DIGITS: &[u8; 16] = b"0123456789abcdef";
    let mut out = String::with_capacity(bytes.len() * 2);
    for byte in bytes {
        out.push(char::from(DIGITS[usize::from(byte >> 4)]));
        out.push(char::from(DIGITS[usize::from(byte & 0x0f)]));
    }
    out
}

fn invalid(message: &str) -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::InvalidInput,
        message: message.to_owned(),
        retryable: false,
    }
}

fn storage_failure() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::StorageFailure,
        message: "totp vault storage failed".to_owned(),
        retryable: true,
    }
}

fn crypto_failure() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::CryptoFailure,
        message: "totp vault encryption failed".to_owned(),
        retryable: false,
    }
}

fn corrupt() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::CryptoFailure,
        message: "totp vault is damaged".to_owned(),
        retryable: false,
    }
}

fn key_mismatch() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::KeyNotReady,
        message: "totp vault cannot be unlocked with this device key".to_owned(),
        retryable: false,
    }
}

fn permission_denied(message: &str) -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::PermissionDenied,
        message: message.to_owned(),
        retryable: false,
    }
}
