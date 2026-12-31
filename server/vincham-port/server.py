#!/usr/bin/env python3
"""Vincham Port - Real 2FA Authorization Relay with RFC 6238 TOTP, STT, and SpeechBrain Voiceprint."""

import base64
import hashlib
import hmac
import json
import os
import re
import secrets
import sqlite3
import struct
import subprocess
import tempfile
import threading
import time
import urllib.error
import unicodedata
import urllib.parse
import urllib.request
import wave
from email.parser import BytesParser
from email.policy import default
from http.cookies import SimpleCookie
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import port_security as ps
import port_otp

HOST = os.environ.get("PORT_HOST", "127.0.0.1")
PORT = int(os.environ.get("PORT_PORT", "8855"))
DB_PATH = os.environ.get("PORT_DB", "/opt/vincham-port/port.db")
ACCESS_TOKEN = os.environ.get("PORT_ACCESS_TOKEN", "").strip()
HMAC_SECRET = os.environ.get("PORT_HMAC_SECRET", "").strip()
STT_URL = os.environ.get("STT_URL", "http://127.0.0.1:8955/audio/transcribe").strip()
STT_TOKEN = os.environ.get("STT_TOKEN", "").strip()
SPEECHBRAIN_URL = os.environ.get("SPEECHBRAIN_URL", "https://soundtitle-voiceprint-phone.onrender.com").rstrip("/")
SPEECHBRAIN_TOKEN = os.environ.get("SPEECHBRAIN_TOKEN", "").strip()
SPEECHBRAIN_SUBJECT_ID = os.environ.get("SPEECHBRAIN_SUBJECT_ID", "martin-port").strip()
SPEECHBRAIN_DISPLAY_NAME = os.environ.get("SPEECHBRAIN_DISPLAY_NAME", "Martin Zhang").strip()
SPEECHBRAIN_THRESHOLD = float(os.environ.get("SPEECHBRAIN_THRESHOLD", "75"))

HERE = os.path.dirname(os.path.abspath(__file__))
STATIC_DIR = os.path.join(HERE, "static")
SESSION_COOKIE = "vincham_port_session"
SESSION_TTL = 86400 * 7
CHALLENGE_TTL = 60
PASS_TTL = 60
ALLOWED_CATEGORIES = {"explorer", "browser", "agent", "app", "email"}
ALLOWED_MODES = {"totp", "challenge"}

_db_lock = threading.RLock()


def b64url_encode(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def b64url_decode(text: str) -> bytes:
    pad = "=" * ((4 - len(text) % 4) % 4)
    return base64.urlsafe_b64decode(text + pad)


def _read_gate_hub_token() -> str:
    env_tok = os.environ.get("GATE_HUB_TOKEN", "").strip()
    if env_tok:
        return env_tok
    env_path = os.environ.get("GATE_HUB_ENV_FILE", "/etc/gate-hub.env")
    try:
        with open(env_path, encoding="utf-8") as f:
            for line in f:
                line = line.strip()
                if line.startswith("GATE_HUB_TOKEN="):
                    return line.split("=", 1)[1].strip().strip('"').strip("'")
    except OSError:
        pass
    return ""


def sign_payload(payload: dict) -> str:
    raw = json.dumps(payload, separators=(",", ":"), sort_keys=True).encode("utf-8")
    p = b64url_encode(raw)
    sig = hmac.new(HMAC_SECRET.encode("utf-8"), p.encode("ascii"), hashlib.sha256).digest()
    return f"{p}.{b64url_encode(sig)}"


def verify_signed(token: str):
    if not token or "." not in token or not HMAC_SECRET:
        return None
    parts = token.split(".")
    if len(parts) != 2:
        return None
    p, sig = parts
    expected = b64url_encode(
        hmac.new(HMAC_SECRET.encode("utf-8"), p.encode("ascii"), hashlib.sha256).digest()
    )
    if not hmac.compare_digest(sig, expected):
        return None
    try:
        data = json.loads(b64url_decode(p).decode("utf-8"))
        if not isinstance(data, dict):
            return None
        if data.get("exp", 0) < int(time.time()):
            return None
        return data
    except Exception:
        return None



def _is_cjk_cp(cp: int) -> bool:
    return (
        (0x4E00 <= cp <= 0x9FFF)
        or (0x3400 <= cp <= 0x4DBF)
        or (0xF900 <= cp <= 0xFAFF)
        or (0x3040 <= cp <= 0x30FF)
        or (0xAC00 <= cp <= 0xD7AF)
    )


def normalize_passphrase(text: str) -> str:
    """Matches Dart normalizePassphrase() in passphrase_crypto.dart."""
    folded = []
    for ch in (text or ""):
        cp = ord(ch)
        if 0xFF01 <= cp <= 0xFF5E:
            cp -= 0xFEE0
        elif cp == 0x3000:
            cp = 0x20
        folded.append(chr(cp))
    lower = "".join(folded).lower()
    kept = []
    for ch in lower:
        cp = ord(ch)
        if cp in (0x20, 0x09, 0x0A, 0x0D, 0xA0):
            kept.append(" ")
        elif unicodedata.category(ch)[0] in ("P", "S"):
            continue
        else:
            kept.append(ch)
    collapsed = re.sub(r"\s+", " ", "".join(kept)).strip()
    out = []
    chars = list(collapsed)
    for i, ch in enumerate(chars):
        if ch == " ":
            prev_cp = ord(chars[i - 1]) if i > 0 else -1
            next_cp = ord(chars[i + 1]) if i + 1 < len(chars) else -1
            if _is_cjk_cp(prev_cp) or _is_cjk_cp(next_cp):
                continue
        out.append(ch)
    return "".join(out)


def _pbkdf2_hash(compact_phrase: str, salt_bytes: bytes, iterations: int) -> bytes:
    return hashlib.pbkdf2_hmac("sha256", compact_phrase.encode("utf-8"), salt_bytes, iterations, dklen=32)


def verify_passphrase_against_record(heard: str, rec: dict):
    """Verify heard transcript against stored salted PBKDF2 verifier.

    Returns (matched: bool, exact: bool, similarity: float).
    Matches GateVoiceLockController.matchHeard() in voice_lock_controller.dart.
    """
    compact = normalize_passphrase(heard).replace(" ", "")
    if not compact or not rec:
        return False, False, 0.0
    try:
        salt_bytes = base64.b64decode(rec["salt_b64"])
        expected_hash = base64.b64decode(rec["hash_b64"])
        iterations = int(rec["iterations"])
        phrase_length = max(int(rec.get("phrase_length") or 1), 1)
        threshold = float(rec.get("fuzzy_threshold") if rec.get("fuzzy_threshold") is not None else 0.85)
        deletion_hashes = json.loads(rec.get("deletion_hashes_json") or "[]")
    except Exception:
        return False, False, 0.0
    if not salt_bytes or len(expected_hash) != 32 or iterations < 1000:
        return False, False, 0.0

    key = _pbkdf2_hash(compact, salt_bytes, iterations)
    if hmac.compare_digest(key, expected_hash):
        return True, True, 1.0

    if threshold >= 1.0:
        return False, False, 0.0

    chars = list(compact)
    sim = 1.0 - 1.0 / max(len(chars), phrase_length)

    if len(chars) >= 2 and sim >= threshold:
        for i in range(len(chars)):
            variant = "".join(chars[:i] + chars[i + 1 :])
            if hmac.compare_digest(_pbkdf2_hash(variant, salt_bytes, iterations), expected_hash):
                return True, False, sim

    if sim >= threshold:
        for dh_b64 in deletion_hashes:
            try:
                dh = base64.b64decode(dh_b64)
            except Exception:
                continue
            if len(dh) == 32 and hmac.compare_digest(key, dh):
                return True, False, sim

    return False, False, 0.0


def get_lock_verifier():
    with _db_lock:
        conn = get_db()
        row = conn.execute("SELECT * FROM gate_lock_verifier WHERE id = 1").fetchone()
        conn.close()
    return dict(row) if row else None


def get_db():
    conn = sqlite3.connect(DB_PATH, timeout=15)
    conn.row_factory = sqlite3.Row
    try:
        conn.execute("PRAGMA journal_mode=WAL;")
        conn.execute("PRAGMA busy_timeout=15000;")
    except Exception:
        pass
    return conn


def init_db():
    os.makedirs(os.path.dirname(DB_PATH), exist_ok=True)
    with _db_lock:
        conn = get_db()
        conn.executescript(
            """
            CREATE TABLE IF NOT EXISTS entries (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                category TEXT NOT NULL,
                target_url TEXT NOT NULL,
                callback_url TEXT NOT NULL DEFAULT '',
                mode TEXT NOT NULL DEFAULT 'totp',
                totp_secret TEXT NOT NULL DEFAULT '',
                totp_issuer TEXT NOT NULL DEFAULT '',
                totp_account TEXT NOT NULL DEFAULT '',
                created_at INTEGER NOT NULL,
                updated_at INTEGER NOT NULL
            );
            CREATE TABLE IF NOT EXISTS challenges (
                id TEXT PRIMARY KEY,
                entry_id TEXT NOT NULL,
                code TEXT NOT NULL,
                expires_at INTEGER NOT NULL,
                used INTEGER NOT NULL DEFAULT 0,
                created_at INTEGER NOT NULL
            );
            CREATE TABLE IF NOT EXISTS passes (
                token_id TEXT PRIMARY KEY,
                entry_id TEXT NOT NULL,
                code TEXT NOT NULL,
                target_url TEXT NOT NULL,
                expires_at INTEGER NOT NULL,
                used INTEGER NOT NULL DEFAULT 0,
                stt_text TEXT NOT NULL DEFAULT '',
                voice_score REAL,
                created_at INTEGER NOT NULL
            );
            CREATE TABLE IF NOT EXISTS voiceprint_meta (
                subject_id TEXT PRIMARY KEY,
                display_name TEXT NOT NULL,
                consent_id TEXT NOT NULL DEFAULT '',
                credential_id TEXT NOT NULL DEFAULT '',
                enrolled_at INTEGER NOT NULL DEFAULT 0,
                last_check_at INTEGER NOT NULL DEFAULT 0
            );
            CREATE TABLE IF NOT EXISTS audit_logs (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                ts INTEGER NOT NULL,
                action TEXT NOT NULL,
                entry_id TEXT NOT NULL DEFAULT '',
                ok INTEGER NOT NULL,
                detail TEXT NOT NULL DEFAULT ''
            );
            """
        )
        row = conn.execute("SELECT COUNT(*) AS c FROM entries").fetchone()
        if row["c"] == 0:
            now = int(time.time())
            demo_secret = base64.b32encode(secrets.token_bytes(20)).decode("ascii").rstrip("=")
            conn.execute(
                """
                INSERT INTO entries (id, name, category, target_url, callback_url, mode, totp_secret, totp_issuer, totp_account, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    "demo-target",
                    "Vincham Demo 登录目标页",
                    "app",
                    "/port/demo-target",
                    "",
                    "totp",
                    demo_secret,
                    "VinchamDemo",
                    "martin@vincham",
                    now,
                    now,
                ),
            )
            conn.commit()
        conn.execute(
            """
            CREATE TABLE IF NOT EXISTS gate_lock_verifier (
                id INTEGER PRIMARY KEY CHECK (id = 1),
                salt_b64 TEXT NOT NULL,
                hash_b64 TEXT NOT NULL,
                iterations INTEGER NOT NULL DEFAULT 60000,
                deletion_hashes_json TEXT NOT NULL DEFAULT '[]',
                phrase_length INTEGER NOT NULL DEFAULT 0,
                fuzzy_threshold REAL NOT NULL DEFAULT 0.85,
                updated_at TEXT NOT NULL
            )
            """
        )
        conn.commit()
        ps.init_security_tables(conn)
        port_otp.init_otp_tables(conn)
        conn.close()


def log_audit(action: str, ok: bool, detail: dict, entry_id: str = ""):
    try:
        with _db_lock:
            conn = get_db()
            conn.execute(
                "INSERT INTO audit_logs (ts, action, entry_id, ok, detail) VALUES (?, ?, ?, ?, ?)",
                (int(time.time()), action, entry_id, 1 if ok else 0, json.dumps(detail, ensure_ascii=False)),
            )
            conn.commit()
            conn.close()
    except Exception:
        pass


def normalize_base32(secret: str) -> str:
    cleaned = re.sub(r"[\s\-]", "", secret or "").upper()
    if not cleaned:
        raise ValueError("TOTP 密钥不能为空")
    pad = "=" * ((8 - len(cleaned) % 8) % 8)
    raw = base64.b32decode(cleaned + pad, casefold=True)
    if len(raw) < 10:
        raise ValueError("TOTP 密钥长度过短")
    return cleaned


def parse_totp_input(raw_value: str):
    raw_value = (raw_value or "").strip()
    issuer = ""
    account = ""
    if raw_value.lower().startswith("otpauth://"):
        parsed = urllib.parse.urlparse(raw_value)
        if parsed.netloc.lower() != "totp":
            raise ValueError("仅支持 otpauth://totp/ 链接")
        qs = urllib.parse.parse_qs(parsed.query)
        secret = (qs.get("secret") or [""])[0]
        issuer = (qs.get("issuer") or [""])[0]
        label = urllib.parse.unquote(parsed.path.lstrip("/"))
        if ":" in label:
            lbl_issuer, lbl_acc = label.split(":", 1)
            if not issuer:
                issuer = lbl_issuer.strip()
            account = lbl_acc.strip()
        else:
            account = label.strip()
        return normalize_base32(secret), issuer, account
    return normalize_base32(raw_value), issuer, account


def totp_code(secret_b32: str, for_time: int = None, period: int = 30, digits: int = 6):
    if for_time is None:
        for_time = int(time.time())
    pad = "=" * ((8 - len(secret_b32) % 8) % 8)
    key = base64.b32decode(secret_b32 + pad, casefold=True)
    counter = int(for_time // period)
    msg = struct.pack(">Q", counter)
    digest = hmac.new(key, msg, hashlib.sha1).digest()
    offset = digest[-1] & 0x0F
    code_int = struct.unpack(">I", digest[offset : offset + 4])[0] & 0x7FFFFFFF
    code = str(code_int % (10**digits)).zfill(digits)
    remaining = period - (for_time % period)
    return code, remaining


def valid_totp_codes(secret_b32: str, now: int = None):
    if now is None:
        now = int(time.time())
    codes = set()
    for delta in (-30, 0, 30):
        c, _ = totp_code(secret_b32, now + delta)
        codes.add(c)
    return codes


CN_DIGITS = {
    "零": "0", "〇": "0", "洞": "0", "Ｏ": "0",
    "一": "1", "幺": "1", "壹": "1", "妖": "1",
    "二": "2", "两": "2", "兩": "2", "贰": "2", "貳": "2",
    "三": "3", "叁": "3", "參": "3",
    "四": "4", "肆": "4",
    "五": "5", "伍": "5",
    "六": "6", "陆": "6", "陸": "6",
    "七": "7", "柒": "7", "拐": "7",
    "八": "8", "捌": "8",
    "九": "9", "玖": "9", "勾": "9",
}

EN_DIGITS = {
    "zero": "0", "oh": "0", "o": "0",
    "one": "1", "won": "1",
    "two": "2", "to": "2", "too": "2",
    "three": "3",
    "four": "4", "for": "4",
    "five": "5",
    "six": "6",
    "seven": "7",
    "eight": "8", "ate": "8",
    "nine": "9", "niner": "9",
}


def extract_spoken_digits(text: str) -> str:
    if not text:
        return ""
    s = text.strip()
    # Replace English number words first (case-insensitive, word boundaries)
    def repl_en(m):
        return EN_DIGITS.get(m.group(0).lower(), m.group(0))

    s = re.sub(r"\b(" + "|".join(EN_DIGITS.keys()) + r")\b", repl_en, s, flags=re.IGNORECASE)
    out = []
    for ch in s:
        if "0" <= ch <= "9":
            out.append(ch)
        elif ch in CN_DIGITS:
            out.append(CN_DIGITS[ch])
    return "".join(out)


def convert_to_pcm16_wav(audio_bytes: bytes, suffix: str = ".webm"):
    with tempfile.TemporaryDirectory(prefix="vport-") as tmpdir:
        src = os.path.join(tmpdir, "in" + suffix)
        dst = os.path.join(tmpdir, "out.wav")
        with open(src, "wb") as f:
            f.write(audio_bytes)
        r = subprocess.run(
            [
                "ffmpeg", "-y", "-loglevel", "error",
                "-i", src,
                "-ar", "16000", "-ac", "1", "-sample_fmt", "s16",
                dst,
            ],
            capture_output=True,
            timeout=30,
        )
        if r.returncode != 0 or not os.path.exists(dst):
            raise RuntimeError("音频转码失败，请重新录音")
        with open(dst, "rb") as f:
            wav_bytes = f.read()
        with wave.open(dst, "rb") as wf:
            frames = wf.getnframes()
            rate = wf.getframerate()
            duration = frames / float(rate) if rate else 0.0
        return wav_bytes, duration


def call_stt(wav_bytes: bytes):
    if not STT_URL:
        return False, "", "STT 服务未配置"
    headers = {"Content-Type": "audio/wav"}
    if STT_TOKEN:
        headers["Authorization"] = f"Bearer {STT_TOKEN}"
    req = urllib.request.Request(STT_URL, data=wav_bytes, headers=headers, method="POST")
    try:
        with urllib.request.urlopen(req, timeout=60) as resp:
            data = json.loads(resp.read().decode("utf-8"))
        text = data.get("text", "")
        if not isinstance(text, str):
            return False, "", "STT 返回格式异常"
        return True, text.strip(), ""
    except urllib.error.HTTPError as e:
        return False, "", f"STT 请求失败 (HTTP {e.code})"
    except Exception as e:
        return False, "", f"STT 连接异常: {e}"


def sb_request(method: str, path: str, payload: dict = None, timeout: int = 45):
    if not SPEECHBRAIN_URL or not SPEECHBRAIN_TOKEN:
        raise RuntimeError("SpeechBrain 服务未配置")
    url = SPEECHBRAIN_URL + path
    headers = {
        "Accept": "application/json",
        "Authorization": f"Bearer {SPEECHBRAIN_TOKEN}",
    }
    data = None
    if payload is not None:
        data = json.dumps(payload).encode("utf-8")
        headers["Content-Type"] = "application/json"
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            raw = resp.read().decode("utf-8")
            return resp.status, json.loads(raw) if raw else {}
    except urllib.error.HTTPError as e:
        raw = e.read().decode("utf-8", errors="replace")
        try:
            err_body = json.loads(raw)
        except Exception:
            err_body = {"error": raw[:300]}
        return e.code, err_body


def get_speechbrain_status():
    res = {
        "configured": bool(SPEECHBRAIN_URL and SPEECHBRAIN_TOKEN),
        "subject_id": SPEECHBRAIN_SUBJECT_ID,
        "display_name": SPEECHBRAIN_DISPLAY_NAME,
        "threshold": SPEECHBRAIN_THRESHOLD,
        "speechbrain_ready": False,
        "enrolled": False,
        "credential_count": 0,
        "latest_credential": None,
        "error": "",
    }
    if not res["configured"]:
        res["error"] = "SpeechBrain 令牌未配置"
        return res
    try:
        code, health = sb_request("GET", "/api/health", timeout=20)
        if code == 200:
            sb_info = health.get("speechbrain") or {}
            res["speechbrain_ready"] = bool(sb_info.get("ready"))
        dcode, dash = sb_request("GET", "/api/dashboard", timeout=25)
        if dcode == 200 and isinstance(dash, dict):
            creds = [
                c for c in (dash.get("credentials") or [])
                if c.get("subject_id") == SPEECHBRAIN_SUBJECT_ID
                and c.get("provider_id") == "speechbrain"
                and c.get("status") == "active"
            ]
            res["credential_count"] = len(creds)
            res["enrolled"] = len(creds) > 0
            if creds:
                latest = sorted(creds, key=lambda x: x.get("enrolled_at") or "", reverse=True)[0]
                res["latest_credential"] = {
                    "id": latest.get("id"),
                    "enrolled_at": latest.get("enrolled_at"),
                    "model_version": latest.get("model_version"),
                }
        else:
            res["error"] = dash.get("error") or f"Dashboard HTTP {dcode}"
    except Exception as e:
        res["error"] = f"无法连接 SpeechBrain: {e}"
    return res


def enroll_speechbrain(wav_bytes: bytes, duration: float):
    if duration < 3.0:
        return False, {"error": f"声纹登记录音需至少 3 秒，当前 {duration:.1f} 秒，请慢速清晰朗读一段话。"}
    if duration > 30.0:
        return False, {"error": f"录音时长不能超过 30 秒，当前 {duration:.1f} 秒。"}
    sc, sb_sub = sb_request("POST", "/api/subjects", {
        "subjectId": SPEECHBRAIN_SUBJECT_ID,
        "displayName": SPEECHBRAIN_DISPLAY_NAME,
    })
    if sc not in (200, 201):
        return False, {"error": sb_sub.get("error") or f"创建声纹主体失败 (HTTP {sc})"}

    cc, sb_con = sb_request("POST", "/api/consents", {
        "subjectId": SPEECHBRAIN_SUBJECT_ID,
        "displayName": SPEECHBRAIN_DISPLAY_NAME,
        "purpose": "voice_authentication",
        "providerId": "speechbrain",
        "policyVersion": "vincham-port-v1",
        "confirmation": True,
    })
    if cc not in (200, 201) or not sb_con.get("id"):
        return False, {"error": sb_con.get("error") or f"创建声纹同意书失败 (HTTP {cc})"}
    consent_id = sb_con["id"]

    ec, sb_enr = sb_request("POST", "/api/enroll", {
        "subjectId": SPEECHBRAIN_SUBJECT_ID,
        "displayName": SPEECHBRAIN_DISPLAY_NAME,
        "consentId": consent_id,
        "providerId": "speechbrain",
        "audioBase64": base64.b64encode(wav_bytes).decode("ascii"),
        "filename": "port-enroll.wav",
    }, timeout=90)
    if ec not in (200, 201):
        return False, {"error": sb_enr.get("error") or f"SpeechBrain 声纹登记失败 (HTTP {ec})"}
    cred = sb_enr.get("credential") or {}
    with _db_lock:
        conn = get_db()
        conn.execute(
            """
            INSERT INTO voiceprint_meta (subject_id, display_name, consent_id, credential_id, enrolled_at, last_check_at)
            VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(subject_id) DO UPDATE SET
                display_name=excluded.display_name,
                consent_id=excluded.consent_id,
                credential_id=excluded.credential_id,
                enrolled_at=excluded.enrolled_at,
                last_check_at=excluded.last_check_at
            """,
            (
                SPEECHBRAIN_SUBJECT_ID,
                SPEECHBRAIN_DISPLAY_NAME,
                consent_id,
                str(cred.get("id") or ""),
                int(time.time()),
                int(time.time()),
            ),
        )
        conn.commit()
        conn.close()
    return True, {"credential": cred, "duration": round(duration, 2)}


def verify_speechbrain(wav_bytes: bytes, duration: float):
    if not SPEECHBRAIN_URL or not SPEECHBRAIN_TOKEN:
        return False, None, "speechbrain_not_configured", "SpeechBrain 服务未配置"
    if duration < 3.0:
        return False, None, "audio_too_short", f"声纹校验需至少 3.0 秒录音（当前 {duration:.1f} 秒），请放慢语速朗读验证码"
    if duration > 30.0:
        return False, None, "audio_too_long", f"录音超过 30 秒上限（当前 {duration:.1f} 秒）"

    call_id = None
    try:
        nonce = secrets.token_hex(6)
        cc, call_body = sb_request("POST", "/api/calls", {
            "subjectId": SPEECHBRAIN_SUBJECT_ID,
            "displayName": SPEECHBRAIN_DISPLAY_NAME,
            "roomId": f"vincham-port-{nonce}",
            "taskId": f"port-verify-{nonce}",
            "targetUserId": SPEECHBRAIN_SUBJECT_ID,
        }, timeout=25)
        if cc not in (200, 201) or not call_body.get("id"):
            return False, None, "speechbrain_call_failed", call_body.get("error") or f"无法发起声纹核验会话 (HTTP {cc})"
        call_id = call_body["id"]

        vc, vbody = sb_request("POST", f"/api/calls/{call_id}/verify", {
            "audioBase64": base64.b64encode(wav_bytes).decode("ascii"),
            "filename": "port-verify.wav",
            "providerIds": ["speechbrain"],
            "threshold": SPEECHBRAIN_THRESHOLD,
        }, timeout=90)
        if vc not in (200, 202):
            return False, None, "speechbrain_verify_error", vbody.get("error") or f"SpeechBrain 核验失败 (HTTP {vc})"
        results = vbody.get("results") or []
        item = next((r for r in results if r.get("providerId") == "speechbrain"), None)
        if not item:
            return False, None, "speechbrain_no_result", "SpeechBrain 未返回比对结果"
        status = item.get("status")
        if status == "missing_credential":
            return False, None, "voiceprint_not_enrolled", "尚未登记声纹，请先在上方「声纹登记」录入至少 3 秒本人声音"
        if status in ("incompatible_template", "missing_private_template"):
            return False, None, status, "声纹模板不可用，请重新登记声纹"
        if status != "completed":
            return False, None, str(status), f"SpeechBrain 返回异常状态: {status}"
        ver = item.get("verification") or {}
        score = ver.get("score")
        decision = str(ver.get("decision") or ver.get("verdict") or "").lower()
        matched = bool(ver.get("matched")) if "matched" in ver else (decision in ("match", "matched", "pass", "passed", "verified"))
        if not matched and score is not None and isinstance(score, (int, float)):
            # Check raw verdict fields if SoundTitle uses verdict/score
            if decision == "" and score >= SPEECHBRAIN_THRESHOLD:
                matched = True
        if matched:
            return True, score, "voiceprint_matched", f"声纹通过（得分 {score}）"
        return False, score, "voiceprint_mismatch", f"声纹未通过（得分 {score}，阈值 {SPEECHBRAIN_THRESHOLD}）"
    except Exception as e:
        return False, None, "speechbrain_exception", f"SpeechBrain 调用异常: {e}"
    finally:
        if call_id:
            try:
                sb_request("POST", f"/api/calls/{call_id}/stop", {}, timeout=10)
            except Exception:
                pass



def verify_speechbrain_detailed(wav_bytes: bytes, duration: float):
    """Returns (ok, score, code, reason, meta) where meta has model_version, threshold, subject_id, pad_result, pad_flagged, already_enrolled."""
    meta = {
        "model_version": "speechbrain/spkrec-ecapa-voxceleb/chunk-1s-mean-v1",
        "threshold": SPEECHBRAIN_THRESHOLD,
        "subject_id": SPEECHBRAIN_SUBJECT_ID,
        "pad_result": "unavailable",
        "pad_flagged": False,
        "already_enrolled": False,
    }
    if not SPEECHBRAIN_URL or not SPEECHBRAIN_TOKEN:
        return False, None, "speechbrain_not_configured", "SpeechBrain 服务未配置", meta
    if duration < 3.0:
        return False, None, "audio_too_short", f"声纹校验需至少 3.0 秒录音（当前 {duration:.1f} 秒），请放慢语速朗读验证码", meta
    if duration > 30.0:
        return False, None, "audio_too_long", f"录音超过 30 秒上限（当前 {duration:.1f} 秒）", meta

    call_id = None
    try:
        nonce = secrets.token_hex(6)
        cc, call_body = sb_request("POST", "/api/calls", {
            "subjectId": SPEECHBRAIN_SUBJECT_ID,
            "displayName": SPEECHBRAIN_DISPLAY_NAME,
            "roomId": f"vincham-port-{nonce}",
            "taskId": f"port-verify-{nonce}",
            "targetUserId": SPEECHBRAIN_SUBJECT_ID,
        }, timeout=25)
        if cc not in (200, 201) or not call_body.get("id"):
            return False, None, "speechbrain_call_failed", call_body.get("error") or f"无法发起声纹核验会话 (HTTP {cc})", meta
        call_id = call_body["id"]

        vc, vbody = sb_request("POST", f"/api/calls/{call_id}/verify", {
            "audioBase64": base64.b64encode(wav_bytes).decode("ascii"),
            "filename": "port-verify.wav",
            "providerIds": ["speechbrain"],
            "threshold": SPEECHBRAIN_THRESHOLD,
        }, timeout=90)
        if vc not in (200, 202):
            return False, None, "speechbrain_verify_error", vbody.get("error") or f"SpeechBrain 核验失败 (HTTP {vc})", meta
        results = vbody.get("results") or []
        item = next((r for r in results if r.get("providerId") == "speechbrain"), None)
        if not item:
            return False, None, "speechbrain_no_result", "SpeechBrain 未返回比对结果", meta
        status = item.get("status")
        if status == "missing_credential":
            return False, None, "voiceprint_not_enrolled", "尚未登记声纹，请先在上方「声纹登记」录入至少 3 秒本人声音", meta
        if status in ("incompatible_template", "missing_private_template"):
            return False, None, status, "声纹模板不可用，请重新登记声纹", meta
        if status != "completed":
            return False, None, str(status), f"SpeechBrain 返回异常状态: {status}", meta

        meta["already_enrolled"] = True
        ver = item.get("verification") or {}
        score = ver.get("score")
        raw_meta = ver.get("metadata") or {}
        if not raw_meta and ver.get("metadata_json"):
            try:
                raw_meta = json.loads(ver["metadata_json"])
            except Exception:
                raw_meta = {}
        if raw_meta.get("model"):
            meta["model_version"] = str(raw_meta["model"])
        elif ver.get("model_version"):
            meta["model_version"] = str(ver["model_version"])
        if "antiSpoofing" in raw_meta:
            if not raw_meta.get("antiSpoofing"):
                meta["pad_result"] = "unavailable"
            else:
                spoof = bool(raw_meta.get("spoofDetected") or raw_meta.get("padFlagged"))
                meta["pad_flagged"] = spoof
                meta["pad_result"] = "flagged" if spoof else "passed"
        elif "pad" in ver:
            pad = ver.get("pad") or {}
            spoof = bool(pad.get("flagged") or pad.get("spoof"))
            meta["pad_flagged"] = spoof
            meta["pad_result"] = "flagged" if spoof else "passed"

        decision = str(ver.get("decision") or ver.get("verdict") or "").lower()
        matched = bool(ver.get("matched")) if "matched" in ver else (decision in ("match", "matched", "pass", "passed", "verified"))
        if not matched and score is not None and isinstance(score, (int, float)):
            if decision == "" and score >= SPEECHBRAIN_THRESHOLD:
                matched = True
        if matched and not meta["pad_flagged"]:
            return True, score, "voiceprint_matched", f"声纹通过（得分 {score}）", meta
        if meta["pad_flagged"]:
            return False, score, "pad_flagged", "活体/防伪检测未通过", meta
        return False, score, "voiceprint_mismatch", f"声纹未通过（得分 {score}，阈值 {SPEECHBRAIN_THRESHOLD}）", meta
    except Exception as e:
        return False, None, "speechbrain_exception", f"SpeechBrain 调用异常: {e}", meta
    finally:
        if call_id:
            try:
                sb_request("POST", f"/api/calls/{call_id}/stop", {}, timeout=10)
            except Exception:
                pass


def maybe_auto_enroll(wav_bytes: bytes, duration: float, audio_sha256: str, *, code_ok: bool, vp_ok: bool, vp_score, vp_meta: dict, stepup_pending: bool, source: str, user_id: str) -> dict:
    eligible, reason = ps.check_auto_enroll_eligibility(
        code_ok=code_ok,
        vp_ok=vp_ok,
        already_enrolled=bool(vp_meta.get("already_enrolled")),
        vp_score=vp_score,
        threshold=float(vp_meta.get("threshold") or SPEECHBRAIN_THRESHOLD),
        pad_flagged=bool(vp_meta.get("pad_flagged")),
        duration=duration,
        stepup_pending=stepup_pending,
    )
    if not eligible:
        return {"enrolled": False, "reason": reason}
    ok, info = enroll_speechbrain(wav_bytes, duration)
    cred_id = str((info.get("credential") or {}).get("id") or "")
    rot_info = {}
    if ok:
        with _db_lock:
            conn = get_db()
            rot_info = ps.record_and_rotate_sample(
                conn,
                subject_id=SPEECHBRAIN_SUBJECT_ID,
                credential_id=cred_id,
                audio_sha256=audio_sha256,
                score=float(vp_score or 0.0),
                duration=duration,
                source=source,
            )
            ps.append_audit_chain(
                conn,
                HMAC_SECRET,
                event_type="voiceprint.auto_enroll",
                actor=user_id,
                outcome="enrolled",
                payload={
                    "user_id": user_id,
                    "entry_id": "",
                    "source": source,
                    "audio_sha256": audio_sha256,
                    "transcript": "",
                    "code_matched": True,
                    "voiceprint_score": vp_score,
                    "voiceprint_threshold": vp_meta.get("threshold", SPEECHBRAIN_THRESHOLD),
                    "voiceprint_model_version": vp_meta.get("model_version", ""),
                    "subject_id": SPEECHBRAIN_SUBJECT_ID,
                    "pad_result": vp_meta.get("pad_result", "unavailable"),
                    "decision": "enrolled",
                    "fed_into_enrolment": True,
                    "credential_id": cred_id,
                    "sample_rotation": rot_info,
                },
            )
            conn.close()
        for old_cid in rot_info.get("rotated_credential_ids") or []:
            try:
                sb_request("DELETE", f"/api/credentials/{old_cid}", timeout=10)
            except Exception:
                pass
    log_audit("voiceprint.auto_enroll", ok, {"reason": reason, "credential_id": cred_id, "rotation": rot_info, "error": info.get("error", "")})
    return {"enrolled": ok, "reason": "enrolled" if ok else info.get("error", "enroll_failed"), "credential_id": cred_id, "rotation": rot_info}


# ---- Gate voice lock: /api/lock/verify -------------------------------------
# Rate limit: at most LOCK_VERIFY_MAX_PER_WINDOW requests per window per session
# (falls back to client address). In-memory; resets on restart.
LOCK_VERIFY_WINDOW_SEC = 60
LOCK_VERIFY_MAX_PER_WINDOW = 10
_lock_verify_hits = {}
_lock_verify_lock = threading.Lock()

_VP_UNAVAILABLE_CODES = {
    "speechbrain_not_configured",
    "speechbrain_call_failed",
    "speechbrain_verify_error",
    "speechbrain_no_result",
    "speechbrain_exception",
    "voiceprint_not_enrolled",
    "incompatible_template",
    "missing_private_template",
    "audio_too_short",
    "audio_too_long",
}


def lock_verify_rate_limited(key: str, now: float = None) -> bool:
    now = time.time() if now is None else now
    with _lock_verify_lock:
        hits = [t for t in _lock_verify_hits.get(key, []) if now - t < LOCK_VERIFY_WINDOW_SEC]
        if len(hits) >= LOCK_VERIFY_MAX_PER_WINDOW:
            _lock_verify_hits[key] = hits
            return True
        hits.append(now)
        _lock_verify_hits[key] = hits
        if len(_lock_verify_hits) > 5000:
            for k in [k for k, v in _lock_verify_hits.items() if not v or now - v[-1] > LOCK_VERIFY_WINDOW_SEC]:
                _lock_verify_hits.pop(k, None)
        return False


def classify_voiceprint(vp_ok: bool, vp_code: str, pad_flagged: bool) -> str:
    """matched | mismatched | unavailable. Never reports matched unless vp_ok."""
    if pad_flagged or vp_code == "pad_flagged":
        return "mismatched"
    if vp_ok:
        return "matched"
    if vp_code == "voiceprint_mismatch":
        return "mismatched"
    if vp_code in _VP_UNAVAILABLE_CODES or not vp_code:
        return "unavailable"
    # Unknown non-success status from the voiceprint service: treat as not checked.
    return "unavailable"


def transcript_fingerprint(text: str) -> str:
    """Keyed hash of the transcript so the audit chain binds it without storing plaintext."""
    norm = re.sub(r"\s+", "", (text or "")).lower()
    return hmac.new(HMAC_SECRET.encode("utf-8"), ("gate-lock-transcript:" + norm).encode("utf-8"), hashlib.sha256).hexdigest()


def parse_multipart(ctype: str, raw: bytes):
    msg = BytesParser(policy=default).parsebytes(
        b"Content-Type: " + ctype.encode("utf-8") + b"\r\nMIME-Version: 1.0\r\n\r\n" + raw
    )
    fields = {}
    files = {}
    for part in msg.iter_parts():
        name = part.get_param("name", header="content-disposition")
        if not name:
            continue
        filename = part.get_filename()
        payload = part.get_payload(decode=True) or b""
        if filename is not None or name == "audio":
            files[name] = (filename or "audio.webm", payload, part.get_content_type())
        else:
            fields[name] = payload.decode("utf-8", errors="replace").strip()
    return fields, files


def serialize_entry(row):
    return {
        "id": row["id"],
        "name": row["name"],
        "category": row["category"],
        "target_url": row["target_url"],
        "callback_url": row["callback_url"],
        "mode": row["mode"],
        "has_totp_secret": bool(row["totp_secret"]),
        "totp_issuer": row["totp_issuer"],
        "totp_account": row["totp_account"],
        "created_at": row["created_at"],
        "updated_at": row["updated_at"],
    }


def validate_url(url: str, allow_relative: bool = True) -> str:
    u = (url or "").strip()
    if not u:
        return ""
    if allow_relative and u.startswith("/"):
        return u
    parsed = urllib.parse.urlparse(u)
    if parsed.scheme not in ("http", "https") or not parsed.netloc:
        raise ValueError("URL 必须以 http://、https:// 或 / 开头")
    host = (parsed.hostname or "").lower()
    if re.match(r"^(127\.|localhost$|0\.0\.0\.0$|10\.|192\.168\.|169\.254\.|172\.(1[6-9]|2\d|3[0-1])\.)", host):
        raise ValueError("不允许指向内网或本机地址")
    return u


class PortHandler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        pass

    def _send_json(self, code: int, body: dict, extra_headers: dict = None):
        raw = json.dumps(body, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        if extra_headers:
            for k, v in extra_headers.items():
                self.send_header(k, v)
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def _send_html(self, filename: str):
        path = os.path.join(STATIC_DIR, filename)
        if not os.path.isfile(path):
            return self._send_json(404, {"ok": False, "error": "not_found"})
        with open(path, "rb") as f:
            raw = f.read()
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def _read_body(self, max_bytes: int = 12 * 1024 * 1024) -> bytes:
        length = int(self.headers.get("Content-Length") or "0")
        if length > max_bytes:
            raise ValueError("payload_too_large")
        return self.rfile.read(length) if length > 0 else b""

    def _read_json(self) -> dict:
        raw = self._read_body(2 * 1024 * 1024)
        if not raw:
            return {}
        data = json.loads(raw.decode("utf-8"))
        if not isinstance(data, dict):
            raise ValueError("invalid_json")
        return data

    def _is_authenticated(self) -> bool:
        if not ACCESS_TOKEN:
            return False
        auth = self.headers.get("Authorization") or ""
        if auth.startswith("Bearer "):
            provided = auth[7:].strip()
            if hmac.compare_digest(provided, ACCESS_TOKEN):
                return True
            hub_tok = _read_gate_hub_token()
            if hub_tok and hmac.compare_digest(provided, hub_tok):
                return True
            sdata = verify_signed(provided)
            if sdata and sdata.get("typ") == "session":
                return True
        cookie_hdr = self.headers.get("Cookie") or ""
        if cookie_hdr:
            c = SimpleCookie()
            try:
                c.load(cookie_hdr)
                if SESSION_COOKIE in c:
                    tok = c[SESSION_COOKIE].value
                    data = verify_signed(tok)
                    if data and data.get("typ") == "session":
                        return True
            except Exception:
                pass
        return False

    def _require_auth(self) -> bool:
        if self._is_authenticated():
            return True
        self._send_json(401, {"ok": False, "error": "unauthorized", "message": "请先使用访问口令登录 Vincham Port"})
        return False

    def _norm_path(self) -> str:
        p = urllib.parse.urlparse(self.path).path
        if p == "/port":
            return "/"
        if p.startswith("/port/"):
            p = p[5:]
        return p.rstrip("/") or "/"

    def do_GET(self):
        path = self._norm_path()
        if path in ("/healthz", "/api/healthz"):
            return self._send_json(200, {
                "ok": True,
                "service": "vincham-port",
                "stt_configured": bool(STT_URL and STT_TOKEN),
                "speechbrain_configured": bool(SPEECHBRAIN_URL and SPEECHBRAIN_TOKEN),
            })
        if path == "/api/otp/pending":
            if not self._require_auth():
                return
            code, res = port_otp.pending(get_db, HMAC_SECRET)
            return self._send_json(code, res)

        if path == "/api/otp/latest":
            if not self._require_auth():
                return
            grant = (self.headers.get("X-Unlock-Grant") or "").strip()
            if not grant:
                q = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query)
                grant = (q.get("unlock_grant") or [""])[0].strip()
            code, res = port_otp.latest(get_db, HMAC_SECRET, grant, verify_signed)
            return self._send_json(code, res)

        if path == "/":
            return self._send_html("index.html")
        if path == "/demo-target":
            return self._send_html("demo_target.html")
        if path == "/api/auth/status":
            return self._send_json(200, {"ok": True, "authenticated": self._is_authenticated()})

        if not self._require_auth():
            return

        if path == "/api/entries":
            with _db_lock:
                conn = get_db()
                rows = conn.execute("SELECT * FROM entries ORDER BY created_at DESC").fetchall()
                conn.close()
            return self._send_json(200, {"ok": True, "entries": [serialize_entry(r) for r in rows]})

        m = re.match(r"^/api/entries/([a-zA-Z0-9_-]+)/code$", path)
        if m:
            eid = m.group(1)
            with _db_lock:
                conn = get_db()
                row = conn.execute("SELECT * FROM entries WHERE id = ?", (eid,)).fetchone()
                if not row:
                    conn.close()
                    return self._send_json(404, {"ok": False, "error": "entry_not_found"})
                if row["mode"] == "totp":
                    conn.close()
                    code, rem = totp_code(row["totp_secret"])
                    return self._send_json(200, {
                        "ok": True,
                        "mode": "totp",
                        "code": code,
                        "remaining_seconds": rem,
                        "period": 30,
                    })
                now = int(time.time())
                ch = conn.execute(
                    "SELECT * FROM challenges WHERE entry_id = ? AND used = 0 AND expires_at > ? ORDER BY created_at DESC LIMIT 1",
                    (eid, now),
                ).fetchone()
                conn.close()
                if not ch:
                    return self._send_json(200, {"ok": True, "mode": "challenge", "code": None, "remaining_seconds": 0})
                return self._send_json(200, {
                    "ok": True,
                    "mode": "challenge",
                    "challenge_id": ch["id"],
                    "code": ch["code"],
                    "remaining_seconds": max(0, ch["expires_at"] - now),
                    "period": CHALLENGE_TTL,
                })

        if path == "/api/voiceprint/status":
            return self._send_json(200, {"ok": True, **get_speechbrain_status()})


        if path == "/api/audit/chain":
            with _db_lock:
                conn = get_db()
                rows = conn.execute("SELECT * FROM audit_chain ORDER BY seq DESC LIMIT 50").fetchall()
                conn.close()
            items = []
            for r in rows:
                try:
                    pl = json.loads(r["payload_json"]) if r["payload_json"] else {}
                except Exception:
                    pl = {}
                items.append({
                    "seq": r["seq"],
                    "event_id": r["event_id"],
                    "event_type": r["event_type"],
                    "actor": r["actor"],
                    "outcome": r["outcome"],
                    "timestamp_ms": r["timestamp_ms"],
                    "prev_hash": r["prev_hash"],
                    "payload_sha256": r["payload_sha256"],
                    "record_hash": r["record_hash"],
                    "record_hmac": r["record_hmac"],
                    "payload": pl,
                })
            return self._send_json(200, {"ok": True, "records": items})

        if path == "/api/audit/verify-chain":
            with _db_lock:
                conn = get_db()
                res = ps.verify_audit_chain(conn, HMAC_SECRET)
                conn.close()
            return self._send_json(200, {"ok": True, **res})

        if path == "/api/key/status":
            with _db_lock:
                conn = get_db()
                status = ps.compute_green_key_status(
                    conn, HMAC_SECRET, user_id=ps.DEFAULT_USER_ID, subject_id=SPEECHBRAIN_SUBJECT_ID
                )
                conn.close()
            return self._send_json(200, {"ok": True, **status})

        if path == "/api/behavioural/config":
            return self._send_json(200, {
                "ok": True,
                "drift_config": ps.DRIFT_CONFIG,
                "reenroll_margin": ps.REENROLL_MARGIN,
                "max_voiceprint_samples": ps.MAX_VOICEPRINT_SAMPLES,
                "default_user_id": ps.DEFAULT_USER_ID,
            })

        if path == "/api/lock/passphrase":
            rec = get_lock_verifier()
            if not rec:
                return self._send_json(200, {"ok": True, "configured": False})
            return self._send_json(200, {
                "ok": True,
                "configured": True,
                "phrase_length": int(rec["phrase_length"]),
                "fuzzy_threshold": float(rec["fuzzy_threshold"]),
                "iterations": int(rec["iterations"]),
                "updated_at": rec["updated_at"],
            })

        if path == "/api/audit":
            with _db_lock:
                conn = get_db()
                rows = conn.execute("SELECT * FROM audit_logs ORDER BY id DESC LIMIT 30").fetchall()
                conn.close()
            logs = []
            for r in rows:
                try:
                    det = json.loads(r["detail"])
                except Exception:
                    det = r["detail"]
                logs.append({"id": r["id"], "ts": r["ts"], "action": r["action"], "entry_id": r["entry_id"], "ok": bool(r["ok"]), "detail": det})
            return self._send_json(200, {"ok": True, "logs": logs})

        return self._send_json(404, {"ok": False, "error": "not_found"})

    def do_POST(self):
        path = self._norm_path()
        try:
            if path == "/api/otp/ingest":
                auth = self.headers.get("Authorization") or ""
                provided = auth[7:].strip() if auth.startswith("Bearer ") else ""
                if not port_otp.ingest_token_ok(provided):
                    return self._send_json(401, {"ok": False, "error": "unauthorized", "message": "缺少或无效的验证码写入令牌"})
                if port_otp.rate_limited(get_db):
                    return self._send_json(429, {"ok": False, "error": "rate_limited", "message": "请求过于频繁"})
                try:
                    length = int(self.headers.get("Content-Length") or "0")
                except ValueError:
                    length = 0
                if length > port_otp.MAX_BODY:
                    # drain nothing; reject oversized input outright
                    return self._send_json(400, {"ok": False, "error": "full_text_forbidden", "message": "请求体过大：只接受 {code, sender_label, received_at}"})
                raw = self.rfile.read(length) if length > 0 else b""
                fields, err = port_otp.validate_ingest_body(raw)
                if err:
                    return self._send_json(err[0], {"ok": False, "error": err[1], "message": err[2]})
                port_otp.purge_expired(get_db, HMAC_SECRET)
                try:
                    code, res = port_otp.ingest(get_db, HMAC_SECRET, fields)
                except RuntimeError:
                    return self._send_json(503, {"ok": False, "error": "otp_key_unavailable"})
                return self._send_json(code, res)

            if path == "/api/auth/login":
                body = self._read_json()
                passcode = str(body.get("passcode") or body.get("token") or "").strip()
                if not ACCESS_TOKEN or not passcode or not hmac.compare_digest(passcode, ACCESS_TOKEN):
                    log_audit("auth.login", False, {"reason": "invalid_passcode"})
                    return self._send_json(401, {"ok": False, "error": "invalid_passcode", "message": "访问口令不正确"})
                now = int(time.time())
                tok = sign_payload({"typ": "session", "iat": now, "exp": now + SESSION_TTL, "jti": secrets.token_hex(8)})
                cookie_val = f"{SESSION_COOKIE}={tok}; Path=/port; HttpOnly; Secure; SameSite=Lax; Max-Age={SESSION_TTL}"
                log_audit("auth.login", True, {"method": "passcode"})
                return self._send_json(200, {"ok": True, "authenticated": True, "session_token": tok, "expires_at": now + SESSION_TTL}, {"Set-Cookie": cookie_val})

            if path == "/api/auth/logout":
                cookie_val = f"{SESSION_COOKIE}=; Path=/port; HttpOnly; Secure; SameSite=Lax; Max-Age=0"
                return self._send_json(200, {"ok": True, "authenticated": False}, {"Set-Cookie": cookie_val})

            if path == "/api/pass/consume":
                body = self._read_json()
                pass_token = str(body.get("pass_token") or "").strip()
                payload = verify_signed(pass_token)
                if not payload or payload.get("typ") != "port_pass":
                    log_audit("pass.consume", False, {"reason": "invalid_or_expired_signature"})
                    return self._send_json(401, {"ok": False, "error": "invalid_pass", "message": "一次性通行证无效或已过期"})
                tid = str(payload.get("tid") or "")
                now = int(time.time())
                with _db_lock:
                    conn = get_db()
                    row = conn.execute("SELECT * FROM passes WHERE token_id = ?", (tid,)).fetchone()
                    if not row:
                        conn.close()
                        return self._send_json(404, {"ok": False, "error": "pass_not_found", "message": "通行证不存在"})
                    if row["used"]:
                        replayed_eid = row["entry_id"]
                        conn.close()
                        replayed = True
                    else:
                        replayed = False
                if replayed:
                    log_audit("pass.consume", False, {"reason": "replay", "tid": tid}, replayed_eid)
                    return self._send_json(409, {"ok": False, "error": "pass_replayed", "message": "该通行证已被使用（防重放拦截）"})
                with _db_lock:
                    conn = get_db()
                    row = conn.execute("SELECT * FROM passes WHERE token_id = ?", (tid,)).fetchone()
                    if row["expires_at"] < now:
                        conn.close()
                        return self._send_json(410, {"ok": False, "error": "pass_expired", "message": "通行证已超时"})
                    conn.execute("UPDATE passes SET used = 1 WHERE token_id = ?", (tid,))
                    entry = conn.execute("SELECT name, category FROM entries WHERE id = ?", (row["entry_id"],)).fetchone()
                    conn.commit()
                    conn.close()
                log_audit("pass.consume", True, {"tid": tid}, row["entry_id"])
                return self._send_json(200, {
                    "ok": True,
                    "entry_id": row["entry_id"],
                    "entry_name": entry["name"] if entry else row["entry_id"],
                    "code": row["code"],
                    "target_url": row["target_url"],
                    "stt_text": row["stt_text"],
                    "voice_score": row["voice_score"],
                    "verified_at": row["created_at"],
                })

            if not self._require_auth():
                return

            if path == "/api/entries":
                body = self._read_json()
                name = str(body.get("name") or "").strip()
                category = str(body.get("category") or "app").strip().lower()
                target_url = validate_url(str(body.get("target_url") or ""), allow_relative=True)
                callback_url = validate_url(str(body.get("callback_url") or ""), allow_relative=False) if body.get("callback_url") else ""
                mode = str(body.get("mode") or "totp").strip().lower()
                if not name or not target_url:
                    return self._send_json(400, {"ok": False, "error": "missing_fields", "message": "名称和目标网址为必填项"})
                if category not in ALLOWED_CATEGORIES:
                    return self._send_json(400, {"ok": False, "error": "invalid_category", "message": "不支持的分类"})
                if mode not in ALLOWED_MODES:
                    return self._send_json(400, {"ok": False, "error": "invalid_mode", "message": "模式仅支持 totp 或 challenge"})
                secret_b32, issuer, account = "", "", ""
                if mode == "totp":
                    raw_secret = str(body.get("totp_secret") or body.get("otpauth_uri") or "").strip()
                    secret_b32, issuer, account = parse_totp_input(raw_secret)
                eid = "ent_" + secrets.token_hex(6)
                now = int(time.time())
                with _db_lock:
                    conn = get_db()
                    conn.execute(
                        """
                        INSERT INTO entries (id, name, category, target_url, callback_url, mode, totp_secret, totp_issuer, totp_account, created_at, updated_at)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                        """,
                        (eid, name, category, target_url, callback_url, mode, secret_b32, issuer, account, now, now),
                    )
                    row = conn.execute("SELECT * FROM entries WHERE id = ?", (eid,)).fetchone()
                    conn.commit()
                    conn.close()
                log_audit("entry.create", True, {"name": name, "mode": mode, "category": category}, eid)
                return self._send_json(201, {"ok": True, "entry": serialize_entry(row)})

            m_ch = re.match(r"^/api/entries/([a-zA-Z0-9_-]+)/challenge$", path)
            if m_ch:
                eid = m_ch.group(1)
                with _db_lock:
                    conn = get_db()
                    row = conn.execute("SELECT * FROM entries WHERE id = ?", (eid,)).fetchone()
                    if not row:
                        conn.close()
                        return self._send_json(404, {"ok": False, "error": "entry_not_found"})
                    now = int(time.time())
                    code = f"{secrets.randbelow(1000000):06d}"
                    cid = "ch_" + secrets.token_hex(8)
                    conn.execute("UPDATE challenges SET used = 1 WHERE entry_id = ? AND used = 0", (eid,))
                    conn.execute(
                        "INSERT INTO challenges (id, entry_id, code, expires_at, used, created_at) VALUES (?, ?, ?, ?, 0, ?)",
                        (cid, eid, code, now + CHALLENGE_TTL, now),
                    )
                    conn.commit()
                    conn.close()
                log_audit("challenge.issue", True, {"challenge_id": cid}, eid)
                return self._send_json(201, {
                    "ok": True,
                    "challenge_id": cid,
                    "code": code,
                    "remaining_seconds": CHALLENGE_TTL,
                    "period": CHALLENGE_TTL,
                })

            if path == "/api/voiceprint/enroll":
                ctype = self.headers.get("Content-Type") or ""
                raw = self._read_body(12 * 1024 * 1024)
                audio_bytes = raw
                suffix = ".webm"
                if "multipart/form-data" in ctype:
                    _, files = parse_multipart(ctype, raw)
                    if "audio" not in files:
                        return self._send_json(400, {"ok": False, "error": "missing_audio", "message": "缺少录音文件"})
                    fname, audio_bytes, fctype = files["audio"]
                    if fname.lower().endswith(".wav") or "wav" in (fctype or ""):
                        suffix = ".wav"
                elif "wav" in ctype:
                    suffix = ".wav"
                if not audio_bytes:
                    return self._send_json(400, {"ok": False, "error": "missing_audio", "message": "录音为空"})
                wav_bytes, duration = convert_to_pcm16_wav(audio_bytes, suffix)
                audio_sha256 = ps.sha256_hex(wav_bytes)
                ok, info = enroll_speechbrain(wav_bytes, duration)
                with _db_lock:
                    conn = get_db()
                    ps.append_audit_chain(
                        conn,
                        HMAC_SECRET,
                        event_type="voiceprint.enroll",
                        actor=ps.DEFAULT_USER_ID,
                        outcome="enrolled" if ok else "enroll_failed",
                        payload={
                            "user_id": ps.DEFAULT_USER_ID,
                            "entry_id": "",
                            "source": "manual_enroll",
                            "audio_sha256": audio_sha256,
                            "transcript": "",
                            "code_matched": False,
                            "voiceprint_score": None,
                            "voiceprint_threshold": SPEECHBRAIN_THRESHOLD,
                            "voiceprint_model_version": (info.get("credential") or {}).get("model_version", "speechbrain/spkrec-ecapa-voxceleb/chunk-1s-mean-v1"),
                            "subject_id": SPEECHBRAIN_SUBJECT_ID,
                            "pad_result": "unavailable",
                            "decision": "enrolled" if ok else "enroll_failed",
                            "fed_into_enrolment": bool(ok),
                        },
                    )
                    conn.close()
                log_audit("voiceprint.enroll", ok, {"duration": round(duration, 2), "audio_sha256": audio_sha256, "error": info.get("error", "")})
                if not ok:
                    return self._send_json(400, {"ok": False, **info})
                return self._send_json(201, {"ok": True, **info})


            if path == "/api/voiceprint/candidate":
                ctype = self.headers.get("Content-Type") or ""
                raw = self._read_body(12 * 1024 * 1024)
                if "multipart/form-data" not in ctype:
                    return self._send_json(400, {"ok": False, "error": "multipart_required"})
                fields, files = parse_multipart(ctype, raw)
                if "audio" not in files:
                    return self._send_json(400, {"ok": False, "error": "missing_audio"})
                fname, audio_bytes, fctype = files["audio"]
                device_id = (fields.get("device_id") or "").strip()[:80]
                source = (fields.get("source") or "voice_command").strip()[:48]
                user_id = (fields.get("user_id") or ps.DEFAULT_USER_ID).strip()[:120]
                suffix = ".wav" if (fname.lower().endswith(".wav") or "wav" in (fctype or "")) else ".webm"
                wav_bytes, duration = convert_to_pcm16_wav(audio_bytes, suffix)
                audio_sha256 = ps.sha256_hex(wav_bytes)
                with _db_lock:
                    conn = get_db()
                    vp_meta = conn.execute("SELECT consent_id FROM voiceprint_meta WHERE subject_id = ?", (SPEECHBRAIN_SUBJECT_ID,)).fetchone()
                    consent_ok = bool(vp_meta and (vp_meta["consent_id"] or "").strip())
                    ok, info = ps.store_candidate_sample(
                        conn,
                        user_id=user_id,
                        device_id=device_id,
                        source=source,
                        audio_sha256=audio_sha256,
                        audio_b64=base64.b64encode(wav_bytes).decode("ascii"),
                        duration=duration,
                        consent_granted=consent_ok,
                    )
                    conn.close()
                log_audit("voiceprint.candidate", ok, {"source": source, "device_id": device_id, "duration": round(duration, 2), **info})
                return self._send_json(201 if ok else 400, {"ok": ok, **info})

            if path == "/api/lock/passphrase":
                body = self._read_json()
                if "passphrase" in body or "plaintext" in body:
                    return self._send_json(400, {"ok": False, "error": "plaintext_forbidden", "message": "禁止上传明文口令，请仅上传加盐 PBKDF2 哈希"})
                salt_b64 = str(body.get("salt") or body.get("salt_b64") or "").strip()
                hash_b64 = str(body.get("hash") or body.get("hash_b64") or "").strip()
                iterations = int(body.get("iterations") or 60000)
                phrase_length = int(body.get("phrase_length") or 0)
                fuzzy_threshold = float(body.get("fuzzy_threshold") if body.get("fuzzy_threshold") is not None else 0.85)
                deletion_hashes = body.get("deletion_hashes") or []
                try:
                    salt_raw = base64.b64decode(salt_b64)
                    hash_raw = base64.b64decode(hash_b64)
                except Exception:
                    return self._send_json(400, {"ok": False, "error": "invalid_hash", "message": "salt 或 hash 不是有效的 Base64"})
                if len(salt_raw) < 16 or len(hash_raw) != 32:
                    return self._send_json(400, {"ok": False, "error": "invalid_hash_length", "message": "salt 至少 16 字节，hash 必须为 32 字节"})
                if not (1000 <= iterations <= 500000):
                    return self._send_json(400, {"ok": False, "error": "invalid_iterations", "message": "iterations 超出允许范围"})
                if phrase_length < 4:
                    return self._send_json(400, {"ok": False, "error": "phrase_too_short", "message": "口令长度至少 4 个字符"})
                if not (0.6 <= fuzzy_threshold <= 1.0):
                    return self._send_json(400, {"ok": False, "error": "invalid_threshold", "message": "fuzzy_threshold 须在 0.6 到 1.0 之间"})
                if not isinstance(deletion_hashes, list) or len(deletion_hashes) > 128:
                    return self._send_json(400, {"ok": False, "error": "invalid_deletion_hashes", "message": "deletion_hashes 格式无效"})
                clean_deletions = []
                for dh in deletion_hashes:
                    try:
                        raw_dh = base64.b64decode(str(dh))
                    except Exception:
                        return self._send_json(400, {"ok": False, "error": "invalid_deletion_hashes", "message": "deletion_hashes 包含无效项"})
                    if len(raw_dh) != 32:
                        return self._send_json(400, {"ok": False, "error": "invalid_deletion_hashes", "message": "deletion_hash 必须为 32 字节"})
                    clean_deletions.append(str(dh))
                ts = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
                with _db_lock:
                    conn = get_db()
                    conn.execute(
                        """
                        INSERT INTO gate_lock_verifier (id, salt_b64, hash_b64, iterations, deletion_hashes_json, phrase_length, fuzzy_threshold, updated_at)
                        VALUES (1, ?, ?, ?, ?, ?, ?, ?)
                        ON CONFLICT(id) DO UPDATE SET
                            salt_b64=excluded.salt_b64,
                            hash_b64=excluded.hash_b64,
                            iterations=excluded.iterations,
                            deletion_hashes_json=excluded.deletion_hashes_json,
                            phrase_length=excluded.phrase_length,
                            fuzzy_threshold=excluded.fuzzy_threshold,
                            updated_at=excluded.updated_at
                        """,
                        (salt_b64, hash_b64, iterations, json.dumps(clean_deletions), phrase_length, fuzzy_threshold, ts),
                    )
                    conn.commit()
                    chain_rec = ps.append_audit_chain(
                        conn,
                        HMAC_SECRET,
                        event_type="gate.lock.passphrase_set",
                        actor=ps.DEFAULT_USER_ID,
                        outcome="ok",
                        payload={"phrase_length": phrase_length, "fuzzy_threshold": fuzzy_threshold, "iterations": iterations},
                    )
                    conn.close()
                log_audit("gate.lock.passphrase_set", True, {"phrase_length": phrase_length, "chain_seq": chain_rec["seq"]})
                return self._send_json(200, {
                    "ok": True,
                    "configured": True,
                    "phrase_length": phrase_length,
                    "fuzzy_threshold": fuzzy_threshold,
                    "updated_at": ts,
                    "audit_seq": chain_rec["seq"],
                })

            if path == "/api/lock/verify":
                auth_hdr = self.headers.get("Authorization") or self.headers.get("Cookie") or ""
                rl_key = hashlib.sha256(auth_hdr.encode("utf-8")).hexdigest() if auth_hdr else (self.client_address[0] if self.client_address else "?")
                if lock_verify_rate_limited(rl_key):
                    return self._send_json(429, {"ok": False, "error": "rate_limited", "message": "请求过于频繁，请稍后再试"})
                ctype = self.headers.get("Content-Type") or ""
                raw = self._read_body(12 * 1024 * 1024)
                if "multipart/form-data" not in ctype:
                    return self._send_json(400, {"ok": False, "error": "multipart_required", "message": "请使用 multipart/form-data 上传录音"})
                fields, files = parse_multipart(ctype, raw)
                if "audio" not in files:
                    return self._send_json(400, {"ok": False, "error": "missing_audio", "message": "缺少录音数据"})
                fname, audio_bytes, fctype = files["audio"]
                if not audio_bytes:
                    return self._send_json(400, {"ok": False, "error": "empty_audio", "message": "录音为空"})
                purpose = (fields.get("purpose") or "unlock").strip()[:32]
                platform = (fields.get("platform") or "").strip()[:32]
                device_id = (fields.get("device_id") or "").strip()[:80]

                suffix = ".wav"
                fl = (fname or "").lower()
                if fl.endswith(".m4a") or "mp4" in (fctype or "") or "m4a" in (fctype or ""):
                    suffix = ".m4a"
                elif fl.endswith(".webm") or "webm" in (fctype or ""):
                    suffix = ".webm"
                elif fl.endswith(".aac"):
                    suffix = ".aac"
                try:
                    wav_bytes, duration = convert_to_pcm16_wav(audio_bytes, suffix)
                except Exception:
                    return self._send_json(400, {"ok": False, "error": "bad_audio", "message": "音频无法解析，请重新录音"})
                audio_sha256 = ps.sha256_hex(wav_bytes)

                stt_ok, stt_text, stt_err = call_stt(wav_bytes)
                if not stt_ok:
                    stt_text = ""
                vp_ok, vp_score, vp_code, vp_reason, vp_meta = verify_speechbrain_detailed(wav_bytes, duration)
                vp_status = classify_voiceprint(bool(vp_ok), str(vp_code or ""), bool(vp_meta.get("pad_flagged")))
                verifier = get_lock_verifier()
                passphrase_configured = verifier is not None
                passphrase_matched = False
                passphrase_similarity = 0.0
                if passphrase_configured and stt_ok and (stt_text or "").strip():
                    passphrase_matched, _exact, passphrase_similarity = verify_passphrase_against_record(stt_text, verifier)

                with _db_lock:
                    conn = get_db()
                    chain_rec = ps.append_audit_chain(
                        conn,
                        HMAC_SECRET,
                        event_type="gate.lock.verify",
                        actor=ps.DEFAULT_USER_ID,
                        outcome=vp_status,
                        payload={
                            "user_id": ps.DEFAULT_USER_ID,
                            "purpose": purpose,
                            "platform": platform,
                            "device_id": device_id,
                            "audio_sha256": audio_sha256,
                            "duration": round(duration, 2),
                            "stt_ok": bool(stt_ok),
                            "transcript_hmac_sha256": transcript_fingerprint(stt_text),
                            "transcript_chars": len(stt_text or ""),
                            "voiceprint_status": vp_status,
                            "voiceprint_code": vp_code,
                            "voiceprint_score": vp_score,
                            "voiceprint_threshold": vp_meta.get("threshold", SPEECHBRAIN_THRESHOLD),
                            "voiceprint_model_version": vp_meta.get("model_version", ""),
                            "subject_id": vp_meta.get("subject_id", SPEECHBRAIN_SUBJECT_ID),
                            "pad_result": vp_meta.get("pad_result", "unavailable"),
                            "passphrase_configured": passphrase_configured,
                            "passphrase_matched": passphrase_matched,
                        },
                    )
                    conn.close()
                log_audit("gate.lock.verify", vp_status == "matched", {
                    "purpose": purpose,
                    "platform": platform,
                    "stt_ok": bool(stt_ok),
                    "voiceprint_status": vp_status,
                    "voiceprint_code": vp_code,
                    "vp_score": vp_score,
                    "chain_seq": chain_rec["seq"],
                })
                unlock_grant = ""
                unlock_grant_vp = ""
                grant_eligible = (
                    bool(passphrase_configured)
                    and bool(passphrase_matched)
                    and bool(stt_ok)
                    and bool((stt_text or "").strip())
                    and not bool(vp_meta.get("pad_flagged"))
                    and (vp_status == "matched" or vp_code == "voiceprint_not_enrolled")
                )
                if grant_eligible and HMAC_SECRET:
                    now_ts = int(time.time())
                    unlock_grant_vp = "matched" if vp_status == "matched" else "not_enrolled"
                    unlock_grant = sign_payload({
                        "typ": "gate_unlock_grant",
                        "jti": secrets.token_hex(12),
                        "iat": now_ts,
                        "exp": now_ts + 90,
                        "vp_status": unlock_grant_vp,
                        "vp_code": str(vp_code or ""),
                        "vp_score": vp_score,
                        "passphrase_matched": True,
                        "audit_seq": chain_rec["seq"],
                        "device_id": device_id,
                    })
                return self._send_json(200, {
                    "ok": True,
                    "stt_ok": bool(stt_ok),
                    "transcript": stt_text if stt_ok else "",
                    "stt_error": "" if stt_ok else (stt_err or "STT 失败"),
                    "duration": round(duration, 2),
                    "passphrase_configured": passphrase_configured,
                    "passphrase_matched": passphrase_matched,
                    "passphrase_similarity": round(passphrase_similarity, 4),
                    "voiceprint_status": vp_status,
                    "voiceprint_ok": vp_status == "matched",
                    "voiceprint_code": vp_code,
                    "voiceprint_score": vp_score,
                    "voiceprint_reason": vp_reason,
                    "voiceprint_threshold": vp_meta.get("threshold", SPEECHBRAIN_THRESHOLD),
                    "pad_result": vp_meta.get("pad_result", "unavailable"),
                    "pad_flagged": bool(vp_meta.get("pad_flagged")),
                    "audit_record_hash": chain_rec["record_hash"],
                    "audit_seq": chain_rec["seq"],
                    "unlock_grant": unlock_grant,
                    "unlock_grant_vp_status": unlock_grant_vp,
                })

            if path == "/api/audit/gate-event":
                body = self._read_json()
                event_type = str(body.get("event_type") or "gate.event").strip()[:64]
                if not event_type.startswith("gate."):
                    return self._send_json(400, {"ok": False, "error": "invalid_event_type"})
                outcome = str(body.get("outcome") or "info").strip()[:32]
                payload = body.get("payload")
                if not isinstance(payload, dict):
                    payload = {}
                with _db_lock:
                    conn = get_db()
                    chain_rec = ps.append_audit_chain(
                        conn,
                        HMAC_SECRET,
                        event_type=event_type,
                        actor=ps.DEFAULT_USER_ID,
                        outcome=outcome,
                        payload=payload,
                    )
                    conn.close()
                log_audit(event_type, outcome in ("ok", "unlocked", "locked", "engaged"), {
                    "outcome": outcome,
                    "chain_seq": chain_rec["seq"],
                })
                return self._send_json(200, {
                    "ok": True,
                    "audit_seq": chain_rec["seq"],
                    "audit_record_hash": chain_rec["record_hash"],
                })

            if path == "/api/verify/incoming":
                ctype = self.headers.get("Content-Type") or ""
                raw = self._read_body(12 * 1024 * 1024)
                if "multipart/form-data" not in ctype:
                    return self._send_json(400, {"ok": False, "error": "multipart_required", "message": "请使用 multipart/form-data 上传录音"})
                fields, files = parse_multipart(ctype, raw)
                if "audio" not in files:
                    return self._send_json(400, {"ok": False, "error": "missing_audio", "message": "缺少录音数据"})
                fname, audio_bytes, fctype = files["audio"]
                if not audio_bytes:
                    return self._send_json(400, {"ok": False, "error": "empty_audio", "message": "录音为空"})

                expected_code = re.sub(r"\s+", "", fields.get("expected_code", "").strip())
                source = (fields.get("source") or "sms_deeplink").strip()[:48]
                source_app = (fields.get("source_app") or "").strip()[:80]
                return_url = (fields.get("return_url") or "").strip()[:512]
                user_id = (fields.get("user_id") or ps.DEFAULT_USER_ID).strip()[:120]
                stepup_id = (fields.get("stepup_id") or "").strip()
                stepup_confirmed = str(fields.get("stepup_confirmed") or "").lower() in ("1", "true", "yes")

                # Behavioural signals from client
                device_id = (fields.get("device_id") or "").strip()[:80]
                coarse_location = (fields.get("coarse_location") or "").strip()[:64]
                local_hour_raw = (fields.get("local_hour") or "").strip()
                time_to_start_raw = (fields.get("time_to_start_ms") or "").strip()
                local_hour = int(local_hour_raw) if local_hour_raw.isdigit() else None
                time_to_start_ms = float(time_to_start_raw) if time_to_start_raw.replace(".", "", 1).isdigit() else None

                suffix = ".wav"
                fl = (fname or "").lower()
                if fl.endswith(".m4a") or "mp4" in (fctype or "") or "m4a" in (fctype or ""):
                    suffix = ".m4a"
                elif fl.endswith(".webm") or "webm" in (fctype or ""):
                    suffix = ".webm"
                elif fl.endswith(".aac"):
                    suffix = ".aac"

                wav_bytes, duration = convert_to_pcm16_wav(audio_bytes, suffix)
                audio_sha256 = ps.sha256_hex(wav_bytes)
                now = int(time.time())

                # Step-up validation if stepup_id provided
                stepup_row = None
                target_code = expected_code
                if stepup_id:
                    with _db_lock:
                        conn = get_db()
                        stepup_row = conn.execute("SELECT * FROM stepup_challenges WHERE id = ?", (stepup_id,)).fetchone()
                        conn.close()
                    if not stepup_row:
                        return self._send_json(404, {"ok": False, "error": "stepup_not_found", "message": "升级验证挑战不存在"})
                    if stepup_row["used"]:
                        return self._send_json(409, {"ok": False, "error": "stepup_used", "message": "升级验证挑战已使用"})
                    if stepup_row["expires_at"] < now:
                        return self._send_json(410, {"ok": False, "error": "stepup_expired", "message": "升级验证挑战已过期"})
                    if not stepup_confirmed:
                        return self._send_json(400, {"ok": False, "error": "stepup_confirm_required", "message": "请勾选或点击明确确认后再完成升级验证"})
                    target_code = stepup_row["challenge_code"]

                # Step 1: STT + digit match
                stt_ok, stt_text, stt_err = call_stt(wav_bytes)
                extracted = extract_spoken_digits(stt_text) if stt_ok else ""
                code_ok = False
                code_reason = stt_err or "digits_mismatch"
                if stt_ok:
                    if target_code:
                        norm_target = re.sub(r"[^0-9]", "", target_code)
                        if norm_target and (extracted == norm_target or norm_target in extracted):
                            code_ok = True
                            code_reason = "stepup_code_matched" if stepup_row else "incoming_code_matched"
                        else:
                            code_reason = f"识别到的数字「{extracted or '无'}」与目标验证码不匹配"
                    elif extracted:
                        code_ok = True
                        target_code = extracted
                        code_reason = "spoken_code_captured"
                    else:
                        code_reason = "未识别到有效数字验证码"

                # Step 2: SpeechBrain voiceprint + PAD metadata
                vp_ok, vp_score, vp_code, vp_reason, vp_meta = verify_speechbrain_detailed(wav_bytes, duration)

                # Step 3: Speech rhythm & behavioural drift
                rhythm = ps.extract_rhythm_features(wav_bytes, max(4, len(target_code or extracted or "000000")))
                signals = {
                    "device_id": device_id,
                    "coarse_location": ps._sanitize_coarse_location(coarse_location),
                    "local_hour": local_hour,
                    "time_to_start_ms": time_to_start_ms if time_to_start_ms is not None else rhythm.get("leading_silence_ms"),
                    "rhythm": rhythm,
                }
                with _db_lock:
                    conn = get_db()
                    drift = ps.evaluate_behavioural_drift(conn, user_id, signals)
                    conn.close()

                # Step 4: Decide allow / stepup_required / deny
                base_passed = bool(code_ok and vp_ok)
                stepup_required = False
                stepup_payload = None
                unlocked = False
                decision = "deny"

                if stepup_row is not None:
                    if base_passed and stepup_confirmed:
                        unlocked = True
                        decision = "allow_after_stepup"
                        with _db_lock:
                            conn = get_db()
                            conn.execute("UPDATE stepup_challenges SET used = 1 WHERE id = ?", (stepup_id,))
                            ps.update_behavioural_baseline(conn, user_id, signals)
                            conn.commit()
                            conn.close()
                    else:
                        decision = "deny_stepup"
                else:
                    if base_passed and drift["stepup_required"]:
                        stepup_required = True
                        decision = "stepup_required"
                        with _db_lock:
                            conn = get_db()
                            stepup_payload = ps.create_stepup_challenge(
                                conn,
                                user_id=user_id,
                                entry_id="",
                                source=source,
                                expected_original_code=expected_code,
                                drift_score=drift["drift_score"],
                                drift_reasons=drift["reasons"],
                            )
                            conn.close()
                    elif base_passed:
                        unlocked = True
                        decision = "allow"
                        with _db_lock:
                            conn = get_db()
                            ps.update_behavioural_baseline(conn, user_id, signals)
                            conn.close()

                # Step 5: Auto-enroll only if unlocked (never before step-up passes!)
                auto_enroll = maybe_auto_enroll(
                    wav_bytes,
                    duration,
                    audio_sha256,
                    code_ok=code_ok,
                    vp_ok=vp_ok,
                    vp_score=vp_score,
                    vp_meta=vp_meta,
                    stepup_pending=stepup_required or (not unlocked),
                    source=source,
                    user_id=user_id,
                )

                # Step 5b: Update 3-stage key lifecycle (shadow agreement/disagreement + green anomaly demotion) & promote candidates
                with _db_lock:
                    conn = get_db()
                    ps.record_shadow_verification_outcome(
                        conn,
                        HMAC_SECRET,
                        user_id=user_id,
                        normal_login_ok=code_ok,
                        voiceprint_ok=vp_ok,
                        large_anomaly=bool(drift.get("stepup_required")),
                        now=now,
                    )
                    cands = ps.find_promotable_candidates(conn, user_id=user_id, device_id=device_id, now=now) if (unlocked and auto_enroll.get("enrolled") and device_id) else []
                    conn.close()
                for cand in cands:
                    try:
                        c_wav = base64.b64decode(cand["audio_b64"])
                        cok, cinfo = enroll_speechbrain(c_wav, float(cand["duration"]))
                        if cok:
                            ccid = str((cinfo.get("credential") or {}).get("id") or "")
                            with _db_lock:
                                conn = get_db()
                                ps.mark_candidate_promoted(conn, cand["id"])
                                ps.record_and_rotate_sample(conn, subject_id=SPEECHBRAIN_SUBJECT_ID, credential_id=ccid, audio_sha256=cand["audio_sha256"], score=float(vp_score or 0.0), duration=float(cand["duration"]), source="candidate_promoted")
                                ps.append_audit_chain(conn, HMAC_SECRET, event_type="voiceprint.candidate_promoted", actor=user_id, outcome="enrolled", payload={"user_id": user_id, "candidate_id": cand["id"], "device_id": device_id, "source": cand["source"], "audio_sha256": cand["audio_sha256"], "subject_id": SPEECHBRAIN_SUBJECT_ID, "decision": "enrolled", "fed_into_enrolment": True})
                                conn.close()
                    except Exception:
                        pass

                # Step 6: Append hash-chained audit record
                with _db_lock:
                    conn = get_db()
                    chain_rec = ps.append_audit_chain(
                        conn,
                        HMAC_SECRET,
                        event_type="port.verify.incoming",
                        actor=user_id,
                        outcome=decision,
                        payload={
                            "user_id": user_id,
                            "entry_id": source_app or source,
                            "source": source,
                            "source_app": source_app,
                            "return_url": return_url,
                            "audio_sha256": audio_sha256,
                            "transcript": stt_text[:200],
                            "code_matched": code_ok,
                            "voiceprint_score": vp_score,
                            "voiceprint_threshold": vp_meta.get("threshold", SPEECHBRAIN_THRESHOLD),
                            "voiceprint_model_version": vp_meta.get("model_version", ""),
                            "subject_id": vp_meta.get("subject_id", SPEECHBRAIN_SUBJECT_ID),
                            "pad_result": vp_meta.get("pad_result", "unavailable"),
                            "decision": decision,
                            "fed_into_enrolment": bool(auto_enroll.get("enrolled")),
                            "behavioural_signals": signals,
                            "drift": drift,
                        },
                    )
                    conn.close()

                log_audit("port.verify.incoming", unlocked, {
                    "source": source,
                    "decision": decision,
                    "code_ok": code_ok,
                    "vp_ok": vp_ok,
                    "vp_score": vp_score,
                    "drift_score": drift["drift_score"],
                    "fed_into_enrolment": bool(auto_enroll.get("enrolled")),
                    "chain_seq": chain_rec["seq"],
                }, source_app or source)

                final_code = (stepup_row["expected_original_code"] if stepup_row else expected_code) or extracted
                return self._send_json(200, {
                    "ok": unlocked,
                    "unlocked": unlocked,
                    "status": decision,
                    "stepup_required": stepup_required,
                    "stepup": stepup_payload,
                    "duration": round(duration, 2),
                    "code_ok": code_ok,
                    "code_reason": code_reason,
                    "stt_text": stt_text,
                    "extracted_digits": extracted,
                    "verified_code": final_code if unlocked else "",
                    "voiceprint_ok": vp_ok,
                    "voiceprint_code": vp_code,
                    "voiceprint_score": vp_score,
                    "voiceprint_reason": vp_reason,
                    "voiceprint_model_version": vp_meta.get("model_version", ""),
                    "pad_result": vp_meta.get("pad_result", "unavailable"),
                    "drift": drift,
                    "rhythm": rhythm,
                    "auto_enroll": auto_enroll,
                    "audit_record_hash": chain_rec["record_hash"],
                    "audit_seq": chain_rec["seq"],
                    "return_url": return_url if unlocked else "",
                })

            if path == "/api/verify":
                ctype = self.headers.get("Content-Type") or ""
                raw = self._read_body(12 * 1024 * 1024)
                if "multipart/form-data" not in ctype:
                    return self._send_json(400, {"ok": False, "error": "multipart_required", "message": "请使用 multipart/form-data 上传录音"})
                fields, files = parse_multipart(ctype, raw)
                entry_id = fields.get("entry_id", "").strip()
                challenge_id = fields.get("challenge_id", "").strip()
                if not entry_id or "audio" not in files:
                    return self._send_json(400, {"ok": False, "error": "missing_fields", "message": "缺少入口 ID 或录音数据"})
                fname, audio_bytes, fctype = files["audio"]
                if not audio_bytes:
                    return self._send_json(400, {"ok": False, "error": "empty_audio", "message": "录音为空"})

                with _db_lock:
                    conn = get_db()
                    entry = conn.execute("SELECT * FROM entries WHERE id = ?", (entry_id,)).fetchone()
                    conn.close()
                if not entry:
                    return self._send_json(404, {"ok": False, "error": "entry_not_found", "message": "授权入口不存在"})

                suffix = ".wav" if (fname.lower().endswith(".wav") or "wav" in (fctype or "")) else ".webm"
                wav_bytes, duration = convert_to_pcm16_wav(audio_bytes, suffix)

                # Step 1: Real STT + strict server-side digit comparison
                stt_ok, stt_text, stt_err = call_stt(wav_bytes)
                extracted = extract_spoken_digits(stt_text) if stt_ok else ""
                code_ok = False
                matched_code = ""
                code_reason = stt_err or "digits_mismatch"
                now = int(time.time())

                if stt_ok:
                    if entry["mode"] == "totp":
                        candidates = valid_totp_codes(entry["totp_secret"], now)
                        if extracted in candidates:
                            code_ok = True
                            matched_code = extracted
                            code_reason = "totp_matched"
                        else:
                            code_reason = f"识别到的数字「{extracted or '无'}」与当前 6 位 TOTP 验证码不匹配"
                    else:
                        with _db_lock:
                            conn = get_db()
                            if challenge_id:
                                ch = conn.execute("SELECT * FROM challenges WHERE id = ? AND entry_id = ?", (challenge_id, entry_id)).fetchone()
                            else:
                                ch = conn.execute(
                                    "SELECT * FROM challenges WHERE entry_id = ? AND used = 0 AND expires_at >= ? ORDER BY created_at DESC LIMIT 1",
                                    (entry_id, now),
                                ).fetchone()
                            if not ch:
                                code_reason = "没有有效的一次性挑战码，请先生成挑战码"
                            elif ch["used"]:
                                code_reason = "该挑战码已使用（防重放）"
                            elif ch["expires_at"] < now:
                                code_reason = "挑战码已过期，请重新生成"
                            elif extracted == ch["code"]:
                                code_ok = True
                                matched_code = ch["code"]
                                code_reason = "challenge_matched"
                                conn.execute("UPDATE challenges SET used = 1 WHERE id = ?", (ch["id"],))
                                conn.commit()
                            else:
                                code_reason = f"识别到的数字「{extracted or '无'}」与挑战码不匹配"
                            conn.close()

                # Step 2: Real SpeechBrain speaker verification (always run, never fake)
                audio_sha256 = ps.sha256_hex(wav_bytes)
                vp_ok, vp_score, vp_code, vp_reason, vp_meta = verify_speechbrain_detailed(wav_bytes, duration)

                unlocked = bool(code_ok and vp_ok)
                pass_token = ""
                redirect_url = ""
                callback_notified = False
                is_external = not entry["target_url"].startswith("/")

                if unlocked:
                    tid = "pass_" + secrets.token_hex(12)
                    exp = now + PASS_TTL
                    pass_token = sign_payload({
                        "typ": "port_pass",
                        "tid": tid,
                        "entry_id": entry_id,
                        "iat": now,
                        "exp": exp,
                    })
                    with _db_lock:
                        conn = get_db()
                        conn.execute(
                            """
                            INSERT INTO passes (token_id, entry_id, code, target_url, expires_at, used, stt_text, voice_score, created_at)
                            VALUES (?, ?, ?, ?, ?, 0, ?, ?, ?)
                            """,
                            (tid, entry_id, matched_code, entry["target_url"], exp, stt_text, vp_score, now),
                        )
                        conn.commit()
                        conn.close()
                    if not is_external:
                        sep = "&" if "?" in entry["target_url"] else "?"
                        redirect_url = f"{entry['target_url']}{sep}port_pass={urllib.parse.quote(pass_token)}&entry_id={urllib.parse.quote(entry_id)}"
                    else:
                        redirect_url = entry["target_url"]
                    if entry["callback_url"]:
                        try:
                            cb_payload = json.dumps({
                                "event": "port.verified",
                                "entry_id": entry_id,
                                "pass_token": pass_token,
                                "expires_at": exp,
                            }).encode("utf-8")
                            cb_req = urllib.request.Request(
                                entry["callback_url"],
                                data=cb_payload,
                                headers={"Content-Type": "application/json"},
                                method="POST",
                            )
                            with urllib.request.urlopen(cb_req, timeout=8):
                                callback_notified = True
                        except Exception:
                            callback_notified = False

                audit_detail = {
                    "duration": round(duration, 2),
                    "code_ok": code_ok,
                    "code_reason": code_reason,
                    "stt_text": stt_text[:120],
                    "extracted_digits": extracted[:16],
                    "voiceprint_ok": vp_ok,
                    "voiceprint_code": vp_code,
                    "voiceprint_score": vp_score,
                    "unlocked": unlocked,
                }
                auto_enr = maybe_auto_enroll(wav_bytes, duration, audio_sha256, code_ok=code_ok, vp_ok=vp_ok, vp_score=vp_score, vp_meta=vp_meta, stepup_pending=not unlocked, source="entry_verify", user_id=ps.DEFAULT_USER_ID)
                with _db_lock:
                    conn = get_db()
                    ps.append_audit_chain(conn, HMAC_SECRET, event_type="port.verify", actor=ps.DEFAULT_USER_ID, outcome="allow" if unlocked else "deny", payload={"user_id": ps.DEFAULT_USER_ID, "entry_id": entry_id, "source": "entry_verify", "audio_sha256": audio_sha256, "transcript": stt_text[:200], "code_matched": code_ok, "voiceprint_score": vp_score, "voiceprint_threshold": vp_meta.get("threshold", SPEECHBRAIN_THRESHOLD), "voiceprint_model_version": vp_meta.get("model_version", ""), "subject_id": vp_meta.get("subject_id", SPEECHBRAIN_SUBJECT_ID), "pad_result": vp_meta.get("pad_result", "unavailable"), "decision": "allow" if unlocked else "deny", "fed_into_enrolment": bool(auto_enr.get("enrolled"))})
                    conn.close()
                audit_detail["fed_into_enrolment"] = bool(auto_enr.get("enrolled"))
                log_audit("port.verify", unlocked, audit_detail, entry_id)

                return self._send_json(200, {
                    "ok": unlocked,
                    "unlocked": unlocked,
                    "duration": round(duration, 2),
                    "code_ok": code_ok,
                    "code_reason": code_reason,
                    "stt_text": stt_text,
                    "extracted_digits": extracted,
                    "voiceprint_ok": vp_ok,
                    "voiceprint_code": vp_code,
                    "voiceprint_score": vp_score,
                    "voiceprint_reason": vp_reason,
                    "pass_token": pass_token if unlocked else "",
                    "verified_code": matched_code if unlocked else "",
                    "redirect_url": redirect_url if unlocked else "",
                    "is_external": is_external,
                    "callback_notified": callback_notified,
                })

            return self._send_json(404, {"ok": False, "error": "not_found"})
        except ValueError as e:
            msg = str(e)
            code = 413 if msg == "payload_too_large" else 400
            return self._send_json(code, {"ok": False, "error": "bad_request", "message": msg})
        except Exception as e:
            return self._send_json(500, {"ok": False, "error": "server_error", "message": str(e)[:300]})

    def do_PUT(self):
        if not self._require_auth():
            return
        path = self._norm_path()
        m = re.match(r"^/api/entries/([a-zA-Z0-9_-]+)$", path)
        if not m:
            return self._send_json(404, {"ok": False, "error": "not_found"})
        eid = m.group(1)
        try:
            body = self._read_json()
            with _db_lock:
                conn = get_db()
                row = conn.execute("SELECT * FROM entries WHERE id = ?", (eid,)).fetchone()
                if not row:
                    conn.close()
                    return self._send_json(404, {"ok": False, "error": "entry_not_found"})
                name = str(body.get("name", row["name"])).strip()
                category = str(body.get("category", row["category"])).strip().lower()
                target_url = validate_url(str(body.get("target_url", row["target_url"])), allow_relative=True)
                cb_in = body.get("callback_url", row["callback_url"])
                callback_url = validate_url(str(cb_in), allow_relative=False) if cb_in else ""
                mode = str(body.get("mode", row["mode"])).strip().lower()
                if not name or not target_url or category not in ALLOWED_CATEGORIES or mode not in ALLOWED_MODES:
                    conn.close()
                    return self._send_json(400, {"ok": False, "error": "invalid_fields", "message": "字段不合法"})
                secret_b32 = row["totp_secret"]
                issuer = row["totp_issuer"]
                account = row["totp_account"]
                new_sec = str(body.get("totp_secret") or body.get("otpauth_uri") or "").strip()
                if new_sec:
                    secret_b32, issuer, account = parse_totp_input(new_sec)
                elif mode == "totp" and not secret_b32:
                    conn.close()
                    return self._send_json(400, {"ok": False, "error": "missing_secret", "message": "TOTP 模式需要密钥"})
                now = int(time.time())
                conn.execute(
                    """
                    UPDATE entries SET name=?, category=?, target_url=?, callback_url=?, mode=?, totp_secret=?, totp_issuer=?, totp_account=?, updated_at=?
                    WHERE id=?
                    """,
                    (name, category, target_url, callback_url, mode, secret_b32, issuer, account, now, eid),
                )
                updated = conn.execute("SELECT * FROM entries WHERE id = ?", (eid,)).fetchone()
                conn.commit()
                conn.close()
            log_audit("entry.update", True, {"name": name, "mode": mode}, eid)
            return self._send_json(200, {"ok": True, "entry": serialize_entry(updated)})
        except ValueError as e:
            return self._send_json(400, {"ok": False, "error": "bad_request", "message": str(e)})
        except Exception as e:
            return self._send_json(500, {"ok": False, "error": "server_error", "message": str(e)[:300]})

    def do_DELETE(self):
        if not self._require_auth():
            return
        path = self._norm_path()
        if path == "/api/lock/passphrase":
            with _db_lock:
                conn = get_db()
                conn.execute("DELETE FROM gate_lock_verifier WHERE id = 1")
                conn.commit()
                chain_rec = ps.append_audit_chain(
                    conn,
                    HMAC_SECRET,
                    event_type="gate.lock.passphrase_cleared",
                    actor=ps.DEFAULT_USER_ID,
                    outcome="ok",
                    payload={},
                )
                conn.close()
            log_audit("gate.lock.passphrase_cleared", True, {"chain_seq": chain_rec["seq"]})
            return self._send_json(200, {"ok": True, "configured": False, "audit_seq": chain_rec["seq"]})
        m = re.match(r"^/api/entries/([a-zA-Z0-9_-]+)$", path)
        if not m:
            return self._send_json(404, {"ok": False, "error": "not_found"})
        eid = m.group(1)
        with _db_lock:
            conn = get_db()
            cur = conn.execute("DELETE FROM entries WHERE id = ?", (eid,))
            conn.commit()
            conn.close()
        if cur.rowcount == 0:
            return self._send_json(404, {"ok": False, "error": "entry_not_found"})
        log_audit("entry.delete", True, {}, eid)
        return self._send_json(200, {"ok": True, "deleted": eid})


if __name__ == "__main__":
    if not ACCESS_TOKEN or not HMAC_SECRET:
        raise SystemExit("PORT_ACCESS_TOKEN and PORT_HMAC_SECRET must be set in environment")
    init_db()
    srv = ThreadingHTTPServer((HOST, PORT), PortHandler)
    print(f"vincham-port listening on http://{HOST}:{PORT}", flush=True)
    srv.serve_forever()
