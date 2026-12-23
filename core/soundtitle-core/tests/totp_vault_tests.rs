use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};

use soundtitle_core::error::{SoundTitleError, SoundTitleErrorCode};
use soundtitle_core::totp_vault::TotpVault;

type TestResult = Result<(), SoundTitleError>;

const SEED_20: &str = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ";
const SEED_32: &str = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZA";
const KEY: [u8; 32] = [7u8; 32];
const OTHER_KEY: [u8; 32] = [9u8; 32];

fn failure() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::StorageFailure,
        message: "test storage failed".to_owned(),
        retryable: false,
    }
}

fn root() -> PathBuf {
    use std::sync::atomic::{AtomicU64, Ordering};
    static COUNTER: AtomicU64 = AtomicU64::new(0);
    let n = COUNTER.fetch_add(1, Ordering::Relaxed);
    std::env::temp_dir().join(format!("st-totp-vault-{}-{n}", std::process::id()))
}

fn uri(issuer: &str, label: &str, seed: &str) -> String {
    format!("otpauth://totp/{issuer}:{label}?secret={seed}&issuer={issuer}")
}

fn contains(haystack: &[u8], needle: &[u8]) -> bool {
    haystack.windows(needle.len()).any(|w| w == needle)
}

fn code_of(error: Option<SoundTitleError>) -> Option<SoundTitleErrorCode> {
    error.map(|error| error.code)
}

#[test]
fn stores_secrets_encrypted_and_survives_reopen() -> TestResult {
    let root = root();
    let mut vault = TotpVault::open(&root, "install-a", "key-1", &KEY)?;
    assert_eq!(vault.account_count()?, 0);
    assert_eq!(format!("{vault:?}"), "TotpVault([redacted])");

    let summary = vault.import_account(&uri("Example", "me", SEED_20), 1_000)?;
    assert_eq!(summary.issuer, "Example");
    assert_eq!(summary.label, "me");
    assert_eq!(summary.algorithm, "SHA1");
    assert_eq!(summary.digits, 6);
    assert_eq!(summary.period_ms, 30_000);
    assert_eq!(summary.account_id.len(), 32);
    assert!(summary.account_id.bytes().all(|b| b.is_ascii_hexdigit()));

    // Re-importing the same site keeps a single account.
    let again = vault.import_account(&uri("Example", "me", SEED_20), 2_000)?;
    assert_eq!(again.account_id, summary.account_id);
    assert_eq!(vault.account_count()?, 1);

    let shown = vault.show_code(&summary.account_id, 59_000)?;
    assert_eq!(shown.code, "287082");
    assert_eq!(shown.remaining_ms, 1_000);
    drop(vault);

    let bytes = fs::read(root.join("soundtitle_totp.sqlite3")).map_err(|_| failure())?;
    assert!(!contains(&bytes, SEED_20.as_bytes()));
    assert!(!contains(&bytes, b"12345678901234567890"));

    let mut reopened = TotpVault::open(&root, "install-a", "key-1", &KEY)?;
    let accounts = reopened.list_accounts()?;
    assert_eq!(accounts, vec![summary.clone()]);
    assert_eq!(
        reopened.show_code(&summary.account_id, 59_000)?.code,
        "287082"
    );
    let _ = fs::remove_dir_all(root);
    Ok(())
}

#[test]
fn wrong_key_foreign_installation_and_swapped_rows_are_rejected() -> TestResult {
    let root = root();
    let mut vault = TotpVault::open(&root, "install-a", "key-1", &KEY)?;
    vault.import_account(&uri("Example", "me", SEED_20), 1_000)?;
    vault.import_account(&uri("Other", "work", SEED_32), 1_000)?;
    drop(vault);

    assert_eq!(
        code_of(TotpVault::open(&root, "install-a", "key-1", &OTHER_KEY).err()),
        Some(SoundTitleErrorCode::KeyNotReady)
    );
    assert_eq!(
        code_of(TotpVault::open(&root, "install-b", "key-1", &KEY).err()),
        Some(SoundTitleErrorCode::PermissionDenied)
    );
    assert_eq!(
        code_of(TotpVault::open(&root, "install-a", "key-2", &KEY).err()),
        Some(SoundTitleErrorCode::PermissionDenied)
    );
    drop(TotpVault::open(&root, "install-a", "key-1", &KEY)?);

    let db =
        rusqlite::Connection::open(root.join("soundtitle_totp.sqlite3")).map_err(|_| failure())?;
    db.execute(
        "UPDATE totp_accounts SET \
         secret_nonce = (SELECT secret_nonce FROM totp_accounts WHERE label = 'me'), \
         secret_ciphertext = (SELECT secret_ciphertext FROM totp_accounts WHERE label = 'me') \
         WHERE label = 'work'",
        [],
    )
    .map_err(|_| failure())?;
    drop(db);
    assert_eq!(
        code_of(TotpVault::open(&root, "install-a", "key-1", &KEY).err()),
        Some(SoundTitleErrorCode::CryptoFailure)
    );
    let _ = fs::remove_dir_all(root);
    Ok(())
}

#[test]
fn used_code_stays_spent_after_reopen() -> TestResult {
    let root = root();
    let mut vault = TotpVault::open(&root, "install-a", "key-1", &KEY)?;
    let account = vault.import_account(&uri("Example", "me", SEED_20), 1_000)?;
    let shown = vault.show_code(&account.account_id, 59_000)?;
    for byte in shown.code.bytes() {
        let result = vault.hear(&account.account_id, byte - b'0', 59_500)?;
        assert!(["matched", "complete"].contains(&result.status.as_str()));
    }
    drop(vault);

    let mut reopened = TotpVault::open(&root, "install-a", "key-1", &KEY)?;
    assert_eq!(
        code_of(reopened.show_code(&account.account_id, 59_600).err()),
        Some(SoundTitleErrorCode::ChallengeReplay)
    );
    let next = reopened.show_code(&account.account_id, 90_000)?;
    assert_ne!(next.code, "287082");
    assert_eq!(next.remaining_ms, 30_000);
    let _ = fs::remove_dir_all(root);
    Ok(())
}

#[test]
fn reading_progress_expiry_and_errors() -> TestResult {
    let root = root();
    let mut vault = TotpVault::open(&root, "install-a", "key-1", &KEY)?;
    let account = vault.import_account(&uri("Example", "me", SEED_20), 0)?;
    assert_eq!(
        code_of(vault.hear(&account.account_id, 2, 59_000).err()),
        Some(SoundTitleErrorCode::InvalidInput)
    );
    assert!(vault.show_code(&account.account_id, -1).is_err());

    vault.show_code(&account.account_id, 59_000)?;
    let first = vault.hear(&account.account_id, 2, 59_100)?;
    assert_eq!((first.status.as_str(), first.matched), ("matched", 1));
    let wrong = vault.hear(&account.account_id, 9, 59_200)?;
    assert_eq!((wrong.status.as_str(), wrong.matched), ("mismatch", 0));
    assert!(vault.hear(&account.account_id, 2, 59_300).is_err());

    vault.show_code(&account.account_id, 59_600)?;
    let expired = vault.hear(&account.account_id, 2, 60_000)?;
    assert_eq!(expired.status, "expired");
    assert!(vault.hear(&account.account_id, 2, 60_100).is_err());

    let shown = vault.show_code(&account.account_id, 61_000)?;
    assert!(vault.hear(&account.account_id, 10, 61_100).is_err());
    let digits: Vec<u8> = shown.code.bytes().map(|b| b - b'0').collect();
    for (index, digit) in digits.iter().enumerate() {
        let result = vault.hear(&account.account_id, *digit, 61_100)?;
        if index + 1 == digits.len() {
            assert_eq!(result.status, "complete");
        } else {
            assert_eq!(result.status, "matched");
            assert_eq!(result.matched as usize, index + 1);
        }
    }
    let _ = fs::remove_dir_all(root);
    Ok(())
}

#[test]
fn reimport_rotates_secret_and_reopens_reading() -> TestResult {
    let root = root();
    let mut vault = TotpVault::open(&root, "install-a", "key-1", &KEY)?;
    let account = vault.import_account(&uri("Example", "me", SEED_20), 1_000)?;
    let shown = vault.show_code(&account.account_id, 59_000)?;
    for byte in shown.code.bytes() {
        vault.hear(&account.account_id, byte - b'0', 59_500)?;
    }
    assert_eq!(
        code_of(vault.show_code(&account.account_id, 59_600).err()),
        Some(SoundTitleErrorCode::ChallengeReplay)
    );

    let rotated = vault.import_account(&uri("Example", "me", SEED_32), 60_000)?;
    assert_eq!(rotated.account_id, account.account_id);
    assert_eq!(vault.account_count()?, 1);
    // The new secret has not been used, so the current step can be shown again.
    let fresh = vault.show_code(&account.account_id, 60_500)?;
    assert_eq!(fresh.code.len(), 6);
    let _ = fs::remove_dir_all(root);
    Ok(())
}

#[test]
fn removes_accounts_and_rejects_unknown_ids() -> TestResult {
    let root = root();
    let mut vault = TotpVault::open(&root, "install-a", "key-1", &KEY)?;
    let account = vault.import_account(&uri("Example", "me", SEED_20), 0)?;
    assert_eq!(
        code_of(vault.show_code("not-an-account", 0).err()),
        Some(SoundTitleErrorCode::InvalidInput)
    );
    vault.remove_account(&account.account_id)?;
    assert_eq!(vault.account_count()?, 0);
    assert_eq!(
        code_of(vault.remove_account(&account.account_id).err()),
        Some(SoundTitleErrorCode::InvalidInput)
    );
    assert_eq!(
        code_of(vault.hear(&account.account_id, 1, 0).err()),
        Some(SoundTitleErrorCode::InvalidInput)
    );
    let _ = fs::remove_dir_all(root);
    Ok(())
}

#[test]
fn keeps_private_permissions_and_rejects_unsafe_paths() -> TestResult {
    let root = root();
    drop(TotpVault::open(&root, "install-a", "key-1", &KEY)?);
    let dir_mode = fs::metadata(&root)
        .map_err(|_| failure())?
        .permissions()
        .mode()
        & 0o777;
    let file_mode = fs::metadata(root.join("soundtitle_totp.sqlite3"))
        .map_err(|_| failure())?
        .permissions()
        .mode()
        & 0o777;
    assert_eq!(dir_mode, 0o700);
    assert_eq!(file_mode, 0o600);

    for bad in [Path::new("relative/path"), Path::new("/tmp/../etc")] {
        assert_eq!(
            code_of(TotpVault::open(bad, "install-a", "key-1", &KEY).err()),
            Some(SoundTitleErrorCode::InvalidInput)
        );
    }
    assert!(TotpVault::open(&root, "", "key-1", &KEY).is_err());
    assert!(TotpVault::open(&root, "install-a", " ", &KEY).is_err());
    let _ = fs::remove_dir_all(root);
    Ok(())
}
