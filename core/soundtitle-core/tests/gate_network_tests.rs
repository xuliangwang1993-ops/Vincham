//! Phase 1 control-plane tests for the Vincham Overlay Network.
//!
//! Covers: owner enrollment, device registration, Ed25519 auth, unique
//! virtual IPs, service reporting, heartbeat, revocation, route queries,
//! default-deny ACLs, ACL expiry, key rotation, replay rejection, restart
//! persistence and the audit chain.

use std::fs;
use std::path::PathBuf;
use std::time::{SystemTime, UNIX_EPOCH};

use serde_json::{json, Value};
use soundtitle_core::gate_network::{
    DeviceIdentity, GateConnectionState, GateNetwork, NetworkReason, PROTOCOL,
};

const T0: i64 = 1_700_000_000_000;

fn scratch(name: &str) -> PathBuf {
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_nanos();
    let dir = std::env::temp_dir().join(format!(
        "vincham-network-{name}-{}-{nanos}",
        std::process::id()
    ));
    fs::create_dir_all(&dir).unwrap();
    dir
}

fn rpc(network: &mut GateNetwork, op: &str, mut fields: Value) -> Value {
    fields["op"] = json!(op);
    fields["protocol"] = json!(PROTOCOL);
    network.handle_json(&fields)
}

fn ok_result(value: &Value) -> Value {
    assert_eq!(
        value.get("ok").and_then(Value::as_bool),
        Some(true),
        "{value}"
    );
    value["result"].clone()
}

fn reason(value: &Value) -> Option<&str> {
    value.get("reason").and_then(Value::as_str)
}

struct Device {
    id: String,
    credential: String,
    identity: DeviceIdentity,
    virtual_ip: String,
}

fn enroll_device(network: &mut GateNetwork, token: &str, name: &str, kind: &str) -> Device {
    let identity = DeviceIdentity::generate();
    let registered = ok_result(&rpc(
        network,
        "register_device",
        json!({
            "enrollment_token": token,
            "public_key_b64": identity.public_key_b64(),
            "display_name": name,
            "kind": kind
        }),
    ));
    let id = registered["device_id"].as_str().unwrap().to_owned();
    let virtual_ip = registered["virtual_ip"].as_str().unwrap().to_owned();
    let challenge = ok_result(&rpc(network, "begin_auth", json!({ "device_id": id })));
    let nonce = challenge["nonce"].as_str().unwrap();
    let signature = identity.sign_auth(&id, nonce);
    let grant = ok_result(&rpc(
        network,
        "finish_auth",
        json!({ "device_id": id, "signature_b64": signature }),
    ));
    let credential = grant["session_credential"].as_str().unwrap().to_owned();
    Device {
        id,
        credential,
        identity,
        virtual_ip,
    }
}

fn setup(network: &mut GateNetwork) -> (String, Device, Device) {
    let owner = ok_result(&rpc(
        network,
        "enroll_owner",
        json!({ "display_name": "Martin" }),
    ));
    let token = owner["enrollment_token"].as_str().unwrap().to_owned();
    let phone = enroll_device(network, &token, "phone", "phone");
    let token2 = ok_result(&rpc(
        network,
        "issue_enrollment_token",
        json!({ "device_id": phone.id, "session_credential": phone.credential }),
    ));
    let server = enroll_device(
        network,
        token2["enrollment_token"].as_str().unwrap(),
        "linux-server",
        "server",
    );
    (
        owner["owner_id"].as_str().unwrap().to_owned(),
        phone,
        server,
    )
}

fn report_ssh(network: &mut GateNetwork, device: &Device) {
    ok_result(&rpc(
        network,
        "report_services",
        json!({
            "device_id": device.id,
            "session_credential": device.credential,
            "services": [{ "name": "ssh-22", "protocol": "ssh", "port": 22 }]
        }),
    ));
}

#[test]
fn owner_and_two_devices_get_unique_virtual_ips() {
    let mut network = GateNetwork::at(T0);
    let (owner_id, phone, server) = setup(&mut network);
    assert!(owner_id.starts_with("own-"));
    assert_ne!(phone.virtual_ip, server.virtual_ip);
    assert!(phone.virtual_ip.starts_with("100."));
    assert!(server.virtual_ip.starts_with("100."));
    let status = network.network_status();
    assert_eq!(status["devices"], 2);
    assert_eq!(status["owners"], 1);
}

#[test]
fn forged_owner_id_is_rejected() {
    let mut network = GateNetwork::at(T0);
    let response = rpc(
        &mut network,
        "enroll_owner",
        json!({ "display_name": "x", "owner_id": "own-forged" }),
    );
    assert_eq!(reason(&response), Some("untrusted_owner_id"));
}

#[test]
fn enrollment_token_is_one_time_and_replay_is_rejected() {
    let mut network = GateNetwork::at(T0);
    let owner = ok_result(&rpc(
        &mut network,
        "enroll_owner",
        json!({ "display_name": "Martin" }),
    ));
    let token = owner["enrollment_token"].as_str().unwrap();
    let identity = DeviceIdentity::generate();
    ok_result(&rpc(
        &mut network,
        "register_device",
        json!({
            "enrollment_token": token,
            "public_key_b64": identity.public_key_b64(),
            "display_name": "a",
            "kind": "phone"
        }),
    ));
    let replay = rpc(
        &mut network,
        "register_device",
        json!({
            "enrollment_token": token,
            "public_key_b64": DeviceIdentity::generate().public_key_b64(),
            "display_name": "b",
            "kind": "phone"
        }),
    );
    assert_eq!(reason(&replay), Some("enrollment_replay"));
}

#[test]
fn auth_requires_valid_signature_and_rejects_replay() {
    let mut network = GateNetwork::at(T0);
    let (_, phone, _) = setup(&mut network);
    let challenge = ok_result(&rpc(
        &mut network,
        "begin_auth",
        json!({ "device_id": phone.id }),
    ));
    let nonce = challenge["nonce"].as_str().unwrap();
    let bad = rpc(
        &mut network,
        "finish_auth",
        json!({
            "device_id": phone.id,
            "signature_b64": DeviceIdentity::generate().sign_auth(&phone.id, nonce)
        }),
    );
    assert_eq!(reason(&bad), Some("auth_failed"));
    let challenge = ok_result(&rpc(
        &mut network,
        "begin_auth",
        json!({ "device_id": phone.id }),
    ));
    let nonce = challenge["nonce"].as_str().unwrap();
    let good = rpc(
        &mut network,
        "finish_auth",
        json!({
            "device_id": phone.id,
            "signature_b64": phone.identity.sign_auth(&phone.id, nonce)
        }),
    );
    ok_result(&good);
    let replay = rpc(
        &mut network,
        "finish_auth",
        json!({
            "device_id": phone.id,
            "signature_b64": phone.identity.sign_auth(&phone.id, nonce)
        }),
    );
    assert_eq!(reason(&replay), Some("challenge_replay"));
}

#[test]
fn discovery_and_route_are_default_deny_until_acl_is_set() {
    let mut network = GateNetwork::at(T0);
    let (_, phone, server) = setup(&mut network);
    report_ssh(&mut network, &server);

    let denied = rpc(
        &mut network,
        "discover",
        json!({ "device_id": phone.id, "session_credential": phone.credential }),
    );
    assert_eq!(reason(&denied), Some("discovery_denied"));
    let denied = rpc(
        &mut network,
        "resolve",
        json!({
            "device_id": phone.id,
            "session_credential": phone.credential,
            "target_device_id": server.id
        }),
    );
    assert_eq!(reason(&denied), Some("permission_denied"));

    let acl = ok_result(&rpc(
        &mut network,
        "set_acl",
        json!({
            "device_id": phone.id,
            "session_credential": phone.credential,
            "rules": [{
                "from_device_id": phone.id,
                "to_device_id": server.id,
                "service": "ssh"
            }]
        }),
    ));
    assert_eq!(acl.as_array().unwrap().len(), 1);

    let found = ok_result(&rpc(
        &mut network,
        "discover",
        json!({ "device_id": phone.id, "session_credential": phone.credential }),
    ));
    let found = found.as_array().unwrap();
    assert_eq!(found.len(), 1);
    assert_eq!(found[0]["virtual_ip"], server.virtual_ip);

    let route = ok_result(&rpc(
        &mut network,
        "resolve",
        json!({
            "device_id": phone.id,
            "session_credential": phone.credential,
            "target_device_id": server.id,
            "service": "ssh"
        }),
    ));
    assert_eq!(route["virtual_ip"], server.virtual_ip);
    assert_eq!(route["services"][0]["protocol"], "ssh");
}

#[test]
fn acl_expiry_blocks_route() {
    let mut network = GateNetwork::at(T0);
    let (_, phone, server) = setup(&mut network);
    report_ssh(&mut network, &server);
    ok_result(&rpc(
        &mut network,
        "set_acl",
        json!({
            "device_id": phone.id,
            "session_credential": phone.credential,
            "rules": [{
                "from_device_id": phone.id,
                "to_device_id": server.id,
                "service": "ssh",
                "expires_at_ms": T0 + 5_000
            }]
        }),
    ));
    network.advance_ms(6_000);
    let expired = rpc(
        &mut network,
        "resolve",
        json!({
            "device_id": phone.id,
            "session_credential": phone.credential,
            "target_device_id": server.id
        }),
    );
    assert_eq!(reason(&expired), Some("permission_denied"));
}

#[test]
fn heartbeat_expires_and_revocation_blocks_everything() {
    let mut network = GateNetwork::at(T0);
    let (_, phone, server) = setup(&mut network);
    report_ssh(&mut network, &server);
    ok_result(&rpc(
        &mut network,
        "set_acl",
        json!({
            "device_id": phone.id,
            "session_credential": phone.credential,
            "rules": [{
                "from_device_id": phone.id,
                "to_device_id": server.id,
                "service": "ssh"
            }]
        }),
    ));
    network.advance_ms(31_000);
    let stale = rpc(
        &mut network,
        "discover",
        json!({ "device_id": phone.id, "session_credential": phone.credential }),
    );
    assert_eq!(reason(&stale), Some("heartbeat_expired"));
    ok_result(&rpc(
        &mut network,
        "heartbeat",
        json!({ "device_id": phone.id, "session_credential": phone.credential }),
    ));
    ok_result(&rpc(
        &mut network,
        "revoke_device",
        json!({
            "device_id": phone.id,
            "session_credential": phone.credential,
            "target_device_id": server.id
        }),
    ));
    let revoked = rpc(
        &mut network,
        "discover",
        json!({ "device_id": phone.id, "session_credential": phone.credential }),
    );
    assert_eq!(reason(&revoked), Some("discovery_denied"));
    let server_auth = rpc(
        &mut network,
        "begin_auth",
        json!({ "device_id": server.id }),
    );
    assert_eq!(reason(&server_auth), Some("device_revoked"));
}

#[test]
fn key_rotation_requires_new_key_signature_and_invalidates_session() {
    let mut network = GateNetwork::at(T0);
    let (_, phone, _) = setup(&mut network);
    let challenge = ok_result(&rpc(
        &mut network,
        "begin_key_rotation",
        json!({ "device_id": phone.id, "session_credential": phone.credential }),
    ));
    let nonce = challenge["nonce"].as_str().unwrap();
    let new_identity = DeviceIdentity::generate();
    let new_public = new_identity.public_key_b64();
    let bad = rpc(
        &mut network,
        "finish_key_rotation",
        json!({
            "device_id": phone.id,
            "session_credential": phone.credential,
            "new_public_key_b64": new_public,
            "signature_b64": phone.identity.sign_rotation(&phone.id, nonce, &new_public)
        }),
    );
    assert_eq!(reason(&bad), Some("key_rotation_failed"));

    let challenge = ok_result(&rpc(
        &mut network,
        "begin_key_rotation",
        json!({ "device_id": phone.id, "session_credential": phone.credential }),
    ));
    let nonce = challenge["nonce"].as_str().unwrap();
    let grant = ok_result(&rpc(
        &mut network,
        "finish_key_rotation",
        json!({
            "device_id": phone.id,
            "session_credential": phone.credential,
            "new_public_key_b64": new_public,
            "signature_b64": new_identity.sign_rotation(&phone.id, nonce, &new_public)
        }),
    ));
    assert_eq!(grant["key_version"], 2);
    let old_session = rpc(
        &mut network,
        "heartbeat",
        json!({ "device_id": phone.id, "session_credential": phone.credential }),
    );
    assert_eq!(reason(&old_session), Some("permission_denied"));
    let challenge = ok_result(&rpc(
        &mut network,
        "begin_auth",
        json!({ "device_id": phone.id }),
    ));
    let nonce = challenge["nonce"].as_str().unwrap();
    ok_result(&rpc(
        &mut network,
        "finish_auth",
        json!({
            "device_id": phone.id,
            "signature_b64": new_identity.sign_auth(&phone.id, nonce)
        }),
    ));
}

#[test]
fn state_persists_across_restart_and_audit_chain_is_valid() {
    let dir = scratch("persist");
    let (owner_id, phone, server) = {
        let mut network = GateNetwork::at(T0);
        network.open_store(&dir).unwrap();
        let (owner_id, phone, server) = setup(&mut network);
        report_ssh(&mut network, &server);
        ok_result(&rpc(
            &mut network,
            "set_acl",
            json!({
                "device_id": phone.id,
                "session_credential": phone.credential,
                "rules": [{
                    "from_device_id": phone.id,
                    "to_device_id": server.id,
                    "service": "ssh"
                }]
            }),
        ));
        assert!(network.audit_chain_valid());
        (owner_id, phone, server)
    };

    let mut restarted = GateNetwork::at(T0 + 1_000);
    restarted.open_store(&dir).unwrap();
    let status = restarted.network_status();
    assert_eq!(status["devices"], 2);
    assert_eq!(status["acls"], 1);
    // Sessions are stored hashed; the same credential still works after restart.
    let route = ok_result(&rpc(
        &mut restarted,
        "resolve",
        json!({
            "device_id": phone.id,
            "session_credential": phone.credential,
            "target_device_id": server.id
        }),
    ));
    assert_eq!(route["virtual_ip"], server.virtual_ip);
    assert_eq!(restarted.network_status()["owners"], 1);
    assert!(restarted.audit_chain_valid());
    let _ = owner_id;
    let _ = fs::remove_dir_all(&dir);
}

#[test]
fn gate_closed_rejects_requests() {
    let mut network = GateNetwork::at(T0);
    let (_, phone, _) = setup(&mut network);
    ok_result(&rpc(
        &mut network,
        "set_gate_connection",
        json!({ "state": GateConnectionState::Closed }),
    ));
    let closed = rpc(
        &mut network,
        "heartbeat",
        json!({ "device_id": phone.id, "session_credential": phone.credential }),
    );
    assert_eq!(reason(&closed), Some("gate_closed"));
    assert_eq!(
        NetworkReason::GateClosed as u8,
        NetworkReason::GateClosed as u8
    );
}

#[test]
fn cross_owner_acl_is_rejected() {
    let mut network = GateNetwork::at(T0);
    let (_, phone, _) = setup(&mut network);
    let other = ok_result(&rpc(
        &mut network,
        "enroll_owner",
        json!({ "display_name": "Other" }),
    ));
    let other_device = enroll_device(
        &mut network,
        other["enrollment_token"].as_str().unwrap(),
        "other-phone",
        "phone",
    );
    let denied = rpc(
        &mut network,
        "set_acl",
        json!({
            "device_id": phone.id,
            "session_credential": phone.credential,
            "rules": [{
                "from_device_id": phone.id,
                "to_device_id": other_device.id,
                "service": "ssh"
            }]
        }),
    );
    assert_eq!(reason(&denied), Some("permission_denied"));
}

#[test]
fn cidr_is_configurable_and_persists_across_restart() {
    let dir = scratch("cidr");
    let mut network = GateNetwork::at(T0);
    network.open_store(&dir).unwrap();
    let status = ok_result(&rpc(
        &mut network,
        "configure_cidr",
        json!({ "cidr": "10.77.0.0/16", "local_addresses": [] }),
    ));
    assert_eq!(status["virtual_cidr"], "10.77.0.0/16");
    assert_eq!(status["virtual_gateway"], "10.77.0.1");

    let owner = ok_result(&rpc(
        &mut network,
        "enroll_owner",
        json!({ "display_name": "Martin" }),
    ));
    let phone = enroll_device(
        &mut network,
        owner["enrollment_token"].as_str().unwrap(),
        "phone",
        "phone",
    );
    assert_eq!(phone.virtual_ip, "10.77.0.2");

    let mut restarted = GateNetwork::at(T0 + 1_000);
    restarted.open_store(&dir).unwrap();
    let status = restarted.network_status();
    assert_eq!(status["virtual_cidr"], "10.77.0.0/16");
    assert_eq!(status["virtual_gateway"], "10.77.0.1");
    let token2 = ok_result(&rpc(
        &mut restarted,
        "issue_enrollment_token",
        json!({ "device_id": phone.id, "session_credential": phone.credential }),
    ));
    let server = enroll_device(
        &mut restarted,
        token2["enrollment_token"].as_str().unwrap(),
        "server",
        "server",
    );
    assert_eq!(server.virtual_ip, "10.77.0.3");
    let _ = fs::remove_dir_all(&dir);
}

#[test]
fn cidr_conflicting_with_tailscale_interface_is_rejected() {
    let mut network = GateNetwork::at(T0);
    // A Tailscale interface at 100.122.11.13 falls inside the default 100.64.0.0/10.
    let conflict = rpc(
        &mut network,
        "configure_cidr",
        json!({
            "cidr": "100.64.0.0/10",
            "local_addresses": [["tailscale0", "100.122.11.13"]]
        }),
    );
    assert_eq!(reason(&conflict), Some("cidr_conflict"));
    assert_eq!(network.network_status()["virtual_cidr"], "100.64.0.0/10");

    let ok = ok_result(&rpc(
        &mut network,
        "configure_cidr",
        json!({
            "cidr": "10.88.0.0/16",
            "local_addresses": [["tailscale0", "100.122.11.13"], ["eth0", "192.168.1.5"]]
        }),
    ));
    assert_eq!(ok["virtual_cidr"], "10.88.0.0/16");
}

#[test]
fn conflicting_cidr_cannot_be_enabled() {
    let mut network = GateNetwork::at(T0);
    ok_result(&rpc(
        &mut network,
        "configure_cidr",
        json!({ "cidr": "10.99.0.0/16", "local_addresses": [] }),
    ));
    let rejected = rpc(
        &mut network,
        "set_network_enabled",
        json!({
            "enabled": true,
            "local_addresses": [["tailscale0", "10.99.3.4"]]
        }),
    );
    assert_eq!(reason(&rejected), Some("cidr_conflict"));
    assert_eq!(network.network_status()["enabled"], false);
    let disabled = rpc(&mut network, "enroll_owner", json!({ "display_name": "x" }));
    assert_eq!(reason(&disabled), Some("gate_closed"));

    let enabled = ok_result(&rpc(
        &mut network,
        "set_network_enabled",
        json!({
            "enabled": true,
            "local_addresses": [["tailscale0", "100.122.11.13"]]
        }),
    ));
    assert_eq!(enabled["enabled"], true);
    ok_result(&rpc(
        &mut network,
        "enroll_owner",
        json!({ "display_name": "x" }),
    ));
}

#[test]
fn invalid_cidr_is_rejected() {
    let mut network = GateNetwork::at(T0);
    for cidr in ["not-a-cidr", "10.0.0.0/33", "10.0.0.0/31"] {
        let rejected = rpc(
            &mut network,
            "configure_cidr",
            json!({ "cidr": cidr, "local_addresses": [] }),
        );
        assert_eq!(reason(&rejected), Some("cidr_invalid"), "{cidr}");
    }
}

#[test]
fn ip_addr_output_parser_reads_interfaces() {
    let sample = "1: lo    inet 127.0.0.1/8 scope host lo\\       valid_lft forever\n4: tailscale0    inet 100.122.11.13/32 scope global tailscale0\n";
    let parsed = soundtitle_core::gate_network::parse_ip_addr_output(sample);
    assert_eq!(parsed.len(), 2);
    assert_eq!(parsed[1].0, "tailscale0");
    assert_eq!(
        parsed[1].1,
        u32::from(std::net::Ipv4Addr::new(100, 122, 11, 13))
    );
}

#[test]
fn conflicting_configure_disables_network_until_resolved() {
    let mut network = GateNetwork::at(T0);
    let conflict = rpc(
        &mut network,
        "configure_cidr",
        json!({
            "cidr": "100.64.0.0/10",
            "local_addresses": [["tailscale0", "100.122.11.13"]]
        }),
    );
    assert_eq!(reason(&conflict), Some("cidr_conflict"));
    let status = network.network_status();
    assert_eq!(status["virtual_cidr"], "100.64.0.0/10");
    assert_eq!(status["enabled"], false);
    let closed = rpc(&mut network, "enroll_owner", json!({ "display_name": "x" }));
    assert_eq!(reason(&closed), Some("gate_closed"));

    // Resolve the conflict with a non-overlapping plan.
    ok_result(&rpc(
        &mut network,
        "configure_cidr",
        json!({
            "cidr": "10.88.0.0/16",
            "local_addresses": [["tailscale0", "100.122.11.13"]]
        }),
    ));
    let status = network.network_status();
    assert_eq!(status["virtual_cidr"], "10.88.0.0/16");
    assert_eq!(status["enabled"], true);
    ok_result(&rpc(
        &mut network,
        "enroll_owner",
        json!({ "display_name": "x" }),
    ));
}
