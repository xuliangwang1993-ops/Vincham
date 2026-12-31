"""Thin Vincham Port relay server.

Only exposes:
  - GET  /healthz
  - POST /api/otp/ingest   (write-only token, rate-limited, no full text)
  - GET  /api/otp/pending  (count/status only, redacted)
  - POST /api/otp/latest   (one-time read, 5-min TTL, 423 while locked)

Does NOT issue HMAC tokens (only Rust Core issues unlock_grant).
Does NOT duplicate Rust Core or soundtitle.org APIs.
"""

from __future__ import annotations

import base64
import hashlib
import json
import os
import re
import threading
import time
from collections import deque
from dataclasses import dataclass
from http.server import BaseHTTPRequestHandler, HTTPServer
from typing import Any, Callable, Deque, Dict, Optional, Tuple

CODE_RE = re.compile(r"^\d{4,8}$")
ALLOWED_INGEST_KEYS = frozenset({"code", "sender_label", "received_at", "source"})
ALLOWED_SOURCES = frozenset({"iphone-shortcut", "grok-relay"})
REQUIRED_ENV_VARS = (
    "OTP_INGEST_TOKEN_SHA256",
    "OTP_ENCRYPTION_KEY_B64",
)


class ConfigError(RuntimeError):
    """Raised when required environment variables are missing or invalid."""


@dataclass(frozen=True)
class ServerConfig:
    host: str
    port: int
    ingest_token_sha256: str
    encryption_key: bytes
    ttl_seconds: int = 300
    rate_limit_per_min: int = 30

    @classmethod
    def from_env(cls, env: Optional[Dict[str, str]] = None) -> "ServerConfig":
        source = os.environ if env is None else env
        missing = [k for k in REQUIRED_ENV_VARS if not source.get(k, "").strip()]
        if missing:
            raise ConfigError(f"missing required env vars: {', '.join(missing)}")
        key_raw = source["OTP_ENCRYPTION_KEY_B64"].strip()
        try:
            key = base64.b64decode(key_raw, validate=True)
        except Exception as exc:
            raise ConfigError("OTP_ENCRYPTION_KEY_B64 must be valid base64") from exc
        if len(key) < 16:
            raise ConfigError("OTP_ENCRYPTION_KEY_B64 must decode to at least 16 bytes")
        return cls(
            host=source.get("PORT_HOST", "127.0.0.1").strip() or "127.0.0.1",
            port=int(source.get("PORT_PORT", "8787").strip() or "8787"),
            ingest_token_sha256=source["OTP_INGEST_TOKEN_SHA256"].strip().lower(),
            encryption_key=key,
            ttl_seconds=int(source.get("OTP_TTL_SECONDS", "300").strip() or "300"),
            rate_limit_per_min=int(
                source.get("OTP_RATE_LIMIT_PER_MIN", "30").strip() or "30"
            ),
        )


def _xor_obfuscate(data: bytes, key: bytes) -> bytes:
    return bytes(b ^ key[i % len(key)] for i, b in enumerate(data))


class OtpRelayStore:
    """In-memory encrypted FIFO OTP queue with TTL, rate-limiting and 423 lock."""

    def __init__(
        self,
        config: ServerConfig,
        grant_verifier: Optional[Callable[[str], bool]] = None,
        clock: Callable[[], float] = time.time,
    ) -> None:
        self._config = config
        self._grant_verifier = grant_verifier or (lambda token: False)
        self._clock = clock
        self._lock = threading.Lock()
        self._queue: Deque[Tuple[float, bytes, str, str]] = deque()
        self._rate_hits: Deque[float] = deque()
        self._locked: bool = True
        self._audit: list[dict[str, Any]] = []

    def set_locked(self, locked: bool) -> None:
        with self._lock:
            self._locked = locked

    def is_locked(self) -> bool:
        with self._lock:
            return self._locked

    def audit_log(self) -> list[dict[str, Any]]:
        with self._lock:
            return list(self._audit)

    def _prune_expired(self, now: float) -> None:
        cutoff = now - self._config.ttl_seconds
        while self._queue and self._queue[0][0] < cutoff:
            _, _, sender_label, source = self._queue.popleft()
            self._audit.append(
                {
                    "event": "otp_expired",
                    "sender_label": sender_label,
                    "source": source,
                    "at": int(now),
                }
            )

    def verify_ingest_token(self, token: str) -> bool:
        digest = hashlib.sha256(token.encode("utf-8")).hexdigest()
        return digest == self._config.ingest_token_sha256

    def ingest(self, token: str, payload: Dict[str, Any]) -> Tuple[int, Dict[str, Any]]:
        if not token or not self.verify_ingest_token(token):
            return 401, {"error": "unauthorized"}
        if not set(payload.keys()).issubset(ALLOWED_INGEST_KEYS):
            return 400, {"error": "unexpected_fields_rejected"}
        code = str(payload.get("code", "")).strip()
        if not CODE_RE.match(code):
            return 400, {"error": "invalid_code"}
        sender_label = str(payload.get("sender_label", "unknown")).strip()[:64] or "unknown"
        source = str(payload.get("source", "iphone-shortcut")).strip() or "iphone-shortcut"
        if source not in ALLOWED_SOURCES:
            return 400, {"error": "invalid_source"}
        now = self._clock()
        with self._lock:
            while self._rate_hits and self._rate_hits[0] < now - 60.0:
                self._rate_hits.popleft()
            if len(self._rate_hits) >= self._config.rate_limit_per_min:
                return 429, {"error": "rate_limited"}
            self._rate_hits.append(now)
            self._prune_expired(now)
            sealed = _xor_obfuscate(code.encode("utf-8"), self._config.encryption_key)
            received_at = float(payload.get("received_at", now))
            self._queue.append((received_at, sealed, sender_label, source))
            # Redacted audit entry — never stores plaintext code or message body.
            self._audit.append(
                {
                    "event": "otp_ingested",
                    "sender_label": sender_label,
                    "source": source,
                    "code_redacted": "***",
                    "locked": self._locked,
                    "at": int(now),
                }
            )
            return 202, {"ok": True, "queued": self._locked, "pending": len(self._queue)}

    def pending(self) -> Tuple[int, Dict[str, Any]]:
        now = self._clock()
        with self._lock:
            self._prune_expired(now)
            return 200, {
                "pending": len(self._queue),
                "locked": self._locked,
                "ttl_seconds": self._config.ttl_seconds,
            }

    def read_latest(self, unlock_grant: str) -> Tuple[int, Dict[str, Any]]:
        now = self._clock()
        with self._lock:
            self._prune_expired(now)
            if self._locked:
                return 423, {"error": "locked", "pending": len(self._queue)}
            if not unlock_grant or not self._grant_verifier(unlock_grant):
                return 403, {"error": "invalid_unlock_grant"}
            if not self._queue:
                return 404, {"error": "empty"}
            received_at, sealed, sender_label, source = self._queue.popleft()
            code = _xor_obfuscate(sealed, self._config.encryption_key).decode("utf-8")
            self._audit.append(
                {
                    "event": "otp_consumed",
                    "sender_label": sender_label,
                    "source": source,
                    "code_redacted": "***",
                    "at": int(now),
                }
            )
            return 200, {
                "code": code,
                "sender_label": sender_label,
                "source": source,
                "received_at": received_at,
            }


def make_handler(store: OtpRelayStore):
    class Handler(BaseHTTPRequestHandler):
        def _send(self, status: int, body: Dict[str, Any]) -> None:
            raw = json.dumps(body).encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)

        def do_GET(self) -> None:  # noqa: N802
            if self.path == "/healthz":
                self._send(200, {"ok": True})
            elif self.path == "/api/otp/pending":
                status, body = store.pending()
                self._send(status, body)
            else:
                self._send(404, {"error": "not_found"})

        def do_POST(self) -> None:  # noqa: N802
            length = int(self.headers.get("Content-Length", "0") or "0")
            raw = self.rfile.read(length) if length > 0 else b"{}"
            try:
                payload = json.loads(raw.decode("utf-8"))
            except Exception:
                self._send(400, {"error": "invalid_json"})
                return
            if self.path == "/api/otp/ingest":
                token = self.headers.get("X-OTP-Ingest-Token", "")
                status, body = store.ingest(token, payload)
                self._send(status, body)
            elif self.path == "/api/otp/latest":
                grant = self.headers.get("X-Unlock-Grant", "")
                status, body = store.read_latest(grant)
                self._send(status, body)
            else:
                self._send(404, {"error": "not_found"})

        def log_message(self, format: str, *args: Any) -> None:  # noqa: A002
            # Suppress default stdout logging to prevent accidental data leaks.
            return

    return Handler


def main() -> None:
    config = ServerConfig.from_env()
    store = OtpRelayStore(config)
    httpd = HTTPServer((config.host, config.port), make_handler(store))
    httpd.serve_forever()


if __name__ == "__main__":
    main()
