use serde::{Deserialize, Serialize};

use crate::error::{SoundTitleError, SoundTitleErrorCode};

const REQUIRED_ROUNDS: u8 = 5;

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
pub enum KeyColor {
    Red,
    Green,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
pub enum KeyState {
    Unregistered,
    RedDayOne,
    GreenActive,
    Suspended,
    Revoked,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct KeyStatus {
    pub color: KeyColor,
    pub state: KeyState,
    pub enrollment_round: u8,
    pub required_rounds: u8,
    pub can_gate_agent: bool,
    pub can_passive_enroll: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct EnrollmentRound {
    pub round: u8,
    pub phrase_id: String,
    pub semantic_verified: bool,
    pub voice_verified: bool,
    pub echo_clean: bool,
    pub completed_at_ms: i64,
}

pub struct KeyStateMachine {
    color: KeyColor,
    state: KeyState,
    enrollment_round: u8,
    active_phrase_id: Option<String>,
}

impl KeyStateMachine {
    pub fn new() -> Self {
        Self {
            color: KeyColor::Red,
            state: KeyState::Unregistered,
            enrollment_round: 0,
            active_phrase_id: None,
        }
    }

    pub fn activate_day_one(&mut self) -> Result<KeyStatus, SoundTitleError> {
        match self.state {
            KeyState::Unregistered => {
                self.color = KeyColor::Red;
                self.state = KeyState::RedDayOne;
                self.enrollment_round = 0;
                Ok(self.status())
            }
            KeyState::RedDayOne | KeyState::GreenActive => Ok(self.status()),
            KeyState::Suspended | KeyState::Revoked => Err(inactive_key()),
        }
    }

    pub fn start_enrollment(
        &mut self,
        phrase_id: &str,
    ) -> Result<EnrollmentRound, SoundTitleError> {
        if phrase_id.trim().is_empty() {
            return Err(invalid_input());
        }

        match self.state {
            KeyState::Unregistered => {
                let _ = self.activate_day_one()?;
                self.active_phrase_id = Some(phrase_id.to_owned());
                Ok(self.round_template(phrase_id))
            }
            KeyState::RedDayOne => {
                match &self.active_phrase_id {
                    Some(active) if self.enrollment_round > 0 && active != phrase_id => {
                        return Err(invalid_input());
                    }
                    Some(_) => {}
                    None => self.active_phrase_id = Some(phrase_id.to_owned()),
                }
                if self.enrollment_round == 0 {
                    self.active_phrase_id = Some(phrase_id.to_owned());
                }
                Ok(self.round_template(phrase_id))
            }
            KeyState::GreenActive => Err(invalid_input()),
            KeyState::Suspended | KeyState::Revoked => Err(inactive_key()),
        }
    }

    pub(crate) fn validate_enrollment_round(
        &self,
        round: &EnrollmentRound,
    ) -> Result<(), SoundTitleError> {
        match self.state {
            KeyState::RedDayOne => {}
            KeyState::Unregistered => return Err(key_not_ready()),
            KeyState::GreenActive => return Err(invalid_input()),
            KeyState::Suspended | KeyState::Revoked => return Err(inactive_key()),
        }

        let active_phrase = match &self.active_phrase_id {
            Some(phrase_id) => phrase_id,
            None => return Err(key_not_ready()),
        };
        if round.phrase_id.trim().is_empty() || round.phrase_id != *active_phrase {
            return Err(invalid_input());
        }
        if round.completed_at_ms < 0 {
            return Err(invalid_input());
        }

        let expected_round = match self.enrollment_round.checked_add(1) {
            Some(value) if value <= REQUIRED_ROUNDS => value,
            _ => return Err(invalid_input()),
        };
        if round.round != expected_round {
            return Err(invalid_input());
        }
        if !round.semantic_verified {
            return Err(semantic_rejected());
        }
        if !round.voice_verified {
            return Err(voice_rejected());
        }
        if !round.echo_clean {
            return Err(echo_contaminated());
        }

        Ok(())
    }

    pub fn submit_enrollment_round(
        &mut self,
        round: &EnrollmentRound,
    ) -> Result<KeyStatus, SoundTitleError> {
        self.validate_enrollment_round(round)?;

        let next_round = self.enrollment_round.saturating_add(1);
        self.enrollment_round = next_round;
        if next_round == REQUIRED_ROUNDS {
            self.color = KeyColor::Green;
            self.state = KeyState::GreenActive;
        }
        Ok(self.status())
    }

    pub fn suspend(&mut self) -> Result<KeyStatus, SoundTitleError> {
        match self.state {
            KeyState::RedDayOne | KeyState::GreenActive => {
                self.state = KeyState::Suspended;
                Ok(self.status())
            }
            KeyState::Unregistered => Err(key_not_ready()),
            KeyState::Suspended | KeyState::Revoked => Err(inactive_key()),
        }
    }

    pub fn revoke(&mut self) -> Result<KeyStatus, SoundTitleError> {
        if self.state == KeyState::Revoked {
            return Err(inactive_key());
        }
        self.state = KeyState::Revoked;
        Ok(self.status())
    }

    pub fn status(&self) -> KeyStatus {
        KeyStatus {
            color: self.color,
            state: self.state,
            enrollment_round: self.enrollment_round,
            required_rounds: REQUIRED_ROUNDS,
            can_gate_agent: matches!(self.state, KeyState::RedDayOne | KeyState::GreenActive),
            can_passive_enroll: self.state == KeyState::GreenActive,
        }
    }

    pub fn is_green_active(&self) -> bool {
        self.state == KeyState::GreenActive
    }

    pub fn can_gate_agent(&self) -> bool {
        matches!(self.state, KeyState::RedDayOne | KeyState::GreenActive)
    }

    fn round_template(&self, phrase_id: &str) -> EnrollmentRound {
        EnrollmentRound {
            round: self.enrollment_round.saturating_add(1),
            phrase_id: phrase_id.to_owned(),
            semantic_verified: false,
            voice_verified: false,
            echo_clean: false,
            completed_at_ms: 0,
        }
    }
}

impl Default for KeyStateMachine {
    fn default() -> Self {
        Self::new()
    }
}

fn invalid_input() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::InvalidInput,
        message: "invalid enrollment input".to_owned(),
        retryable: false,
    }
}

fn key_not_ready() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::KeyNotReady,
        message: "key is not ready".to_owned(),
        retryable: false,
    }
}

fn semantic_rejected() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::SemanticPasswordRejected,
        message: "semantic verification required".to_owned(),
        retryable: false,
    }
}

fn voice_rejected() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::VoiceRejected,
        message: "voice verification required".to_owned(),
        retryable: false,
    }
}

fn echo_contaminated() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::EchoContamination,
        message: "echo check required".to_owned(),
        retryable: false,
    }
}

fn inactive_key() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::PermissionDenied,
        message: "key is not active".to_owned(),
        retryable: false,
    }
}
