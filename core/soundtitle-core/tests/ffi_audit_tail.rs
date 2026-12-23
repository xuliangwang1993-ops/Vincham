use soundtitle_core::error::{SoundTitleError, SoundTitleErrorCode};
use soundtitle_core::ffi;

fn test_failure() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::Internal,
        message: "test assertion failed".to_owned(),
        retryable: false,
    }
}

fn count_events(path: &std::path::Path) -> Result<i64, SoundTitleError> {
    let db = rusqlite::Connection::open(path).map_err(|_| test_failure())?;
    let count: i64 = db
        .query_row("SELECT COUNT(*) FROM audit_events", [], |row| row.get(0))
        .map_err(|_| test_failure())?;
    Ok(count)
}

#[test]
fn ffi_get_audit_tail_is_read_only_and_paginates_backwards() -> Result<(), SoundTitleError> {
    match ffi::get_audit_tail(2, None) {
        Err(error) => assert_eq!(error.code, SoundTitleErrorCode::Internal),
        Ok(_) => return Err(test_failure()),
    }

    let root = std::env::temp_dir().join(format!("soundtitle-ffi-tail-{}", std::process::id()));
    if root.exists() {
        std::fs::remove_dir_all(&root).map_err(|_| test_failure())?;
    }
    let path = root.to_string_lossy().into_owned();
    ffi::core_initialize(path, "owner-device-0001".to_owned())?;

    for _ in 0..3 {
        match ffi::update_semantic_password("secret-do-not-store".to_owned()) {
            Err(error) => assert_eq!(error.code, SoundTitleErrorCode::PermissionDenied),
            Ok(_) => return Err(test_failure()),
        }
    }

    let db_path = root.join("soundtitle_audit.sqlite3");
    let before = count_events(&db_path)?;
    assert_eq!(before, 4);

    let page1 = ffi::get_audit_tail(2, None)?;
    assert_eq!(page1.len(), 2);
    assert_eq!(page1[0].event_type, "enrollment.password");
    assert_eq!(page1[1].event_type, "enrollment.password");
    assert_eq!(page1[1].previous_hash, page1[0].event_hash);
    assert!(!page1[0].payload_sha256.contains("secret"));

    let page2 = ffi::get_audit_tail(2, Some(page1[0].event_id.clone()))?;
    assert_eq!(page2.len(), 2);
    assert_eq!(page2[0].event_type, "core.initialize");
    assert_eq!(page2[1].previous_hash, page2[0].event_hash);
    assert_eq!(page1[0].previous_hash, page2[1].event_hash);

    let page3 = ffi::get_audit_tail(2, Some(page2[0].event_id.clone()))?;
    assert!(page3.is_empty());

    for limit in [0usize, 257usize] {
        match ffi::get_audit_tail(limit, None) {
            Err(error) => assert_eq!(error.code, SoundTitleErrorCode::InvalidInput),
            Ok(_) => return Err(test_failure()),
        }
    }
    for cursor in ["bad-cursor", "evt_00000000000000000000000000000000"] {
        match ffi::get_audit_tail(2, Some(cursor.to_owned())) {
            Err(error) => assert_eq!(error.code, SoundTitleErrorCode::InvalidInput),
            Ok(_) => return Err(test_failure()),
        }
    }

    assert_eq!(count_events(&db_path)?, before);
    assert!(ffi::verify_audit_chain()?);
    match ffi::totp_list_accounts() {
        Err(error) => assert_eq!(error.code, SoundTitleErrorCode::KeyNotReady),
        Ok(_) => return Err(test_failure()),
    }
    let _ = std::fs::remove_dir_all(&root);
    Ok(())
}
