use soundtitle_core::error::SoundTitleErrorCode;
use soundtitle_core::ffi;
use soundtitle_core::gate::{AgentTransport, GateChallengeRequest};

#[test]
fn ffi_scaffold_returns_safe_error() {
    let result = ffi::get_key_status();
    assert!(result.is_err());
    if let Err(error) = result {
        assert_eq!(error.code, SoundTitleErrorCode::Internal);
        assert!(!error.retryable);
    }
}

#[test]
fn gate_challenge_request_serializes_locked_fields() {
    let request = GateChallengeRequest {
        protocol_version: "1.0".to_owned(),
        agent_id: "agent-1".to_owned(),
        operation: "read".to_owned(),
        risk_level: 3,
        transport: AgentTransport::LocalIpc,
        nonce: "0123456789abcdef".to_owned(),
        issued_at_ms: 1,
    };

    let value = serde_json::to_value(request);
    assert!(value.is_ok());
    if let Ok(json) = value {
        assert_eq!(json["protocol_version"], "1.0");
        assert_eq!(json["transport"], "LocalIpc");
    }
}

#[test]
fn ffi_initialization_writes_private_persistent_audit_chain(
) -> Result<(), soundtitle_core::error::SoundTitleError> {
    use std::fs;
    let root = std::env::temp_dir().join(format!("soundtitle-ffi-audit-{}", std::process::id()));
    if root.exists() {
        fs::remove_dir_all(&root).map_err(|_| soundtitle_core::error::SoundTitleError {
            code: SoundTitleErrorCode::StorageFailure,
            message: "test cleanup failed".to_owned(),
            retryable: false,
        })?;
    }
    let path = root.to_string_lossy().into_owned();
    ffi::core_initialize(path.clone(), "stable-device-0001".to_owned())?;
    assert!(ffi::verify_audit_chain()?);
    let db = root.join("soundtitle_audit.sqlite3");
    assert!(db.is_file());
    let mode = std::os::unix::fs::PermissionsExt::mode(
        &fs::metadata(&db)
            .map_err(|_| soundtitle_core::error::SoundTitleError {
                code: SoundTitleErrorCode::StorageFailure,
                message: "test metadata failed".to_owned(),
                retryable: false,
            })?
            .permissions(),
    ) & 0o777;
    assert_eq!(mode, 0o600);
    let _ = ffi::update_semantic_password("secret-do-not-store".to_owned());
    assert!(ffi::verify_audit_chain()?);
    let event_count: i64 = rusqlite::Connection::open(&db)
        .map_err(|_| soundtitle_core::error::SoundTitleError {
            code: SoundTitleErrorCode::StorageFailure,
            message: "test database open failed".to_owned(),
            retryable: false,
        })?
        .query_row("SELECT COUNT(*) FROM audit_events", [], |row| row.get(0))
        .map_err(|_| soundtitle_core::error::SoundTitleError {
            code: SoundTitleErrorCode::StorageFailure,
            message: "test query failed".to_owned(),
            retryable: false,
        })?;
    assert!(event_count >= 2);
    let _ = fs::remove_dir_all(root);
    Ok(())
}
