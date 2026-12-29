//! Vincham Overlay Network — Linux/server device agent (Phase 1: control plane).
//!
//! The agent registers a device with the Gate, authenticates with its Ed25519
//! key, keeps a heartbeat, reports local services and answers route queries.
//! It does NOT open a tunnel yet; the WireGuard data plane is Phase 2.
//!
//! Secrets (device private key, session credential) are written to the state
//! directory with mode 0600 and are never printed to stdout/stderr.

use std::fs;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpStream;
use std::path::{Path, PathBuf};
use std::process::ExitCode;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use soundtitle_core::gate_network::{DeviceIdentity, ServiceSpec, PROTOCOL};

const STATE_FILE: &str = "agent-state.json";

#[derive(Serialize, Deserialize)]
struct AgentState {
    gate: String,
    device_id: String,
    virtual_ip: String,
    #[serde(default)]
    secret_key_b64: String,
    #[serde(default)]
    session_credential: String,
    #[serde(default)]
    session_expires_at_ms: i64,
    #[serde(default)]
    services: Vec<ServiceSpec>,
}

fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

fn state_path(dir: &Path) -> PathBuf {
    dir.join(STATE_FILE)
}

fn load_state(dir: &Path) -> Result<AgentState, String> {
    let text = fs::read_to_string(state_path(dir)).map_err(|e| format!("state unreadable: {e}"))?;
    serde_json::from_str(&text).map_err(|e| format!("state invalid: {e}"))
}

fn save_state(dir: &Path, state: &AgentState) -> Result<(), String> {
    fs::create_dir_all(dir).map_err(|e| format!("state dir: {e}"))?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = fs::set_permissions(dir, fs::Permissions::from_mode(0o700));
    }
    let path = state_path(dir);
    let tmp = dir.join(format!(".{STATE_FILE}.tmp-{}", std::process::id()));
    let text = serde_json::to_string_pretty(state).map_err(|e| e.to_string())?;
    let mut options = fs::OpenOptions::new();
    options.write(true).create(true).truncate(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let mut file = options
        .open(&tmp)
        .map_err(|e| format!("state write: {e}"))?;
    file.write_all(text.as_bytes()).map_err(|e| e.to_string())?;
    file.sync_all().ok();
    fs::rename(&tmp, &path).map_err(|e| format!("state rename: {e}"))?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = fs::set_permissions(&path, fs::Permissions::from_mode(0o600));
    }
    Ok(())
}

/// Minimal HTTP/1.1 JSON POST over loopback or LAN. No TLS (Gate is localhost
/// in this phase; a TLS terminator sits in front in deployment).
fn post_json(gate: &str, body: &Value) -> Result<Value, String> {
    let without_scheme = gate
        .strip_prefix("http://")
        .ok_or_else(|| "gate URL must start with http://".to_owned())?;
    let (host_port, base_path) = match without_scheme.find('/') {
        Some(index) => (&without_scheme[..index], &without_scheme[index..]),
        None => (without_scheme, ""),
    };
    let addr = if host_port.contains(':') {
        host_port.to_owned()
    } else {
        format!("{host_port}:80")
    };
    let path = format!("{}/v1/call", base_path.trim_end_matches('/'));
    let payload = body.to_string();
    let mut stream = TcpStream::connect(&addr).map_err(|e| format!("connect {addr}: {e}"))?;
    stream.set_read_timeout(Some(Duration::from_secs(15))).ok();
    stream.set_write_timeout(Some(Duration::from_secs(15))).ok();
    let request = format!(
        "POST {path} HTTP/1.1\r\nHost: {host_port}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{payload}",
        payload.len()
    );
    stream
        .write_all(request.as_bytes())
        .map_err(|e| format!("write: {e}"))?;
    let mut response = Vec::new();
    stream
        .read_to_end(&mut response)
        .map_err(|e| format!("read: {e}"))?;
    let text = String::from_utf8_lossy(&response);
    let (head, body) = text
        .split_once("\r\n\r\n")
        .ok_or_else(|| "malformed HTTP response".to_owned())?;
    if !head.starts_with("HTTP/1.1 200") && !head.starts_with("HTTP/1.0 200") {
        return Err(format!(
            "gate returned {}",
            head.lines().next().unwrap_or("")
        ));
    }
    serde_json::from_str(body).map_err(|e| format!("gate JSON: {e}"))
}

fn rpc(gate: &str, op: &str, mut fields: Value) -> Result<Value, String> {
    fields["protocol"] = json!(PROTOCOL);
    fields["op"] = json!(op);
    let response = post_json(
        gate,
        &json!({ "op": "gate_network", "args": { "request": fields } }),
    )?;
    if response.get("ok").and_then(Value::as_bool) == Some(true) {
        Ok(response.get("result").cloned().unwrap_or(Value::Null))
    } else {
        Err(format!(
            "{}: {}",
            response
                .get("reason")
                .and_then(Value::as_str)
                .unwrap_or("error"),
            response
                .get("message")
                .and_then(Value::as_str)
                .unwrap_or("gate rejected the request")
        ))
    }
}

fn parse_services(spec: &str) -> Result<Vec<ServiceSpec>, String> {
    let mut services = Vec::new();
    for item in spec.split(',').map(str::trim).filter(|s| !s.is_empty()) {
        let (protocol, port) = item
            .split_once(':')
            .ok_or_else(|| format!("service must be protocol:port, got {item}"))?;
        let port: u16 = port.parse().map_err(|_| format!("bad port in {item}"))?;
        services.push(ServiceSpec {
            name: format!("{protocol}-{port}"),
            protocol: protocol.to_owned(),
            port,
        });
    }
    Ok(services)
}

fn authenticate(state: &mut AgentState, dir: &Path) -> Result<(), String> {
    let identity = DeviceIdentity::from_secret_b64(&state.secret_key_b64)
        .map_err(|e| format!("{:?}: {}", e.reason, e.message))?;
    let challenge = rpc(
        &state.gate,
        "begin_auth",
        json!({ "device_id": state.device_id }),
    )?;
    let nonce = challenge
        .get("nonce")
        .and_then(Value::as_str)
        .ok_or("begin_auth returned no nonce")?;
    let signature = identity.sign_auth(&state.device_id, nonce);
    let grant = rpc(
        &state.gate,
        "finish_auth",
        json!({ "device_id": state.device_id, "signature_b64": signature }),
    )?;
    state.session_credential = grant
        .get("session_credential")
        .and_then(Value::as_str)
        .ok_or("finish_auth returned no credential")?
        .to_owned();
    state.session_expires_at_ms = grant
        .get("expires_at_ms")
        .and_then(Value::as_i64)
        .unwrap_or(0);
    save_state(dir, state)
}

fn ensure_session(state: &mut AgentState, dir: &Path) -> Result<(), String> {
    if state.session_credential.is_empty() || now_ms() + 30_000 >= state.session_expires_at_ms {
        authenticate(state, dir)?;
    }
    Ok(())
}

fn print_json(value: &Value) {
    println!(
        "{}",
        serde_json::to_string_pretty(value).unwrap_or_else(|_| "{}".to_owned())
    );
}

fn usage() -> ExitCode {
    eprintln!(
        "usage: vincham-agent <command> [options]\n\
         \x20 enroll --gate URL --token TOKEN --name NAME --kind server --state-dir DIR\n\
         \x20 auth --state-dir DIR\n\
         \x20 heartbeat --state-dir DIR\n\
         \x20 report-services --state-dir DIR --services ssh:22,http:8080,mcp:9000\n\
         \x20 discover --state-dir DIR\n\
         \x20 resolve --state-dir DIR --target DEVICE_ID [--service ssh]\n\
         \x20 status --state-dir DIR\n\
         \x20 rotate-key --state-dir DIR\n\
         \x20 run --state-dir DIR [--interval-ms 10000] [--once]"
    );
    ExitCode::from(2)
}

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let Some(command) = args.first() else {
        return usage();
    };
    let flag = |name: &str| -> Option<String> {
        args.iter()
            .position(|arg| arg == name)
            .and_then(|index| args.get(index + 1))
            .cloned()
    };
    let state_dir = PathBuf::from(flag("--state-dir").unwrap_or_else(|| ".".to_owned()));

    let result: Result<Value, String> = match command.as_str() {
        "enroll" => (|| {
            let gate = flag("--gate").ok_or("--gate is required")?;
            let token = flag("--token").ok_or("--token is required")?;
            let name = flag("--name").ok_or("--name is required")?;
            let kind = flag("--kind").unwrap_or_else(|| "server".to_owned());
            let identity = DeviceIdentity::generate();
            let registered = rpc(
                &gate,
                "register_device",
                json!({
                    "enrollment_token": token,
                    "public_key_b64": identity.public_key_b64(),
                    "display_name": name,
                    "kind": kind
                }),
            )?;
            let state = AgentState {
                gate: gate.clone(),
                device_id: registered["device_id"]
                    .as_str()
                    .unwrap_or_default()
                    .to_owned(),
                virtual_ip: registered["virtual_ip"]
                    .as_str()
                    .unwrap_or_default()
                    .to_owned(),
                secret_key_b64: identity.secret_b64(),
                session_credential: String::new(),
                session_expires_at_ms: 0,
                services: Vec::new(),
            };
            save_state(&state_dir, &state)?;
            Ok(json!({
                "device_id": state.device_id,
                "virtual_ip": state.virtual_ip,
                "key_fingerprint": registered["key_fingerprint"],
                "kind": registered["kind"],
                "protocol": PROTOCOL
            }))
        })(),
        "auth" => (|| {
            let mut state = load_state(&state_dir)?;
            authenticate(&mut state, &state_dir)?;
            Ok(json!({
                "device_id": state.device_id,
                "authenticated": true,
                "expires_at_ms": state.session_expires_at_ms
            }))
        })(),
        "heartbeat" => (|| {
            let mut state = load_state(&state_dir)?;
            ensure_session(&mut state, &state_dir)?;
            let presence = rpc(
                &state.gate,
                "heartbeat",
                json!({ "device_id": state.device_id, "session_credential": state.session_credential }),
            )?;
            Ok(presence)
        })(),
        "report-services" => (|| {
            let mut state = load_state(&state_dir)?;
            let services = parse_services(&flag("--services").unwrap_or_default())?;
            ensure_session(&mut state, &state_dir)?;
            let reported = rpc(
                &state.gate,
                "report_services",
                json!({
                    "device_id": state.device_id,
                    "session_credential": state.session_credential,
                    "services": services
                }),
            )?;
            state.services = services;
            save_state(&state_dir, &state)?;
            Ok(reported)
        })(),
        "discover" => (|| {
            let mut state = load_state(&state_dir)?;
            ensure_session(&mut state, &state_dir)?;
            rpc(
                &state.gate,
                "discover",
                json!({ "device_id": state.device_id, "session_credential": state.session_credential }),
            )
        })(),
        "resolve" => (|| {
            let mut state = load_state(&state_dir)?;
            let target = flag("--target").ok_or("--target is required")?;
            ensure_session(&mut state, &state_dir)?;
            let mut fields = json!({
                "device_id": state.device_id,
                "session_credential": state.session_credential,
                "target_device_id": target
            });
            if let Some(service) = flag("--service") {
                fields["service"] = json!(service);
            }
            rpc(&state.gate, "resolve", fields)
        })(),
        "status" => (|| {
            let state = load_state(&state_dir)?;
            Ok(json!({
                "device_id": state.device_id,
                "virtual_ip": state.virtual_ip,
                "gate": state.gate,
                "has_session": !state.session_credential.is_empty(),
                "session_expires_at_ms": state.session_expires_at_ms,
                "services": state.services
            }))
        })(),
        "rotate-key" => (|| {
            let mut state = load_state(&state_dir)?;
            ensure_session(&mut state, &state_dir)?;
            let challenge = rpc(
                &state.gate,
                "begin_key_rotation",
                json!({ "device_id": state.device_id, "session_credential": state.session_credential }),
            )?;
            let nonce = challenge
                .get("nonce")
                .and_then(Value::as_str)
                .ok_or("begin_key_rotation returned no nonce")?;
            let new_identity = DeviceIdentity::generate();
            let new_public = new_identity.public_key_b64();
            let signature = new_identity.sign_rotation(&state.device_id, nonce, &new_public);
            let grant = rpc(
                &state.gate,
                "finish_key_rotation",
                json!({
                    "device_id": state.device_id,
                    "session_credential": state.session_credential,
                    "new_public_key_b64": new_public,
                    "signature_b64": signature
                }),
            )?;
            state.secret_key_b64 = new_identity.secret_b64();
            state.session_credential.clear();
            state.session_expires_at_ms = 0;
            save_state(&state_dir, &state)?;
            Ok(grant)
        })(),
        "run" => (|| {
            let interval_ms: u64 = flag("--interval-ms")
                .and_then(|v| v.parse().ok())
                .unwrap_or(10_000);
            let once = args.iter().any(|arg| arg == "--once");
            let mut state = load_state(&state_dir)?;
            loop {
                ensure_session(&mut state, &state_dir)?;
                let presence = rpc(
                    &state.gate,
                    "heartbeat",
                    json!({ "device_id": state.device_id, "session_credential": state.session_credential }),
                )?;
                if !state.services.is_empty() {
                    let _ = rpc(
                        &state.gate,
                        "report_services",
                        json!({
                            "device_id": state.device_id,
                            "session_credential": state.session_credential,
                            "services": state.services
                        }),
                    );
                }
                if once {
                    return Ok(presence);
                }
                eprintln!(
                    "vincham-agent: heartbeat ok device={} online={}",
                    state.device_id,
                    presence
                        .get("online")
                        .and_then(Value::as_bool)
                        .unwrap_or(false)
                );
                std::thread::sleep(Duration::from_millis(interval_ms));
            }
        })(),
        _ => return usage(),
    };

    match result {
        Ok(value) => {
            print_json(&value);
            ExitCode::SUCCESS
        }
        Err(error) => {
            eprintln!("vincham-agent: {error}");
            ExitCode::from(1)
        }
    }
}

// Keep BufReader import used for future line-oriented mode.
#[allow(dead_code)]
fn _unused(stream: TcpStream) {
    let _ = BufReader::new(stream).lines();
}
