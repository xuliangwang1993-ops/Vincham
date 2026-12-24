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

#[test]
fn ffi_export_audit_jsonl_covers_uninitialized_chain_and_tamper() -> Result<(), SoundTitleError> {
    match ffi::export_audit_jsonl() {
        Err(error) => {
            assert_eq!(error.code, SoundTitleErrorCode::Internal);
            assert_eq!(error.message, "SoundTitle core is not initialized");
        }
        Ok(_) => return Err(test_failure()),
    }

    let root = std::env::temp_dir().join(format!(
        "soundtitle-ffi-export-extra-{}",
        std::process::id()
    ));
    if root.exists() {
        std::fs::remove_dir_all(&root).map_err(|_| test_failure())?;
    }
    let path = root.to_string_lossy().into_owned();
    ffi::core_initialize(path, "owner-device-export-extra-0001".to_owned())?;
    let _ = ffi::suspend_key()?;

    let exported = ffi::export_audit_jsonl()?;
    assert!(exported.ends_with('\n'));
    assert!(!exported.contains('\r'));
    let lines: Vec<&str> = exported.lines().collect();
    assert_eq!(lines.len(), 2);

    let mut previous_hash = "0".repeat(64);
    for line in &lines {
        let event = serde_json::from_str::<AuditEvent>(line).map_err(|_| test_failure())?;
        assert_eq!(event.previous_hash, previous_hash);
        assert_eq!(event.event_hash.len(), 64);
        previous_hash = event.event_hash;
    }

    let db_path = root.join("soundtitle_audit.sqlite3");
    let tampered_json: String = {
        let db = rusqlite::Connection::open(&db_path).map_err(|_| test_failure())?;
        let original: String = db
            .query_row(
                "SELECT event_json FROM audit_events WHERE sequence = 0",
                [],
                |row| row.get(0),
            )
            .map_err(|_| test_failure())?;
        let tampered = original.replace("\"ready\"", "\"tampered\"");
        assert_ne!(tampered, original);
        db.execute(
            "UPDATE audit_events SET event_json = ?1 WHERE sequence = 0",
            rusqlite::params![tampered],
        )
        .map_err(|_| test_failure())?;
        tampered
    };
    serde_json::from_str::<AuditEvent>(&tampered_json).map_err(|_| test_failure())?;

    match ffi::export_audit_jsonl() {
        Err(error) => {
            assert_eq!(error.code, SoundTitleErrorCode::AuditChainInvalid);
            assert_eq!(error.message, "audit chain verification failed");
        }
        Ok(_) => return Err(test_failure()),
    }

    let _ = std::fs::remove_dir_all(&root);
    Ok(())
}
