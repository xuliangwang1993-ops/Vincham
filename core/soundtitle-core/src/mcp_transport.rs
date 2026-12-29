//! NOTE (RETIRED as active Gate MCP endpoint):
//! `/gatemcp/mcp` (`gate_mcp_http.py`) now talks directly to Python `hub.py`
//! and no longer spawns `soundtitle_mcp_hub` or serves placeholder tools.
//! Stdio JSON-RPC 2.0 transport for the SoundTitle MCP hub.
//!
//! The transport is intentionally synchronous and line-oriented: one JSON-RPC
//! request per input line, one JSON response per output line. It performs no
//! networking and does not issue Gate tokens; `soundtitle_gate_request` only
//! validates params, registers the agent in the hub, and reports a queued
//! placeholder result.

use serde_json::{json, Map, Value};

use crate::mcp_hub::{mcp_tools, McpAgentRegistration, McpHub, MCP_PROTOCOL_VERSION};

const JSONRPC_VERSION: &str = "2.0";
const PARSE_ERROR: i64 = -32700;
const INVALID_REQUEST: i64 = -32600;
const METHOD_NOT_FOUND: i64 = -32601;
const INVALID_PARAMS: i64 = -32602;

/// Handle one JSON-RPC line against the hub.
///
/// Returns `None` for notifications (requests without an `id`) and for valid
/// notifications that produce no response. Invalid JSON produces a `-32700`
/// response with a `null` id.
pub fn handle_mcp_line(line: &str, hub: &mut McpHub) -> Option<String> {
    let request: Value = match serde_json::from_str(line) {
        Ok(value) => value,
        Err(err) => {
            return Some(error_response(
                Value::Null,
                PARSE_ERROR,
                format!("Parse error: {err}"),
            ));
        }
    };

    let is_notification = request
        .as_object()
        .is_some_and(|object| !object.contains_key("id"));
    let id = request.get("id").cloned().unwrap_or(Value::Null);

    let Some(object) = request.as_object() else {
        return if is_notification {
            None
        } else {
            Some(error_response(
                id,
                INVALID_REQUEST,
                "Invalid Request: expected a JSON object",
            ))
        };
    };

    if object.get("jsonrpc").and_then(Value::as_str) != Some(JSONRPC_VERSION) {
        return if is_notification {
            None
        } else {
            Some(error_response(
                id,
                INVALID_REQUEST,
                "Invalid Request: jsonrpc must be \"2.0\"",
            ))
        };
    }

    let Some(method) = object.get("method").and_then(Value::as_str) else {
        return if is_notification {
            None
        } else {
            Some(error_response(
                id,
                INVALID_REQUEST,
                "Invalid Request: method must be a string",
            ))
        };
    };

    let outcome = dispatch(method, object.get("params"), hub);
    if is_notification {
        return None;
    }

    Some(match outcome {
        Ok(result) => result_response(id, result),
        Err((code, message)) => error_response(id, code, message),
    })
}

fn dispatch(
    method: &str,
    params: Option<&Value>,
    hub: &mut McpHub,
) -> Result<Value, (i64, String)> {
    match method {
        "initialize" => Ok(json!({
            "protocolVersion": MCP_PROTOCOL_VERSION,
            "capabilities": {
                "tools": {
                    "listChanged": false
                }
            },
            "serverInfo": {
                "name": "soundtitle-mcp-hub",
                "version": env!("CARGO_PKG_VERSION")
            }
        })),
        "ping" => Ok(json!({})),
        "tools/list" => Ok(tools_list_result()),
        "tools/call" => call_tool(params, hub),
        _ => Err((METHOD_NOT_FOUND, format!("Method not found: {method}"))),
    }
}

fn tools_list_result() -> Value {
    let tools = mcp_tools()
        .into_iter()
        .map(|tool| {
            let mut schema = tool.input_schema;
            if tool.name == "soundtitle_gate_request" {
                add_optional_gate_request_schema_fields(&mut schema);
            }
            json!({
                "name": tool.name,
                "description": tool.description,
                "inputSchema": schema
            })
        })
        .collect::<Vec<_>>();
    json!({ "tools": tools })
}

fn add_optional_gate_request_schema_fields(schema: &mut Value) {
    let Some(properties) = schema
        .as_object_mut()
        .and_then(|object| object.get_mut("properties"))
        .and_then(Value::as_object_mut)
    else {
        return;
    };

    properties
        .entry("display_name".to_owned())
        .or_insert_with(|| json!({ "type": "string" }));
    properties
        .entry("voice_control".to_owned())
        .or_insert_with(|| {
            json!({
                "type": "array",
                "items": {
                    "type": "string",
                    "enum": ["raise_to_front", "handoff_to_background"]
                }
            })
        });
}

fn call_tool(params: Option<&Value>, hub: &mut McpHub) -> Result<Value, (i64, String)> {
    let params = params
        .and_then(Value::as_object)
        .ok_or_else(|| invalid_params("params must be an object"))?;
    let tool_name = required_string(params, "name")?;
    let arguments = match params.get("arguments") {
        Some(Value::Object(arguments)) => arguments.clone(),
        Some(Value::Null) | None => Map::new(),
        Some(_) => return Err(invalid_params("arguments must be an object")),
    };

    match tool_name {
        "soundtitle_gate_request" => gate_request_tool(&arguments, hub),
        "soundtitle_gate_verify" => gate_verify_tool(&arguments),
        "soundtitle_voice_status" => voice_status_tool(hub),
        _ => Err(invalid_params(format!("Unknown tool: {tool_name}"))),
    }
}

fn gate_request_tool(
    arguments: &Map<String, Value>,
    hub: &mut McpHub,
) -> Result<Value, (i64, String)> {
    let agent_id = required_string(arguments, "agent_id")?;
    let operation = required_string(arguments, "operation")?;
    let risk_level = arguments
        .get("risk_level")
        .and_then(Value::as_u64)
        .filter(|value| *value <= u64::from(u8::MAX))
        .ok_or_else(|| invalid_params("risk_level must be an integer between 0 and 255"))?
        as u8;
    let nonce = arguments
        .get("nonce")
        .and_then(Value::as_str)
        .filter(|value| value.chars().count() >= 16)
        .ok_or_else(|| invalid_params("nonce must be a string of at least 16 characters"))?;
    let mic_handoff = optional_bool(arguments, "mic_handoff")?.unwrap_or(false);
    let display_name = optional_string(arguments, "display_name")?;
    let voice_control = optional_string_array(arguments, "voice_control")?;

    let registration = McpAgentRegistration {
        agent_id: agent_id.to_owned(),
        display_name: display_name.map(str::to_owned),
        transport: "mcp".to_owned(),
        online: true,
        mic_handoff,
        voice_control: voice_control
            .iter()
            .map(|value| (*value).to_owned())
            .collect(),
    };
    hub.register(registration)
        .map_err(|err| invalid_params(err.message))?;

    let structured = json!({
        "status": "accepted",
        "queued": true,
        "placeholder": true,
        "agent_id": agent_id,
        "operation": operation,
        "risk_level": risk_level,
        "nonce": nonce,
        "mic_handoff": mic_handoff
    });

    Ok(json!({
        "status": "accepted",
        "queued": true,
        "placeholder": true,
        "agent_id": agent_id,
        "operation": operation,
        "risk_level": risk_level,
        "mic_handoff": mic_handoff,
        "content": [{
            "type": "text",
            "text": "Gate request accepted and queued (placeholder; no authorization or token issued)."
        }],
        "structuredContent": structured
    }))
}

fn gate_verify_tool(arguments: &Map<String, Value>) -> Result<Value, (i64, String)> {
    let challenge_id = required_string(arguments, "challenge_id")?;
    let audio_session_id = required_string(arguments, "audio_session_id")?;
    let structured = json!({
        "status": "accepted",
        "queued": true,
        "placeholder": true,
        "tool": "soundtitle_gate_verify",
        "challenge_id": challenge_id,
        "audio_session_id": audio_session_id
    });

    Ok(json!({
        "status": "accepted",
        "queued": true,
        "placeholder": true,
        "tool": "soundtitle_gate_verify",
        "content": [{
            "type": "text",
            "text": "Gate verify request accepted and queued (placeholder; no verification result issued)."
        }],
        "structuredContent": structured
    }))
}

fn voice_status_tool(hub: &McpHub) -> Result<Value, (i64, String)> {
    let agents = hub.list();
    let online_count = hub.online_count();
    let structured = json!({
        "agents": agents,
        "online_count": online_count,
        "placeholder": true
    });

    Ok(json!({
        "agents": agents,
        "online_count": online_count,
        "placeholder": true,
        "content": [{
            "type": "text",
            "text": "Voice lock hub status (read-only placeholder)."
        }],
        "structuredContent": structured
    }))
}

fn required_string<'a>(
    object: &'a Map<String, Value>,
    key: &str,
) -> Result<&'a str, (i64, String)> {
    object
        .get(key)
        .and_then(Value::as_str)
        .filter(|value| !value.trim().is_empty())
        .ok_or_else(|| invalid_params(format!("{key} must be a non-empty string")))
}

fn optional_string<'a>(
    object: &'a Map<String, Value>,
    key: &str,
) -> Result<Option<&'a str>, (i64, String)> {
    match object.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(Value::String(value)) if !value.trim().is_empty() => Ok(Some(value)),
        Some(_) => Err(invalid_params(format!("{key} must be a non-empty string"))),
    }
}

fn optional_bool(object: &Map<String, Value>, key: &str) -> Result<Option<bool>, (i64, String)> {
    match object.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(Value::Bool(value)) => Ok(Some(*value)),
        Some(_) => Err(invalid_params(format!("{key} must be a boolean"))),
    }
}

fn optional_string_array<'a>(
    object: &'a Map<String, Value>,
    key: &str,
) -> Result<Vec<&'a str>, (i64, String)> {
    match object.get(key) {
        None | Some(Value::Null) => Ok(Vec::new()),
        Some(Value::Array(values)) => values
            .iter()
            .map(|value| {
                value
                    .as_str()
                    .ok_or_else(|| invalid_params(format!("{key} must be an array of strings")))
            })
            .collect(),
        Some(_) => Err(invalid_params(format!("{key} must be an array of strings"))),
    }
}

fn invalid_params(message: impl Into<String>) -> (i64, String) {
    (
        INVALID_PARAMS,
        format!("Invalid params: {}", message.into()),
    )
}

fn result_response(id: Value, result: Value) -> String {
    json!({
        "jsonrpc": JSONRPC_VERSION,
        "id": id,
        "result": result
    })
    .to_string()
}

fn error_response(id: Value, code: i64, message: impl Into<String>) -> String {
    json!({
        "jsonrpc": JSONRPC_VERSION,
        "id": id,
        "error": {
            "code": code,
            "message": message.into()
        }
    })
    .to_string()
}
