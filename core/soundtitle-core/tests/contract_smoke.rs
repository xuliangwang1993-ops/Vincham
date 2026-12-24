use soundtitle_core::error::SoundTitleErrorCode;
use soundtitle_core::ffi;
use soundtitle_core::gate::{AgentTransport, GateChallengeRequest};

#[test]
fn ffi_suspend_and_revoke_are_terminal_for_the_current_session() {
    let root =
        std::env::temp_dir().join(format!("soundtitle-key-lifecycle-{}", std::process::id()));
    let path = root.to_string_lossy().into_owned();
    ffi::core_initialize(path, "lifecycle-device-0001".to_owned()).expect("init");
    let initial = ffi::get_key_status().expect("status");
    assert_eq!(
        initial.state,
        soundtitle_core::key_state::KeyState::RedDayOne
    );
    let suspended = ffi::suspend_key().expect("suspend");
    assert_eq!(
        suspended.state,
        soundtitle_core::key_state::KeyState::Suspended
    );
    let revoked = ffi::revoke_key().expect("revoked");
    assert_eq!(revoked.state, soundtitle_core::key_state::KeyState::Revoked);
    let second_revoke = ffi::revoke_key().expect_err("revoked key cannot be revoked twice");
    assert_eq!(second_revoke.code, SoundTitleErrorCode::PermissionDenied);
    assert!(ffi::verify_audit_chain().expect("audit"));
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
        mic_handoff: false,
    };

    let value = serde_json::to_value(request);
    assert!(value.is_ok());
    if let Ok(json) = value {
        assert_eq!(json["protocol_version"], "1.0");
        assert_eq!(json["transport"], "LocalIpc");
    }
}
