use soundtitle_core::audit::AuditEvent;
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
fn ffi_export_audit_jsonl_is_read_only_and_never_leaks_secrets() -> Result<(), SoundTitleError> {
    match ffi::export_audit_jsonl() {
        Err(error) => {
            assert_eq!(error.code, SoundTitleErrorCode::Internal);
            assert_eq!(error.message, "SoundTitle core is not initialized");
        }
        Ok(_) => return Err(test_failure()),
    }

    let root = std::env::temp_dir().join(format!("soundtitle-ffi-export-{}", std::process::id()));
    if root.exists() {
        std::fs::remove_dir_all(&root).map_err(|_| test_failure())?;
    }
    let path = root.to_string_lossy().into_owned();
    ffi::core_initialize(path, "owner-device-export-0001".to_owned())?;

    let secret_password = "secret-password-do-not-export-9481";
    match ffi::update_semantic_password(secret_password.to_owned()) {
        Err(error) => assert_eq!(error.code, SoundTitleErrorCode::PermissionDenied),
        Ok(_) => return Err(test_failure()),
    }
    let _ = ffi::suspend_key()?;

    let db_path = root.join("soundtitle_audit.sqlite3");
    let before = count_events(&db_path)?;
    assert_eq!(before, 3);

    let exported = ffi::export_audit_jsonl()?;
    assert_eq!(count_events(&db_path)?, before);
    assert!(ffi::verify_audit_chain()?);
    assert_eq!(ffi::export_audit_jsonl()?, exported);

    let lines: Vec<&str> = exported.lines().collect();
    assert_eq!(lines.len(), 3);
    assert!(exported.ends_with('\n'));
    assert!(!exported.contains(secret_password));
    assert!(!exported.contains("secret-password"));
    assert!(!exported.contains("trusted_native_authorization_required"));
    assert!(!exported.contains("\"payload\""));

    let mut events: Vec<AuditEvent> = Vec::new();
    let mut previous_hash = "0".repeat(64);
    for line in &lines {
        let event = serde_json::from_str::<AuditEvent>(line).map_err(|_| test_failure())?;
        assert_eq!(event.previous_hash, previous_hash);
        previous_hash = event.event_hash.clone();
        events.push(event);
    }
    assert_eq!(events[0].event_type, "core.initialize");
    assert_eq!(events[1].event_type, "enrollment.password");
    assert_eq!(events[1].outcome, "rejected");
    assert_eq!(events[2].event_type, "key.state");
    assert_eq!(events[2].outcome, "suspended");

    match ffi::totp_list_accounts() {
        Err(error) => assert_eq!(error.code, SoundTitleErrorCode::KeyNotReady),
        Ok(_) => return Err(test_failure()),
    }

    let tamper_marker = "SECRET-TAMPER-ERROR-LEAK-7319";
    let tampered_json = format!("{{\"leak\":\"{tamper_marker}\"}}");
    {
        let db = rusqlite::Connection::open(&db_path).map_err(|_| test_failure())?;
        db.execute(
            "UPDATE audit_events SET event_json = ?1 WHERE sequence = 0",
            rusqlite::params![tampered_json],
        )
        .map_err(|_| test_failure())?;
    }

    match ffi::export_audit_jsonl() {
        Err(error) => {
            assert_eq!(error.code, SoundTitleErrorCode::AuditChainInvalid);
            assert_eq!(error.message, "audit chain verification failed");
            assert!(!error.message.contains(tamper_marker));
            assert!(!format!("{:?}", error).contains(tamper_marker));
        }
        Ok(_) => return Err(test_failure()),
    }
    assert_eq!(count_events(&db_path)?, before);

    let _ = std::fs::remove_dir_all(&root);
    Ok(())
}
