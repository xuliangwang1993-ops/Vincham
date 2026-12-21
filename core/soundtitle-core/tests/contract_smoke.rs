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
