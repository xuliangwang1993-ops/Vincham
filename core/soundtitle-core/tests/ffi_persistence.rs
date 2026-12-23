use soundtitle_core::{error::SoundTitleErrorCode, ffi};
#[test]
fn ffi_initialization_writes_private_persistent_audit_chain(
) -> Result<(), soundtitle_core::error::SoundTitleError> {
    use soundtitle_core::error::SoundTitleError;
    use std::fs;
    let root = std::env::temp_dir().join(format!("soundtitle-ffi-audit-{}", std::process::id()));
    if root.exists() {
        fs::remove_dir_all(&root).map_err(|_| SoundTitleError {
            code: SoundTitleErrorCode::StorageFailure,
            message: "test cleanup failed".to_owned(),
            retryable: false,
        })?;
    }
    let path = root.to_string_lossy().into_owned();
    ffi::core_initialize(path.clone(), "owner-device-0001".to_owned())?;
    assert!(ffi::verify_audit_chain()?);
    let db_path = root.join("soundtitle_audit.sqlite3");
    assert!(db_path.is_file());
    let mode = std::os::unix::fs::PermissionsExt::mode(
        &fs::metadata(&db_path)
            .map_err(|_| SoundTitleError {
                code: SoundTitleErrorCode::StorageFailure,
                message: "test metadata failed".to_owned(),
                retryable: false,
            })?
            .permissions(),
    ) & 0o777;
    assert_eq!(mode, 0o600);
    match ffi::update_semantic_password("secret-do-not-store".to_owned()) {
        Err(error) => assert_eq!(error.code, SoundTitleErrorCode::PermissionDenied),
        Ok(_) => {
            return Err(SoundTitleError {
                code: SoundTitleErrorCode::Internal,
                message: "untrusted update unexpectedly succeeded".to_owned(),
                retryable: false,
            })
        }
    }
    assert!(ffi::verify_audit_chain()?);
    let db = rusqlite::Connection::open(&db_path).map_err(|_| SoundTitleError {
        code: SoundTitleErrorCode::StorageFailure,
        message: "test database open failed".to_owned(),
        retryable: false,
    })?;
    let event_count: i64 = db
        .query_row("SELECT COUNT(*) FROM audit_events", [], |row| row.get(0))
        .map_err(|_| SoundTitleError {
            code: SoundTitleErrorCode::StorageFailure,
            message: "test query failed".to_owned(),
            retryable: false,
        })?;
    assert!(event_count >= 2);
    let _ = fs::remove_dir_all(&root);
    let _ = path;
    Ok(())
}
