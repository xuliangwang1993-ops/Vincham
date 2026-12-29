//! NOTE (RETIRED as active Gate registry):
//! The single authoritative Gate service/MCP/agent registry is now Python
//! `/opt/gate-hub/hub.py` (accessed via `/gatehub/` and `/gatemcp/mcp`).
//! This module is retained only for local FFI compatibility and unit tests;
//! TOTP vault, audit chain, and key state remain active in `soundtitle-core`.
//! SoundTitle MCP hub.
//!
//! The voice lock acts as an MCP server (a hub): multiple Gate agents connect
//! to it and call its tools to request authentication. The hub keeps the
//! registry of connected agents that the Gate panel displays.
//!
//! This module is pure bookkeeping: no network, no transport. The actual MCP
//! stdio/http transport is wired by the platform layer; everything here can
//! be tested in-process.

use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};

use crate::error::{SoundTitleError, SoundTitleErrorCode};

pub const MCP_PROTOCOL_VERSION: &str = "2025-06-18";

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct McpAgentRegistration {
    pub agent_id: String,
    pub display_name: Option<String>,
    /// e.g. "mcp" | "local_ipc" | "rest_webhook"
    pub transport: String,
    pub online: bool,
    /// Agent promised to hand its microphone to the voice lock (gate-mic-handoff).
    pub mic_handoff: bool,
    /// Voice commands this agent accepts: raise_to_front / handoff_to_background.
    pub voice_control: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct McpToolDefinition {
    pub name: String,
    pub description: String,
    pub input_schema: serde_json::Value,
}

/// What the voice lock exposes to any MCP client connected to the hub.
pub fn mcp_tools() -> Vec<McpToolDefinition> {
    vec![
        McpToolDefinition {
            name: "soundtitle_gate_request".to_owned(),
            description: "Ask the SoundTitle voice lock for a one-time Gate challenge.".to_owned(),
            input_schema: serde_json::json!({
                "type": "object",
                "properties": {
                    "agent_id": {"type": "string"},
                    "operation": {"type": "string"},
                    "risk_level": {"type": "integer", "minimum": 0, "maximum": 255},
                    "nonce": {"type": "string", "minLength": 16},
                    "mic_handoff": {"type": "boolean"}
                },
                "required": ["agent_id", "operation", "risk_level", "nonce"]
            }),
        },
        McpToolDefinition {
            name: "soundtitle_gate_verify".to_owned(),
            description: "Submit the voice read-out / semantic password for a challenge."
                .to_owned(),
            input_schema: serde_json::json!({
                "type": "object",
                "properties": {
                    "challenge_id": {"type": "string"},
                    "audio_session_id": {"type": "string"}
                },
                "required": ["challenge_id", "audio_session_id"]
            }),
        },
        McpToolDefinition {
            name: "soundtitle_voice_status".to_owned(),
            description:
                "Read-only status: which agents are bridged and whether the lock can listen."
                    .to_owned(),
            input_schema: serde_json::json!({"type": "object", "properties": {}}),
        },
    ]
}

#[derive(Debug, Default)]
pub struct McpHub {
    agents: BTreeMap<String, McpAgentRegistration>,
}

impl McpHub {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn register(&mut self, mut reg: McpAgentRegistration) -> Result<(), SoundTitleError> {
        if reg.agent_id.trim().is_empty() || reg.transport.trim().is_empty() {
            return Err(invalid("agent_id and transport are required"));
        }
        if reg
            .voice_control
            .iter()
            .any(|v| !matches!(v.as_str(), "raise_to_front" | "handoff_to_background"))
        {
            return Err(invalid("unknown voice_control command"));
        }
        reg.online = true;
        self.agents.insert(reg.agent_id.clone(), reg);
        Ok(())
    }

    pub fn unregister(&mut self, agent_id: &str) -> bool {
        self.agents.remove(agent_id).is_some()
    }

    pub fn set_online(&mut self, agent_id: &str, online: bool) -> bool {
        if let Some(a) = self.agents.get_mut(agent_id) {
            a.online = online;
            true
        } else {
            false
        }
    }

    /// Agents currently bridged through the hub (the Gate panel list).
    pub fn list(&self) -> Vec<McpAgentRegistration> {
        self.agents.values().cloned().collect()
    }

    pub fn get(&self, agent_id: &str) -> Option<McpAgentRegistration> {
        self.agents.get(agent_id).cloned()
    }

    pub fn online_count(&self) -> usize {
        self.agents.values().filter(|a| a.online).count()
    }
}

fn invalid(message: &str) -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::InvalidInput,
        message: message.to_owned(),
        retryable: false,
    }
}
