#!/usr/bin/env python3
"""Vincham Port security primitives:
- Hash-chained audit trail aligned with soundtitle-core (soundtitle.audit.event.v1)
- Audio speech rhythm extraction from PCM16 WAV
- Per-user behavioural baseline, drift scoring, and step-up challenges
- Voiceprint auto-enrolment gating with sample cap and rotation
"""

import hashlib
import hmac
import io
import json
import math
import os
import secrets
import struct
import time
import wave

GENESIS_HASH = "0" * 64
HASH_DOMAIN = "soundtitle.audit.event.v1"

DEFAULT_USER_ID = os.environ.get(
    "VOICEPRINT_USER_ID",
    "google-oauth2|user_01KYPDJ00M29WKVTZJX0EJTJDD",
).strip()

REENROLL_MARGIN = float(os.environ.get("VOICEPRINT_REENROLL_MARGIN", "5.0"))
MAX_VOICEPRINT_SAMPLES = int(os.environ.get("VOICEPRINT_MAX_SAMPLES", "12"))

DRIFT_CONFIG = {
    "stepup_threshold": float(os.environ.get("DRIFT_STEPUP_THRESHOLD", "50.0")),
    "new_device_weight": float(os.environ.get("DRIFT_NEW_DEVICE_WEIGHT", "45.0")),
    "location_jump_weight": float(os.environ.get("DRIFT_LOCATION_JUMP_WEIGHT", "35.0")),
    "time_weight": float(os.environ.get("DRIFT_TIME_WEIGHT", "15.0")),
    "rhythm_weight": float(os.environ.get("DRIFT_RHYTHM_WEIGHT", "30.0")),
    "stepup_ttl": int(os.environ.get("STEPUP_CHALLENGE_TTL", "120")),
}


def init_security_tables(conn):
    conn.executescript(
        """
        CREATE TABLE IF NOT EXISTS audit_chain (
            seq INTEGER PRIMARY KEY AUTOINCREMENT,
            event_id TEXT NOT NULL UNIQUE,
            event_type TEXT NOT NULL,
            actor TEXT NOT NULL,
            outcome TEXT NOT NULL,
            timestamp_ms INTEGER NOT NULL,
            prev_hash TEXT NOT NULL,
            payload_json TEXT NOT NULL,
            payload_sha256 TEXT NOT NULL,
            record_hash TEXT NOT NULL,
            record_hmac TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS voiceprint_samples (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            subject_id TEXT NOT NULL,
            credential_id TEXT NOT NULL DEFAULT '',
            audio_sha256 TEXT NOT NULL,
            score REAL,
            duration REAL,
            source TEXT NOT NULL DEFAULT 'auto_verify',
            created_at INTEGER NOT NULL,
            rotated_out INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE IF NOT EXISTS behavioural_baselines (
            user_id TEXT PRIMARY KEY,
            device_ids_json TEXT NOT NULL DEFAULT '[]',
            locations_json TEXT NOT NULL DEFAULT '[]',
            last_location TEXT NOT NULL DEFAULT '',
            hours_json TEXT NOT NULL DEFAULT '[]',
            reading_rate_mean REAL NOT NULL DEFAULT 0.0,
            reading_rate_m2 REAL NOT NULL DEFAULT 0.0,
            start_ms_mean REAL NOT NULL DEFAULT 0.0,
            start_ms_m2 REAL NOT NULL DEFAULT 0.0,
            pause_count_mean REAL NOT NULL DEFAULT 0.0,
            pause_count_m2 REAL NOT NULL DEFAULT 0.0,
            sample_count INTEGER NOT NULL DEFAULT 0,
            updated_at INTEGER NOT NULL
        );
        CREATE TABLE IF NOT EXISTS stepup_challenges (
            id TEXT PRIMARY KEY,
            user_id TEXT NOT NULL,
            entry_id TEXT NOT NULL DEFAULT '',
            source TEXT NOT NULL DEFAULT '',
            expected_original_code TEXT NOT NULL DEFAULT '',
            challenge_code TEXT NOT NULL,
            drift_score REAL NOT NULL DEFAULT 0.0,
            drift_reasons_json TEXT NOT NULL DEFAULT '[]',
            expires_at INTEGER NOT NULL,
            used INTEGER NOT NULL DEFAULT 0,
            created_at INTEGER NOT NULL
        );
        """
    )
    conn.commit()
    init_green_key_tables(conn)


def canonical_json(obj) -> str:
    return json.dumps(obj, sort_keys=True, separators=(",", ":"), ensure_ascii=False)


def sha256_hex(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def compute_record_hash(
    event_id: str,
    event_type: str,
    actor: str,
    outcome: str,
    timestamp_ms: int,
    prev_hash: str,
    payload_sha256: str,
) -> str:
    envelope = {
        "domain": HASH_DOMAIN,
        "event_id": event_id,
        "event_type": event_type,
        "actor": actor,
        "outcome": outcome,
        "timestamp_ms": timestamp_ms,
        "prev_hash": prev_hash,
        "payload_sha256": payload_sha256,
    }
    return sha256_hex(canonical_json(envelope).encode("utf-8"))


def compute_record_hmac(hmac_secret: str, record_hash: str) -> str:
    if not hmac_secret:
        return ""
    return hmac.new(
        hmac_secret.encode("utf-8"),
        record_hash.encode("ascii"),
        hashlib.sha256,
    ).hexdigest()


def append_audit_chain(
    conn,
    hmac_secret: str,
    *,
    event_type: str,
    actor: str,
    outcome: str,
    payload: dict,
) -> dict:
    row = conn.execute(
        "SELECT record_hash FROM audit_chain ORDER BY seq DESC LIMIT 1"
    ).fetchone()
    prev_hash = row["record_hash"] if row else GENESIS_HASH
    timestamp_ms = int(time.time() * 1000)
    event_id = "evt_" + secrets.token_hex(12)

    enriched = dict(payload)
    enriched["prev_hash"] = prev_hash
    enriched["timestamp_ms"] = timestamp_ms
    payload_json = canonical_json(enriched)
    payload_sha256 = sha256_hex(payload_json.encode("utf-8"))
    record_hash = compute_record_hash(
        event_id=event_id,
        event_type=event_type,
        actor=actor,
        outcome=outcome,
        timestamp_ms=timestamp_ms,
        prev_hash=prev_hash,
        payload_sha256=payload_sha256,
    )
    record_hmac = compute_record_hmac(hmac_secret, record_hash)
    cur = conn.execute(
        """
        INSERT INTO audit_chain (
            event_id, event_type, actor, outcome, timestamp_ms,
            prev_hash, payload_json, payload_sha256, record_hash, record_hmac
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """,
        (
            event_id,
            event_type,
            actor,
            outcome,
            timestamp_ms,
            prev_hash,
            payload_json,
            payload_sha256,
            record_hash,
            record_hmac,
        ),
    )
    conn.commit()
    return {
        "seq": cur.lastrowid,
        "event_id": event_id,
        "event_type": event_type,
        "actor": actor,
        "outcome": outcome,
        "timestamp_ms": timestamp_ms,
        "prev_hash": prev_hash,
        "payload": enriched,
        "payload_sha256": payload_sha256,
        "record_hash": record_hash,
        "record_hmac": record_hmac,
    }


def verify_audit_chain(conn, hmac_secret: str) -> dict:
    rows = conn.execute(
        "SELECT * FROM audit_chain ORDER BY seq ASC"
    ).fetchall()
    expected_prev = GENESIS_HASH
    head_hash = GENESIS_HASH
    for r in rows:
        seq = r["seq"]
        if r["prev_hash"] != expected_prev:
            return {
                "valid": False,
                "total_records": len(rows),
                "head_hash": head_hash,
                "first_broken_seq": seq,
                "first_broken_event_id": r["event_id"],
                "reason": f"prev_hash mismatch at seq {seq}",
            }
        calc_payload_sha = sha256_hex(r["payload_json"].encode("utf-8"))
        if calc_payload_sha != r["payload_sha256"]:
            return {
                "valid": False,
                "total_records": len(rows),
                "head_hash": head_hash,
                "first_broken_seq": seq,
                "first_broken_event_id": r["event_id"],
                "reason": f"payload_sha256 mismatch at seq {seq} (payload tampered)",
            }
        calc_hash = compute_record_hash(
            event_id=r["event_id"],
            event_type=r["event_type"],
            actor=r["actor"],
            outcome=r["outcome"],
            timestamp_ms=r["timestamp_ms"],
            prev_hash=r["prev_hash"],
            payload_sha256=r["payload_sha256"],
        )
        if calc_hash != r["record_hash"]:
            return {
                "valid": False,
                "total_records": len(rows),
                "head_hash": head_hash,
                "first_broken_seq": seq,
                "first_broken_event_id": r["event_id"],
                "reason": f"record_hash mismatch at seq {seq} (envelope tampered)",
            }
        if hmac_secret:
            calc_hmac = compute_record_hmac(hmac_secret, r["record_hash"])
            if not hmac.compare_digest(calc_hmac, r["record_hmac"] or ""):
                return {
                    "valid": False,
                    "total_records": len(rows),
                    "head_hash": head_hash,
                    "first_broken_seq": seq,
                    "first_broken_event_id": r["event_id"],
                    "reason": f"record_hmac mismatch at seq {seq} (signature invalid)",
                }
        expected_prev = r["record_hash"]
        head_hash = r["record_hash"]
    return {
        "valid": True,
        "total_records": len(rows),
        "head_hash": head_hash,
        "first_broken_seq": None,
        "first_broken_event_id": None,
        "reason": "ok",
    }


def extract_rhythm_features(wav_bytes: bytes, digits_count: int = 6) -> dict:
    """Extract speech rhythm features (reading speed, pause pattern, time-to-start) from PCM16 WAV."""
    default_res = {
        "total_ms": 0,
        "leading_silence_ms": 0,
        "active_speech_ms": 0,
        "pause_count": 0,
        "mean_pause_ms": 0.0,
        "voiced_ratio": 0.0,
        "reading_rate_dps": 0.0,
    }
    try:
        with wave.open(io.BytesIO(wav_bytes), "rb") as w:
            sr = w.getframerate() or 16000
            nch = w.getnchannels() or 1
            sw = w.getsampwidth() or 2
            nframes = w.getnframes()
            raw = w.readframes(nframes)
        if sw != 2 or not raw:
            return default_res
        total_samples = len(raw) // 2
        samples = struct.unpack(f"<{total_samples}h", raw)
        if nch > 1:
            samples = samples[::nch]
        frame_ms = 20
        frame_len = max(1, int(sr * frame_ms / 1000))
        energies = []
        for i in range(0, len(samples), frame_len):
            chunk = samples[i : i + frame_len]
            if not chunk:
                continue
            rms = math.sqrt(sum(s * s for s in chunk) / len(chunk))
            energies.append(rms)
        if not energies:
            return default_res
        sorted_e = sorted(energies)
        noise_floor = sorted_e[max(0, int(len(sorted_e) * 0.2))]
        peak = sorted_e[-1]
        thresh = max(250.0, noise_floor * 2.5, peak * 0.12)
        voiced = [e >= thresh for e in energies]

        total_ms = len(energies) * frame_ms
        first_voiced = next((idx for idx, v in enumerate(voiced) if v), None)
        last_voiced = next((len(voiced) - 1 - idx for idx, v in enumerate(reversed(voiced)) if v), None)
        if first_voiced is None or last_voiced is None:
            return {**default_res, "total_ms": total_ms, "leading_silence_ms": total_ms}

        leading_silence_ms = first_voiced * frame_ms
        active_speech_ms = sum(1 for v in voiced if v) * frame_ms

        pauses = []
        cur_gap = 0
        for v in voiced[first_voiced : last_voiced + 1]:
            if not v:
                cur_gap += frame_ms
            else:
                if cur_gap >= 180:
                    pauses.append(cur_gap)
                cur_gap = 0
        pause_count = len(pauses)
        mean_pause_ms = round(sum(pauses) / pause_count, 1) if pause_count else 0.0
        voiced_ratio = round(active_speech_ms / max(1, total_ms), 3)
        reading_rate_dps = round(
            max(1, digits_count) / max(0.25, active_speech_ms / 1000.0), 2
        )
        return {
            "total_ms": total_ms,
            "leading_silence_ms": leading_silence_ms,
            "active_speech_ms": active_speech_ms,
            "pause_count": pause_count,
            "mean_pause_ms": mean_pause_ms,
            "voiced_ratio": voiced_ratio,
            "reading_rate_dps": reading_rate_dps,
        }
    except Exception:
        return default_res


def _sanitize_coarse_location(loc: str) -> str:
    """Keep only coarse city/region or geohash (max 5 chars if geohash), never raw GPS coords."""
    s = (loc or "").strip()[:64]
    if not s:
        return ""
    # Reject raw lat,lon coordinates like "-33.8688, 151.2093"
    if "," in s:
        parts = [p.strip() for p in s.split(",")]
        if len(parts) == 2:
            try:
                float(parts[0])
                float(parts[1])
                return ""
            except ValueError:
                pass
    return s


def evaluate_behavioural_drift(conn, user_id: str, signals: dict, config: dict = None) -> dict:
    cfg = config or DRIFT_CONFIG
    row = conn.execute(
        "SELECT * FROM behavioural_baselines WHERE user_id = ?", (user_id,)
    ).fetchone()

    device_id = str(signals.get("device_id") or "").strip()[:80]
    coarse_loc = _sanitize_coarse_location(str(signals.get("coarse_location") or ""))
    local_hour = signals.get("local_hour")
    if local_hour is not None:
        try:
            local_hour = int(local_hour) % 24
        except Exception:
            local_hour = None
    rhythm = signals.get("rhythm") or {}
    rate = float(rhythm.get("reading_rate_dps") or 0.0)
    start_ms = float(signals.get("time_to_start_ms") or rhythm.get("leading_silence_ms") or 0.0)
    pauses = float(rhythm.get("pause_count") or 0.0)

    if not row or row["sample_count"] == 0:
        return {
            "drift_score": 0.0,
            "threshold": cfg["stepup_threshold"],
            "stepup_required": False,
            "reasons": ["baseline_bootstrap"],
            "baseline_samples": 0,
        }

    score = 0.0
    reasons = []
    known_devices = json.loads(row["device_ids_json"] or "[]")
    known_locs = json.loads(row["locations_json"] or "[]")
    known_hours = json.loads(row["hours_json"] or "[]")

    if device_id and known_devices and device_id not in known_devices:
        score += cfg["new_device_weight"]
        reasons.append("new_device")

    if coarse_loc and known_locs and coarse_loc not in known_locs:
        score += cfg["location_jump_weight"]
        reasons.append("location_jump")

    if local_hour is not None and len(known_hours) >= 3:
        min_dist = min(min(abs(local_hour - h), 24 - abs(local_hour - h)) for h in known_hours)
        if min_dist >= 5:
            score += cfg["time_weight"]
            reasons.append("unusual_hour")

    # Rhythm z-score check when we have >= 3 baseline samples
    n = row["sample_count"]
    if n >= 3 and rate > 0:
        rhythm_flags = 0
        rate_std = max(0.8, math.sqrt(row["reading_rate_m2"] / max(1, n - 1)))
        if abs(rate - row["reading_rate_mean"]) / rate_std > 2.5:
            rhythm_flags += 1
        start_std = max(450.0, math.sqrt(row["start_ms_m2"] / max(1, n - 1)))
        if start_ms > 0 and abs(start_ms - row["start_ms_mean"]) / start_std > 2.5:
            rhythm_flags += 1
        pause_std = max(1.5, math.sqrt(row["pause_count_m2"] / max(1, n - 1)))
        if abs(pauses - row["pause_count_mean"]) / pause_std > 2.5:
            rhythm_flags += 1
        if rhythm_flags >= 2:
            score += cfg["rhythm_weight"]
            reasons.append("rhythm_deviation")
        elif rhythm_flags == 1:
            score += round(cfg["rhythm_weight"] * 0.4, 1)
            reasons.append("minor_rhythm_shift")

    score = round(min(100.0, score), 1)
    return {
        "drift_score": score,
        "threshold": cfg["stepup_threshold"],
        "stepup_required": score >= cfg["stepup_threshold"],
        "reasons": reasons,
        "baseline_samples": n,
    }


def _welford_update(mean: float, m2: float, n: int, x: float):
    n1 = n + 1
    delta = x - mean
    mean1 = mean + delta / n1
    delta2 = x - mean1
    m2_1 = m2 + delta * delta2
    return mean1, m2_1


def update_behavioural_baseline(conn, user_id: str, signals: dict):
    now = int(time.time())
    row = conn.execute(
        "SELECT * FROM behavioural_baselines WHERE user_id = ?", (user_id,)
    ).fetchone()
    device_id = str(signals.get("device_id") or "").strip()[:80]
    coarse_loc = _sanitize_coarse_location(str(signals.get("coarse_location") or ""))
    local_hour = signals.get("local_hour")
    if local_hour is not None:
        try:
            local_hour = int(local_hour) % 24
        except Exception:
            local_hour = None
    rhythm = signals.get("rhythm") or {}
    rate = float(rhythm.get("reading_rate_dps") or 0.0)
    start_ms = float(signals.get("time_to_start_ms") or rhythm.get("leading_silence_ms") or 0.0)
    pauses = float(rhythm.get("pause_count") or 0.0)

    if not row:
        devices = [device_id] if device_id else []
        locs = [coarse_loc] if coarse_loc else []
        hours = [local_hour] if local_hour is not None else []
        conn.execute(
            """
            INSERT INTO behavioural_baselines (
                user_id, device_ids_json, locations_json, last_location, hours_json,
                reading_rate_mean, reading_rate_m2, start_ms_mean, start_ms_m2,
                pause_count_mean, pause_count_m2, sample_count, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, 0.0, ?, 0.0, ?, 0.0, 1, ?)
            """,
            (
                user_id,
                json.dumps(devices),
                json.dumps(locs),
                coarse_loc,
                json.dumps(hours),
                rate,
                start_ms,
                pauses,
                now,
            ),
        )
        conn.commit()
        return

    devices = json.loads(row["device_ids_json"] or "[]")
    if device_id and device_id not in devices:
        devices = (devices + [device_id])[-10:]
    locs = json.loads(row["locations_json"] or "[]")
    if coarse_loc and coarse_loc not in locs:
        locs = (locs + [coarse_loc])[-15:]
    hours = json.loads(row["hours_json"] or "[]")
    if local_hour is not None:
        hours = (hours + [local_hour])[-30:]

    n = row["sample_count"]
    r_mean, r_m2 = _welford_update(row["reading_rate_mean"], row["reading_rate_m2"], n, rate)
    s_mean, s_m2 = _welford_update(row["start_ms_mean"], row["start_ms_m2"], n, start_ms)
    p_mean, p_m2 = _welford_update(row["pause_count_mean"], row["pause_count_m2"], n, pauses)

    conn.execute(
        """
        UPDATE behavioural_baselines SET
            device_ids_json=?, locations_json=?, last_location=?, hours_json=?,
            reading_rate_mean=?, reading_rate_m2=?,
            start_ms_mean=?, start_ms_m2=?,
            pause_count_mean=?, pause_count_m2=?,
            sample_count=?, updated_at=?
        WHERE user_id=?
        """,
        (
            json.dumps(devices),
            json.dumps(locs),
            coarse_loc or row["last_location"],
            json.dumps(hours),
            r_mean,
            r_m2,
            s_mean,
            s_m2,
            p_mean,
            p_m2,
            n + 1,
            now,
            user_id,
        ),
    )
    conn.commit()


def create_stepup_challenge(
    conn,
    *,
    user_id: str,
    entry_id: str,
    source: str,
    expected_original_code: str,
    drift_score: float,
    drift_reasons: list,
    ttl: int = None,
) -> dict:
    now = int(time.time())
    exp = now + (ttl or DRIFT_CONFIG["stepup_ttl"])
    sid = "su_" + secrets.token_hex(8)
    code = f"{secrets.randbelow(1000000):06d}"
    conn.execute(
        """
        INSERT INTO stepup_challenges (
            id, user_id, entry_id, source, expected_original_code,
            challenge_code, drift_score, drift_reasons_json, expires_at, used, created_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?)
        """,
        (
            sid,
            user_id,
            entry_id,
            source,
            expected_original_code,
            code,
            drift_score,
            json.dumps(drift_reasons),
            exp,
            now,
        ),
    )
    conn.commit()
    return {
        "stepup_id": sid,
        "challenge_code": code,
        "expires_at": exp,
        "remaining_seconds": exp - now,
    }


def check_auto_enroll_eligibility(
    *,
    code_ok: bool,
    vp_ok: bool,
    already_enrolled: bool,
    vp_score,
    threshold: float,
    pad_flagged: bool,
    duration: float,
    stepup_pending: bool,
    margin: float = None,
) -> tuple:
    m = REENROLL_MARGIN if margin is None else margin
    if stepup_pending:
        return False, "stepup_pending"
    if not code_ok:
        return False, "code_mismatch"
    if not already_enrolled:
        return False, "not_previously_enrolled"
    if not vp_ok or vp_score is None:
        return False, "voiceprint_not_passed"
    if float(vp_score) < float(threshold) + float(m):
        return False, f"below_margin({vp_score}<{threshold + m})"
    if pad_flagged:
        return False, "pad_flagged"
    if duration < 3.0 or duration > 30.0:
        return False, f"duration_out_of_range({duration:.1f}s)"
    return True, "eligible"


def record_and_rotate_sample(
    conn,
    *,
    subject_id: str,
    credential_id: str,
    audio_sha256: str,
    score: float,
    duration: float,
    source: str = "auto_verify",
    max_samples: int = None,
) -> dict:
    cap = MAX_VOICEPRINT_SAMPLES if max_samples is None else max_samples
    now = int(time.time())
    conn.execute(
        """
        INSERT INTO voiceprint_samples (
            subject_id, credential_id, audio_sha256, score, duration, source, created_at, rotated_out
        ) VALUES (?, ?, ?, ?, ?, ?, ?, 0)
        """,
        (subject_id, credential_id, audio_sha256, score, duration, source, now),
    )
    active = conn.execute(
        "SELECT id, credential_id FROM voiceprint_samples WHERE subject_id = ? AND rotated_out = 0 ORDER BY id ASC",
        (subject_id,),
    ).fetchall()
    rotated_ids = []
    excess = len(active) - cap
    if excess > 0:
        to_rotate = active[:excess]
        for r in to_rotate:
            conn.execute("UPDATE voiceprint_samples SET rotated_out = 1 WHERE id = ?", (r["id"],))
            if r["credential_id"]:
                rotated_ids.append(r["credential_id"])
    conn.commit()
    return {
        "active_count": min(len(active), cap),
        "cap": cap,
        "rotated_credential_ids": rotated_ids,
    }


GREEN_KEY_CONFIG = {
    "min_qualified_samples": int(os.environ.get("GREEN_KEY_MIN_SAMPLES", "10")),
    "min_chain_length": int(os.environ.get("GREEN_KEY_MIN_CHAIN_LEN", "12")),
    "max_mean_drift": float(os.environ.get("GREEN_KEY_MAX_MEAN_DRIFT", "15.0")),
    "min_distinct_devices": int(os.environ.get("GREEN_KEY_MIN_DEVICES", "1")),
    "min_distinct_locations": int(os.environ.get("GREEN_KEY_MIN_LOCATIONS", "1")),
    "min_maturity_score": float(os.environ.get("GREEN_KEY_MIN_SCORE", "0.90")),
    "yellow_min_days": int(os.environ.get("GREEN_KEY_YELLOW_MIN_DAYS", "7")),
    "yellow_min_agreements": int(os.environ.get("GREEN_KEY_YELLOW_MIN_AGREEMENTS", "15")),
    "candidate_window_sec": int(os.environ.get("GREEN_KEY_CANDIDATE_WINDOW_SEC", "900")),
}


def init_green_key_tables(conn):
    conn.executescript(
        """
        CREATE TABLE IF NOT EXISTS voiceprint_candidates (
            id TEXT PRIMARY KEY,
            user_id TEXT NOT NULL,
            device_id TEXT NOT NULL,
            source TEXT NOT NULL DEFAULT 'voice_command',
            audio_sha256 TEXT NOT NULL,
            audio_b64 TEXT NOT NULL,
            duration REAL NOT NULL DEFAULT 0.0,
            created_at INTEGER NOT NULL,
            promoted INTEGER NOT NULL DEFAULT 0,
            promoted_at INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE IF NOT EXISTS key_lifecycle (
            user_id TEXT PRIMARY KEY,
            stage TEXT NOT NULL DEFAULT 'red',
            yellow_entered_at INTEGER NOT NULL DEFAULT 0,
            yellow_agree_count INTEGER NOT NULL DEFAULT 0,
            yellow_disagree_count INTEGER NOT NULL DEFAULT 0,
            last_transition_reason TEXT NOT NULL DEFAULT 'init',
            updated_at INTEGER NOT NULL DEFAULT 0
        );
        """
    )
    conn.commit()


def store_candidate_sample(
    conn,
    *,
    user_id: str,
    device_id: str,
    source: str,
    audio_sha256: str,
    audio_b64: str,
    duration: float,
    consent_granted: bool,
) -> tuple:
    if not consent_granted:
        return False, {"error": "consent_required", "message": "需先完成明确声纹授权同意，方可暂存候选样本"}
    if not device_id:
        return False, {"error": "device_id_required", "message": "候选样本必须绑定设备标识"}
    if duration < 3.0 or duration > 30.0:
        return False, {"error": "duration_out_of_range", "message": f"候选录音时长需在 3–30 秒之间（当前 {duration:.1f} 秒）"}
    cid = "cand_" + secrets.token_hex(8)
    now = int(time.time())
    conn.execute(
        """
        INSERT INTO voiceprint_candidates (
            id, user_id, device_id, source, audio_sha256, audio_b64, duration, created_at, promoted, promoted_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0, 0)
        """,
        (cid, user_id, device_id, source, audio_sha256, audio_b64, duration, now),
    )
    conn.commit()
    return True, {"candidate_id": cid, "created_at": now}


def find_promotable_candidates(conn, *, user_id: str, device_id: str, now: int = None, window_sec: int = None) -> list:
    if not device_id:
        return []
    ts = now or int(time.time())
    win = window_sec or GREEN_KEY_CONFIG["candidate_window_sec"]
    rows = conn.execute(
        """
        SELECT * FROM voiceprint_candidates
        WHERE user_id = ? AND device_id = ? AND promoted = 0 AND created_at >= ?
        ORDER BY created_at DESC LIMIT 3
        """,
        (user_id, device_id, ts - win),
    ).fetchall()
    return [dict(r) for r in rows]


def mark_candidate_promoted(conn, candidate_id: str):
    conn.execute(
        "UPDATE voiceprint_candidates SET promoted = 1, promoted_at = ? WHERE id = ?",
        (int(time.time()), candidate_id),
    )
    conn.commit()


def _get_or_init_lifecycle(conn, user_id: str) -> dict:
    row = conn.execute("SELECT * FROM key_lifecycle WHERE user_id = ?", (user_id,)).fetchone()
    if row:
        return dict(row)
    now = int(time.time())
    conn.execute(
        "INSERT INTO key_lifecycle (user_id, stage, yellow_entered_at, yellow_agree_count, yellow_disagree_count, last_transition_reason, updated_at) VALUES (?, 'red', 0, 0, 0, 'init', ?)",
        (user_id, now),
    )
    conn.commit()
    return {
        "user_id": user_id,
        "stage": "red",
        "yellow_entered_at": 0,
        "yellow_agree_count": 0,
        "yellow_disagree_count": 0,
        "last_transition_reason": "init",
        "updated_at": now,
    }


def record_shadow_verification_outcome(
    conn,
    hmac_secret: str,
    *,
    user_id: str,
    normal_login_ok: bool,
    voiceprint_ok: bool,
    large_anomaly: bool = False,
    now: int = None,
    config: dict = None,
) -> dict:
    """Records a verification against the 3-stage key lifecycle:
    - During yellow (shadow mode): tracks agreeing verifications; any disagreement resets the safety period.
    - During green: any large behavioural anomaly demotes green -> yellow.
    """
    ts = now or int(time.time())
    lc = _get_or_init_lifecycle(conn, user_id)
    stage = lc["stage"]
    agreed = bool(normal_login_ok) == bool(voiceprint_ok)

    if stage == "yellow":
        if agreed:
            lc["yellow_agree_count"] = int(lc["yellow_agree_count"]) + 1
            lc["updated_at"] = ts
            conn.execute(
                "UPDATE key_lifecycle SET yellow_agree_count=?, updated_at=? WHERE user_id=?",
                (lc["yellow_agree_count"], ts, user_id),
            )
            conn.commit()
        else:
            lc["yellow_entered_at"] = ts
            lc["yellow_agree_count"] = 0
            lc["yellow_disagree_count"] = int(lc["yellow_disagree_count"]) + 1
            lc["last_transition_reason"] = "shadow_disagreement_reset"
            lc["updated_at"] = ts
            conn.execute(
                "UPDATE key_lifecycle SET yellow_entered_at=?, yellow_agree_count=0, yellow_disagree_count=?, last_transition_reason=?, updated_at=? WHERE user_id=?",
                (ts, lc["yellow_disagree_count"], lc["last_transition_reason"], ts, user_id),
            )
            conn.commit()
            append_audit_chain(
                conn,
                hmac_secret,
                event_type="key.yellow_reset",
                actor=user_id,
                outcome="yellow_reset",
                payload={
                    "user_id": user_id,
                    "stage": "yellow",
                    "normal_login_ok": normal_login_ok,
                    "voiceprint_ok": voiceprint_ok,
                    "reason": "shadow_disagreement_reset",
                },
            )
    elif stage == "green" and large_anomaly:
        lc["stage"] = "yellow"
        lc["yellow_entered_at"] = ts
        lc["yellow_agree_count"] = 0
        lc["last_transition_reason"] = "demoted_behavioural_anomaly"
        lc["updated_at"] = ts
        conn.execute(
            "UPDATE key_lifecycle SET stage='yellow', yellow_entered_at=?, yellow_agree_count=0, last_transition_reason=?, updated_at=? WHERE user_id=?",
            (ts, lc["last_transition_reason"], ts, user_id),
        )
        conn.commit()
        append_audit_chain(
            conn,
            hmac_secret,
            event_type="key.stage_transition",
            actor=user_id,
            outcome="green_to_yellow",
            payload={
                "user_id": user_id,
                "from_stage": "green",
                "to_stage": "yellow",
                "reason": "demoted_behavioural_anomaly",
            },
        )
    return lc


def compute_green_key_status(
    conn,
    hmac_secret: str,
    *,
    user_id: str = None,
    subject_id: str = "martin-port",
    config: dict = None,
    now: int = None,
) -> dict:
    cfg = config or GREEN_KEY_CONFIG
    uid = user_id or DEFAULT_USER_ID
    ts = now or int(time.time())
    chain_check = verify_audit_chain(conn, hmac_secret)
    chain_valid = bool(chain_check["valid"])
    chain_len = int(chain_check["total_records"])

    vp_meta = conn.execute(
        "SELECT consent_id, credential_id FROM voiceprint_meta WHERE subject_id = ?",
        (subject_id,),
    ).fetchone()
    consent_granted = bool(vp_meta and (vp_meta["consent_id"] or "").strip())

    rows = conn.execute(
        "SELECT event_type, outcome, payload_json FROM audit_chain ORDER BY seq ASC"
    ).fetchall()
    qualified_passes = 0
    drift_scores = []
    devices = set()
    locations = set()
    for r in rows:
        try:
            pl = json.loads(r["payload_json"] or "{}")
        except Exception:
            continue
        if r["event_type"] in ("port.verify", "port.verify.incoming"):
            code_ok = bool(pl.get("code_matched"))
            decision = str(pl.get("decision") or r["outcome"] or "")
            pad_res = str(pl.get("pad_result") or "unavailable")
            vp_score = pl.get("voiceprint_score")
            vp_thresh = float(pl.get("voiceprint_threshold") or 75.0)
            vp_passed = vp_score is not None and float(vp_score) >= vp_thresh
            pad_ok = pad_res != "flagged"
            if code_ok and vp_passed and pad_ok and decision.startswith("allow"):
                qualified_passes += 1
                sig = pl.get("behavioural_signals") or {}
                if sig.get("device_id"):
                    devices.add(str(sig["device_id"]))
                if sig.get("coarse_location"):
                    locations.add(str(sig["coarse_location"]))
            dr = pl.get("drift") or {}
            if "drift_score" in dr and dr["drift_score"] is not None:
                drift_scores.append(float(dr["drift_score"]))

    enrolled_samples = conn.execute(
        "SELECT COUNT(*) AS c FROM voiceprint_samples WHERE subject_id = ? AND rotated_out = 0",
        (subject_id,),
    ).fetchone()["c"]
    qualified_samples = max(qualified_passes, int(enrolled_samples))
    mean_drift = round(sum(drift_scores) / len(drift_scores), 2) if drift_scores else 0.0

    # Baseline criteria (Red -> Yellow)
    baseline_criteria = {
        "consent_granted": consent_granted,
        "chain_valid": chain_valid,
        "qualified_samples_ok": qualified_samples >= cfg["min_qualified_samples"],
        "chain_length_ok": chain_len >= cfg["min_chain_length"],
        "behavioural_stability_ok": qualified_passes > 0 and mean_drift <= cfg["max_mean_drift"],
        "device_coverage_ok": len(devices) >= cfg["min_distinct_devices"],
        "location_coverage_ok": len(locations) >= cfg["min_distinct_locations"],
    }
    baseline_met = all(baseline_criteria.values())

    lc = _get_or_init_lifecycle(conn, uid)
    prev_stage = lc["stage"]
    new_stage = prev_stage
    transition_reason = ""

    # State transitions
    if prev_stage == "green" and not chain_valid:
        new_stage = "yellow"
        lc["yellow_entered_at"] = ts
        lc["yellow_agree_count"] = 0
        transition_reason = "demoted_chain_break"
    elif prev_stage == "red" and baseline_met:
        new_stage = "yellow"
        lc["yellow_entered_at"] = ts
        lc["yellow_agree_count"] = 0
        transition_reason = "baseline_criteria_met"

    # Check Yellow -> Green safety period
    days_elapsed = 0.0
    if new_stage == "yellow" and lc["yellow_entered_at"] > 0:
        days_elapsed = round(max(0, ts - lc["yellow_entered_at"]) / 86400.0, 2)
        if (
            baseline_met
            and days_elapsed >= cfg["yellow_min_days"]
            and lc["yellow_agree_count"] >= cfg["yellow_min_agreements"]
        ):
            new_stage = "green"
            transition_reason = "yellow_safety_period_cleared"

    if new_stage != prev_stage:
        conn.execute(
            "UPDATE key_lifecycle SET stage=?, yellow_entered_at=?, yellow_agree_count=?, last_transition_reason=?, updated_at=? WHERE user_id=?",
            (new_stage, lc["yellow_entered_at"], lc["yellow_agree_count"], transition_reason, ts, uid),
        )
        conn.commit()
        append_audit_chain(
            conn,
            hmac_secret,
            event_type="key.stage_transition",
            actor=uid,
            outcome=f"{prev_stage}_to_{new_stage}",
            payload={
                "user_id": uid,
                "subject_id": subject_id,
                "from_stage": prev_stage,
                "to_stage": new_stage,
                "reason": transition_reason,
                "qualified_samples": qualified_samples,
                "chain_length": chain_len,
                "chain_valid": chain_valid,
            },
        )

    # Continuous maturity score 0..1 reflecting Red (0..0.49) -> Yellow (0.50..0.89) -> Green (0.90..1.0)
    s_samples = min(1.0, qualified_samples / max(1, cfg["min_qualified_samples"]))
    s_chain = (min(1.0, chain_len / max(1, cfg["min_chain_length"])) if chain_valid else 0.0)
    s_stability = max(0.0, min(1.0, 1.0 - (mean_drift / 100.0))) if qualified_passes > 0 else 0.0
    s_coverage = min(
        1.0,
        0.5 * min(1.0, len(devices) / max(1, cfg["min_distinct_devices"]))
        + 0.5 * min(1.0, len(locations) / max(1, cfg["min_distinct_locations"])),
    )
    baseline_ratio = 0.40 * s_samples + 0.25 * s_chain + 0.20 * s_stability + 0.15 * s_coverage

    if new_stage == "red":
        maturity_score = round(min(0.49, 0.49 * baseline_ratio), 4)
        color_hex = "#D32F2F"
    elif new_stage == "yellow":
        y_days = min(1.0, days_elapsed / max(1, cfg["yellow_min_days"]))
        y_agree = min(1.0, lc["yellow_agree_count"] / max(1, cfg["yellow_min_agreements"]))
        maturity_score = round(0.50 + 0.39 * (0.5 * y_days + 0.5 * y_agree), 4)
        color_hex = "#F59E0B"
    else:
        maturity_score = round(max(cfg["min_maturity_score"], min(1.0, 0.90 + 0.10 * baseline_ratio)), 4)
        color_hex = "#16A34A"

    pending_candidates = conn.execute(
        "SELECT COUNT(*) AS c FROM voiceprint_candidates WHERE user_id = ? AND promoted = 0",
        (uid,),
    ).fetchone()["c"]

    return {
        "user_id": uid,
        "subject_id": subject_id,
        "stage": new_stage,
        "state": new_stage,
        "shadow_mode": new_stage == "yellow",
        "maturity_score": maturity_score,
        "is_green": new_stage == "green",
        "usable_as_pass_credential": new_stage == "green",
        "color_hex": color_hex,
        "yellow_progress": {
            "days_elapsed": days_elapsed,
            "days_required": cfg["yellow_min_days"],
            "agree_count": int(lc["yellow_agree_count"]),
            "agree_required": cfg["yellow_min_agreements"],
            "disagree_count": int(lc["yellow_disagree_count"]),
        },
        "metrics": {
            "qualified_samples": qualified_samples,
            "chain_length": chain_len,
            "chain_valid": chain_valid,
            "mean_drift": mean_drift,
            "distinct_devices": len(devices),
            "distinct_locations": len(locations),
            "pending_candidates": int(pending_candidates),
        },
        "criteria": {
            **baseline_criteria,
            "yellow_safety_period_ok": new_stage == "green",
        },
        "thresholds": cfg,
    }
