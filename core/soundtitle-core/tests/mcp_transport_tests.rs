use std::io::Write;
use std::process::{Command, Stdio};

use serde_json::{json, Value};
use soundtitle_core::mcp_hub::{McpHub, MCP_PROTOCOL_VERSION};
use soundtitle_core::mcp_transport::handle_mcp_line;

fn request(method: &str, id: u64, params: Option<Value>) -> String {
    let mut object = json!({
        "jsonrpc": "2.0",
        "id": id,
        "method": method
    });
    if let Some(params) = params {
        object["params"] = params;
    }
    object.to_string()
}

fn respond(line: &str, hub: &mut McpHub) -> Value {
    let response = handle_mcp_line(line, hub).expect("request must produce a response");
    serde_json::from_str(&response).expect("response must be valid JSON")
}

#[test]
fn initialize_returns_protocol_and_capabilities() {
    let mut hub = McpHub::new();
    let response = respond(&request("initialize", 1, None), &mut hub);

    assert_eq!(response["jsonrpc"], "2.0");
    assert_eq!(response["id"], 1);
    assert_eq!(response["result"]["protocolVersion"], MCP_PROTOCOL_VERSION);
    assert_eq!(
        response["result"]["capabilities"]["tools"]["listChanged"],
        false
    );
    assert_eq!(
        response["result"]["serverInfo"]["name"],
        "soundtitle-mcp-hub"
    );
    assert!(response.get("error").is_none());
}

#[test]
fn tools_list_exposes_three_tools_and_json_schemas() {
    let mut hub = McpHub::new();
    let response = respond(&request("tools/list", 2, None), &mut hub);
    let tools = response["result"]["tools"]
        .as_array()
        .expect("tools must be an array");

    assert_eq!(tools.len(), 3);
    let names: Vec<&str> = tools
        .iter()
        .map(|tool| tool["name"].as_str().expect("tool name"))
        .collect();
    assert!(names.contains(&"soundtitle_gate_request"));
    assert!(names.contains(&"soundtitle_gate_verify"));
    assert!(names.contains(&"soundtitle_voice_status"));

    for tool in tools {
        assert!(!tool["description"]
            .as_str()
            .expect("description")
            .trim()
            .is_empty());
        assert!(tool["inputSchema"].is_object());
    }

    let gate_request = tools
        .iter()
        .find(|tool| tool["name"] == "soundtitle_gate_request")
        .expect("gate request tool");
    let properties = gate_request["inputSchema"]["properties"]
        .as_object()
        .expect("gate request schema properties");
    assert!(properties.contains_key("mic_handoff"));
    assert!(properties.contains_key("voice_control"));
    assert_eq!(properties["risk_level"]["minimum"], 0);
    assert_eq!(properties["risk_level"]["maximum"], 255);
}

#[test]
fn tools_call_gate_request_registers_agent_and_returns_placeholder() {
    let mut hub = McpHub::new();
    let response = respond(
        &request(
            "tools/call",
            3,
            Some(json!({
                "name": "soundtitle_gate_request",
                "arguments": {
                    "agent_id": "agent-alpha",
                    "display_name": "Alpha",
                    "operation": "listen",
                    "risk_level": 1,
                    "nonce": "0123456789abcdef",
                    "mic_handoff": true,
                    "voice_control": ["raise_to_front", "handoff_to_background"]
                }
            })),
        ),
        &mut hub,
    );

    assert_eq!(response["id"], 3);
    let result = &response["result"];
    assert_eq!(result["status"], "accepted");
    assert_eq!(result["queued"], true);
    assert_eq!(result["placeholder"], true);
    assert_eq!(result["agent_id"], "agent-alpha");
    assert_eq!(result["mic_handoff"], true);
    assert!(result.get("token").is_none());
    assert!(result["structuredContent"].get("token").is_none());
    assert_eq!(result["structuredContent"]["queued"], true);

    let registered = hub.get("agent-alpha").expect("agent must be registered");
    assert_eq!(registered.display_name.as_deref(), Some("Alpha"));
    assert_eq!(registered.transport, "mcp");
    assert!(registered.online);
    assert!(registered.mic_handoff);
    assert_eq!(
        registered.voice_control,
        vec![
            "raise_to_front".to_owned(),
            "handoff_to_background".to_owned()
        ]
    );
    assert_eq!(hub.online_count(), 1);
}

#[test]
fn tools_call_supports_verify_and_voice_status() {
    let mut hub = McpHub::new();
    let verify = respond(
        &request(
            "tools/call",
            4,
            Some(json!({
                "name": "soundtitle_gate_verify",
                "arguments": {
                    "challenge_id": "challenge-1",
                    "audio_session_id": "session-1"
                }
            })),
        ),
        &mut hub,
    );
    assert_eq!(verify["result"]["status"], "accepted");
    assert_eq!(verify["result"]["queued"], true);
    assert_eq!(verify["result"]["placeholder"], true);

    let status = respond(
        &request(
            "tools/call",
            5,
            Some(json!({
                "name": "soundtitle_voice_status",
                "arguments": {}
            })),
        ),
        &mut hub,
    );
    assert_eq!(status["result"]["online_count"], 0);
    assert_eq!(
        status["result"]["agents"]
            .as_array()
            .expect("agents array")
            .len(),
        0
    );
    assert_eq!(status["result"]["placeholder"], true);
}

#[test]
fn unknown_method_returns_method_not_found() {
    let mut hub = McpHub::new();
    let response = respond(&request("no/such/method", 6, None), &mut hub);

    assert_eq!(response["id"], 6);
    assert_eq!(response["error"]["code"], -32601);
    assert!(response.get("result").is_none());
}

#[test]
fn invalid_json_returns_parse_error() {
    let mut hub = McpHub::new();
    let response = respond("{not-json", &mut hub);

    assert!(response["id"].is_null());
    assert_eq!(response["error"]["code"], -32700);
    assert!(response.get("result").is_none());
}

#[test]
fn notification_without_id_returns_none() {
    let mut hub = McpHub::new();
    let response = handle_mcp_line(r#"{"jsonrpc":"2.0","method":"ping"}"#, &mut hub);
    assert!(response.is_none());

    let register_notification = json!({
        "jsonrpc": "2.0",
        "method": "tools/call",
        "params": {
            "name": "soundtitle_gate_request",
            "arguments": {
                "agent_id": "notify-agent",
                "operation": "listen",
                "risk_level": 0,
                "nonce": "abcdef0123456789"
            }
        }
    });
    assert!(handle_mcp_line(&register_notification.to_string(), &mut hub).is_none());
    assert!(hub.get("notify-agent").is_some());
}

#[test]
fn ping_returns_empty_result() {
    let mut hub = McpHub::new();
    let response = respond(&request("ping", 7, None), &mut hub);
    assert_eq!(response["id"], 7);
    assert_eq!(response["result"], json!({}));
}

#[test]
fn binary_reads_lines_writes_responses_and_exits_zero() {
    let mut child = Command::new(env!("CARGO_BIN_EXE_soundtitle_mcp_hub"))
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .expect("spawn soundtitle_mcp_hub");

    {
        let stdin = child.stdin.as_mut().expect("piped stdin");
        writeln!(stdin, "{}", request("initialize", 1, None)).expect("write initialize");
        writeln!(
            stdin,
            "{{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}}"
        )
        .expect("write notification");
        writeln!(stdin, "{}", request("ping", 2, None)).expect("write ping");
    }

    let output = child.wait_with_output().expect("wait for binary");
    assert!(output.status.success(), "binary must exit 0");
    let stdout = String::from_utf8(output.stdout).expect("utf8 stdout");
    let lines: Vec<&str> = stdout.lines().collect();
    assert_eq!(
        lines.len(),
        2,
        "notification must not produce a response line"
    );

    let init: Value = serde_json::from_str(lines[0]).expect("initialize JSON");
    let pong: Value = serde_json::from_str(lines[1]).expect("ping JSON");
    assert_eq!(init["id"], 1);
    assert_eq!(init["result"]["protocolVersion"], MCP_PROTOCOL_VERSION);
    assert_eq!(pong["id"], 2);
    assert_eq!(pong["result"], json!({}));
}
