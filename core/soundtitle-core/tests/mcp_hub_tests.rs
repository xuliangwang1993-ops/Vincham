use soundtitle_core::error::SoundTitleErrorCode;
use soundtitle_core::mcp_hub::{mcp_tools, McpAgentRegistration, McpHub, MCP_PROTOCOL_VERSION};

#[test]
fn hub_registers_lists_and_unregisters_agents() {
    let mut hub = McpHub::new();
    assert!(hub.list().is_empty());
    assert_eq!(hub.online_count(), 0);

    hub.register(McpAgentRegistration {
        agent_id: "agent-1".to_owned(),
        display_name: Some("工作助手".to_owned()),
        transport: "mcp".to_owned(),
        online: false,
        mic_handoff: true,
        voice_control: vec!["raise_to_front".to_owned()],
    })
    .expect("register");
    hub.register(McpAgentRegistration {
        agent_id: "agent-2".to_owned(),
        display_name: None,
        transport: "local_ipc".to_owned(),
        online: true,
        mic_handoff: false,
        voice_control: vec!["handoff_to_background".to_owned()],
    })
    .expect("register");

    let list = hub.list();
    assert_eq!(list.len(), 2);
    assert_eq!(hub.online_count(), 2);
    assert!(list.iter().all(|a| a.online));

    assert!(hub.set_online("agent-1", false));
    assert_eq!(hub.online_count(), 1);
    assert!(!hub.set_online("missing", true));

    assert!(hub.unregister("agent-1"));
    assert!(!hub.unregister("agent-1"));
    assert_eq!(hub.list().len(), 1);
    assert!(hub.get("agent-2").is_some());
}

#[test]
fn hub_rejects_invalid_registration_and_unknown_voice_commands() {
    let mut hub = McpHub::new();
    let err = hub
        .register(McpAgentRegistration {
            agent_id: " ".to_owned(),
            display_name: None,
            transport: "mcp".to_owned(),
            online: true,
            mic_handoff: false,
            voice_control: vec![],
        })
        .expect_err("empty agent_id must be rejected");
    assert_eq!(err.code, SoundTitleErrorCode::InvalidInput);
    assert!(!err.retryable);

    let err = hub
        .register(McpAgentRegistration {
            agent_id: "agent-3".to_owned(),
            display_name: None,
            transport: "mcp".to_owned(),
            online: true,
            mic_handoff: false,
            voice_control: vec!["steal_mic".to_owned()],
        })
        .expect_err("unknown voice command must be rejected");
    assert_eq!(err.code, SoundTitleErrorCode::InvalidInput);
    assert!(hub.list().is_empty());
}

#[test]
fn hub_exposes_the_gate_tools() {
    let names: Vec<String> = mcp_tools().into_iter().map(|t| t.name).collect();
    assert!(names.contains(&"soundtitle_gate_request".to_owned()));
    assert!(names.contains(&"soundtitle_gate_verify".to_owned()));
    assert!(names.contains(&"soundtitle_voice_status".to_owned()));
    assert_eq!(MCP_PROTOCOL_VERSION, "2025-06-18");
    for tool in mcp_tools() {
        assert!(!tool.description.trim().is_empty());
        assert!(tool.input_schema.is_object());
    }
}
