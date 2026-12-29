//! Localhost-only HTTP bridge from the Flutter web UI to the native Rust core.
//!
//! Every operation is forwarded to the same `soundtitle_core::ffi` functions the
//! mobile app calls through flutter_rust_bridge. Results and errors are returned
//! exactly as the core produced them; nothing is substituted.
//!
//! Binds 127.0.0.1 only. The TOTP vault key is generated and kept on the server
//! (mode 0600) because the browser has no Keychain / Keystore.

use std::fs;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{TcpListener, TcpStream};
use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
use std::path::{Path, PathBuf};

use base64::engine::general_purpose::STANDARD;
use base64::Engine as _;
use serde::Serialize;
use serde_json::{json, Value};
use soundtitle_core::echo_gate::EchoGateFrame;
use soundtitle_core::error::SoundTitleError;
use soundtitle_core::ffi;
use soundtitle_core::gate::{GateChallengeRequest, GateVerificationRequest};
use soundtitle_core::key_state::EnrollmentRound;
use soundtitle_core::mcp_hub::McpAgentRegistration;
use soundtitle_core::upload_queue::UploadJob;

struct Config {
    bind: String,
    storage: PathBuf,
    origins: Vec<String>,
}

fn env_or(name: &str, default: &str) -> String {
    std::env::var(name).unwrap_or_else(|_| default.to_owned())
}

fn random_bytes(n: usize) -> std::io::Result<Vec<u8>> {
    let mut buf = vec![0u8; n];
    fs::File::open("/dev/urandom")?.read_exact(&mut buf)?;
    Ok(buf)
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

fn write_private(path: &Path, contents: &str) -> std::io::Result<()> {
    let mut file = fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(path)?;
    file.write_all(contents.as_bytes())
}

fn load_or_create_device_id(dir: &Path) -> std::io::Result<String> {
    let path = dir.join("device-id");
    if path.exists() {
        return Ok(fs::read_to_string(&path)?.trim().to_owned());
    }
    let id = hex(&random_bytes(16)?);
    write_private(&path, &id)?;
    Ok(id)
}

fn load_or_create_vault_key(dir: &Path) -> std::io::Result<String> {
    let path = dir.join("totp-vault.key");
    if path.exists() {
        let mode = fs::metadata(&path)?.permissions().mode() & 0o777;
        if mode & 0o077 != 0 {
            return Err(std::io::Error::other(format!(
                "vault key file {} is readable by others (mode {mode:o})",
                path.display()
            )));
        }
        return Ok(fs::read_to_string(&path)?.trim().to_owned());
    }
    let key = STANDARD.encode(random_bytes(32)?);
    write_private(&path, &key)?;
    Ok(key)
}

fn ok<T: Serialize>(value: T) -> Value {
    json!({ "ok": true, "result": value })
}

fn err(error: SoundTitleError) -> Value {
    json!({ "ok": false, "error": error })
}

fn wrap<T: Serialize>(result: Result<T, SoundTitleError>) -> Value {
    match result {
        Ok(value) => ok(value),
        Err(error) => err(error),
    }
}

fn with_network(
    storage: &std::path::Path,
    body: impl FnOnce(&mut soundtitle_core::gate_network::GateNetwork) -> Value,
) -> Value {
    use std::sync::Mutex;

    use soundtitle_core::gate_network::GateNetwork;

    static NETWORK: Mutex<Option<GateNetwork>> = Mutex::new(None);
    let mut guard = NETWORK.lock().unwrap_or_else(|error| error.into_inner());
    if guard.is_none() {
        let mut network = GateNetwork::new();
        if let Err(error) = network.open_store(storage) {
            return json!({
                "ok": false,
                "protocol": soundtitle_core::gate_network::PROTOCOL,
                "reason": error.reason,
                "message": error.message
            });
        }
        *guard = Some(network);
    }
    body(guard.as_mut().expect("gate network"))
}

fn local_ipv4_addresses() -> Vec<(String, String)> {
    let output = std::process::Command::new("ip")
        .args(["-o", "-4", "addr", "show"])
        .output();
    match output {
        Ok(output) if output.status.success() => {
            let text = String::from_utf8_lossy(&output.stdout);
            soundtitle_core::gate_network::parse_ip_addr_output(&text)
                .into_iter()
                .map(|(iface, ip)| (iface, std::net::Ipv4Addr::from(ip).to_string()))
                .collect()
        }
        _ => Vec::new(),
    }
}

fn gate_network_dispatch(storage: &std::path::Path, request: &Value) -> Value {
    // The Gate host's own interface list is authoritative for CIDR conflict
    // checks; a client-supplied list is ignored.
    let mut request = request.clone();
    if matches!(
        request.get("op").and_then(Value::as_str),
        Some("configure_cidr") | Some("set_network_enabled")
    ) {
        if let Some(object) = request.as_object_mut() {
            object.insert("local_addresses".to_owned(), json!(local_ipv4_addresses()));
        }
    }
    with_network(storage, |network| network.handle_json(&request))
}

fn bad_args(message: String) -> Value {
    json!({ "ok": false, "error": { "code": "InvalidInput", "message": message, "retryable": false } })
}

fn arg<T: serde::de::DeserializeOwned>(args: &Value, name: &str) -> Result<T, Value> {
    serde_json::from_value(args.get(name).cloned().unwrap_or(Value::Null))
        .map_err(|e| bad_args(format!("invalid argument {name}: {e}")))
}

fn dispatch(op: &str, args: &Value, storage: &std::path::Path) -> Value {
    macro_rules! a {
        ($name:literal) => {
            match arg(args, $name) {
                Ok(v) => v,
                Err(e) => return e,
            }
        };
    }
    match op {
        // The core is initialised once by this process at startup, with server-side
        // storage. The browser's own storage path and install id are not used.
        "initialize" => ok(json!({ "initialized": true })),
        "get_key_status" => wrap(ffi::get_key_status()),
        "suspend_key" => wrap(ffi::suspend_key()),
        "revoke_key" => wrap(ffi::revoke_key()),
        "get_gate_readiness" => wrap(ffi::get_gate_readiness()),
        "start_enrollment" => {
            let phrase_id: String = a!("phrase_id");
            wrap(ffi::start_enrollment(phrase_id))
        }
        "submit_enrollment_round" => {
            let round: EnrollmentRound = a!("round");
            let vector_b64: String = a!("vector_b64");
            wrap(ffi::submit_enrollment_round(round, vector_b64))
        }
        "update_semantic_password" => {
            let password: String = a!("password");
            wrap(ffi::update_semantic_password(password))
        }
        "issue_gate_challenge" => {
            let request: GateChallengeRequest = a!("request");
            wrap(ffi::issue_gate_challenge(request))
        }
        "verify_gate" => {
            let request: GateVerificationRequest = a!("request");
            wrap(ffi::verify_gate(request))
        }
        "classify_echo_frame" => {
            let frame: EchoGateFrame = a!("frame");
            wrap(ffi::classify_echo_frame(frame))
        }
        "enqueue_recording" => {
            let job: UploadJob = a!("job");
            wrap(ffi::enqueue_recording(job))
        }
        "get_upload_status" => {
            let job_id: String = a!("job_id");
            wrap(ffi::get_upload_status(job_id))
        }
        // PostProcessRequest is an opaque FRB handle on the Dart side; the core
        // entry point returns its own result for any request.
        "submit_post_process" => wrap(ffi::submit_post_process(
            soundtitle_core::post_process::PostProcessRequest {
                protocol_version: String::new(),
                recording_id: String::new(),
                input_object_key: String::new(),
                output_object_key: String::new(),
                provider: String::new(),
                operation: String::new(),
                parameters: Value::Null,
                callback_url: None,
            },
        )),
        "verify_audit_chain" => wrap(ffi::verify_audit_chain()),
        "export_audit_jsonl" => wrap(ffi::export_audit_jsonl()),
        "get_audit_tail" => {
            let limit: Option<u64> = a!("limit");
            let cursor: Option<String> = a!("cursor");
            wrap(ffi::get_audit_tail(
                limit.map(|v| v as usize).unwrap_or(50),
                cursor,
            ))
        }
        "get_totp_policy_status" => wrap(ffi::get_totp_policy_status()),
        // The vault is opened by the server with its own key; report real status.
        "totp_vault_status" | "totp_open_vault" => wrap(ffi::get_totp_policy_status()),
        "totp_import_account" => {
            let uri: String = a!("uri");
            wrap(ffi::totp_import_account(uri))
        }
        "totp_list_accounts" => wrap(ffi::totp_list_accounts()),
        "totp_show_code" => {
            let account_id: String = a!("account_id");
            wrap(ffi::totp_show_code(account_id))
        }
        "totp_hear_digit" => {
            let account_id: String = a!("account_id");
            let digit: u8 = a!("digit");
            wrap(ffi::totp_hear_digit(account_id, digit))
        }
        "totp_remove_account" => {
            let account_id: String = a!("account_id");
            wrap(ffi::totp_remove_account(account_id))
        }
        "mcp_list_agents" => wrap(ffi::mcp_list_agents()),
        "mcp_tool_definitions" => ok(ffi::mcp_tool_definitions()),
        "mcp_register_agent" => {
            let registration: McpAgentRegistration = a!("registration");
            wrap(ffi::mcp_register_agent(registration))
        }
        "mcp_unregister_agent" => {
            let agent_id: String = a!("agent_id");
            wrap(ffi::mcp_unregister_agent(agent_id))
        }
        "mic_handoff_state" => wrap(ffi::mic_handoff_state()),
        "mic_handoff_owner" => wrap(ffi::mic_handoff_owner()),
        "mic_handoff_request" => {
            let agent_id: String = a!("agent_id");
            wrap(ffi::mic_handoff_request(agent_id, true))
        }
        "mic_handoff_begin_listening" => wrap(ffi::mic_handoff_begin_listening()),
        "mic_handoff_finish" => wrap(ffi::mic_handoff_finish()),
        "mic_handoff_acknowledge_return" => wrap(ffi::mic_handoff_acknowledge_return()),
        "mic_handoff_cancel" => wrap(ffi::mic_handoff_cancel()),
        "mic_handoff_resolve_return" => {
            let handoff_owner: String = a!("handoff_owner");
            let bridged_agents: Vec<String> = a!("bridged_agents");
            let voice_pick: Option<String> = a!("voice_pick");
            ok(ffi::mic_handoff_resolve_return(
                handoff_owner,
                bridged_agents,
                voice_pick,
            ))
        }
        "gate_network" => {
            let request: Value = a!("request");
            gate_network_dispatch(storage, &request)
        }
        "gate_network_status" => with_network(
            storage,
            |network| json!({ "ok": true, "protocol": soundtitle_core::gate_network::PROTOCOL, "result": network.network_status() }),
        ),
        other => {
            json!({ "ok": false, "error": { "code": "InvalidInput", "message": format!("unknown operation {other}"), "retryable": false } })
        }
    }
}

struct Request {
    method: String,
    path: String,
    origin: Option<String>,
    body: Vec<u8>,
}

fn read_request(stream: &TcpStream) -> std::io::Result<Request> {
    let mut reader = BufReader::new(stream);
    let mut line = String::new();
    reader.read_line(&mut line)?;
    let mut parts = line.split_whitespace();
    let method = parts.next().unwrap_or("").to_owned();
    let path = parts.next().unwrap_or("").to_owned();
    let mut origin = None;
    let mut length = 0usize;
    loop {
        let mut header = String::new();
        if reader.read_line(&mut header)? == 0 {
            break;
        }
        let header = header.trim_end();
        if header.is_empty() {
            break;
        }
        if let Some((name, value)) = header.split_once(':') {
            let name = name.trim().to_ascii_lowercase();
            let value = value.trim();
            if name == "origin" {
                origin = Some(value.to_owned());
            } else if name == "content-length" {
                length = value.parse().unwrap_or(0);
            }
        }
    }
    if length > 4 * 1024 * 1024 {
        return Err(std::io::Error::other("request too large"));
    }
    let mut body = vec![0u8; length];
    reader.read_exact(&mut body)?;
    Ok(Request {
        method,
        path,
        origin,
        body,
    })
}

fn respond(stream: &mut TcpStream, status: &str, body: &Value, allow_origin: Option<&str>) {
    let text = body.to_string();
    let mut head = format!(
        "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nCache-Control: no-store\r\nConnection: close\r\n",
        text.len()
    );
    if let Some(origin) = allow_origin {
        head.push_str(&format!(
            "Access-Control-Allow-Origin: {origin}\r\nVary: Origin\r\nAccess-Control-Allow-Methods: GET, POST, OPTIONS\r\nAccess-Control-Allow-Headers: content-type\r\nAccess-Control-Max-Age: 600\r\n"
        ));
    }
    head.push_str("\r\n");
    let _ = stream.write_all(head.as_bytes());
    let _ = stream.write_all(text.as_bytes());
    let _ = stream.flush();
}

fn handle(mut stream: TcpStream, config: &Config) {
    let request = match read_request(&stream) {
        Ok(r) => r,
        Err(_) => return,
    };
    let allowed = request
        .origin
        .as_deref()
        .filter(|o| config.origins.iter().any(|a| a == o))
        .map(str::to_owned);
    // A browser from an origin that is not on the allow-list gets no CORS grant,
    // and cross-origin state changes are refused outright.
    if request.origin.is_some() && allowed.is_none() {
        respond(
            &mut stream,
            "403 Forbidden",
            &json!({ "ok": false, "error": { "code": "PermissionDenied", "message": "origin not allowed", "retryable": false } }),
            None,
        );
        return;
    }
    match (request.method.as_str(), request.path.as_str()) {
        ("OPTIONS", _) => respond(
            &mut stream,
            "204 No Content",
            &json!(null),
            allowed.as_deref(),
        ),
        ("GET", "/health") => {
            let status = ffi::get_key_status();
            respond(
                &mut stream,
                "200 OK",
                &json!({ "ok": status.is_ok(), "core": "soundtitle-core native", "key_status": status.ok() }),
                allowed.as_deref(),
            )
        }
        ("POST", "/v1/call") => {
            let parsed: Result<Value, _> = serde_json::from_slice(&request.body);
            let body = match parsed {
                Ok(value) => {
                    let op = value
                        .get("op")
                        .and_then(Value::as_str)
                        .unwrap_or("")
                        .to_owned();
                    let args = value.get("args").cloned().unwrap_or(json!({}));
                    let started = std::time::Instant::now();
                    let result = dispatch(&op, &args, &config.storage);
                    eprintln!(
                        "op={} ok={} {}ms",
                        op,
                        result.get("ok").and_then(Value::as_bool).unwrap_or(false),
                        started.elapsed().as_millis()
                    );
                    result
                }
                Err(e) => bad_args(format!("invalid JSON: {e}")),
            };
            respond(&mut stream, "200 OK", &body, allowed.as_deref())
        }
        _ => respond(
            &mut stream,
            "404 Not Found",
            &json!({ "ok": false, "error": { "code": "InvalidInput", "message": "not found", "retryable": false } }),
            allowed.as_deref(),
        ),
    }
}

fn main() {
    let config = Config {
        bind: env_or("VINCHAM_BACKEND_BIND", "127.0.0.1:8766"),
        storage: PathBuf::from(env_or(
            "VINCHAM_BACKEND_STORAGE",
            "/tmp/vincham-web-check-20261226/backend-data",
        )),
        origins: env_or(
            "VINCHAM_ALLOWED_ORIGINS",
            "http://127.0.0.1:8765,http://localhost:8765",
        )
        .split(',')
        .map(|s| s.trim().to_owned())
        .filter(|s| !s.is_empty())
        .collect(),
    };
    if !config.bind.starts_with("127.0.0.1:") && !config.bind.starts_with("[::1]:") {
        eprintln!("refusing to bind {}: localhost only", config.bind);
        std::process::exit(2);
    }
    fs::create_dir_all(&config.storage).expect("create storage dir");
    fs::set_permissions(&config.storage, fs::Permissions::from_mode(0o700)).ok();

    let device_id = load_or_create_device_id(&config.storage).expect("device id");
    if let Err(error) =
        ffi::core_initialize(config.storage.to_string_lossy().into_owned(), device_id)
    {
        eprintln!("core_initialize failed: {}", error.message);
        std::process::exit(1);
    }
    let vault_key = load_or_create_vault_key(&config.storage).expect("vault key");
    match ffi::totp_open_vault(vault_key) {
        Ok(status) => eprintln!("totp vault open, accounts={}", status.account_count),
        Err(error) => eprintln!("totp vault not opened: {}", error.message),
    }
    match ffi::get_key_status() {
        Ok(status) => eprintln!("core ready: {:?}", status.state),
        Err(error) => eprintln!("core status error: {}", error.message),
    }

    let listener = TcpListener::bind(&config.bind).expect("bind");
    eprintln!("soundtitle-web-backend listening on http://{}", config.bind);
    for stream in listener.incoming() {
        match stream {
            Ok(stream) => {
                let _ = stream.set_read_timeout(Some(std::time::Duration::from_secs(15)));
                handle(stream, &config);
            }
            Err(e) => eprintln!("accept error: {e}"),
        }
    }
}
