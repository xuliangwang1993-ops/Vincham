"""Vincham Port - OTP (SMS / iMessage 2FA code) ingest and one-time read.

POST /api/otp/ingest   dedicated write-only ingest token; body {code, sender_label, received_at}
GET  /api/otp/pending  Port session; count + sender labels only (no codes)
GET  /api/otp/latest   Port session + one-time unlock_grant; returns and deletes codes; 423 while Gate locked

Codes are stored AES-256-GCM encrypted. Audit events carry only an HMAC of the code.
"""

import base64
import hashlib
import hmac
import json
import os
import re
import secrets
import sqlite3
import threading
import time
from datetime import datetime, timezone

from cryptography.hazmat.primitives.ciphers.aead import AESGCM

import port_security as ps

INGEST_TOKEN_HASH_FILE = os.environ.get("PORT_OTP_INGEST_TOKEN_HASH_FILE", "/etc/vincham-port-otp-ingest.sha256")
ENC_KEY_FILE = os.environ.get("PORT_OTP_KEY_FILE", "/etc/vincham-port-otp.key")
GATE_HUB_DB = os.environ.get("GATE_HUB_DB", "/opt/gate-hub/gate_hub.db")
TTL_SECONDS = int(os.environ.get("PORT_OTP_TTL_SECONDS", "300"))
RATE_PER_MIN = 10
RATE_PER_DAY = 100
MAX_BODY = 1024
ALLOWED_FIELDS = {"code", "sender_label", "received_at"}
TEXT_FIELDS = {"text", "body", "message", "content", "msg", "sms", "full_text", "raw", "shortcut_input"}

_lock = threading.RLock()
_CODE_RE = re.compile(r"^[0-9]{4,8}$")
_LABEL_BODY_HINT = re.compile(r"(验证码|校验码|动态码|verification|passcode|one[- ]time|\botp\b|\bcode\b|https?://|www\.)", re.I)


def init_otp_tables(conn):
    conn.executescript(
        """
        CREATE TABLE IF NOT EXISTS otp_queue (
            id TEXT PRIMARY KEY,
            code_enc TEXT NOT NULL,
            code_hmac TEXT NOT NULL,
            sender_label TEXT NOT NULL,
            received_at INTEGER NOT NULL,
            arrived_at INTEGER NOT NULL,
            expires_at INTEGER NOT NULL
        );
        CREATE TABLE IF NOT EXISTS otp_used_grants (
            jti TEXT PRIMARY KEY,
            used_at INTEGER NOT NULL
        );
        CREATE TABLE IF NOT EXISTS otp_ingest_rate (
            ts INTEGER NOT NULL
        );
        """
    )
    conn.commit()


def _read_file(path):
    try:
        with open(path, "rb") as f:
            return f.read().strip()
    except OSError:
        return b""


def ingest_token_ok(provided: str) -> bool:
    stored = _read_file(INGEST_TOKEN_HASH_FILE).decode("ascii", "ignore").strip().lower()
    if not stored or not provided:
        return False
    digest = hashlib.sha256(provided.encode("utf-8")).hexdigest()
    return hmac.compare_digest(digest, stored)


def _enc_key() -> bytes:
    raw = _read_file(ENC_KEY_FILE)
    if not raw:
        raise RuntimeError("otp_key_missing")
    key = base64.b64decode(raw)
    if len(key) != 32:
        raise RuntimeError("otp_key_invalid")
    return key


def encrypt_code(code: str, aad: str) -> str:
    nonce = secrets.token_bytes(12)
    ct = AESGCM(_enc_key()).encrypt(nonce, code.encode("utf-8"), aad.encode("utf-8"))
    return base64.b64encode(nonce + ct).decode("ascii")


def decrypt_code(blob: str, aad: str) -> str:
    raw = base64.b64decode(blob)
    return AESGCM(_enc_key()).decrypt(raw[:12], raw[12:], aad.encode("utf-8")).decode("utf-8")


def code_hmac(secret: str, code: str) -> str:
    return hmac.new(secret.encode("utf-8"), ("otp:" + code).encode("utf-8"), hashlib.sha256).hexdigest()


def iso(ts: int) -> str:
    return datetime.fromtimestamp(int(ts), timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def parse_received_at(value, now: int):
    if value is None or value == "":
        return now
    if isinstance(value, (int, float)) and not isinstance(value, bool):
        ts = int(value)
        if ts > 10**12:
            ts //= 1000
        return ts
    if not isinstance(value, str) or len(value) > 40:
        raise ValueError("invalid_received_at")
    s = value.strip()
    if s.endswith("Z") or s.endswith("z"):
        s = s[:-1] + "+00:00"
    # Shortcuts may emit "2026-12-31 16:40:00 +1100"
    s = re.sub(r"\s+", "T", s, count=1) if "T" not in s else s
    s = s.replace("T", " ", 1)
    s = re.sub(r"\s*([+-]\d{2}):?(\d{2})$", r"\1:\2", s)
    try:
        dt = datetime.fromisoformat(s.replace(" ", "T", 1))
    except ValueError:
        raise ValueError("invalid_received_at")
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=timezone.utc)
    return int(dt.timestamp())


def gate_locked():
    """Reads Gate hub's server-side lock_state. Returns True/False, or None if unknown."""
    try:
        conn = sqlite3.connect(f"file:{GATE_HUB_DB}?mode=ro", uri=True, timeout=5)
        try:
            row = conn.execute("SELECT locked FROM lock_state WHERE id = 1").fetchone()
        finally:
            conn.close()
        if row is None:
            return None
        return bool(row[0])
    except Exception:
        return None


def _chain(conn, secret, event_type, outcome, payload):
    return ps.append_audit_chain(conn, secret, event_type=event_type, actor=ps.DEFAULT_USER_ID, outcome=outcome, payload=payload)


def purge_expired(get_db, secret, now=None):
    now = int(time.time()) if now is None else now
    with _lock:
        conn = get_db()
        try:
            rows = conn.execute("SELECT id, code_hmac, sender_label, received_at FROM otp_queue WHERE expires_at <= ?", (now,)).fetchall()
            if rows:
                conn.execute("DELETE FROM otp_queue WHERE expires_at <= ?", (now,))
                conn.commit()
                for r in rows:
                    _chain(conn, secret, "port.otp.expired", "expired", {
                        "otp_id": r["id"],
                        "sender_label": r["sender_label"],
                        "received_at": iso(r["received_at"]),
                        "code_hmac_sha256": r["code_hmac"],
                    })
            conn.execute("DELETE FROM otp_ingest_rate WHERE ts < ?", (now - 86400,))
            conn.execute("DELETE FROM otp_used_grants WHERE used_at < ?", (now - 86400,))
            conn.commit()
        finally:
            conn.close()
    return len(rows)


def rate_limited(get_db, now=None) -> bool:
    now = int(time.time()) if now is None else now
    with _lock:
        conn = get_db()
        try:
            per_min = conn.execute("SELECT COUNT(*) FROM otp_ingest_rate WHERE ts > ?", (now - 60,)).fetchone()[0]
            per_day = conn.execute("SELECT COUNT(*) FROM otp_ingest_rate WHERE ts > ?", (now - 86400,)).fetchone()[0]
            if per_min >= RATE_PER_MIN or per_day >= RATE_PER_DAY:
                return True
            conn.execute("INSERT INTO otp_ingest_rate (ts) VALUES (?)", (now,))
            conn.commit()
            return False
        finally:
            conn.close()


def validate_ingest_body(raw: bytes):
    """Returns (fields, None) or (None, (status, error, message))."""
    if len(raw) > MAX_BODY:
        return None, (400, "full_text_forbidden", "请求体过大：只接受 {code, sender_label, received_at}，不要发送短信全文")
    try:
        data = json.loads(raw.decode("utf-8")) if raw else None
    except Exception:
        return None, (400, "invalid", "JSON 格式错误")
    if not isinstance(data, dict):
        return None, (400, "invalid", "请求体必须是 JSON 对象")
    extra = set(data.keys()) - ALLOWED_FIELDS
    if extra:
        if extra & TEXT_FIELDS or any(isinstance(v, str) and len(v) > 40 for k, v in data.items() if k in extra):
            return None, (400, "full_text_forbidden", "只接受 {code, sender_label, received_at}，不要发送短信全文")
        return None, (400, "invalid", "包含不允许的字段")
    code = data.get("code")
    if isinstance(code, int) and not isinstance(code, bool):
        code = str(code)
    if isinstance(code, str):
        code = re.sub(r"\s+", "", code)
    if not isinstance(code, str) or not _CODE_RE.match(code):
        return None, (400, "invalid", "code 必须是 4–8 位数字")
    label = data.get("sender_label", "")
    if label is None:
        label = ""
    if not isinstance(label, str):
        return None, (400, "invalid", "sender_label 必须是字符串")
    label = re.sub(r"\s+", " ", label).strip()
    if len(label) > 40:
        return None, (400, "full_text_forbidden", "sender_label 超过 40 字符，疑似短信全文")
    if _LABEL_BODY_HINT.search(label) or re.search(r"\d{4,}", label) and not re.fullmatch(r"[+\d\s\-()]{1,40}", label):
        return None, (400, "full_text_forbidden", "sender_label 疑似包含短信内容")
    label = "".join(ch for ch in label if ch.isprintable())
    try:
        received = parse_received_at(data.get("received_at"), int(time.time()))
    except ValueError:
        return None, (400, "invalid", "received_at 必须是 ISO 8601 时间")
    return {"code": code, "sender_label": label or "未知发件人", "received_at": received}, None


def ingest(get_db, secret, fields):
    now = int(time.time())
    received = fields["received_at"]
    if received > now + 120:
        received = now
    expires = received + TTL_SECONDS
    locked = gate_locked()
    if expires <= now:
        with _lock:
            conn = get_db()
            try:
                _chain(conn, secret, "port.otp.expired", "expired_on_arrival", {
                    "sender_label": fields["sender_label"],
                    "received_at": iso(received),
                    "code_hmac_sha256": code_hmac(secret, fields["code"]),
                })
            finally:
                conn.close()
        return 200, {"ok": True, "stored": False, "expired": True}
    otp_id = "otp_" + secrets.token_hex(8)
    enc = encrypt_code(fields["code"], otp_id)
    ch = code_hmac(secret, fields["code"])
    with _lock:
        conn = get_db()
        try:
            conn.execute(
                "INSERT INTO otp_queue (id, code_enc, code_hmac, sender_label, received_at, arrived_at, expires_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
                (otp_id, enc, ch, fields["sender_label"], received, now, expires),
            )
            conn.commit()
            rec = _chain(conn, secret, "port.otp.ingested", "queued_locked" if locked else "queued", {
                "otp_id": otp_id,
                "sender_label": fields["sender_label"],
                "received_at": iso(received),
                "code_hmac_sha256": ch,
                "gate_locked": bool(locked) if locked is not None else None,
            })
        finally:
            conn.close()
    return 200, {
        "ok": True,
        "stored": True,
        "id": otp_id,
        "expires_at": iso(expires),
        "queued_while_locked": bool(locked),
        "audit_seq": rec["seq"],
    }


def pending(get_db, secret):
    purge_expired(get_db, secret)
    locked = gate_locked()
    with _lock:
        conn = get_db()
        try:
            rows = conn.execute("SELECT sender_label, received_at, expires_at FROM otp_queue ORDER BY received_at ASC, arrived_at ASC").fetchall()
        finally:
            conn.close()
    return 200, {
        "ok": True,
        "count": len(rows),
        "locked": True if locked is None else bool(locked),
        "items": [{"sender_label": r["sender_label"], "received_at": iso(r["received_at"]), "expires_at": iso(r["expires_at"])} for r in rows],
    }


def _grant_used_in_hub(jti: str) -> bool:
    try:
        conn = sqlite3.connect(f"file:{GATE_HUB_DB}?mode=ro", uri=True, timeout=5)
        try:
            return conn.execute("SELECT 1 FROM used_unlock_grants WHERE jti = ?", (jti,)).fetchone() is not None
        finally:
            conn.close()
    except Exception:
        return True  # fail closed


def latest(get_db, secret, grant: str, verify_signed):
    if not grant:
        return 403, {"ok": False, "error": "unlock_grant_required", "message": "读取验证码需要先朗读口令取得解锁凭证"}
    payload = verify_signed(grant)
    if not payload or payload.get("typ") != "gate_unlock_grant":
        return 403, {"ok": False, "error": "invalid_unlock_grant", "message": "解锁凭证无效或已过期，请重新朗读口令"}
    if str(payload.get("vp_status") or "") not in ("matched", "not_enrolled"):
        return 403, {"ok": False, "error": "voiceprint_not_verified", "message": "解锁凭证未包含通过的声纹核验"}
    jti = str(payload.get("jti") or "").strip()
    if not jti:
        return 403, {"ok": False, "error": "invalid_unlock_grant", "message": "解锁凭证缺少 jti"}
    purge_expired(get_db, secret)
    locked = gate_locked()
    if locked is None or locked:
        with _lock:
            conn = get_db()
            try:
                n = conn.execute("SELECT COUNT(*) FROM otp_queue").fetchone()[0]
                _chain(conn, secret, "port.otp.read_refused", "gate_locked" if locked else "lock_state_unknown", {"queued": n})
            finally:
                conn.close()
        return 423, {"ok": False, "locked": True, "error": "gate_locked", "message": "Gate 声音锁已锁定，验证码已加密排队，解锁后可读取"}
    now = int(time.time())
    with _lock:
        conn = get_db()
        try:
            conn.execute("BEGIN IMMEDIATE")
            used = conn.execute("SELECT 1 FROM otp_used_grants WHERE jti = ?", (jti,)).fetchone()
            if used or _grant_used_in_hub(jti):
                conn.rollback()
                _chain(conn, secret, "port.otp.read_refused", "replayed_grant", {})
                return 403, {"ok": False, "error": "unlock_grant_replayed", "message": "解锁凭证已使用过，请重新朗读口令"}
            conn.execute("INSERT INTO otp_used_grants (jti, used_at) VALUES (?, ?)", (jti, now))
            rows = conn.execute("SELECT * FROM otp_queue WHERE expires_at > ? ORDER BY received_at ASC, arrived_at ASC", (now,)).fetchall()
            conn.execute("DELETE FROM otp_queue WHERE expires_at > ?", (now,))
            conn.commit()
            items = []
            for r in rows:
                try:
                    code = decrypt_code(r["code_enc"], r["id"])
                except Exception:
                    continue
                items.append({
                    "code": code,
                    "sender_label": r["sender_label"],
                    "received_at": iso(r["received_at"]),
                    "expires_at": iso(r["expires_at"]),
                })
                _chain(conn, secret, "port.otp.read", "read", {
                    "otp_id": r["id"],
                    "sender_label": r["sender_label"],
                    "received_at": iso(r["received_at"]),
                    "code_hmac_sha256": r["code_hmac"],
                    "grant_jti": jti,
                })
            if not rows:
                _chain(conn, secret, "port.otp.read", "empty", {"grant_jti": jti})
        finally:
            conn.close()
    return 200, {"ok": True, "count": len(items), "items": items, "latest": items[-1] if items else None}
