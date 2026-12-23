use sha2::{Digest, Sha256};
use soundtitle_core::audit::{AuditChain, AuditEvent, InMemoryAuditChain, SqliteAuditChain};
use soundtitle_core::error::{SoundTitleError, SoundTitleErrorCode};
use std::collections::HashSet;

fn test_failure() -> SoundTitleError {
    SoundTitleError {
        code: SoundTitleErrorCode::Internal,
        message: "test assertion failed".to_owned(),
        retryable: false,
    }
}

fn hex_encode(bytes: &[u8]) -> String {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let mut output = String::new();
    for &byte in bytes {
        output.push(HEX[(byte >> 4) as usize] as char);
        output.push(HEX[(byte & 0x0f) as usize] as char);
    }
    output
}

fn sha256_hex(data: &[u8]) -> String {
    let digest = Sha256::digest(data);
    hex_encode(digest.as_slice())
}

fn three_event_chain() -> Result<InMemoryAuditChain, SoundTitleError> {
    let mut chain = InMemoryAuditChain::new();
    chain.append(
        "gate.verify",
        "agent-alpha",
        "allowed",
        b"first confidential payload",
    )?;
    chain.append(
        "gate.verify",
        "agent-beta",
        "rejected",
        b"second confidential payload",
    )?;
    chain.append(
        "enrollment.complete",
        "device-1",
        "success",
        b"third confidential payload",
    )?;
    Ok(chain)
}

fn assert_tampered(events: Vec<AuditEvent>) -> Result<(), SoundTitleError> {
    let chain = InMemoryAuditChain::from_events(events.clone());
    assert!(!chain.verify()?);
    let restored = InMemoryAuditChain::restore(events);
    match restored {
        Err(error) if error.code == SoundTitleErrorCode::AuditChainInvalid => Ok(()),
        Err(_) => Err(test_failure()),
        Ok(_) => Err(test_failure()),
    }
}

fn flip_hex_digest(value: &str) -> String {
    let mut chars: Vec<char> = value.chars().collect();
    if let Some(first) = chars.first_mut() {
        *first = if *first == '0' { '1' } else { '0' };
    }
    chars.into_iter().collect()
}

fn assert_no_sensitive_leak(error: &SoundTitleError, values: &[&str]) {
    let rendered = format!("{:?}", error);
    for value in values {
        assert!(!error.message.contains(value));
        assert!(!rendered.contains(value));
    }
}

#[test]
fn empty_chain_verifies_and_exports_empty_jsonl() -> Result<(), SoundTitleError> {
    let chain = InMemoryAuditChain::new();

    assert!(chain.verify()?);
    assert!(chain.events().is_empty());
    assert!(chain.export_jsonl()?.is_empty());

    Ok(())
}

#[test]
fn single_event_verifies_and_uses_genesis_previous_hash() -> Result<(), SoundTitleError> {
    let mut chain = InMemoryAuditChain::new();
    let event = chain.append("gate.verify", "agent-1", "allowed", b"single-event-payload")?;

    assert!(chain.verify()?);
    assert_eq!(event.previous_hash, "0".repeat(64));
    assert_eq!(event.event_id.len(), 36);
    assert_eq!(event.event_hash.len(), 64);
    assert_eq!(event.payload_sha256.len(), 64);
    assert!(event
        .event_hash
        .bytes()
        .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte)));
    assert_eq!(chain.events().len(), 1);
    if let Some(stored) = chain.events().first() {
        assert_eq!(stored.event_id, event.event_id);
        assert_eq!(stored.event_hash, event.event_hash);
    } else {
        return Err(test_failure());
    }

    Ok(())
}

#[test]
fn multiple_events_verify_with_consecutive_hashes() -> Result<(), SoundTitleError> {
    let mut chain = InMemoryAuditChain::new();
    let first = chain.append("event-1", "actor-1", "ok", b"payload-1")?;
    let second = chain.append("event-2", "actor-2", "ok", b"payload-2")?;
    let third = chain.append("event-3", "actor-3", "ok", b"payload-3")?;

    assert!(chain.verify()?);
    assert_eq!(second.previous_hash, first.event_hash);
    assert_eq!(third.previous_hash, second.event_hash);

    let ids: HashSet<&str> = chain
        .events()
        .iter()
        .map(|event| event.event_id.as_str())
        .collect();
    assert_eq!(ids.len(), 3);

    Ok(())
}

#[test]
fn payload_hash_is_sha256_of_exact_payload() -> Result<(), SoundTitleError> {
    let mut chain = InMemoryAuditChain::new();
    let payload = b"voiceprint-payload-raw-bytes";
    let first = chain.append("event-a", "actor", "ok", payload)?;
    let second = chain.append("event-b", "actor", "ok", payload)?;
    let other = chain.append("event-c", "actor", "ok", b"voiceprint-payload-raw-bytez")?;

    assert_eq!(first.payload_sha256, sha256_hex(payload));
    assert_eq!(first.payload_sha256, second.payload_sha256);
    assert_ne!(first.payload_sha256, other.payload_sha256);
    assert!(chain.verify()?);

    Ok(())
}

#[test]
fn detects_payload_and_event_field_tampering() -> Result<(), SoundTitleError> {
    let chain = three_event_chain()?;
    assert!(chain.verify()?);
    let baseline = chain.events().to_vec();
    assert_eq!(baseline.len(), 3);

    let mut tampered = baseline.clone();
    tampered[1].payload_sha256 = "a".repeat(64);
    assert_tampered(tampered)?;

    let mut tampered = baseline.clone();
    tampered[1].payload_sha256 = "not-a-sha256-digest".to_owned();
    assert_tampered(tampered)?;

    let mut tampered = baseline.clone();
    tampered[0].event_id = format!("{}x", tampered[0].event_id);
    assert_tampered(tampered)?;

    let mut tampered = baseline.clone();
    tampered[1].event_type = "gate.bypass".to_owned();
    assert_tampered(tampered)?;

    let mut tampered = baseline.clone();
    tampered[1].actor = "actor-tampered".to_owned();
    assert_tampered(tampered)?;

    let mut tampered = baseline.clone();
    tampered[2].outcome = "failure".to_owned();
    assert_tampered(tampered)?;

    let mut tampered = baseline.clone();
    tampered[1].timestamp_ms += 1;
    assert_tampered(tampered)?;

    Ok(())
}

#[test]
fn detects_previous_hash_tampering() -> Result<(), SoundTitleError> {
    let chain = three_event_chain()?;
    let mut events = chain.events().to_vec();
    events[1].previous_hash = flip_hex_digest(&events[1].previous_hash);
    assert_tampered(events)?;

    let mut events = chain.events().to_vec();
    events[0].previous_hash = "0".repeat(63);
    assert_tampered(events)?;

    Ok(())
}

#[test]
fn detects_event_hash_tampering() -> Result<(), SoundTitleError> {
    let chain = three_event_chain()?;
    let mut events = chain.events().to_vec();
    events[0].event_hash = flip_hex_digest(&events[0].event_hash);
    assert_tampered(events)?;

    let mut events = chain.events().to_vec();
    events[2].event_hash = "not-a-digest".to_owned();
    assert_tampered(events)?;

    Ok(())
}

#[test]
fn detects_event_deletion() -> Result<(), SoundTitleError> {
    let chain = three_event_chain()?;

    let mut events = chain.events().to_vec();
    let _ = events.remove(1);
    assert_tampered(events)?;

    let mut events = chain.events().to_vec();
    let _ = events.remove(0);
    assert_tampered(events)?;

    Ok(())
}

#[test]
fn detects_event_insertion() -> Result<(), SoundTitleError> {
    let chain = three_event_chain()?;

    let mut events = chain.events().to_vec();
    let duplicate = events[1].clone();
    events.insert(2, duplicate);
    assert_tampered(events)?;

    let mut events = chain.events().to_vec();
    let last = events[2].clone();
    events.push(last);
    assert_tampered(events)?;

    Ok(())
}

#[test]
fn detects_event_reordering() -> Result<(), SoundTitleError> {
    let chain = three_event_chain()?;

    let mut events = chain.events().to_vec();
    events.swap(0, 1);
    assert_tampered(events)?;

    let mut events = chain.events().to_vec();
    events.swap(1, 2);
    assert_tampered(events)?;

    Ok(())
}

#[test]
fn export_jsonl_has_one_line_per_event_without_raw_payload() -> Result<(), SoundTitleError> {
    let mut chain = InMemoryAuditChain::new();
    let first = chain.append("event-1", "actor-1", "ok", b"RAW-PAYLOAD-MARKER-ONE")?;
    let second = chain.append("event-2", "actor-2", "ok", b"RAW-PAYLOAD-MARKER-TWO")?;
    let third = chain.append("event-3", "actor-3", "ok", b"RAW-PAYLOAD-MARKER-THREE")?;
    let expected = [&first, &second, &third];

    let jsonl = chain.export_jsonl()?;
    let lines: Vec<&str> = jsonl.lines().collect();
    assert_eq!(lines.len(), 3);
    assert!(jsonl.ends_with('\n'));
    assert!(!jsonl.contains("RAW-PAYLOAD-MARKER"));

    for (line, event) in lines.iter().zip(expected.iter()) {
        let value = serde_json::from_str::<serde_json::Value>(line).map_err(|_| test_failure())?;
        assert_eq!(
            value.get("event_id").and_then(|item| item.as_str()),
            Some(event.event_id.as_str())
        );
        assert_eq!(
            value.get("payload_sha256").and_then(|item| item.as_str()),
            Some(event.payload_sha256.as_str())
        );
        assert_eq!(
            value.get("previous_hash").and_then(|item| item.as_str()),
            Some(event.previous_hash.as_str())
        );
        assert_eq!(
            value.get("event_hash").and_then(|item| item.as_str()),
            Some(event.event_hash.as_str())
        );
        assert!(value.get("payload").is_none());
    }

    Ok(())
}

#[test]
fn errors_do_not_leak_sensitive_values() -> Result<(), SoundTitleError> {
    let mut chain = InMemoryAuditChain::new();
    let sensitive_event_type = "sensitive-event-type-7319";
    let sensitive_actor = "sensitive-actor-8426";
    let sensitive_outcome = "sensitive-outcome-9537";
    let sensitive_payload = "sensitive-payload-password-voiceprint-secret-token-1648";

    let invalid_error = match chain.append(
        "",
        sensitive_actor,
        sensitive_outcome,
        sensitive_payload.as_bytes(),
    ) {
        Ok(_) => return Err(test_failure()),
        Err(error) => error,
    };
    assert_eq!(invalid_error.code, SoundTitleErrorCode::InvalidInput);
    assert_no_sensitive_leak(
        &invalid_error,
        &[
            sensitive_event_type,
            sensitive_actor,
            sensitive_outcome,
            sensitive_payload,
            "password",
            "voiceprint",
            "secret",
            "token",
        ],
    );

    let mut populated = InMemoryAuditChain::new();
    populated.append(
        sensitive_event_type,
        sensitive_actor,
        sensitive_outcome,
        sensitive_payload.as_bytes(),
    )?;
    let mut tampered = populated.events().to_vec();
    tampered[0].payload_sha256 = "b".repeat(64);
    let restore_error = match InMemoryAuditChain::restore(tampered) {
        Ok(_) => return Err(test_failure()),
        Err(error) => error,
    };
    assert_eq!(restore_error.code, SoundTitleErrorCode::AuditChainInvalid);
    assert_no_sensitive_leak(
        &restore_error,
        &[
            sensitive_event_type,
            sensitive_actor,
            sensitive_outcome,
            sensitive_payload,
        ],
    );

    Ok(())
}
use std::fs;

fn root() -> std::path::PathBuf {
    let id = format!(
        "st-audit-{}-{}",
        std::process::id(),
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|x| x.as_nanos())
            .unwrap_or(0)
    );
    std::env::temp_dir().join(id)
}

#[test]
fn sqlite_chain_persists_and_verifies_across_reopen() -> Result<(), SoundTitleError> {
    let root = root();
    let mut first = SqliteAuditChain::open(&root)?;
    let one = first.append("gate.challenge", "agent", "issued", b"private-payload")?;
    let two = first.append("gate.verify", "agent", "denied", b"voice-rejected")?;
    assert_eq!(one.previous_hash, "0".repeat(64));
    assert_eq!(two.previous_hash, one.event_hash);
    assert!(first.verify()?);
    drop(first);
    let reopened = SqliteAuditChain::open(&root)?;
    assert!(reopened.verify()?);
    let events = reopened.events()?;
    assert_eq!(events.len(), 2);
    assert_eq!(events[0].event_hash, one.event_hash);
    let exported = reopened.export_jsonl()?;
    assert_eq!(exported.lines().count(), 2);
    assert!(!exported.contains("private-payload"));
    let mode = std::os::unix::fs::PermissionsExt::mode(
        &fs::metadata(root.join("soundtitle_audit.sqlite3"))
            .map_err(|_| SoundTitleError {
                code: SoundTitleErrorCode::StorageFailure,
                message: "test metadata failed".to_owned(),
                retryable: false,
            })?
            .permissions(),
    ) & 0o777;
    assert_eq!(mode, 0o600);
    let _ = fs::remove_dir_all(root);
    Ok(())
}

#[test]
fn sqlite_chain_rejects_tampering_and_non_private_paths() -> Result<(), SoundTitleError> {
    let root = root();
    let mut chain = SqliteAuditChain::open(&root)?;
    let event = chain.append("gate.test", "actor", "accepted", b"payload")?;
    drop(chain);
    let path = root.join("soundtitle_audit.sqlite3");
    let db = rusqlite::Connection::open(&path).map_err(|_| SoundTitleError {
        code: SoundTitleErrorCode::StorageFailure,
        message: "test database open failed".to_owned(),
        retryable: false,
    })?;
    db.execute(
        "UPDATE audit_events SET event_json=?1 WHERE event_id=?2",
        rusqlite::params!["{}", event.event_id],
    )
    .map_err(|_| SoundTitleError {
        code: SoundTitleErrorCode::StorageFailure,
        message: "test mutation failed".to_owned(),
        retryable: false,
    })?;
    drop(db);
    match SqliteAuditChain::open(&root) {
        Err(error) => assert_eq!(error.code, SoundTitleErrorCode::AuditChainInvalid),
        Ok(_) => {
            return Err(SoundTitleError {
                code: SoundTitleErrorCode::Internal,
                message: "tampered audit chain accepted".to_owned(),
                retryable: false,
            })
        }
    }
    let relative = SqliteAuditChain::open("relative-soundtitle-audit-path");
    assert!(relative.is_err());
    let _ = fs::remove_dir_all(root);
    Ok(())
}

fn sqlite_tail_root() -> std::path::PathBuf {
    let nanos = match std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH) {
        Ok(duration) => duration.as_nanos(),
        Err(_) => 0,
    };
    std::env::temp_dir().join(format!("st-audit-tail-{}-{}", std::process::id(), nanos))
}

#[test]
fn sqlite_audit_tail_pages_backwards_in_chronological_order() -> Result<(), SoundTitleError> {
    let root = sqlite_tail_root();
    let mut chain = SqliteAuditChain::open(&root)?;
    let mut appended = Vec::new();
    for index in 0..5 {
        appended.push(chain.append(
            "tail.test",
            "actor",
            "ok",
            format!("payload-{index}").as_bytes(),
        )?);
    }

    let page1 = chain.tail(2, None)?;
    assert_eq!(page1.len(), 2);
    assert_eq!(page1[0].event_id, appended[3].event_id);
    assert_eq!(page1[1].event_id, appended[4].event_id);

    let page2 = chain.tail(2, Some(&page1[0].event_id))?;
    assert_eq!(page2.len(), 2);
    assert_eq!(page2[0].event_id, appended[1].event_id);
    assert_eq!(page2[1].event_id, appended[2].event_id);

    let page3 = chain.tail(2, Some(&page2[0].event_id))?;
    assert_eq!(page3.len(), 1);
    assert_eq!(page3[0].event_id, appended[0].event_id);

    let page4 = chain.tail(2, Some(&page3[0].event_id))?;
    assert!(page4.is_empty());

    assert_eq!(chain.events()?.len(), 5);
    assert!(chain.verify()?);
    let _ = std::fs::remove_dir_all(root);
    Ok(())
}

#[test]
fn sqlite_audit_tail_rejects_invalid_limit_cursor_and_tampered_chain() -> Result<(), SoundTitleError>
{
    let root = sqlite_tail_root();
    let mut chain = SqliteAuditChain::open(&root)?;
    let event = chain.append("tail.test", "actor", "ok", b"payload")?;

    for limit in [0usize, 257usize] {
        match chain.tail(limit, None) {
            Err(error) => assert_eq!(error.code, SoundTitleErrorCode::InvalidInput),
            Ok(_) => return Err(test_failure()),
        }
    }
    for cursor in [
        "",
        "not-an-event",
        "evt_zzzz",
        "evt_00000000000000000000000000000000",
    ] {
        match chain.tail(2, Some(cursor)) {
            Err(error) => assert_eq!(error.code, SoundTitleErrorCode::InvalidInput),
            Ok(_) => return Err(test_failure()),
        }
    }
    let page = chain.tail(2, None)?;
    assert_eq!(page.len(), 1);
    assert_eq!(page[0].event_id, event.event_id);

    let db = rusqlite::Connection::open(chain.database_path()).map_err(|_| test_failure())?;
    db.execute(
        "UPDATE audit_events SET event_json=?1 WHERE event_id=?2",
        rusqlite::params!["{}", event.event_id],
    )
    .map_err(|_| test_failure())?;
    drop(db);

    match chain.tail(2, None) {
        Err(error) => assert_eq!(error.code, SoundTitleErrorCode::AuditChainInvalid),
        Ok(_) => return Err(test_failure()),
    }
    let db = rusqlite::Connection::open(chain.database_path()).map_err(|_| test_failure())?;
    let count: i64 = db
        .query_row("SELECT COUNT(*) FROM audit_events", [], |row| row.get(0))
        .map_err(|_| test_failure())?;
    assert_eq!(count, 1);
    drop(db);
    let _ = std::fs::remove_dir_all(root);
    Ok(())
}
