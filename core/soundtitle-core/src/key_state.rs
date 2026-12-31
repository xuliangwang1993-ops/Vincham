use serde::{Deserialize, Serialize};

use crate::error::{SoundTitleError, SoundTitleErrorCode};

const REQUIRED_ROUNDS: u8 = 5;
pub const YELLOW_CONFIDENCE_THRESHOLD: f64 = 0.50;
pub const GREEN_CONFIDENCE_THRESHOLD: f64 = 0.80;

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
pub enum KeyColor {
    Red,
    Yellow,
    Green,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
pub enum KeyState {
    Unregistered,
    RedDayOne,
    YellowActive,
    GreenActive,
    Suspended,
    Revoked,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct VerificationRecord {
    pub sequence: u64,
    pub phase_at_record: KeyColor,
    pub semantic_verified: bool,
    pub voice_verified: bool,
    pub echo_clean: bool,
    pub voice_score: f64,
    pub recorded_at_ms: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct KeyStatus {
    pub color: KeyColor,
    pub state: KeyState,
    pub enrollment_round: u8,
    pub required_rounds: u8,
    pub can_gate_agent: bool,
    pub can_passive_enroll: bool,
    pub confidence: f64,
    pub history_len: usize,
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
    confidence: f64,
    history: Vec<VerificationRecord>,
}

impl KeyStateMachine {
    pub fn new() -> Self {
        Self {
            color: KeyColor::Red,
            state: KeyState::Unregistered,
            enrollment_round: 0,
            active_phrase_id: None,
            confidence: 0.0,
            history: Vec::new(),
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
            KeyState::RedDayOne | KeyState::YellowActive | KeyState::GreenActive => {
                Ok(self.status())
            }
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
            KeyState::RedDayOne | KeyState::YellowActive => {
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
            KeyState::RedDayOne | KeyState::YellowActive => {}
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
        let record = VerificationRecord {
            sequence: self.history.len() as u64 + 1,
            phase_at_record: self.color,
            semantic_verified: round.semantic_verified,
            voice_verified: round.voice_verified,
            echo_clean: round.echo_clean,
            voice_score: 1.0,
            recorded_at_ms: round.completed_at_ms,
        };
        self.history.push(record);
        self.recompute_confidence();
        if next_round == REQUIRED_ROUNDS {
            self.color = KeyColor::Green;
            self.state = KeyState::GreenActive;
            if self.confidence < GREEN_CONFIDENCE_THRESHOLD {
                self.confidence = GREEN_CONFIDENCE_THRESHOLD;
            }
        }
        Ok(self.status())
    }

    /// Record a verification event and upgrade or downgrade the SAME key
    /// according to confidence thresholds while preserving full history.
    pub fn record_verification(
        &mut self,
        semantic_verified: bool,
        voice_verified: bool,
        echo_clean: bool,
        voice_score: f64,
        recorded_at_ms: i64,
    ) -> Result<KeyStatus, SoundTitleError> {
        match self.state {
            KeyState::Unregistered => return Err(key_not_ready()),
            KeyState::Suspended | KeyState::Revoked => return Err(inactive_key()),
            KeyState::RedDayOne | KeyState::YellowActive | KeyState::GreenActive => {}
        }
        if recorded_at_ms < 0 || !voice_score.is_finite() {
            return Err(invalid_input());
        }
        let clamped = voice_score.clamp(0.0, 1.0);
        let record = VerificationRecord {
            sequence: self.history.len() as u64 + 1,
            phase_at_record: self.color,
            semantic_verified,
            voice_verified,
            echo_clean,
            voice_score: clamped,
            recorded_at_ms,
        };
        self.history.push(record);
        self.recompute_confidence();
        self.apply_confidence_transition();
        Ok(self.status())
    }

    pub fn history(&self) -> &[VerificationRecord] {
        &self.history
    }

    pub fn confidence(&self) -> f64 {
        self.confidence
    }

    pub fn suspend(&mut self) -> Result<KeyStatus, SoundTitleError> {
        match self.state {
            KeyState::RedDayOne | KeyState::YellowActive | KeyState::GreenActive => {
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
            can_gate_agent: matches!(
                self.state,
                KeyState::RedDayOne | KeyState::YellowActive | KeyState::GreenActive
            ),
            can_passive_enroll: matches!(self.state, KeyState::YellowActive | KeyState::GreenActive),
            confidence: self.confidence,
            history_len: self.history.len(),
        }
    }

    pub fn is_green_active(&self) -> bool {
        self.state == KeyState::GreenActive
    }

    pub fn can_gate_agent(&self) -> bool {
        matches!(
            self.state,
            KeyState::RedDayOne | KeyState::YellowActive | KeyState::GreenActive
        )
    }

    fn recompute_confidence(&mut self) {
        if self.history.is_empty() {
            self.confidence = 0.0;
            return;
        }
        let sum: f64 = self
            .history
            .iter()
            .map(|r| {
                if r.semantic_verified && r.voice_verified && r.echo_clean {
                    r.voice_score
                } else {
                    0.0
                }
            })
            .sum();
        self.confidence = (sum / self.history.len() as f64).clamp(0.0, 1.0);
    }

    fn apply_confidence_transition(&mut self) {
        if self.confidence >= GREEN_CONFIDENCE_THRESHOLD {
            self.color = KeyColor::Green;
            self.state = KeyState::GreenActive;
        } else if self.confidence >= YELLOW_CONFIDENCE_THRESHOLD {
            self.color = KeyColor::Yellow;
            self.state = KeyState::YellowActive;
        } else {
            self.color = KeyColor::Red;
            self.state = KeyState::RedDayOne;
        }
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn confidence_transitions_preserve_history() {
        let mut sm = KeyStateMachine::new();
        sm.activate_day_one().expect("activate");

        // Red phase: low score stays Red
        let s = sm
            .record_verification(true, true, true, 0.30, 100)
            .expect("red record");
        assert_eq!(s.color, KeyColor::Red);
        assert_eq!(s.state, KeyState::RedDayOne);
        assert_eq!(s.history_len, 1);

        // Upgrade to Yellow (confidence >= 0.50)
        let s = sm
            .record_verification(true, true, true, 0.90, 200)
            .expect("yellow record");
        assert_eq!(s.color, KeyColor::Yellow);
        assert_eq!(s.state, KeyState::YellowActive);
        assert_eq!(s.history_len, 2);

        // Upgrade to Green (average >= 0.80)
        for i in 0..4 {
            sm.record_verification(true, true, true, 1.0, 300 + i * 100)
                .expect("green boost");
        }
        let s = sm.status();
        assert_eq!(s.color, KeyColor::Green);
        assert_eq!(s.state, KeyState::GreenActive);
        assert_eq!(s.history_len, 6);
        assert!(s.confidence >= GREEN_CONFIDENCE_THRESHOLD);

        // Downgrade on repeated failures, history never lost
        for i in 0..4 {
            sm.record_verification(true, false, true, 0.0, 800 + i * 100)
                .expect("failure");
        }
        let s = sm.status();
        assert_eq!(s.history_len, 10);
        assert!(s.confidence < GREEN_CONFIDENCE_THRESHOLD);
        assert_ne!(s.color, KeyColor::Green);
    }
}
