use std::collections::{HashMap, HashSet};
use std::sync::atomic::{AtomicI64, Ordering};
use std::sync::Arc;
use std::time::{SystemTime, UNIX_EPOCH};

use base64::{engine::general_purpose::STANDARD, Engine as _};
use hmac::{Hmac, Mac};
use rand::rngs::OsRng;
use rand::RngCore;
use serde::{Deserialize, Serialize};
use sha2::Sha256;
use subtle::ConstantTimeEq;
use zeroize::{Zeroize, Zeroizing};

use crate::audit::{AuditChain, AuditEvent, InMemoryAuditChain};
use crate::crypto::{CryptoVault, EncryptedVoiceprint, SemanticPasswordHash};
use crate::error::{SoundTitleError, SoundTitleErrorCode};
use crate::key_state::{EnrollmentRound, KeyColor, KeyState, KeyStateMachine, KeyStatus};

const PROTOCOL_VERSION: &str = "1.0";
const HMAC_ALGORITHM: &str = "HMAC-SHA256";
const HIGH_RISK_THRESHOLD: u8 = 7;
const CHALLENGE_TTL_MS: i64 = 30_000;
const TOKEN_TTL_MS: i64 = 60_000;
const MIN_NONCE_LEN: usize = 16;

const REASON_ALLOWED: &str = "allowed";
const REASON_INVALID_REQUEST: &str = "invalid_request";
const REASON_KEY_NOT_READY: &str = "key_not_ready";
const REASON_KEY_NOT_ACTIVE: &str = "key_not_active";
const REASON_RED_KEY_RESTRICTED: &str = "red_key_restricted";
const REASON_KEY_SUSPENDED: &str = "key_suspended";
const REASON_KEY_REVOKED: &str = "key_revoked";
const REASON_CHALLENGE_NOT_FOUND: &str = "challenge_not_found";
const REASON_CHALLENGE_REPLAY: &str = "challenge_replay";
const REASON_CHALLENGE_EXPIRED: &str = "challenge_expired";
const REASON_CREDENTIALS_NOT_READY: &str = "credentials_not_ready";
const REASON_AUDIO_SESSION_MISMATCH: &str = "audio_session_mismatch";
const REASON_SEMANTIC_PASSWORD_REJECTED: &str = "semantic_password_rejected";
const REASON_VOICEPRINT_REJECTED: &str = "voiceprint_rejected";
const REASON_ECHO_CONTAMINATION: &str = "echo_contamination";
const REASON_INVALID_TOKEN: &str = "invalid_token";
const REASON_TOKEN_CONSUMED: &str = "token_consumed";
const REASON_TOKEN_REVOKED: &str = "token_revoked";
const REASON_TOKEN_BINDING_MISMATCH: &str = "token_binding_mismatch";
const REASON_INVALID_ENROLLMENT: &str = "invalid_enrollment";
const REASON_CRYPTO_FAILURE: &str = "crypto_failure";

type HmacSha256 = Hmac<Sha256>;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub enum AgentTransport {
    Mcp,
    LocalIpc,
    RestWebhook,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct GateChallengeRequest {
    pub protocol_version: String, // "1.0"
    pub agent_id: String,
    pub operation: String,
    pub risk_level: u8,
    pub transport: AgentTransport,
    pub nonce: String,
    pub issued_at_ms: i64,
    /// Agent promises to hand its microphone to the voice lock for read-out
    /// (see docs/gate-mic-handoff.md). Optional; defaults to false.
    #[serde(default)]
    pub mic_handoff: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct GateChallenge {
    pub protocol_version: String, // "1.0"
    pub challenge_id: String,
    pub agent_id: String,
    pub operation: String,
    pub nonce: String,
    pub expires_at_ms: i64,
    pub required_key: KeyColor,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct GateVerificationRequest {
    pub protocol_version: String, // "1.0"
    pub challenge_id: String,
    pub semantic_password: String,
    pub voiceprint_vector_b64: String,
    pub audio_session_id: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct GateToken {
    pub protocol_version: String, // "1.0"
    pub token: String,
    pub challenge_id: String,
    pub agent_id: String,
    pub operation: String,
    pub issued_at_ms: i64,
    pub expires_at_ms: i64,
    pub nonce: String,
    pub mac_algorithm: String, // "HMAC-SHA256"
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct GateDecision {
    pub allowed: bool,
    pub reason_code: String,
    pub token: Option<GateToken>,
    pub audit_event_id: String,
}

pub trait AgentGate: Send + Sync {
    fn issue_challenge(
        &mut self,
        request: GateChallengeRequest,
    ) -> Result<GateChallenge, crate::error::SoundTitleError>;

    fn verify_and_issue(
        &mut self,
        request: GateVerificationRequest,
    ) -> Result<GateDecision, crate::error::SoundTitleError>;

    fn revoke_token(&mut self, token: &str) -> Result<(), crate::error::SoundTitleError>;
}

pub trait GateClock: Send + Sync {
    fn now_ms(&self) -> i64;
}

pub(crate) struct GateSystemClock {}

impl GateClock for GateSystemClock {
    fn now_ms(&self) -> i64 {
        current_time_ms()
    }
}

pub struct ManualClock {
    now_ms: AtomicI64,
}

impl ManualClock {
    pub fn new(now_ms: i64) -> Self {
        Self {
            now_ms: AtomicI64::new(now_ms),
        }
    }

    pub fn set(&self, now_ms: i64) {
        self.now_ms.store(now_ms, Ordering::SeqCst);
    }

    pub fn advance(&self, delta_ms: i64) {
        let current = self.now_ms.load(Ordering::SeqCst);
        self.now_ms
            .store(current.saturating_add(delta_ms), Ordering::SeqCst);
    }
}

impl GateClock for ManualClock {
    fn now_ms(&self) -> i64 {
        self.now_ms.load(Ordering::SeqCst)
    }
}

#[derive(Clone)]
pub struct GateCredentials {
    pub semantic_password_hash: SemanticPasswordHash,
    pub encrypted_voiceprint: EncryptedVoiceprint,
    pub expected_audio_session_id: String,
}

#[derive(Clone)]
struct ChallengeRecord {
    challenge_id: String,
    agent_id: String,
    operation: String,
    nonce: String,
    expires_at_ms: i64,
    required_key: KeyColor,
    consumed: bool,
}

#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
pub struct GateReadiness {
    pub transport_ready: bool,
    pub capture_ready: bool,
    pub active_challenges: u32,
    pub active_tokens: u32,
    pub low_risk_denoise_allowed: bool,
    pub green_operations_allowed: bool,
}

pub struct SoundTitleGate {
    vault: Arc<dyn CryptoVault>,
    audit: InMemoryAuditChain,
    key_state: KeyStateMachine,
    semantic_password_hash: Option<SemanticPasswordHash>,
    encrypted_voiceprint: Option<EncryptedVoiceprint>,
    expected_audio_session_id: Option<String>,
    enrollment_key_id: Option<String>,
    enrollment_aad: Option<Vec<u8>>,
    challenges: HashMap<String, ChallengeRecord>,
    revoked_tokens: HashSet<String>,
    consumed_tokens: HashSet<String>,
    token_key: Zeroizing<[u8; 32]>,
    clock: Arc<dyn GateClock>,
    transport_ready: bool,
    capture_ready: bool,
}

impl SoundTitleGate {
    pub fn new(
        vault: Arc<dyn CryptoVault>,
        key_state: KeyStateMachine,
        token_key: [u8; 32],
    ) -> Self {
        Self::with_clock(vault, key_state, token_key, Arc::new(GateSystemClock {}))
    }

    pub fn with_clock(
        vault: Arc<dyn CryptoVault>,
        key_state: KeyStateMachine,
        token_key: [u8; 32],
        clock: Arc<dyn GateClock>,
    ) -> Self {
        Self {
            vault,
            audit: InMemoryAuditChain::new(),
            key_state,
            semantic_password_hash: None,
            encrypted_voiceprint: None,
            expected_audio_session_id: None,
            enrollment_key_id: None,
            enrollment_aad: None,
            challenges: HashMap::new(),
            revoked_tokens: HashSet::new(),
            consumed_tokens: HashSet::new(),
            token_key: Zeroizing::new(token_key),
            clock,
            transport_ready: false,
            capture_ready: false,
        }
    }

    pub fn ephemeral(
        vault: Arc<dyn CryptoVault>,
        key_state: KeyStateMachine,
    ) -> Result<Self, SoundTitleError> {
        let mut token_key = generate_secret_key()?;
        let gate = Self::new(vault, key_state, token_key);
        token_key.zeroize();
        Ok(gate)
    }

    pub fn configure_credentials(
        &mut self,
        credentials: GateCredentials,
    ) -> Result<(), SoundTitleError> {
        if credentials.expected_audio_session_id.trim().is_empty() {
            return Err(invalid_gate_input());
        }
        self.semantic_password_hash = Some(credentials.semantic_password_hash);
        self.encrypted_voiceprint = Some(credentials.encrypted_voiceprint);
        self.expected_audio_session_id = Some(credentials.expected_audio_session_id);
        Ok(())
    }

    pub fn configure_enrollment_context(
        &mut self,
        key_id: &str,
        device_id: &str,
    ) -> Result<(), SoundTitleError> {
        if key_id.trim().is_empty() || device_id.trim().is_empty() {
            return Err(invalid_gate_input());
        }
        let mut aad = Vec::new();
        aad.extend_from_slice(b"soundtitle.voiceprint.v1");
        push_length_prefixed(&mut aad, key_id.as_bytes());
        push_length_prefixed(&mut aad, device_id.as_bytes());
        self.enrollment_key_id = Some(key_id.to_owned());
        self.enrollment_aad = Some(aad);
        Ok(())
    }

    pub fn set_audio_session_id(&mut self, session_id: &str) -> Result<(), SoundTitleError> {
        if session_id.trim().is_empty() {
            return Err(invalid_gate_input());
        }
        self.expected_audio_session_id = Some(session_id.to_owned());
        Ok(())
    }

    #[allow(dead_code)]
    pub(crate) fn expected_audio_session_id(&self) -> Option<&str> {
        self.expected_audio_session_id.as_deref()
    }

    #[allow(dead_code)]
    pub(crate) fn set_bridge_readiness(&mut self, transport_ready: bool, capture_ready: bool) {
        self.transport_ready = transport_ready;
        self.capture_ready = capture_ready;
    }

    #[allow(dead_code)]
    pub(crate) fn replace_vault_and_token_key(
        &mut self,
        vault: Arc<dyn CryptoVault>,
        mut token_key: [u8; 32],
    ) {
        self.vault = vault;
        self.token_key = Zeroizing::new(token_key);
        token_key.zeroize();
    }

    pub fn read_readiness(&self, now_ms: i64) -> GateReadiness {
        let active_challenges = self
            .challenges
            .values()
            .filter(|record| !record.consumed && now_ms < record.expires_at_ms)
            .count() as u32;
        let status = self.key_state.status();
        let green_operations_allowed = status.state == KeyState::GreenActive;
        GateReadiness {
            transport_ready: self.transport_ready,
            capture_ready: self.capture_ready,
            active_challenges,
            active_tokens: 0,
            low_risk_denoise_allowed: status.can_gate_agent,
            green_operations_allowed,
        }
    }

    pub fn key_status(&self) -> KeyStatus {
        self.key_state.status()
    }

    pub fn start_enrollment(
        &mut self,
        phrase_id: &str,
    ) -> Result<EnrollmentRound, SoundTitleError> {
        match self.key_state.start_enrollment(phrase_id) {
            Ok(round) => {
                let _ = self.audit.append(
                    "enrollment.start",
                    "system",
                    "started",
                    b"enrollment_started",
                )?;
                Ok(round)
            }
            Err(error) => {
                self.audit_enrollment_rejection("enrollment.start", &error)?;
                Err(error)
            }
        }
    }

    pub fn submit_enrollment_round_with_vector(
        &mut self,
        round: &EnrollmentRound,
        vector_b64: &str,
    ) -> Result<KeyStatus, SoundTitleError> {
        if let Err(error) = self.key_state.validate_enrollment_round(round) {
            self.audit_enrollment_rejection("enrollment.round", &error)?;
            return Err(error);
        }

        let key_id = match self.enrollment_key_id.as_deref() {
            Some(value) => value,
            None => {
                let _ = self.record_rejection(
                    "enrollment.round",
                    "system",
                    REASON_CREDENTIALS_NOT_READY,
                )?;
                return Err(key_not_ready());
            }
        };
        let aad = match self.enrollment_aad.as_deref() {
            Some(value) => value,
            None => {
                let _ = self.record_rejection(
                    "enrollment.round",
                    "system",
                    REASON_CREDENTIALS_NOT_READY,
                )?;
                return Err(key_not_ready());
            }
        };

        let vector = match STANDARD.decode(vector_b64) {
            Ok(bytes) if !bytes.is_empty() => Zeroizing::new(bytes),
            _ => {
                let _ = self.record_rejection(
                    "enrollment.round",
                    "system",
                    REASON_VOICEPRINT_REJECTED,
                )?;
                return Err(voice_rejected());
            }
        };

        let encrypted = match self
            .vault
            .encrypt_voiceprint(key_id, vector.as_slice(), aad)
        {
            Ok(value) => value,
            Err(_) => {
                let _ =
                    self.record_rejection("enrollment.round", "system", REASON_CRYPTO_FAILURE)?;
                return Err(crypto_operation_failed());
            }
        };

        let status = match self.key_state.submit_enrollment_round(round) {
            Ok(value) => value,
            Err(error) => {
                self.audit_enrollment_rejection("enrollment.round", &error)?;
                return Err(error);
            }
        };
        self.encrypted_voiceprint = Some(encrypted);
        let _ = self.audit.append(
            "enrollment.round",
            "system",
            "accepted",
            b"enrollment_round_accepted",
        )?;
        Ok(status)
    }

    pub fn update_semantic_password(&mut self, password: &str) -> Result<(), SoundTitleError> {
        if password.is_empty() {
            let _ =
                self.record_rejection("enrollment.password", "system", REASON_INVALID_REQUEST)?;
            return Err(invalid_gate_input());
        }

        let hash = match self.vault.hash_semantic_password(password) {
            Ok(value) => value,
            Err(_) => {
                let _ =
                    self.record_rejection("enrollment.password", "system", REASON_CRYPTO_FAILURE)?;
                return Err(crypto_operation_failed());
            }
        };
        let _ = self.audit.append(
            "enrollment.password",
            "system",
            "updated",
            b"semantic_password_updated",
        )?;
        self.semantic_password_hash = Some(hash);
        Ok(())
    }

    pub fn suspend_key(&mut self) -> Result<KeyStatus, SoundTitleError> {
        match self.key_state.suspend() {
            Ok(status) => {
                let _ = self
                    .audit
                    .append("key.state", "system", "suspended", b"key_suspended")?;
                Ok(status)
            }
            Err(error) => {
                let reason = key_state_rejection_reason(&error.code);
                let _ = self.record_rejection("key.state", "system", reason)?;
                Err(error)
            }
        }
    }

    pub fn revoke_key(&mut self) -> Result<KeyStatus, SoundTitleError> {
        match self.key_state.revoke() {
            Ok(status) => {
                let _ = self
                    .audit
                    .append("key.state", "system", "revoked", b"key_revoked")?;
                Ok(status)
            }
            Err(error) => {
                let reason = key_state_rejection_reason(&error.code);
                let _ = self.record_rejection("key.state", "system", reason)?;
                Err(error)
            }
        }
    }

    pub fn verify_token(&self, token: &GateToken) -> Result<bool, SoundTitleError> {
        let status = self.key_state.status();
        if !status.can_gate_agent {
            return Ok(false);
        }
        if token.operation != "denoise" && !self.key_state.is_green_active() {
            return Ok(false);
        }
        if token.protocol_version != PROTOCOL_VERSION
            || token.mac_algorithm != HMAC_ALGORITHM
            || token.challenge_id.trim().is_empty()
            || token.agent_id.trim().is_empty()
            || token.operation.trim().is_empty()
            || token.nonce.trim().is_empty()
            || !is_lowercase_hex_digest(&token.token)
            || token.issued_at_ms < 0
            || token.expires_at_ms <= token.issued_at_ms
            || token.expires_at_ms.saturating_sub(token.issued_at_ms) > TOKEN_TTL_MS
        {
            return Ok(false);
        }
        let now = self.clock.now_ms();
        if now < token.issued_at_ms || now >= token.expires_at_ms {
            return Ok(false);
        }
        if self.revoked_tokens.contains(&token.token) || self.consumed_tokens.contains(&token.token)
        {
            return Ok(false);
        }
        let expected = self.compute_token_mac(token)?;
        let matches = bool::from(expected.as_bytes().ct_eq(token.token.as_bytes()));
        Ok(matches)
    }

    pub fn verify_token_for(
        &self,
        token: &GateToken,
        agent_id: &str,
        operation: &str,
    ) -> Result<bool, SoundTitleError> {
        if !self.verify_token(token)? {
            return Ok(false);
        }
        let actor_matches = bool::from(token.agent_id.as_bytes().ct_eq(agent_id.as_bytes()));
        let operation_matches = bool::from(token.operation.as_bytes().ct_eq(operation.as_bytes()));
        Ok(actor_matches && operation_matches)
    }

    pub fn consume_token_for(
        &mut self,
        token: &GateToken,
        agent_id: &str,
        operation: &str,
    ) -> Result<bool, SoundTitleError> {
        let actor = if agent_id.trim().is_empty() {
            "unknown"
        } else {
            agent_id
        };
        if let Some(reason_code) =
            self.token_consumption_rejection_reason(token, agent_id, operation)?
        {
            let _ = self.record_rejection("gate.token", actor, reason_code)?;
            return Ok(false);
        }
        self.consumed_tokens.insert(token.token.clone());
        let _ = self
            .audit
            .append("gate.token", actor, "consumed", b"token_consumed")?;
        Ok(true)
    }

    fn token_consumption_rejection_reason(
        &self,
        token: &GateToken,
        agent_id: &str,
        operation: &str,
    ) -> Result<Option<&'static str>, SoundTitleError> {
        let status = self.key_state.status();
        if !status.can_gate_agent {
            let reason = match status.state {
                KeyState::Unregistered => REASON_KEY_NOT_READY,
                KeyState::RedDayOne | KeyState::YellowActive => REASON_RED_KEY_RESTRICTED,
                KeyState::GreenActive => REASON_ALLOWED,
                KeyState::Suspended => REASON_KEY_SUSPENDED,
                KeyState::Revoked => REASON_KEY_REVOKED,
            };
            return Ok(Some(reason));
        }
        let actor_matches = bool::from(token.agent_id.as_bytes().ct_eq(agent_id.as_bytes()));
        let operation_matches = bool::from(token.operation.as_bytes().ct_eq(operation.as_bytes()));
        if !actor_matches || !operation_matches {
            return Ok(Some(REASON_TOKEN_BINDING_MISMATCH));
        }
        if self.consumed_tokens.contains(&token.token) {
            return Ok(Some(REASON_TOKEN_CONSUMED));
        }
        if self.revoked_tokens.contains(&token.token) {
            return Ok(Some(REASON_TOKEN_REVOKED));
        }
        if token.operation != "denoise" && !self.key_state.is_green_active() {
            return Ok(Some(REASON_RED_KEY_RESTRICTED));
        }
        if !self.verify_token(token)? {
            return Ok(Some(REASON_INVALID_TOKEN));
        }
        Ok(None)
    }

    pub fn audit_events(&self) -> &[AuditEvent] {
        self.audit.events()
    }

    pub fn audit_is_valid(&self) -> Result<bool, SoundTitleError> {
        self.audit.verify()
    }

    fn audit_enrollment_rejection(
        &mut self,
        event_type: &str,
        error: &SoundTitleError,
    ) -> Result<(), SoundTitleError> {
        let reason = enrollment_rejection_reason(error);
        let _ = self.record_rejection(event_type, "system", reason)?;
        Ok(())
    }

    fn record_rejection(
        &mut self,
        event_type: &str,
        actor: &str,
        reason_code: &str,
    ) -> Result<String, SoundTitleError> {
        let audit_actor = if actor.trim().is_empty() {
            "unknown"
        } else {
            actor
        };
        let event =
            self.audit
                .append(event_type, audit_actor, "rejected", reason_code.as_bytes())?;
        Ok(event.event_id)
    }

    fn reject_verification(
        &mut self,
        actor: &str,
        reason_code: &str,
    ) -> Result<GateDecision, SoundTitleError> {
        let audit_event_id = self.record_rejection("gate.verify", actor, reason_code)?;
        Ok(GateDecision {
            allowed: false,
            reason_code: reason_code.to_owned(),
            token: None,
            audit_event_id,
        })
    }

    fn compute_token_mac(&self, token: &GateToken) -> Result<String, SoundTitleError> {
        let mut mac =
            HmacSha256::new_from_slice(&self.token_key[..]).map_err(|_| gate_operation_failed())?;
        mac.update(&canonical_token_bytes(token));
        let result = mac.finalize().into_bytes();
        Ok(hex_encode(result.as_slice()))
    }

    fn generate_challenge_id(&self) -> Result<String, SoundTitleError> {
        for _ in 0..8 {
            let candidate = random_identifier("chl_")?;
            if !self.challenges.contains_key(&candidate) {
                return Ok(candidate);
            }
        }
        Err(gate_operation_failed())
    }
}

impl AgentGate for SoundTitleGate {
    fn issue_challenge(
        &mut self,
        request: GateChallengeRequest,
    ) -> Result<GateChallenge, SoundTitleError> {
        if request.protocol_version != PROTOCOL_VERSION
            || request.agent_id.trim().is_empty()
            || request.operation.trim().is_empty()
            || request.nonce.len() < MIN_NONCE_LEN
            || request.issued_at_ms < 0
        {
            let _ = self.record_rejection("gate.challenge", "unknown", REASON_INVALID_REQUEST)?;
            return Err(invalid_gate_input());
        }

        let status = self.key_state.status();
        if !status.can_gate_agent {
            let reason = key_rejection_reason(status.state);
            let _ = self.record_rejection("gate.challenge", &request.agent_id, reason)?;
            return Err(key_state_error(status.state));
        }

        let required_key =
            if request.operation == "denoise" && request.risk_level < HIGH_RISK_THRESHOLD {
                KeyColor::Red
            } else {
                KeyColor::Green
            };
        if required_key == KeyColor::Green && !self.key_state.is_green_active() {
            let _ = self.record_rejection(
                "gate.challenge",
                &request.agent_id,
                REASON_RED_KEY_RESTRICTED,
            )?;
            return Err(red_key_restricted());
        }

        let now = self.clock.now_ms();
        let challenge_id = self.generate_challenge_id()?;
        let nonce = random_identifier("")?;
        let expires_at_ms = now.saturating_add(CHALLENGE_TTL_MS);
        let challenge = GateChallenge {
            protocol_version: PROTOCOL_VERSION.to_owned(),
            challenge_id: challenge_id.clone(),
            agent_id: request.agent_id.clone(),
            operation: request.operation.clone(),
            nonce: nonce.clone(),
            expires_at_ms,
            required_key,
        };
        let _ = self.audit.append(
            "gate.challenge",
            &request.agent_id,
            "issued",
            b"challenge_issued",
        )?;
        self.challenges.insert(
            challenge_id.clone(),
            ChallengeRecord {
                challenge_id,
                agent_id: request.agent_id,
                operation: request.operation,
                nonce,
                expires_at_ms,
                required_key,
                consumed: false,
            },
        );
        Ok(challenge)
    }

    fn verify_and_issue(
        &mut self,
        request: GateVerificationRequest,
    ) -> Result<GateDecision, SoundTitleError> {
        let GateVerificationRequest {
            protocol_version,
            challenge_id,
            semantic_password,
            voiceprint_vector_b64,
            audio_session_id,
        } = request;
        let password = Zeroizing::new(semantic_password);
        let vector_b64 = Zeroizing::new(voiceprint_vector_b64);

        if protocol_version != PROTOCOL_VERSION
            || challenge_id.trim().is_empty()
            || password.is_empty()
            || vector_b64.trim().is_empty()
            || audio_session_id.trim().is_empty()
        {
            return self.reject_verification("unknown", REASON_INVALID_REQUEST);
        }

        let challenge = match self.challenges.get(&challenge_id) {
            Some(record) => record.clone(),
            None => {
                return self.reject_verification("unknown", REASON_CHALLENGE_NOT_FOUND);
            }
        };
        let actor = challenge.agent_id.clone();
        if challenge.consumed {
            return self.reject_verification(&actor, REASON_CHALLENGE_REPLAY);
        }
        let now = self.clock.now_ms();
        if now >= challenge.expires_at_ms {
            return self.reject_verification(&actor, REASON_CHALLENGE_EXPIRED);
        }
        if let Some(record) = self.challenges.get_mut(&challenge.challenge_id) {
            record.consumed = true;
        }

        let status = self.key_state.status();
        if !status.can_gate_agent {
            let reason = key_rejection_reason(status.state);
            return self.reject_verification(&actor, reason);
        }
        if challenge.required_key == KeyColor::Green && !self.key_state.is_green_active() {
            return self.reject_verification(&actor, REASON_RED_KEY_RESTRICTED);
        }

        let (semantic_hash, encrypted_voiceprint, expected_session) = match (
            &self.semantic_password_hash,
            &self.encrypted_voiceprint,
            &self.expected_audio_session_id,
        ) {
            (Some(hash), Some(voiceprint), Some(session)) => {
                (hash.clone(), voiceprint.clone(), session.clone())
            }
            _ => return self.reject_verification(&actor, REASON_CREDENTIALS_NOT_READY),
        };
        if audio_session_id != expected_session.as_str() {
            return self.reject_verification(&actor, REASON_AUDIO_SESSION_MISMATCH);
        }

        let semantic_ok = matches!(
            self.vault
                .verify_semantic_password(password.as_str(), &semantic_hash),
            Ok(true)
        );
        let voice_ok = match STANDARD.decode(vector_b64.as_str()) {
            Ok(bytes) if !bytes.is_empty() => {
                let vector = Zeroizing::new(bytes);
                matches!(
                    self.vault
                        .verify_voiceprint(&encrypted_voiceprint, vector.as_slice()),
                    Ok(true)
                )
            }
            _ => false,
        };

        if !semantic_ok {
            return self.reject_verification(&actor, REASON_SEMANTIC_PASSWORD_REJECTED);
        }
        if !voice_ok {
            return self.reject_verification(&actor, REASON_VOICEPRINT_REJECTED);
        }

        let issued_at_ms = now;
        let mut token = GateToken {
            protocol_version: PROTOCOL_VERSION.to_owned(),
            token: String::new(),
            challenge_id: challenge.challenge_id.clone(),
            agent_id: actor.clone(),
            operation: challenge.operation.clone(),
            issued_at_ms,
            expires_at_ms: issued_at_ms.saturating_add(TOKEN_TTL_MS),
            nonce: challenge.nonce.clone(),
            mac_algorithm: HMAC_ALGORITHM.to_owned(),
        };
        token.token = self.compute_token_mac(&token)?;

        let event = self
            .audit
            .append("gate.verify", &actor, "allowed", b"reason_code=allowed")?;
        Ok(GateDecision {
            allowed: true,
            reason_code: REASON_ALLOWED.to_owned(),
            token: Some(token),
            audit_event_id: event.event_id,
        })
    }

    fn revoke_token(&mut self, token: &str) -> Result<(), SoundTitleError> {
        if token.trim().is_empty() {
            let _ = self.record_rejection("gate.token", "unknown", REASON_INVALID_TOKEN)?;
            return Err(invalid_gate_input());
        }
        self.revoked_tokens.insert(token.to_owned());
        let _ = self
            .audit
            .append("gate.token", "system", "revoked", b"token_revoked")?;
        Ok(())
    }
}

pub(crate) fn generate_secret_key() -> Result<[u8; 32], SoundTitleError> {
    let mut key = [0u8; 32];
    let mut rng = OsRng;
    if rng.try_fill_bytes(&mut key).is_err() {
        key.zeroize();
        return Err(gate_operation_failed());
    }
    Ok(key)
}

fn canonical_token_bytes(token: &GateToken) -> Vec<u8> {
    let mut bytes = Vec::new();
    push_length_prefixed(&mut bytes, b"soundtitle.gate.token.v1");
    push_length_prefixed(&mut bytes, token.protocol_version.as_bytes());
    push_length_prefixed(&mut bytes, token.challenge_id.as_bytes());
    push_length_prefixed(&mut bytes, token.agent_id.as_bytes());
    push_length_prefixed(&mut bytes, token.operation.as_bytes());
    bytes.extend_from_slice(&token.issued_at_ms.to_be_bytes());
    bytes.extend_from_slice(&token.expires_at_ms.to_be_bytes());
    push_length_prefixed(&mut bytes, token.nonce.as_bytes());
    push_length_prefixed(&mut bytes, token.mac_algorithm.as_bytes());
    bytes
}

fn push_length_prefixed(bytes: &mut Vec<u8>, value: &[u8]) {
    bytes.extend_from_slice(&(value.len() as u64).to_be_bytes());
    bytes.extend_from_slice(value);
}

fn random_identifier(prefix: &str) -> Result<String, SoundTitleError> {
    let mut random = [0u8; 16];
    let mut rng = OsRng;
    rng.try_fill_bytes(&mut random)
        .map_err(|_| gate_operation_failed())?;
    let mut value = String::with_capacity(prefix.len() + random.len() * 2);
    value.push_str(prefix);
    value.push_str(&hex_encode(&random));
    Ok(value)
}

fn hex_encode(bytes: &[u8]) -> String {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let mut output = String::with_capacity(bytes.len() * 2);
    for &byte in bytes {
        output.push(HEX[(byte >> 4) as usize] as char);
        output.push(HEX[(byte & 0x0f) as usize] as char);
    }
    output
}

fn is_lowercase_hex_digest(value: &str) -> bool {
    value.len() == 64
        && value
            .bytes()
            .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte))
}

fn key_rejection_reason(state: KeyState) -> &'static str {
    match state {
        KeyState::Unregistered => REASON_KEY_NOT_READY,
        KeyState::RedDayOne | KeyState::YellowActive => REASON_RED_KEY_RESTRICTED,
        KeyState::GreenActive => REASON_ALLOWED,
        KeyState::Suspended => REASON_KEY_SUSPENDED,
        KeyState::Revoked => REASON_KEY_REVOKED,
    }
}

fn key_state_rejection_reason(code: &SoundTitleErrorCode) -> &'static str {
    match code {
        SoundTitleErrorCode::KeyNotReady => REASON_KEY_NOT_READY,
        SoundTitleErrorCode::RedKeyRestricted => REASON_RED_KEY_RESTRICTED,
        SoundTitleErrorCode::PermissionDenied => REASON_KEY_NOT_ACTIVE,
        SoundTitleErrorCode::SemanticPasswordRejected => REASON_SEMANTIC_PASSWORD_REJECTED,
        SoundTitleErrorCode::VoiceRejected => REASON_VOICEPRINT_REJECTED,
        SoundTitleErrorCode::EchoContamination => REASON_ECHO_CONTAMINATION,
        SoundTitleErrorCode::CryptoFailure => REASON_CRYPTO_FAILURE,
        SoundTitleErrorCode::InvalidInput => REASON_INVALID_ENROLLMENT,
        _ => REASON_KEY_NOT_ACTIVE,
    }
}

fn enrollment_rejection_reason(error: &SoundTitleError) -> &'static str {
    key_state_rejection_reason(&error.code)
}

fn key_state_error(state: KeyState) -> SoundTitleError {
    match state {
        KeyState::Unregistered => key_not_ready(),
        KeyState::Suspended | KeyState::Revoked => key_not_active(),
        KeyState::RedDayOne | KeyState::YellowActive => red_key_restricted(),
        KeyState::GreenActive => gate_operation_failed(),
    }
}

fn invalid_gate_input() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::InvalidInput,
        message: "invalid gate request".to_owned(),
        retryable: false,
    }
}

fn key_not_ready() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::KeyNotReady,
        message: "required credential is unavailable".to_owned(),
        retryable: false,
    }
}

fn key_not_active() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::PermissionDenied,
        message: "key is not active".to_owned(),
        retryable: false,
    }
}

fn red_key_restricted() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::RedKeyRestricted,
        message: "green key required".to_owned(),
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

fn crypto_operation_failed() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::CryptoFailure,
        message: "cryptographic operation failed".to_owned(),
        retryable: false,
    }
}

fn gate_operation_failed() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::Internal,
        message: "gate operation failed".to_owned(),
        retryable: false,
    }
}

fn current_time_ms() -> i64 {
    match SystemTime::now().duration_since(UNIX_EPOCH) {
        Ok(duration) => {
            let millis = duration.as_millis();
            if millis > i64::MAX as u128 {
                i64::MAX
            } else {
                millis as i64
            }
        }
        Err(_) => 0,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    struct FixedClock;

    impl GateClock for FixedClock {
        fn now_ms(&self) -> i64 {
            42
        }
    }

    #[test]
    fn manual_clock_and_system_clock_implement_gate_clock() {
        let clock = ManualClock::new(100);
        assert_eq!(clock.now_ms(), 100);
        clock.advance(25);
        assert_eq!(clock.now_ms(), 125);
        clock.set(7);
        assert_eq!(clock.now_ms(), 7);
        assert!(GateSystemClock {}.now_ms() >= 0);
        assert_eq!(FixedClock.now_ms(), 42);
    }
}
