//! Vincham Overlay Network — Gate network control plane (Phase 1).
//!
//! This module is the *control plane* only: device registration, Ed25519
//! public-key authentication, owner binding, virtual IP allocation, service
//! reporting, heartbeat, revocation, route queries, default-deny ACLs,
//! device key rotation, durable state and an audit hash chain.
//!
//! It does not carry packets. The data plane (WireGuard) is Phase 2 and lives
//! in the agent. Nothing here pretends a tunnel exists: a route query only
//! answers "this device is allowed to reach that virtual IP and these
//! services".
//!
//! Trust rules:
//! - `owner_id` is assigned by the Gate at owner enrollment. A request that
//!   carries a top-level `owner_id` is rejected, never trusted.
//! - Session credentials, enrollment tokens are returned once and stored only
//!   as SHA-256 hashes.
//! - ACLs are default deny. A device with no matching rule cannot discover or
//!   resolve another device.
//! - Revoked devices cannot authenticate, heartbeat, resolve or be resolved.
//! - Key rotation requires a fresh nonce and a signature by the *new* key.

use std::collections::BTreeMap;
use std::fs;
use std::path::{Component, Path, PathBuf};
use std::sync::Mutex;
use std::time::{SystemTime, UNIX_EPOCH};

use base64::{engine::general_purpose::STANDARD, Engine as _};
use ed25519_dalek::{Signature, Signer, SigningKey, Verifier, VerifyingKey};
use rand::rngs::OsRng;
use rand::RngCore;
use rusqlite::{params, Connection, OpenFlags, OptionalExtension};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use subtle::ConstantTimeEq;

use crate::audit::{AuditChain, AuditEvent, InMemoryAuditChain};

pub const PROTOCOL: &str = "vincham.gate-network.v1";
pub const HEARTBEAT_TTL_MS: i64 = 30_000;
pub const SESSION_TTL_MS: i64 = 300_000;
pub const AUTH_CHALLENGE_TTL_MS: i64 = 30_000;
pub const ROTATION_CHALLENGE_TTL_MS: i64 = 30_000;
pub const VIRTUAL_CIDR: &str = "100.64.0.0/10";
pub const VIRTUAL_GATEWAY: &str = "100.64.0.1";
const VIRTUAL_FIRST_HOST: u32 = 2;

/// Virtual address plan. Configurable per Gate; persisted with the snapshot.
/// Defaults to the shared 100.64.0.0/10 range. A plan that overlaps a local
/// interface (for example an existing Tailscale 100.x address) must be
/// rejected before the network is enabled.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CidrConfig {
    pub network: u32,
    pub prefix: u8,
    pub gateway: u32,
}

impl Default for CidrConfig {
    fn default() -> Self {
        Self::parse(VIRTUAL_CIDR).expect("default cidr")
    }
}

impl CidrConfig {
    pub fn parse(cidr: &str) -> Result<Self, NetworkFailure> {
        let (addr, prefix) = cidr.trim().split_once('/').ok_or_else(cidr_invalid)?;
        let prefix: u8 = prefix.parse().map_err(|_| cidr_invalid())?;
        if prefix > 30 {
            return Err(cidr_invalid());
        }
        let ip: std::net::Ipv4Addr = addr.parse().map_err(|_| cidr_invalid())?;
        let mask = if prefix == 0 {
            0
        } else {
            u32::MAX << (32 - prefix)
        };
        let network = u32::from(ip) & mask;
        let gateway = network | 1;
        Ok(Self {
            network,
            prefix,
            gateway,
        })
    }

    pub fn network_addr(&self) -> std::net::Ipv4Addr {
        std::net::Ipv4Addr::from(self.network)
    }

    pub fn gateway_addr(&self) -> std::net::Ipv4Addr {
        std::net::Ipv4Addr::from(self.gateway)
    }

    pub fn broadcast(&self) -> u32 {
        self.network | (!0u32 >> self.prefix)
    }

    pub fn contains(&self, ip: u32) -> bool {
        let mask = if self.prefix == 0 {
            0
        } else {
            u32::MAX << (32 - self.prefix)
        };
        (ip & mask) == self.network
    }

    pub fn overlaps(&self, other: &CidrConfig) -> bool {
        self.contains(other.network) || other.contains(self.network)
    }

    pub fn cidr_string(&self) -> String {
        format!("{}/{}", self.network_addr(), self.prefix)
    }

    pub fn gateway_string(&self) -> String {
        self.gateway_addr().to_string()
    }

    /// First and last assignable host. Gateway is reserved.
    pub fn host_range(&self) -> (u32, u32) {
        let first = self.network.saturating_add(2);
        let last = self.broadcast().saturating_sub(1);
        (first, last)
    }
}

fn cidr_invalid() -> NetworkFailure {
    NetworkFailure::new(NetworkReason::CidrInvalid, "virtual CIDR is invalid")
}

fn cidr_conflict() -> NetworkFailure {
    NetworkFailure::new(
        NetworkReason::CidrConflict,
        "virtual CIDR conflicts with an existing local network",
    )
}

/// Parse `ip -o -4 addr show` output into (interface, address) pairs.
pub fn parse_ip_addr_output(text: &str) -> Vec<(String, u32)> {
    let mut out = Vec::new();
    for line in text.lines() {
        let mut parts = line.split_whitespace();
        let Some(_index) = parts.next() else { continue };
        let Some(iface) = parts.next() else { continue };
        let iface = iface.trim_end_matches(':').to_owned();
        let mut iter = parts;
        while let Some(token) = iter.next() {
            if token == "inet" {
                if let Some(addr) = iter.next() {
                    if let Some((ip, _prefix)) = addr.split_once('/') {
                        if let Ok(ip) = ip.parse::<std::net::Ipv4Addr>() {
                            out.push((iface, u32::from(ip)));
                        }
                    }
                }
                break;
            }
        }
    }
    out
}

const AUTH_DOMAIN: &str = "vincham.gate-network.auth.v1";
const ROTATE_DOMAIN: &str = "vincham.gate-network.rotate.v1";

const DB_FILE: &str = "gate-network.sqlite3";
const SCHEMA_VERSION: i64 = 1;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum NetworkReason {
    InvalidInput,
    EnrollmentRejected,
    UntrustedOwnerId,
    EnrollmentReplay,
    AuthFailed,
    ChallengeExpired,
    ChallengeReplay,
    SessionExpired,
    HeartbeatExpired,
    DeviceRevoked,
    PermissionDenied,
    DiscoveryDenied,
    AclInvalid,
    ServiceInvalid,
    KeyAlreadyRegistered,
    KeyRotationFailed,
    NotFound,
    StorageFailure,
    GateClosed,
    CidrConflict,
    CidrInvalid,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NetworkFailure {
    pub reason: NetworkReason,
    pub message: &'static str,
}

impl NetworkFailure {
    const fn new(reason: NetworkReason, message: &'static str) -> Self {
        Self { reason, message }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum GateConnectionState {
    Open,
    Closed,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ServiceSpec {
    pub name: String,
    /// "ssh" | "http" | "mcp"
    pub protocol: String,
    pub port: u16,
}

#[derive(Clone, Serialize)]
pub struct OwnerEnrollment {
    pub owner_id: String,
    pub enrollment_token: String,
    pub display_name: String,
}

#[derive(Clone, Serialize)]
pub struct RegisteredDevice {
    pub device_id: String,
    pub owner_id: String,
    pub display_name: String,
    pub kind: String,
    pub virtual_ip: String,
    pub key_fingerprint: String,
    pub protocol: String,
}

#[derive(Clone, Serialize)]
pub struct AuthChallenge {
    pub device_id: String,
    pub nonce: String,
    pub expires_at_ms: i64,
}

#[derive(Clone, Serialize)]
pub struct SessionGrant {
    pub device_id: String,
    pub owner_id: String,
    pub session_credential: String,
    pub expires_at_ms: i64,
}

impl std::fmt::Debug for SessionGrant {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("SessionGrant")
            .field("device_id", &self.device_id)
            .field("owner_id", &self.owner_id)
            .field("session_credential", &"[redacted]")
            .field("expires_at_ms", &self.expires_at_ms)
            .finish()
    }
}

#[derive(Clone, Serialize)]
pub struct DevicePresence {
    pub device_id: String,
    pub owner_id: String,
    pub virtual_ip: String,
    pub online: bool,
    pub revoked: bool,
    pub last_heartbeat_ms: i64,
    pub key_fingerprint: String,
}

#[derive(Clone, Serialize)]
pub struct AclView {
    pub acl_id: String,
    pub from_device_id: String,
    pub to_device_id: String,
    pub service: String,
    pub created_at_ms: i64,
    pub expires_at_ms: Option<i64>,
    pub expired: bool,
    pub revoked: bool,
}

#[derive(Clone, Serialize)]
pub struct RouteView {
    pub target_device_id: String,
    pub virtual_ip: String,
    pub online: bool,
    pub services: Vec<ServiceSpec>,
    pub acl_ids: Vec<String>,
}

#[derive(Clone, Serialize)]
pub struct DiscoveredDevice {
    pub device_id: String,
    pub display_name: String,
    pub kind: String,
    pub virtual_ip: String,
    pub online: bool,
    pub services: Vec<ServiceSpec>,
}

#[derive(Clone, Serialize)]
pub struct KeyRotationGrant {
    pub device_id: String,
    pub key_version: u32,
    pub key_fingerprint: String,
}

#[derive(Clone, Copy)]
enum Clock {
    Fixed(i64),
    System,
}

#[derive(Clone, Serialize, Deserialize)]
struct OwnerRec {
    display_name: String,
}

#[derive(Clone, Serialize, Deserialize)]
struct TokenRec {
    owner_id: String,
    used: bool,
}

#[derive(Clone, Serialize, Deserialize)]
struct DeviceRec {
    owner_id: String,
    display_name: String,
    kind: String,
    public_key: [u8; 32],
    virtual_ip: String,
    session_hash: Option<String>,
    session_expires_at_ms: i64,
    last_heartbeat_ms: i64,
    revoked: bool,
    services: Vec<ServiceSpec>,
    key_version: u32,
}

#[derive(Clone, Serialize, Deserialize)]
struct ChallengeRec {
    nonce: String,
    expires_at_ms: i64,
    used: bool,
}

#[derive(Clone, Serialize, Deserialize)]
struct RotationRec {
    nonce: String,
    expires_at_ms: i64,
    used: bool,
}

#[derive(Clone, Serialize, Deserialize)]
struct AclRec {
    acl_id: String,
    owner_id: String,
    from_device_id: String,
    to_device_id: String,
    service: String,
    created_at_ms: i64,
    expires_at_ms: Option<i64>,
    revoked: bool,
}

#[derive(Serialize, Deserialize)]
struct NetworkSnapshot {
    connection: GateConnectionState,
    owners: BTreeMap<String, OwnerRec>,
    tokens: BTreeMap<String, TokenRec>,
    devices: BTreeMap<String, DeviceRec>,
    challenges: BTreeMap<String, ChallengeRec>,
    rotations: BTreeMap<String, RotationRec>,
    acls: Vec<AclRec>,
    next_host: u32,
    #[serde(default)]
    cidr: CidrConfig,
    #[serde(default)]
    enabled: bool,
    audit: Vec<AuditEvent>,
}

impl Default for NetworkSnapshot {
    fn default() -> Self {
        Self {
            connection: GateConnectionState::Open,
            owners: BTreeMap::new(),
            tokens: BTreeMap::new(),
            devices: BTreeMap::new(),
            challenges: BTreeMap::new(),
            rotations: BTreeMap::new(),
            acls: Vec::new(),
            next_host: VIRTUAL_FIRST_HOST,
            cidr: CidrConfig::default(),
            enabled: true,
            audit: Vec::new(),
        }
    }
}

struct NetworkStore {
    root: PathBuf,
    path: PathBuf,
    conn: Mutex<Connection>,
}

impl NetworkStore {
    fn open(root: &Path) -> Result<Self, NetworkFailure> {
        if !root.is_absolute()
            || root.as_os_str().is_empty()
            || root
                .components()
                .any(|part| matches!(part, Component::ParentDir))
        {
            return Err(storage_failure());
        }
        let meta = fs::symlink_metadata(root).map_err(|_| storage_failure())?;
        if meta.file_type().is_symlink() || !meta.is_dir() {
            return Err(storage_failure());
        }
        let path = root.join(DB_FILE);
        match fs::symlink_metadata(&path) {
            Ok(file) if file.file_type().is_symlink() || !file.is_file() => {
                return Err(storage_failure())
            }
            Ok(_) => {}
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
                let mut options = fs::OpenOptions::new();
                options.write(true).create_new(true);
                #[cfg(unix)]
                {
                    use std::os::unix::fs::OpenOptionsExt;
                    options.mode(0o600);
                }
                options.open(&path).map_err(|_| storage_failure())?;
            }
            Err(_) => return Err(storage_failure()),
        }
        let conn = Connection::open_with_flags(
            &path,
            OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_CREATE,
        )
        .map_err(|_| storage_failure())?;
        conn.execute_batch(
            "PRAGMA journal_mode=DELETE; PRAGMA synchronous=FULL; PRAGMA foreign_keys=ON;
             CREATE TABLE IF NOT EXISTS schema_migrations (
                 version INTEGER PRIMARY KEY NOT NULL,
                 applied_at_ms INTEGER NOT NULL
             );
             CREATE TABLE IF NOT EXISTS network_state (
                 id INTEGER PRIMARY KEY NOT NULL CHECK (id = 1),
                 state_json TEXT NOT NULL
             );",
        )
        .map_err(|_| storage_failure())?;
        let version: Option<i64> = conn
            .query_row("SELECT MAX(version) FROM schema_migrations", [], |row| {
                row.get(0)
            })
            .map_err(|_| storage_failure())?;
        match version {
            None => {
                conn.execute(
                    "INSERT INTO schema_migrations (version, applied_at_ms) VALUES (?1, ?2)",
                    params![SCHEMA_VERSION, 0_i64],
                )
                .map_err(|_| storage_failure())?;
            }
            Some(SCHEMA_VERSION) => {}
            Some(_) => return Err(storage_failure()),
        }
        Ok(Self {
            root: root.to_path_buf(),
            path,
            conn: Mutex::new(conn),
        })
    }

    fn load(&self) -> Result<NetworkSnapshot, NetworkFailure> {
        let conn = self.conn.lock().map_err(|_| storage_failure())?;
        let json: Option<String> = conn
            .query_row(
                "SELECT state_json FROM network_state WHERE id = 1",
                [],
                |row| row.get(0),
            )
            .optional()
            .map_err(|_| storage_failure())?;
        match json {
            None => Ok(NetworkSnapshot::default()),
            Some(json) => serde_json::from_str(&json).map_err(|_| storage_failure()),
        }
    }

    fn save(&self, snapshot: &NetworkSnapshot) -> Result<(), NetworkFailure> {
        let json = serde_json::to_string(snapshot).map_err(|_| storage_failure())?;
        if json_contains_plaintext_marker(&json) {
            return Err(storage_failure());
        }
        let mut conn = self.conn.lock().map_err(|_| storage_failure())?;
        let tx = conn.transaction().map_err(|_| storage_failure())?;
        tx.execute("DELETE FROM network_state", [])
            .map_err(|_| storage_failure())?;
        tx.execute(
            "INSERT INTO network_state (id, state_json) VALUES (1, ?1)",
            params![json],
        )
        .map_err(|_| storage_failure())?;
        tx.commit().map_err(|_| storage_failure())?;
        Ok(())
    }
}

fn json_contains_plaintext_marker(json: &str) -> bool {
    json.contains("\"enrollment_token\"") || json.contains("\"session_credential\"")
}

pub struct GateNetwork {
    clock: Clock,
    connection: GateConnectionState,
    owners: BTreeMap<String, OwnerRec>,
    tokens: BTreeMap<String, TokenRec>,
    devices: BTreeMap<String, DeviceRec>,
    challenges: BTreeMap<String, ChallengeRec>,
    rotations: BTreeMap<String, RotationRec>,
    acls: Vec<AclRec>,
    next_host: u32,
    cidr: CidrConfig,
    enabled: bool,
    audit: InMemoryAuditChain,
    store: Option<NetworkStore>,
}

impl Default for GateNetwork {
    fn default() -> Self {
        Self::new()
    }
}

impl GateNetwork {
    pub fn new() -> Self {
        Self::empty(Clock::System)
    }

    pub fn at(now_ms: i64) -> Self {
        Self::empty(Clock::Fixed(now_ms))
    }

    fn empty(clock: Clock) -> Self {
        Self {
            clock,
            connection: GateConnectionState::Open,
            owners: BTreeMap::new(),
            tokens: BTreeMap::new(),
            devices: BTreeMap::new(),
            challenges: BTreeMap::new(),
            rotations: BTreeMap::new(),
            acls: Vec::new(),
            next_host: VIRTUAL_FIRST_HOST,
            cidr: CidrConfig::default(),
            enabled: true,
            audit: InMemoryAuditChain::new(),
            store: None,
        }
    }

    pub fn open_store(&mut self, root: &Path) -> Result<(), NetworkFailure> {
        let store = NetworkStore::open(root)?;
        self.load_from(&store)?;
        self.store = Some(store);
        Ok(())
    }

    pub fn reload(&mut self) -> Result<(), NetworkFailure> {
        let root = self
            .store
            .as_ref()
            .map(|store| store.root.clone())
            .ok_or_else(storage_failure)?;
        let store = NetworkStore::open(&root)?;
        self.load_from(&store)?;
        self.store = Some(store);
        Ok(())
    }

    pub fn database_path(&self) -> Option<&Path> {
        self.store.as_ref().map(|store| store.path.as_path())
    }

    pub fn set_now_ms(&mut self, now_ms: i64) {
        self.clock = Clock::Fixed(now_ms);
    }

    pub fn advance_ms(&mut self, delta_ms: i64) {
        let now = self.now();
        self.clock = Clock::Fixed(now.saturating_add(delta_ms));
    }

    pub fn now_ms(&self) -> i64 {
        self.now()
    }

    fn now(&self) -> i64 {
        match self.clock {
            Clock::Fixed(ms) => ms,
            Clock::System => SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map(|d| d.as_millis() as i64)
                .unwrap_or(0),
        }
    }

    fn ensure_open(&self) -> Result<(), NetworkFailure> {
        if self.connection != GateConnectionState::Open {
            return Err(NetworkFailure::new(
                NetworkReason::GateClosed,
                "gate network is closed",
            ));
        }
        if !self.enabled {
            return Err(NetworkFailure::new(
                NetworkReason::GateClosed,
                "gate network is not enabled",
            ));
        }
        Ok(())
    }

    fn persist(&mut self) -> Result<(), NetworkFailure> {
        let Some(store) = self.store.as_ref() else {
            return Ok(());
        };
        let snapshot = self.snapshot();
        if store.save(&snapshot).is_err() {
            let root = store.root.clone();
            let reopened = NetworkStore::open(&root)?;
            self.load_from(&reopened)?;
            self.store = Some(reopened);
            return Err(storage_failure());
        }
        Ok(())
    }

    fn load_from(&mut self, store: &NetworkStore) -> Result<(), NetworkFailure> {
        let snapshot = store.load()?;
        self.connection = snapshot.connection;
        self.owners = snapshot.owners;
        self.tokens = snapshot.tokens;
        self.devices = snapshot.devices;
        self.challenges = snapshot.challenges;
        self.rotations = snapshot.rotations;
        self.acls = snapshot.acls;
        self.cidr = snapshot.cidr;
        self.enabled = snapshot.enabled;
        let (first, _) = self.cidr.host_range();
        self.next_host = snapshot.next_host.max(first);
        self.audit = InMemoryAuditChain::restore(snapshot.audit).map_err(|_| storage_failure())?;
        Ok(())
    }

    fn snapshot(&self) -> NetworkSnapshot {
        NetworkSnapshot {
            connection: self.connection,
            owners: self.owners.clone(),
            tokens: self.tokens.clone(),
            devices: self.devices.clone(),
            challenges: self.challenges.clone(),
            rotations: self.rotations.clone(),
            acls: self.acls.clone(),
            next_host: self.next_host,
            cidr: self.cidr.clone(),
            enabled: self.enabled,
            audit: self.audit.events().to_vec(),
        }
    }

    fn audit_meta(
        &mut self,
        event_type: &str,
        actor: &str,
        outcome: &str,
        payload: &Value,
    ) -> Result<(), NetworkFailure> {
        let bytes = serde_json::to_vec(payload).unwrap_or_default();
        self.audit
            .append(event_type, actor, outcome, &bytes)
            .map_err(|_| invalid())?;
        Ok(())
    }

    fn audit_and_persist(
        &mut self,
        event_type: &str,
        actor: &str,
        outcome: &str,
        payload: &Value,
    ) -> Result<(), NetworkFailure> {
        self.audit_meta(event_type, actor, outcome, payload)?;
        self.persist()
    }

    // ---- owner / enrollment ------------------------------------------------

    pub fn enroll_owner(&mut self, display_name: &str) -> Result<OwnerEnrollment, NetworkFailure> {
        self.ensure_open()?;
        let display_name = require_text(display_name)?;
        let owner_id = prefixed_id("own");
        let token = random_hex(32);
        self.owners.insert(
            owner_id.clone(),
            OwnerRec {
                display_name: display_name.clone(),
            },
        );
        self.tokens.insert(
            sha256_hex(token.as_bytes()),
            TokenRec {
                owner_id: owner_id.clone(),
                used: false,
            },
        );
        self.audit_and_persist(
            "owner.enrolled",
            "gate",
            "ok",
            &json!({ "owner_id": owner_id }),
        )?;
        Ok(OwnerEnrollment {
            owner_id,
            enrollment_token: token,
            display_name,
        })
    }

    pub fn issue_enrollment_token(
        &mut self,
        device_id: &str,
        session_credential: &str,
    ) -> Result<OwnerEnrollment, NetworkFailure> {
        self.ensure_open()?;
        self.authorize_session(device_id, session_credential)?;
        let owner_id = self.device(device_id)?.owner_id.clone();
        let display_name = self
            .owners
            .get(&owner_id)
            .map(|owner| owner.display_name.clone())
            .unwrap_or_default();
        let token = random_hex(32);
        self.tokens.insert(
            sha256_hex(token.as_bytes()),
            TokenRec {
                owner_id: owner_id.clone(),
                used: false,
            },
        );
        self.audit_and_persist(
            "enrollment.issued",
            device_id,
            "ok",
            &json!({ "owner_id": owner_id }),
        )?;
        Ok(OwnerEnrollment {
            owner_id,
            enrollment_token: token,
            display_name,
        })
    }

    pub fn register_device(
        &mut self,
        enrollment_token: &str,
        public_key_b64: &str,
        display_name: &str,
        kind: &str,
    ) -> Result<RegisteredDevice, NetworkFailure> {
        self.ensure_open()?;
        let display_name = require_text(display_name)?;
        let kind = require_text(kind)?;
        if !matches!(
            kind.as_str(),
            "phone" | "server" | "desktop" | "tablet" | "gateway"
        ) {
            return Err(NetworkFailure::new(
                NetworkReason::InvalidInput,
                "unknown device kind",
            ));
        }
        let public_key = decode_public_key(public_key_b64)?;
        if self
            .devices
            .values()
            .any(|device| device.public_key == public_key)
        {
            return Err(NetworkFailure::new(
                NetworkReason::KeyAlreadyRegistered,
                "public key is already registered",
            ));
        }
        let token_hash = self.matching_token_hash(enrollment_token).ok_or_else(|| {
            NetworkFailure::new(
                NetworkReason::EnrollmentRejected,
                "enrollment token was rejected",
            )
        })?;
        let (owner_id, used) = {
            let token = self.tokens.get(&token_hash).ok_or_else(|| {
                NetworkFailure::new(
                    NetworkReason::EnrollmentRejected,
                    "enrollment token was rejected",
                )
            })?;
            (token.owner_id.clone(), token.used)
        };
        if used {
            self.audit_and_persist("enrollment.replayed", "gate", "rejected", &json!({}))?;
            return Err(NetworkFailure::new(
                NetworkReason::EnrollmentReplay,
                "enrollment token was already used",
            ));
        }
        if !self.owners.contains_key(&owner_id) {
            return Err(NetworkFailure::new(
                NetworkReason::EnrollmentRejected,
                "enrollment token was rejected",
            ));
        }
        let virtual_ip = self.allocate_virtual_ip()?;
        if let Some(token) = self.tokens.get_mut(&token_hash) {
            token.used = true;
        }
        let device_id = prefixed_id("dev");
        self.devices.insert(
            device_id.clone(),
            DeviceRec {
                owner_id: owner_id.clone(),
                display_name: display_name.clone(),
                kind: kind.clone(),
                public_key,
                virtual_ip: virtual_ip.clone(),
                session_hash: None,
                session_expires_at_ms: 0,
                last_heartbeat_ms: 0,
                revoked: false,
                services: Vec::new(),
                key_version: 1,
            },
        );
        self.audit_and_persist(
            "device.registered",
            &device_id,
            "ok",
            &json!({ "owner_id": owner_id, "virtual_ip": virtual_ip }),
        )?;
        Ok(RegisteredDevice {
            device_id,
            owner_id,
            display_name,
            kind,
            virtual_ip,
            key_fingerprint: key_fingerprint(&public_key),
            protocol: PROTOCOL.to_owned(),
        })
    }

    fn allocate_virtual_ip(&mut self) -> Result<String, NetworkFailure> {
        let used: Vec<String> = self
            .devices
            .values()
            .map(|device| device.virtual_ip.clone())
            .collect();
        let (first, last) = self.cidr.host_range();
        let mut host = self.next_host.max(first);
        while host <= last {
            let ip = std::net::Ipv4Addr::from(host).to_string();
            if !used.iter().any(|existing| existing == &ip) {
                self.next_host = host + 1;
                return Ok(ip);
            }
            host += 1;
        }
        Err(NetworkFailure::new(
            NetworkReason::StorageFailure,
            "virtual address pool exhausted",
        ))
    }

    // ---- network configuration ---------------------------------------------

    /// Configure the virtual address plan. Refuses a CIDR that overlaps an
    /// existing local interface (e.g. Tailscale) or is invalid. Persisted.
    pub fn configure_cidr(
        &mut self,
        cidr: &str,
        local_addresses: &[(String, u32)],
    ) -> Result<Value, NetworkFailure> {
        let parsed = CidrConfig::parse(cidr)?;
        if self.devices.values().any(|device| {
            device
                .virtual_ip
                .parse::<std::net::Ipv4Addr>()
                .map(|ip| parsed.contains(u32::from(ip)))
                .unwrap_or(false)
        }) {
            return Err(NetworkFailure::new(
                NetworkReason::CidrInvalid,
                "existing devices are outside the new CIDR",
            ));
        }
        // A new plan only takes effect when it does not overlap a local
        // interface. A conflicting plan is stored but the network stays
        // disabled until the conflict is resolved.
        let mut conflict = false;
        for (iface, addr) in local_addresses {
            if parsed.contains(*addr) {
                conflict = true;
                self.audit_and_persist(
                    "cidr.conflict",
                    "gate",
                    "rejected",
                    &json!({ "cidr": parsed.cidr_string(), "interface": iface }),
                )?;
                break;
            }
        }
        self.cidr = parsed;
        let (first, _) = self.cidr.host_range();
        self.next_host = first;
        self.enabled = !conflict;
        self.audit_and_persist(
            "cidr.configured",
            "gate",
            if conflict { "conflict" } else { "ok" },
            &json!({ "cidr": self.cidr.cidr_string() }),
        )?;
        if conflict {
            return Err(cidr_conflict());
        }
        Ok(self.network_status())
    }

    /// Enable or disable the overlay network. Enabling re-checks the local
    /// interface list for a conflict; a conflicting plan stays disabled.
    pub fn set_enabled(
        &mut self,
        enabled: bool,
        local_addresses: &[(String, u32)],
    ) -> Result<Value, NetworkFailure> {
        if enabled {
            for (iface, addr) in local_addresses {
                if self.cidr.contains(*addr) {
                    self.enabled = false;
                    self.audit_and_persist(
                        "cidr.conflict",
                        "gate",
                        "rejected",
                        &json!({ "cidr": self.cidr.cidr_string(), "interface": iface }),
                    )?;
                    return Err(cidr_conflict());
                }
            }
        }
        self.enabled = enabled;
        self.audit_and_persist(
            "network.enabled",
            "gate",
            if enabled { "ok" } else { "disabled" },
            &json!({ "enabled": enabled }),
        )?;
        Ok(self.network_status())
    }

    pub fn cidr(&self) -> &CidrConfig {
        &self.cidr
    }

    pub fn is_enabled(&self) -> bool {
        self.enabled
    }

    // ---- auth --------------------------------------------------------------

    pub fn begin_auth(&mut self, device_id: &str) -> Result<AuthChallenge, NetworkFailure> {
        self.ensure_open()?;
        let device = self.device(device_id)?;
        if device.revoked {
            return Err(revoked());
        }
        let nonce = random_hex(16);
        let expires_at_ms = self.now().saturating_add(AUTH_CHALLENGE_TTL_MS);
        self.challenges.insert(
            device_id.to_owned(),
            ChallengeRec {
                nonce: nonce.clone(),
                expires_at_ms,
                used: false,
            },
        );
        self.persist()?;
        Ok(AuthChallenge {
            device_id: device_id.to_owned(),
            nonce,
            expires_at_ms,
        })
    }

    pub fn finish_auth(
        &mut self,
        device_id: &str,
        signature_b64: &str,
    ) -> Result<SessionGrant, NetworkFailure> {
        self.ensure_open()?;
        let now = self.now();
        let public_key = self.device(device_id)?.public_key;
        let Some(challenge) = self.challenges.get_mut(device_id) else {
            return Err(NetworkFailure::new(NetworkReason::NotFound, "not found"));
        };
        if challenge.used {
            return Err(NetworkFailure::new(
                NetworkReason::ChallengeReplay,
                "challenge replay",
            ));
        }
        if now > challenge.expires_at_ms {
            challenge.used = true;
            self.persist()?;
            return Err(NetworkFailure::new(
                NetworkReason::ChallengeExpired,
                "challenge expired",
            ));
        }
        let nonce = challenge.nonce.clone();
        challenge.used = true;
        if !verify_signature(&public_key, &auth_message(device_id, &nonce), signature_b64) {
            self.audit_and_persist("auth.failed", device_id, "rejected", &json!({}))?;
            return Err(NetworkFailure::new(
                NetworkReason::AuthFailed,
                "authentication failed",
            ));
        }
        let credential = random_hex(32);
        let expires_at_ms = now.saturating_add(SESSION_TTL_MS);
        let owner_id = self.device(device_id)?.owner_id.clone();
        let Some(device) = self.devices.get_mut(device_id) else {
            return Err(NetworkFailure::new(NetworkReason::NotFound, "not found"));
        };
        device.session_hash = Some(sha256_hex(credential.as_bytes()));
        device.session_expires_at_ms = expires_at_ms;
        device.last_heartbeat_ms = now;
        self.audit_and_persist("auth.ok", device_id, "ok", &json!({ "owner_id": owner_id }))?;
        Ok(SessionGrant {
            device_id: device_id.to_owned(),
            owner_id,
            session_credential: credential,
            expires_at_ms,
        })
    }

    pub fn heartbeat(
        &mut self,
        device_id: &str,
        session_credential: &str,
    ) -> Result<DevicePresence, NetworkFailure> {
        self.ensure_open()?;
        self.authorize_session(device_id, session_credential)?;
        let now = self.now();
        let Some(device) = self.devices.get_mut(device_id) else {
            return Err(NetworkFailure::new(NetworkReason::NotFound, "not found"));
        };
        device.last_heartbeat_ms = now;
        self.audit_and_persist("heartbeat.ok", device_id, "ok", &json!({}))?;
        Ok(self.presence(device_id))
    }

    pub fn report_services(
        &mut self,
        device_id: &str,
        session_credential: &str,
        services: Vec<ServiceSpec>,
    ) -> Result<Vec<ServiceSpec>, NetworkFailure> {
        self.ensure_open()?;
        self.authorize_online(device_id, session_credential)?;
        validate_services(&services)?;
        let Some(device) = self.devices.get_mut(device_id) else {
            return Err(NetworkFailure::new(NetworkReason::NotFound, "not found"));
        };
        device.services = services.clone();
        self.audit_and_persist(
            "services.reported",
            device_id,
            "ok",
            &json!({ "count": services.len() }),
        )?;
        Ok(services)
    }

    // ---- discovery / routes / ACL -----------------------------------------

    pub fn discover(
        &mut self,
        device_id: &str,
        session_credential: &str,
    ) -> Result<Vec<DiscoveredDevice>, NetworkFailure> {
        self.ensure_open()?;
        self.authorize_online(device_id, session_credential)?;
        let now = self.now();
        let owner_id = self.device(device_id)?.owner_id.clone();
        let mut visible: Vec<DiscoveredDevice> = Vec::new();
        for (target_id, target) in &self.devices {
            if target_id == device_id || target.revoked || target.owner_id != owner_id {
                continue;
            }
            let allowed_services: Vec<ServiceSpec> = target
                .services
                .iter()
                .filter(|service| self.acl_allows(device_id, target_id, service, now))
                .cloned()
                .collect();
            if allowed_services.is_empty() {
                continue;
            }
            visible.push(DiscoveredDevice {
                device_id: target_id.clone(),
                display_name: target.display_name.clone(),
                kind: target.kind.clone(),
                virtual_ip: target.virtual_ip.clone(),
                online: self.is_online(target),
                services: allowed_services,
            });
        }
        if visible.is_empty() {
            self.audit_and_persist("discovery.denied", device_id, "rejected", &json!({}))?;
            return Err(NetworkFailure::new(
                NetworkReason::DiscoveryDenied,
                "no ACL grants discovery of any device",
            ));
        }
        self.audit_and_persist(
            "discovery.ok",
            device_id,
            "ok",
            &json!({ "count": visible.len() }),
        )?;
        Ok(visible)
    }

    pub fn resolve(
        &mut self,
        device_id: &str,
        session_credential: &str,
        target_device_id: &str,
        service_name: Option<&str>,
    ) -> Result<RouteView, NetworkFailure> {
        self.ensure_open()?;
        self.authorize_online(device_id, session_credential)?;
        let now = self.now();
        let caller = self.device(device_id)?;
        let target = self.device(target_device_id)?;
        if target.revoked {
            return Err(revoked());
        }
        if target.owner_id != caller.owner_id {
            return Err(NetworkFailure::new(
                NetworkReason::PermissionDenied,
                "cross-owner route denied",
            ));
        }
        let mut services = Vec::new();
        let mut acl_ids = Vec::new();
        for service in &target.services {
            if let Some(wanted) = service_name {
                if service.name != wanted && service.protocol != wanted {
                    continue;
                }
            }
            if let Some(acl) = self.matching_acl(device_id, target_device_id, service, now) {
                services.push(service.clone());
                if !acl_ids.contains(&acl.acl_id) {
                    acl_ids.push(acl.acl_id.clone());
                }
            }
        }
        if services.is_empty() {
            self.audit_and_persist(
                "route.denied",
                device_id,
                "rejected",
                &json!({ "target_device_id": target_device_id }),
            )?;
            return Err(NetworkFailure::new(
                NetworkReason::PermissionDenied,
                "no ACL allows this route",
            ));
        }
        let virtual_ip = target.virtual_ip.clone();
        let online = self.is_online(target);
        self.audit_and_persist(
            "route.allowed",
            device_id,
            "ok",
            &json!({ "target_device_id": target_device_id }),
        )?;
        Ok(RouteView {
            target_device_id: target_device_id.to_owned(),
            virtual_ip,
            online,
            services,
            acl_ids,
        })
    }

    pub fn set_acl(
        &mut self,
        device_id: &str,
        session_credential: &str,
        rules: Vec<AclRuleInput>,
    ) -> Result<Vec<AclView>, NetworkFailure> {
        self.ensure_open()?;
        self.authorize_session(device_id, session_credential)?;
        let owner_id = self.device(device_id)?.owner_id.clone();
        let now = self.now();
        let mut created = Vec::new();
        for rule in rules {
            let from = self.device(&rule.from_device_id)?;
            let to = self.device(&rule.to_device_id)?;
            if from.owner_id != owner_id || to.owner_id != owner_id {
                return Err(NetworkFailure::new(
                    NetworkReason::PermissionDenied,
                    "ACL devices must belong to the same owner",
                ));
            }
            let service = require_text(&rule.service)?;
            if !matches!(service.as_str(), "ssh" | "http" | "mcp" | "*") {
                return Err(NetworkFailure::new(
                    NetworkReason::AclInvalid,
                    "ACL service must be ssh, http, mcp or *",
                ));
            }
            if let Some(expires) = rule.expires_at_ms {
                if expires <= now {
                    return Err(NetworkFailure::new(
                        NetworkReason::AclInvalid,
                        "ACL expiry must be in the future",
                    ));
                }
            }
            let acl = AclRec {
                acl_id: prefixed_id("acl"),
                owner_id: owner_id.clone(),
                from_device_id: rule.from_device_id,
                to_device_id: rule.to_device_id,
                service,
                created_at_ms: now,
                expires_at_ms: rule.expires_at_ms,
                revoked: false,
            };
            created.push(self.acl_view(&acl, now));
            self.acls.push(acl);
        }
        self.audit_and_persist(
            "acl.set",
            device_id,
            "ok",
            &json!({ "count": created.len() }),
        )?;
        Ok(created)
    }

    pub fn revoke_acl(
        &mut self,
        device_id: &str,
        session_credential: &str,
        acl_id: &str,
    ) -> Result<(), NetworkFailure> {
        self.ensure_open()?;
        self.authorize_session(device_id, session_credential)?;
        let owner_id = self.device(device_id)?.owner_id.clone();
        let Some(acl) = self.acls.iter_mut().find(|acl| acl.acl_id == acl_id) else {
            return Err(NetworkFailure::new(NetworkReason::NotFound, "not found"));
        };
        if acl.owner_id != owner_id {
            return Err(NetworkFailure::new(
                NetworkReason::PermissionDenied,
                "ACL belongs to another owner",
            ));
        }
        acl.revoked = true;
        self.audit_and_persist("acl.revoked", device_id, "ok", &json!({ "acl_id": acl_id }))?;
        Ok(())
    }

    pub fn list_acls(&self) -> Vec<AclView> {
        let now = self.now();
        self.acls
            .iter()
            .map(|acl| self.acl_view(acl, now))
            .collect()
    }

    fn acl_view(&self, acl: &AclRec, now: i64) -> AclView {
        AclView {
            acl_id: acl.acl_id.clone(),
            from_device_id: acl.from_device_id.clone(),
            to_device_id: acl.to_device_id.clone(),
            service: acl.service.clone(),
            created_at_ms: acl.created_at_ms,
            expires_at_ms: acl.expires_at_ms,
            expired: acl.expires_at_ms.is_some_and(|expires| now > expires),
            revoked: acl.revoked,
        }
    }

    fn matching_acl(
        &self,
        from_device_id: &str,
        to_device_id: &str,
        service: &ServiceSpec,
        now: i64,
    ) -> Option<&AclRec> {
        self.acls.iter().find(|acl| {
            !acl.revoked
                && acl.from_device_id == from_device_id
                && acl.to_device_id == to_device_id
                && (acl.service == "*"
                    || acl.service == service.protocol
                    || acl.service == service.name)
                && acl.expires_at_ms.is_none_or(|expires| now <= expires)
        })
    }

    fn acl_allows(
        &self,
        from_device_id: &str,
        to_device_id: &str,
        service: &ServiceSpec,
        now: i64,
    ) -> bool {
        self.matching_acl(from_device_id, to_device_id, service, now)
            .is_some()
    }

    // ---- revocation / rotation --------------------------------------------

    pub fn revoke_device(
        &mut self,
        device_id: &str,
        session_credential: &str,
        target_device_id: &str,
    ) -> Result<(), NetworkFailure> {
        self.ensure_open()?;
        self.authorize_session(device_id, session_credential)?;
        let owner_id = self.device(device_id)?.owner_id.clone();
        let target_owner = self.device(target_device_id)?.owner_id.clone();
        if target_owner != owner_id {
            return Err(NetworkFailure::new(
                NetworkReason::PermissionDenied,
                "device belongs to another owner",
            ));
        }
        if let Some(target) = self.devices.get_mut(target_device_id) {
            target.revoked = true;
            target.session_hash = None;
            target.session_expires_at_ms = 0;
            target.last_heartbeat_ms = 0;
        }
        self.audit_and_persist(
            "device.revoked",
            device_id,
            "ok",
            &json!({ "target_device_id": target_device_id }),
        )?;
        Ok(())
    }

    pub fn begin_key_rotation(
        &mut self,
        device_id: &str,
        session_credential: &str,
    ) -> Result<AuthChallenge, NetworkFailure> {
        self.ensure_open()?;
        self.authorize_session(device_id, session_credential)?;
        let nonce = random_hex(16);
        let expires_at_ms = self.now().saturating_add(ROTATION_CHALLENGE_TTL_MS);
        self.rotations.insert(
            device_id.to_owned(),
            RotationRec {
                nonce: nonce.clone(),
                expires_at_ms,
                used: false,
            },
        );
        self.persist()?;
        Ok(AuthChallenge {
            device_id: device_id.to_owned(),
            nonce,
            expires_at_ms,
        })
    }

    pub fn finish_key_rotation(
        &mut self,
        device_id: &str,
        session_credential: &str,
        new_public_key_b64: &str,
        signature_b64: &str,
    ) -> Result<KeyRotationGrant, NetworkFailure> {
        self.ensure_open()?;
        self.authorize_session(device_id, session_credential)?;
        let new_key = decode_public_key(new_public_key_b64)?;
        if self
            .devices
            .values()
            .any(|device| device.public_key == new_key)
        {
            return Err(NetworkFailure::new(
                NetworkReason::KeyAlreadyRegistered,
                "public key is already registered",
            ));
        }
        let now = self.now();
        let Some(rotation) = self.rotations.get_mut(device_id) else {
            return Err(NetworkFailure::new(NetworkReason::NotFound, "not found"));
        };
        if rotation.used {
            return Err(NetworkFailure::new(
                NetworkReason::ChallengeReplay,
                "challenge replay",
            ));
        }
        if now > rotation.expires_at_ms {
            rotation.used = true;
            self.persist()?;
            return Err(NetworkFailure::new(
                NetworkReason::ChallengeExpired,
                "challenge expired",
            ));
        }
        let nonce = rotation.nonce.clone();
        rotation.used = true;
        let message = rotate_message(device_id, &nonce, new_public_key_b64);
        if !verify_signature(&new_key, &message, signature_b64) {
            self.audit_and_persist("key.rotate.failed", device_id, "rejected", &json!({}))?;
            return Err(NetworkFailure::new(
                NetworkReason::KeyRotationFailed,
                "rotation signature rejected",
            ));
        }
        let Some(device) = self.devices.get_mut(device_id) else {
            return Err(NetworkFailure::new(NetworkReason::NotFound, "not found"));
        };
        device.public_key = new_key;
        device.key_version = device.key_version.saturating_add(1);
        // Old sessions are bound to the old key: force re-auth with the new key.
        device.session_hash = None;
        device.session_expires_at_ms = 0;
        let key_version = device.key_version;
        self.audit_and_persist(
            "key.rotated",
            device_id,
            "ok",
            &json!({ "key_version": key_version }),
        )?;
        Ok(KeyRotationGrant {
            device_id: device_id.to_owned(),
            key_version,
            key_fingerprint: key_fingerprint(&new_key),
        })
    }

    // ---- status ------------------------------------------------------------

    pub fn network_status(&self) -> Value {
        json!({
            "protocol": PROTOCOL,
            "connection": self.connection,
            "virtual_cidr": self.cidr.cidr_string(),
            "virtual_gateway": self.cidr.gateway_string(),
            "enabled": self.enabled,
            "owners": self.owners.len(),
            "devices": self.devices.len(),
            "online_devices": self.devices.values().filter(|d| self.is_online(d)).count(),
            "revoked_devices": self.devices.values().filter(|d| d.revoked).count(),
            "acls": self.acls.len(),
            "heartbeat_ttl_ms": HEARTBEAT_TTL_MS,
        })
    }

    pub fn set_connection(&mut self, state: GateConnectionState) -> Result<Value, NetworkFailure> {
        self.connection = state;
        self.audit_and_persist(
            "gate.connection",
            "gate",
            match state {
                GateConnectionState::Open => "open",
                GateConnectionState::Closed => "closed",
            },
            &json!({ "state": state }),
        )?;
        Ok(self.network_status())
    }

    pub fn audit_event_types(&self) -> Vec<String> {
        let mut types: Vec<String> = self
            .audit
            .events()
            .iter()
            .map(|event| event.event_type.clone())
            .collect();
        types.sort();
        types.dedup();
        types
    }

    pub fn audit_chain_valid(&self) -> bool {
        self.audit.verify().unwrap_or(false)
    }

    // ---- helpers -----------------------------------------------------------

    fn device(&self, device_id: &str) -> Result<&DeviceRec, NetworkFailure> {
        self.devices
            .get(device_id)
            .ok_or_else(|| NetworkFailure::new(NetworkReason::NotFound, "not found"))
    }

    fn authorize_session(
        &mut self,
        device_id: &str,
        session_credential: &str,
    ) -> Result<(), NetworkFailure> {
        let now = self.now();
        let device = self.device(device_id)?;
        if device.revoked {
            return Err(revoked());
        }
        let Some(stored) = device.session_hash.clone() else {
            return Err(credential_bound());
        };
        let expires_at_ms = device.session_expires_at_ms;
        if !ct_eq(&stored, &sha256_hex(session_credential.as_bytes())) {
            self.audit_meta(
                "permission.denied",
                device_id,
                "credential_bound",
                &json!({}),
            )?;
            return Err(credential_bound());
        }
        if now > expires_at_ms {
            return Err(NetworkFailure::new(
                NetworkReason::SessionExpired,
                "session expired",
            ));
        }
        Ok(())
    }

    fn authorize_online(
        &mut self,
        device_id: &str,
        session_credential: &str,
    ) -> Result<(), NetworkFailure> {
        self.authorize_session(device_id, session_credential)?;
        if !self.heartbeat_fresh(device_id) {
            self.audit_meta("heartbeat.expired", device_id, "rejected", &json!({}))?;
            return Err(NetworkFailure::new(
                NetworkReason::HeartbeatExpired,
                "heartbeat expired",
            ));
        }
        Ok(())
    }

    fn heartbeat_fresh(&self, device_id: &str) -> bool {
        self.devices
            .get(device_id)
            .is_some_and(|device| self.is_online(device))
    }

    fn is_online(&self, device: &DeviceRec) -> bool {
        !device.revoked
            && device.session_hash.is_some()
            && self.now() <= device.session_expires_at_ms
            && self.now().saturating_sub(device.last_heartbeat_ms) <= HEARTBEAT_TTL_MS
    }

    fn presence(&self, device_id: &str) -> DevicePresence {
        let device = self.devices.get(device_id).expect("device exists");
        DevicePresence {
            device_id: device_id.to_owned(),
            owner_id: device.owner_id.clone(),
            virtual_ip: device.virtual_ip.clone(),
            online: self.is_online(device),
            revoked: device.revoked,
            last_heartbeat_ms: device.last_heartbeat_ms,
            key_fingerprint: key_fingerprint(&device.public_key),
        }
    }

    fn matching_token_hash(&self, raw: &str) -> Option<String> {
        let want = sha256_hex(raw.as_bytes());
        let mut found = None;
        for hash in self.tokens.keys() {
            if ct_eq(hash, &want) {
                found = Some(hash.clone());
            }
        }
        found
    }

    pub fn handle_json(&mut self, request: &Value) -> Value {
        match self.dispatch_json(request) {
            Ok(result) => json!({ "ok": true, "protocol": PROTOCOL, "result": result }),
            Err(error) => json!({
                "ok": false,
                "protocol": PROTOCOL,
                "reason": error.reason,
                "message": error.message
            }),
        }
    }

    fn dispatch_json(&mut self, request: &Value) -> Result<Value, NetworkFailure> {
        if request.get("owner_id").is_some() {
            return Err(NetworkFailure::new(
                NetworkReason::UntrustedOwnerId,
                "client supplied owner_id is not accepted",
            ));
        }
        if request.get("protocol").and_then(Value::as_str) != Some(PROTOCOL) {
            return Err(NetworkFailure::new(
                NetworkReason::InvalidInput,
                "protocol is not supported",
            ));
        }
        let op = request
            .get("op")
            .and_then(Value::as_str)
            .ok_or_else(invalid)?;
        match op {
            "enroll_owner" => {
                let display_name = text_field(request, "display_name")?;
                Ok(json!(self.enroll_owner(&display_name)?))
            }
            "issue_enrollment_token" => {
                let device_id = text_field(request, "device_id")?;
                let credential = text_field(request, "session_credential")?;
                Ok(json!(self.issue_enrollment_token(&device_id, &credential)?))
            }
            "register_device" => {
                let token = text_field(request, "enrollment_token")?;
                let public_key = text_field(request, "public_key_b64")?;
                let display_name = text_field(request, "display_name")?;
                let kind = text_field(request, "kind")?;
                Ok(json!(self.register_device(
                    &token,
                    &public_key,
                    &display_name,
                    &kind
                )?))
            }
            "begin_auth" => {
                let device_id = text_field(request, "device_id")?;
                Ok(json!(self.begin_auth(&device_id)?))
            }
            "finish_auth" => {
                let device_id = text_field(request, "device_id")?;
                let signature = text_field(request, "signature_b64")?;
                Ok(json!(self.finish_auth(&device_id, &signature)?))
            }
            "heartbeat" => {
                let device_id = text_field(request, "device_id")?;
                let credential = text_field(request, "session_credential")?;
                Ok(json!(self.heartbeat(&device_id, &credential)?))
            }
            "report_services" => {
                let device_id = text_field(request, "device_id")?;
                let credential = text_field(request, "session_credential")?;
                let services: Vec<ServiceSpec> = parse_field(request, "services")?;
                Ok(json!(self.report_services(
                    &device_id,
                    &credential,
                    services
                )?))
            }
            "discover" => {
                let device_id = text_field(request, "device_id")?;
                let credential = text_field(request, "session_credential")?;
                Ok(json!(self.discover(&device_id, &credential)?))
            }
            "resolve" => {
                let device_id = text_field(request, "device_id")?;
                let credential = text_field(request, "session_credential")?;
                let target = text_field(request, "target_device_id")?;
                let service = request.get("service").and_then(Value::as_str);
                Ok(json!(self.resolve(
                    &device_id,
                    &credential,
                    &target,
                    service
                )?))
            }
            "set_acl" => {
                let device_id = text_field(request, "device_id")?;
                let credential = text_field(request, "session_credential")?;
                let rules: Vec<AclRuleInput> = parse_field(request, "rules")?;
                Ok(json!(self.set_acl(&device_id, &credential, rules)?))
            }
            "revoke_acl" => {
                let device_id = text_field(request, "device_id")?;
                let credential = text_field(request, "session_credential")?;
                let acl_id = text_field(request, "acl_id")?;
                self.revoke_acl(&device_id, &credential, &acl_id)?;
                Ok(json!({ "revoked": true }))
            }
            "list_acls" => Ok(json!(self.list_acls())),
            "revoke_device" => {
                let device_id = text_field(request, "device_id")?;
                let credential = text_field(request, "session_credential")?;
                let target = text_field(request, "target_device_id")?;
                self.revoke_device(&device_id, &credential, &target)?;
                Ok(json!({ "revoked": true }))
            }
            "begin_key_rotation" => {
                let device_id = text_field(request, "device_id")?;
                let credential = text_field(request, "session_credential")?;
                Ok(json!(self.begin_key_rotation(&device_id, &credential)?))
            }
            "finish_key_rotation" => {
                let device_id = text_field(request, "device_id")?;
                let credential = text_field(request, "session_credential")?;
                let new_key = text_field(request, "new_public_key_b64")?;
                let signature = text_field(request, "signature_b64")?;
                Ok(json!(self.finish_key_rotation(
                    &device_id,
                    &credential,
                    &new_key,
                    &signature
                )?))
            }
            "network_status" => Ok(self.network_status()),
            "configure_cidr" => {
                let cidr = text_field(request, "cidr")?;
                let local = request
                    .get("local_addresses")
                    .cloned()
                    .map(serde_json::from_value::<Vec<(String, String)>>)
                    .transpose()
                    .map_err(|_| invalid())?
                    .unwrap_or_default()
                    .into_iter()
                    .filter_map(|(iface, ip)| {
                        ip.parse::<std::net::Ipv4Addr>()
                            .ok()
                            .map(|ip| (iface, u32::from(ip)))
                    })
                    .collect::<Vec<_>>();
                Ok(self.configure_cidr(&cidr, &local)?)
            }
            "set_network_enabled" => {
                let enabled = request
                    .get("enabled")
                    .and_then(Value::as_bool)
                    .ok_or_else(invalid)?;
                let local = request
                    .get("local_addresses")
                    .cloned()
                    .map(serde_json::from_value::<Vec<(String, String)>>)
                    .transpose()
                    .map_err(|_| invalid())?
                    .unwrap_or_default()
                    .into_iter()
                    .filter_map(|(iface, ip)| {
                        ip.parse::<std::net::Ipv4Addr>()
                            .ok()
                            .map(|ip| (iface, u32::from(ip)))
                    })
                    .collect::<Vec<_>>();
                Ok(self.set_enabled(enabled, &local)?)
            }
            "set_gate_connection" => {
                let state: GateConnectionState = parse_field(request, "state")?;
                Ok(self.set_connection(state)?)
            }
            "audit_tail" => Ok(json!({
                "event_types": self.audit_event_types(),
                "chain_valid": self.audit_chain_valid()
            })),
            _ => Err(NetworkFailure::new(NetworkReason::NotFound, "not found")),
        }
    }
}

#[derive(Debug, Clone, Deserialize)]
pub struct AclRuleInput {
    pub from_device_id: String,
    pub to_device_id: String,
    pub service: String,
    #[serde(default)]
    pub expires_at_ms: Option<i64>,
}

/// Agent-side device identity. The private half never leaves this value.
pub struct DeviceIdentity {
    signing: SigningKey,
}

impl std::fmt::Debug for DeviceIdentity {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("DeviceIdentity([redacted])")
    }
}

impl DeviceIdentity {
    pub fn generate() -> Self {
        Self {
            signing: SigningKey::generate(&mut OsRng),
        }
    }

    pub fn from_secret_b64(secret_b64: &str) -> Result<Self, NetworkFailure> {
        let bytes = STANDARD.decode(secret_b64.trim()).map_err(|_| invalid())?;
        let array: [u8; 32] = bytes.try_into().map_err(|_| invalid())?;
        Ok(Self {
            signing: SigningKey::from_bytes(&array),
        })
    }

    pub fn secret_b64(&self) -> String {
        STANDARD.encode(self.signing.to_bytes())
    }

    pub fn public_key_b64(&self) -> String {
        STANDARD.encode(self.signing.verifying_key().to_bytes())
    }

    pub fn sign_auth(&self, device_id: &str, nonce: &str) -> String {
        let signature = self.signing.sign(&auth_message(device_id, nonce));
        STANDARD.encode(signature.to_bytes())
    }

    pub fn sign_rotation(&self, device_id: &str, nonce: &str, new_public_key_b64: &str) -> String {
        let signature = self
            .signing
            .sign(&rotate_message(device_id, nonce, new_public_key_b64));
        STANDARD.encode(signature.to_bytes())
    }
}

pub fn auth_message(device_id: &str, nonce: &str) -> Vec<u8> {
    format!("{AUTH_DOMAIN}\n{device_id}\n{nonce}").into_bytes()
}

pub fn rotate_message(device_id: &str, nonce: &str, new_public_key_b64: &str) -> Vec<u8> {
    format!("{ROTATE_DOMAIN}\n{device_id}\n{nonce}\n{new_public_key_b64}").into_bytes()
}

fn verify_signature(public_key: &[u8; 32], message: &[u8], signature_b64: &str) -> bool {
    let Ok(verifying) = VerifyingKey::from_bytes(public_key) else {
        return false;
    };
    let Ok(bytes) = STANDARD.decode(signature_b64) else {
        return false;
    };
    let Ok(signature) = Signature::from_slice(&bytes) else {
        return false;
    };
    verifying.verify(message, &signature).is_ok()
}

fn decode_public_key(public_key_b64: &str) -> Result<[u8; 32], NetworkFailure> {
    let bytes = STANDARD
        .decode(public_key_b64.trim())
        .map_err(|_| invalid())?;
    let array: [u8; 32] = bytes.try_into().map_err(|_| invalid())?;
    VerifyingKey::from_bytes(&array).map_err(|_| invalid())?;
    Ok(array)
}

fn key_fingerprint(public_key: &[u8; 32]) -> String {
    let digest = Sha256::digest(public_key);
    digest[..8].iter().map(|b| format!("{b:02x}")).collect()
}

fn validate_services(services: &[ServiceSpec]) -> Result<(), NetworkFailure> {
    if services.len() > 32 {
        return Err(NetworkFailure::new(
            NetworkReason::ServiceInvalid,
            "too many services",
        ));
    }
    for service in services {
        if service.name.trim().is_empty() || service.name.len() > 64 {
            return Err(NetworkFailure::new(
                NetworkReason::ServiceInvalid,
                "service name is invalid",
            ));
        }
        if !matches!(service.protocol.as_str(), "ssh" | "http" | "mcp") {
            return Err(NetworkFailure::new(
                NetworkReason::ServiceInvalid,
                "service protocol must be ssh, http or mcp",
            ));
        }
        if service.port == 0 {
            return Err(NetworkFailure::new(
                NetworkReason::ServiceInvalid,
                "service port is invalid",
            ));
        }
    }
    Ok(())
}

fn text_field(request: &Value, name: &str) -> Result<String, NetworkFailure> {
    request
        .get(name)
        .and_then(Value::as_str)
        .map(str::to_owned)
        .ok_or_else(invalid)
}

fn parse_field<T: serde::de::DeserializeOwned>(
    request: &Value,
    name: &str,
) -> Result<T, NetworkFailure> {
    serde_json::from_value(request.get(name).cloned().unwrap_or(Value::Null)).map_err(|_| invalid())
}

fn require_text(value: &str) -> Result<String, NetworkFailure> {
    let trimmed = value.trim();
    if trimmed.is_empty() || trimmed.len() > 128 {
        return Err(invalid());
    }
    Ok(trimmed.to_owned())
}

fn invalid() -> NetworkFailure {
    NetworkFailure::new(NetworkReason::InvalidInput, "invalid input")
}

fn revoked() -> NetworkFailure {
    NetworkFailure::new(NetworkReason::DeviceRevoked, "device is revoked")
}

fn credential_bound() -> NetworkFailure {
    NetworkFailure::new(
        NetworkReason::PermissionDenied,
        "credential is not bound to this device",
    )
}

fn storage_failure() -> NetworkFailure {
    NetworkFailure::new(
        NetworkReason::StorageFailure,
        "gate network state could not be stored",
    )
}

fn sha256_hex(bytes: &[u8]) -> String {
    let digest = Sha256::digest(bytes);
    digest.iter().map(|b| format!("{b:02x}")).collect()
}

fn random_hex(nbytes: usize) -> String {
    let mut buf = vec![0u8; nbytes];
    OsRng.fill_bytes(&mut buf);
    buf.iter().map(|b| format!("{b:02x}")).collect()
}

fn prefixed_id(prefix: &str) -> String {
    format!("{prefix}-{}", random_hex(8))
}

fn ct_eq(left: &str, right: &str) -> bool {
    left.as_bytes().ct_eq(right.as_bytes()).into()
}
