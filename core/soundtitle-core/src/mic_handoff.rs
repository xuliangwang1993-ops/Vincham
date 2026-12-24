//! Microphone handoff between a Gate agent and the voice lock.
//!
//! Contract: docs/gate-mic-handoff.md.
//!
//! One-to-one rule: whoever gives the microphone gets it back after the voice
//! lock finishes the read-out. Only when several agents are bridged does the
//! voice lock have to decide who receives the microphone next (by voice
//! command, defaulting to the agent that handed it over).

use serde::{Deserialize, Serialize};

use crate::error::{SoundTitleError, SoundTitleErrorCode};

fn handoff_error(code: SoundTitleErrorCode, message: &str) -> SoundTitleError {
    SoundTitleError {
        code,
        message: message.to_owned(),
        retryable: false,
    }
}

/// The two voice commands a Gate agent can accept (see gate-mic-handoff.md).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum VoiceCommand {
    /// Bring a background agent to the foreground.
    RaiseToFront,
    /// Hand the foreground microphone to a background agent.
    HandoffToBackground,
}

impl VoiceCommand {
    pub fn parse(text: &str) -> Option<Self> {
        match text.trim() {
            "raise_to_front" => Some(Self::RaiseToFront),
            "handoff_to_background" => Some(Self::HandoffToBackground),
            _ => None,
        }
    }

    pub fn as_str(self) -> &'static str {
        match self {
            Self::RaiseToFront => "raise_to_front",
            Self::HandoffToBackground => "handoff_to_background",
        }
    }
}

/// Where the microphone is in the handoff cycle.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "state", rename_all = "snake_case")]
pub enum MicHandoffState {
    Idle,
    /// The agent asked for the voice lock; the lock has not taken the mic yet.
    Requested {
        agent_id: String,
    },
    /// The voice lock holds the microphone and is listening for the read-out.
    Listening {
        agent_id: String,
    },
    /// Read-out done; the microphone goes back to `agent_id`.
    Returning {
        agent_id: String,
    },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MicHandoff {
    state: MicHandoffState,
}

impl Default for MicHandoff {
    fn default() -> Self {
        Self::new()
    }
}

impl MicHandoff {
    pub fn new() -> Self {
        Self {
            state: MicHandoffState::Idle,
        }
    }

    pub fn state(&self) -> &MicHandoffState {
        &self.state
    }

    /// Agent hands the microphone to the voice lock.
    ///
    /// `mic_handoff` must be true: only Gate agents that promised the handoff
    /// may enter this cycle.
    pub fn request(&mut self, agent_id: &str, mic_handoff: bool) -> Result<(), SoundTitleError> {
        if agent_id.trim().is_empty() || !mic_handoff {
            return Err(handoff_error(
                SoundTitleErrorCode::InvalidInput,
                "mic handoff requires a Gate agent that promised mic_handoff",
            ));
        }
        if !matches!(self.state, MicHandoffState::Idle) {
            return Err(handoff_error(
                SoundTitleErrorCode::PermissionDenied,
                "a microphone handoff is already in progress",
            ));
        }
        self.state = MicHandoffState::Requested {
            agent_id: agent_id.to_owned(),
        };
        Ok(())
    }

    /// The voice lock takes the microphone and starts listening.
    pub fn begin_listening(&mut self) -> Result<(), SoundTitleError> {
        match &self.state {
            MicHandoffState::Requested { agent_id } => {
                self.state = MicHandoffState::Listening {
                    agent_id: agent_id.clone(),
                };
                Ok(())
            }
            _ => Err(handoff_error(
                SoundTitleErrorCode::InvalidInput,
                "no pending microphone handoff request",
            )),
        }
    }

    /// The read-out finished (success or failure). Returns the agent that
    /// must get the microphone back.
    pub fn finish(&mut self) -> Result<String, SoundTitleError> {
        match &self.state {
            MicHandoffState::Listening { agent_id } => {
                let agent = agent_id.clone();
                self.state = MicHandoffState::Returning {
                    agent_id: agent.clone(),
                };
                Ok(agent)
            }
            _ => Err(handoff_error(
                SoundTitleErrorCode::InvalidInput,
                "the voice lock is not listening",
            )),
        }
    }

    /// The microphone was handed back; the cycle is over.
    pub fn acknowledge_return(&mut self) -> Result<(), SoundTitleError> {
        match &self.state {
            MicHandoffState::Returning { .. } => {
                self.state = MicHandoffState::Idle;
                Ok(())
            }
            _ => Err(handoff_error(
                SoundTitleErrorCode::InvalidInput,
                "no microphone return is pending",
            )),
        }
    }

    /// Abort the cycle; returns the agent that should get the microphone back.
    pub fn cancel(&mut self) -> Option<String> {
        let owner = match &self.state {
            MicHandoffState::Requested { agent_id }
            | MicHandoffState::Listening { agent_id }
            | MicHandoffState::Returning { agent_id } => Some(agent_id.clone()),
            MicHandoffState::Idle => None,
        };
        self.state = MicHandoffState::Idle;
        owner
    }

    /// Who currently holds (or is about to hold) the microphone.
    pub fn owner(&self) -> Option<&str> {
        match &self.state {
            MicHandoffState::Requested { agent_id }
            | MicHandoffState::Listening { agent_id }
            | MicHandoffState::Returning { agent_id } => Some(agent_id.as_str()),
            MicHandoffState::Idle => None,
        }
    }
}

/// Decide who gets the microphone after the read-out.
///
/// * one bridged agent  -> that agent gets it back (no allocation question);
/// * several agents     -> `voice_pick` if given, otherwise the agent that
///   handed the microphone over.
pub fn resolve_mic_return(
    handoff_owner: &str,
    bridged_agents: &[String],
    voice_pick: Option<&str>,
) -> Option<String> {
    if bridged_agents.len() <= 1 {
        return Some(handoff_owner.to_owned());
    }
    if let Some(pick) = voice_pick {
        if bridged_agents.iter().any(|a| a == pick) {
            return Some(pick.to_owned());
        }
        return None;
    }
    Some(handoff_owner.to_owned())
}
