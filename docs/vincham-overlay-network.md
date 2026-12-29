# Vincham Overlay Network — Phase 1 (control plane)

Baseline: `xuliangwang1993-ops/Vincham` `feat/windows-desktop` @ `5361f12` (PR #5 merge).
Work branch: `feat/vincham-overlay-network` in `vincham-overlay/upstream`.
The older working copy `vincham/` (gate_relay work, uncommitted) is left untouched;
it is based on `feat/vincham-live-status-login` (`1a4fea0`) and has no `gate_network`.

## What Phase 1 delivers

Control plane only — no packets are carried yet (WireGuard is Phase 2).

| Area | Implementation |
|---|---|
| Device registration | `register_device` with one-time enrollment token (SHA-256 stored) |
| Public-key auth | Ed25519 challenge/response (`begin_auth` / `finish_auth`), session credential stored as SHA-256 |
| Owner binding | `enroll_owner` assigns `owner_id`; a client-supplied `owner_id` is rejected (`untrusted_owner_id`) |
| Virtual IP | `100.64.0.0/10` pool, first host `100.64.0.2`, unique per device, persisted |
| Service reporting | `report_services` (ssh / http / mcp, port 1-65535) |
| Heartbeat | 30 s TTL; stale device is `heartbeat_expired` |
| Revocation | `revoke_device` (same owner), clears session; revoked device cannot auth/heartbeat/resolve |
| Route query | `resolve` returns virtual IP + allowed services + ACL ids |
| ACL | Default deny; `set_acl` / `revoke_acl` / `list_acls`; optional `expires_at_ms`; same-owner only |
| Key rotation | `begin_key_rotation` / `finish_key_rotation`; new key must sign the nonce; old session invalidated |
| Persistence | `gate-network.sqlite3` in the backend storage dir, mode 0600, snapshot JSON, no plaintext secrets |
| Audit | In-memory hash chain persisted in the snapshot, `audit_tail` returns event types + chain validity |
| Gate connection | `set_gate_connection` open/closed, persisted |

## Files

- `core/soundtitle-core/src/gate_network.rs` — protocol, state, ACL, persistence
- `core/soundtitle-core/src/bin/vincham_agent.rs` — Linux/server agent CLI
- `core/soundtitle-core/tests/gate_network_tests.rs` — 11 control-plane tests
- `core/soundtitle-web-backend/src/main.rs` — `op=gate_network` and `op=gate_network_status`
- `core/soundtitle-core/Cargo.toml`, `Cargo.lock` — `ed25519-dalek`, `vincham-agent` bin

## How to run

```sh
cargo build --offline -p soundtitle-core --bin vincham-agent
cargo build --offline -p soundtitle-web-backend

VINCHAM_BACKEND_BIND=127.0.0.1:18766 \
VINCHAM_BACKEND_STORAGE=/tmp/vn-p1/data \
./target/debug/soundtitle-web-backend

./target/debug/vincham-agent enroll --gate http://127.0.0.1:18766 \
  --token <enrollment_token> --name phone --kind phone --state-dir /tmp/vn-p1/phone
./target/debug/vincham-agent auth --state-dir /tmp/vn-p1/phone
./target/debug/vincham-agent heartbeat --state-dir /tmp/vn-p1/phone
./target/debug/vincham-agent report-services --state-dir /tmp/vn-p1/server \
  --services ssh:22,http:8080,mcp:9000
./target/debug/vincham-agent discover --state-dir /tmp/vn-p1/phone
./target/debug/vincham-agent resolve --state-dir /tmp/vn-p1/phone --target <device_id> --service ssh
./target/debug/vincham-agent rotate-key --state-dir /tmp/vn-p1/phone
./target/debug/vincham-agent run --state-dir /tmp/vn-p1/phone --interval-ms 10000
```

## Tests

```sh
cargo fmt --all -- --check
cargo clippy --offline --workspace --all-targets --all-features -- -D warnings
cargo test --offline --workspace --all-features
```

## Verified in this phase

- 11/11 `gate_network_tests` pass; full workspace 141 passed (27 suites)
- Real HTTP run against `soundtitle-web-backend` on 127.0.0.1: two devices got
  `100.64.0.2` / `100.64.0.3`; discovery denied before ACL; allowed after ACL;
  restart kept devices, ACL and session; key rotation bumped `key_version` to 2;
  revoked server heartbeat rejected.

## Limits (Phase 1)

- No WireGuard tunnel, no data plane, no SSH/HTTP/MCP traffic yet.
- Phone side is represented by the same CLI in tests; iOS Network Extension is Phase 3.
- Gate is HTTP on loopback; no TLS terminator in this phase.
- Audit chain has no external anchor.
- No NAT traversal / relay data path.
