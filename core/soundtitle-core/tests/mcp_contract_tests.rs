use soundtitle_core::error::SoundTitleErrorCode;
use soundtitle_core::gate::{AgentTransport, GateChallengeRequest};
use soundtitle_core::mcp_hub::{mcp_tools, McpAgentRegistration, McpHub, MCP_PROTOCOL_VERSION};

fn make_reg(agent_id: &str, voice_control: Vec<&str>) -> McpAgentRegistration {
    McpAgentRegistration {
        agent_id: agent_id.to_owned(),
        display_name: Some(format!("Agent {agent_id}")),
        transport: "mcp".to_owned(),
        online: false,
        mic_handoff: false,
        voice_control: voice_control.into_iter().map(str::to_owned).collect(),
    }
}

#[test]
fn hub_duplicate_register_overwrites_and_keeps_online_true() {
    let mut hub = McpHub::new();

    hub.register(McpAgentRegistration {
        agent_id: "agent-dup".to_owned(),
        display_name: Some("First".to_owned()),
        transport: "mcp".to_owned(),
        online: false,
        mic_handoff: false,
        voice_control: vec!["raise_to_front".to_owned()],
    })
    .expect("initial register");
    assert!(hub.set_online("agent-dup", false));
    assert_eq!(hub.online_count(), 0);

    hub.register(McpAgentRegistration {
        agent_id: "agent-dup".to_owned(),
        display_name: Some("Second".to_owned()),
        transport: "local_ipc".to_owned(),
        online: false,
        mic_handoff: true,
        voice_control: vec!["handoff_to_background".to_owned()],
    })
    .expect("duplicate register overwrites");

    let list = hub.list();
    assert_eq!(list.len(), 1);
    let saved = hub.get("agent-dup").expect("agent exists");
    assert_eq!(saved.display_name.as_deref(), Some("Second"));
    assert_eq!(saved.transport, "local_ipc");
    assert!(saved.online);
    assert!(saved.mic_handoff);
    assert_eq!(
        saved.voice_control,
        vec!["handoff_to_background".to_owned()]
    );
    assert_eq!(hub.online_count(), 1);

    let err = hub
        .register(make_reg("agent-dup", vec!["invalid_cmd"]))
        .expect_err("invalid duplicate register must fail");
    assert_eq!(err.code, SoundTitleErrorCode::InvalidInput);
    assert_eq!(hub.get("agent-dup"), Some(saved));
}

#[test]
fn hub_unregister_missing_and_set_online_count() {
    let mut hub = McpHub::new();
    assert!(!hub.unregister("does-not-exist"));
    assert!(!hub.set_online("does-not-exist", true));
    assert_eq!(hub.online_count(), 0);

    hub.register(make_reg("a1", vec!["raise_to_front"]))
        .expect("register a1");
    hub.register(make_reg("a2", vec!["handoff_to_background"]))
        .expect("register a2");
    assert_eq!(hub.online_count(), 2);

    assert!(hub.set_online("a1", false));
    assert_eq!(hub.online_count(), 1);
    assert!(hub.set_online("a2", false));
    assert_eq!(hub.online_count(), 0);
    assert!(hub.set_online("a1", true));
    assert_eq!(hub.online_count(), 1);

    assert!(hub.unregister("a1"));
    assert!(!hub.unregister("a1"));
    assert_eq!(hub.online_count(), 0);
}

#[test]
fn hub_list_order_is_deterministic_by_agent_id() {
    let mut hub = McpHub::new();
    hub.register(make_reg("agent-c", vec![])).expect("c");
    hub.register(make_reg("agent-a", vec![])).expect("a");
    hub.register(make_reg("agent-b", vec![])).expect("b");

    let ids: Vec<String> = hub.list().into_iter().map(|a| a.agent_id).collect();
    assert_eq!(ids, vec!["agent-a", "agent-b", "agent-c"]);
}

#[test]
fn registration_serde_rejects_missing_required_fields() {
    let missing_agent_id =
        r#"{"transport":"mcp","online":true,"mic_handoff":false,"voice_control":[]}"#;
    assert!(serde_json::from_str::<McpAgentRegistration>(missing_agent_id).is_err());

    let missing_transport =
        r#"{"agent_id":"a1","online":true,"mic_handoff":false,"voice_control":[]}"#;
    assert!(serde_json::from_str::<McpAgentRegistration>(missing_transport).is_err());

    let missing_online =
        r#"{"agent_id":"a1","transport":"mcp","mic_handoff":false,"voice_control":[]}"#;
    assert!(serde_json::from_str::<McpAgentRegistration>(missing_online).is_err());

    let missing_mic_handoff =
        r#"{"agent_id":"a1","transport":"mcp","online":true,"voice_control":[]}"#;
    assert!(serde_json::from_str::<McpAgentRegistration>(missing_mic_handoff).is_err());

    let missing_voice_control =
        r#"{"agent_id":"a1","transport":"mcp","online":true,"mic_handoff":false}"#;
    assert!(serde_json::from_str::<McpAgentRegistration>(missing_voice_control).is_err());

    let valid_without_display_name = r#"{"agent_id":"a1","transport":"mcp","online":true,"mic_handoff":false,"voice_control":["raise_to_front"]}"#;
    let parsed: McpAgentRegistration =
        serde_json::from_str(valid_without_display_name).expect("optional display_name");
    assert_eq!(parsed.display_name, None);
}

#[test]
fn hub_voice_control_allows_only_known_commands() {
    let mut hub = McpHub::new();
    hub.register(make_reg(
        "agent-valid",
        vec!["raise_to_front", "handoff_to_background"],
    ))
    .expect("both valid commands allowed");

    for bad in ["steal_mic", "raise", "background", ""] {
        let err = hub
            .register(make_reg("agent-bad", vec![bad]))
            .expect_err("unknown voice_control must be rejected");
        assert_eq!(err.code, SoundTitleErrorCode::InvalidInput);
        assert!(!err.retryable);
    }
    assert!(hub.get("agent-bad").is_none());
}

#[test]
fn gate_challenge_request_mic_handoff_serde_default_and_round_trip() {
    let json_without_mic_handoff = r#"{
        "protocol_version": "1.0",
        "agent_id": "agent-1",
        "operation": "git.push",
        "risk_level": 2,
        "transport": "Mcp",
        "nonce": "0123456789abcdef",
        "issued_at_ms": 1700000000000
    }"#;

    let defaulted: GateChallengeRequest =
        serde_json::from_str(json_without_mic_handoff).expect("mic_handoff defaults to false");
    assert!(!defaulted.mic_handoff);

    let with_handoff = GateChallengeRequest {
        protocol_version: "1.0".to_owned(),
        agent_id: "agent-1".to_owned(),
        operation: "git.push".to_owned(),
        risk_level: 2,
        transport: AgentTransport::Mcp,
        nonce: "0123456789abcdef".to_owned(),
        issued_at_ms: 1_700_000_000_000,
        mic_handoff: true,
    };

    let serialized = serde_json::to_string(&with_handoff).expect("serialize");
    let round_tripped: GateChallengeRequest =
        serde_json::from_str(&serialized).expect("deserialize");
    assert!(round_tripped.mic_handoff);
    assert_eq!(round_tripped.agent_id, "agent-1");
    assert_eq!(round_tripped.operation, "git.push");
    assert_eq!(round_tripped.risk_level, 2);
    assert!(matches!(round_tripped.transport, AgentTransport::Mcp));
    assert_eq!(round_tripped.nonce, "0123456789abcdef");
    assert_eq!(round_tripped.issued_at_ms, 1_700_000_000_000);
}

#[test]
fn mcp_tools_exposes_three_fixed_tools_with_object_schemas() {
    assert_eq!(MCP_PROTOCOL_VERSION, "2025-06-18");
    let tools = mcp_tools();
    let names: Vec<&str> = tools.iter().map(|t| t.name.as_str()).collect();
    assert_eq!(
        names,
        vec![
            "soundtitle_gate_request",
            "soundtitle_gate_verify",
            "soundtitle_voice_status",
        ]
    );

    for tool in &tools {
        assert!(!tool.description.trim().is_empty());
        assert!(tool.input_schema.is_object());
        assert_eq!(
            tool.input_schema.get("type"),
            Some(&serde_json::Value::String("object".to_owned()))
        );
    }
}
