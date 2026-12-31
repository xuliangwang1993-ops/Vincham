"""Server-side tests for the Port OTP inbox. Run: python3 -m unittest server/vincham-port/tests/test_port_otp.py
Uses a temporary DB, temp key files and a fake Gate lock DB; no real secrets."""
import base64
import hashlib
import json
import os
import sqlite3
import sys
import tempfile
import threading
import time
import unittest
import urllib.request
import urllib.error
from http.server import ThreadingHTTPServer

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))

TMP = tempfile.mkdtemp(prefix="otp-test-")
INGEST = "test-ingest-token-" + "x" * 20
with open(os.path.join(TMP, "ingest.sha256"), "w") as f:
    f.write(hashlib.sha256(INGEST.encode()).hexdigest())
with open(os.path.join(TMP, "key"), "w") as f:
    f.write(base64.b64encode(os.urandom(32)).decode())
GATE_DB = os.path.join(TMP, "gate.db")
g = sqlite3.connect(GATE_DB)
g.executescript("CREATE TABLE lock_state (id INTEGER PRIMARY KEY, locked INTEGER); INSERT INTO lock_state VALUES (1, 0);"
                "CREATE TABLE used_unlock_grants (jti TEXT PRIMARY KEY, used_at INTEGER);")
g.commit(); g.close()

os.environ.update({
    "PORT_DB": os.path.join(TMP, "port.db"),
    "PORT_ACCESS_TOKEN": "test-access",
    "PORT_HMAC_SECRET": "test-hmac-secret",
    "PORT_OTP_INGEST_TOKEN_HASH_FILE": os.path.join(TMP, "ingest.sha256"),
    "PORT_OTP_KEY_FILE": os.path.join(TMP, "key"),
    "GATE_HUB_DB": GATE_DB,
})
import server  # noqa: E402
import port_otp  # noqa: E402


def set_locked(v):
    c = sqlite3.connect(GATE_DB); c.execute("UPDATE lock_state SET locked = ?", (1 if v else 0,)); c.commit(); c.close()


class OtpTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        server.init_db()
        cls.srv = ThreadingHTTPServer(("127.0.0.1", 0), server.PortHandler)
        cls.port = cls.srv.server_address[1]
        threading.Thread(target=cls.srv.serve_forever, daemon=True).start()
        now = int(time.time())
        cls.session = server.sign_payload({"typ": "session", "exp": now + 600})

    def setUp(self):
        c = sqlite3.connect(os.environ["PORT_DB"])
        for t in ("otp_queue", "otp_used_grants", "otp_ingest_rate"):
            c.execute("DELETE FROM " + t)
        c.commit(); c.close()
        set_locked(False)

    def req(self, method, path, body=None, headers=None):
        data = None if body is None else (body if isinstance(body, bytes) else json.dumps(body).encode())
        r = urllib.request.Request(f"http://127.0.0.1:{self.port}{path}", data=data, method=method, headers=headers or {})
        try:
            with urllib.request.urlopen(r, timeout=10) as resp:
                return resp.status, json.loads(resp.read())
        except urllib.error.HTTPError as e:
            return e.code, json.loads(e.read())

    def ingest(self, body, token=INGEST):
        h = {"Content-Type": "application/json"}
        if token is not None:
            h["Authorization"] = "Bearer " + token
        return self.req("POST", "/api/otp/ingest", body, h)

    def grant(self, exp_delta=90, vp="matched"):
        now = int(time.time())
        return server.sign_payload({"typ": "gate_unlock_grant", "jti": os.urandom(8).hex(), "iat": now,
                                    "exp": now + exp_delta, "vp_status": vp})

    def latest(self, grant=None, session=True):
        h = {}
        if session:
            h["Authorization"] = "Bearer " + self.session
        if grant:
            h["X-Unlock-Grant"] = grant
        return self.req("GET", "/port/api/otp/latest", None, h)

    def test_ingest_and_encrypted_at_rest(self):
        s, j = self.ingest({"code": "730194", "sender_label": "BANK", "received_at": "2026-12-31T05:00:00Z"})
        # received_at far in the past -> expired on arrival, not stored
        self.assertEqual(s, 200); self.assertFalse(j["stored"])
        s, j = self.ingest({"code": "730194", "sender_label": "BANK"})
        self.assertEqual(s, 200); self.assertTrue(j["stored"])
        raw = open(os.environ["PORT_DB"], "rb").read()
        self.assertNotIn(b"730194", raw)
        c = sqlite3.connect(os.environ["PORT_DB"])
        blob, = c.execute("SELECT code_enc FROM otp_queue").fetchone()
        self.assertNotIn("730194", blob)

    def test_rejects_full_text_and_bad_auth(self):
        self.assertEqual(self.ingest({"code": "123456", "sender_label": "A", "text": "your code 123456"})[1]["error"], "full_text_forbidden")
        self.assertEqual(self.ingest({"code": "123456", "sender_label": "您的验证码是 123456 请勿泄露"})[0], 400)
        self.assertEqual(self.ingest({"code": "123456", "sender_label": "A" * 41})[0], 400)
        self.assertEqual(self.ingest({"code": "12a456", "sender_label": "A"})[0], 400)
        self.assertEqual(self.ingest({"code": "123456", "x": 1})[1]["error"], "invalid")
        self.assertEqual(self.ingest({"code": "123456"}, token=None)[0], 401)
        self.assertEqual(self.ingest({"code": "123456"}, token="wrong")[0], 401)
        self.assertEqual(self.ingest({"code": "123456"}, token=self.session)[0], 401)
        # phone-number sender labels are fine
        self.assertEqual(self.ingest({"code": "123456", "sender_label": "+61 400 123 456"})[0], 200)

    def test_ingest_token_cannot_read(self):
        h = {"Authorization": "Bearer " + INGEST}
        for p in ("/api/otp/latest", "/api/otp/pending", "/api/entries"):
            self.assertEqual(self.req("GET", p, None, h)[0], 401, p)

    def test_read_requires_session_and_grant(self):
        self.ingest({"code": "222333", "sender_label": "A"})
        self.assertEqual(self.latest(self.grant(), session=False)[0], 401)
        self.assertEqual(self.latest()[0], 403)
        self.assertEqual(self.latest("garbage.sig")[0], 403)
        self.assertEqual(self.latest(self.grant(exp_delta=-5))[0], 403)
        self.assertEqual(self.latest(self.session)[0], 403)  # a session token is not a grant

    def test_locked_queues_then_oldest_first_one_time_replay(self):
        self.ingest({"code": "111111", "sender_label": "A"})
        time.sleep(1.05)
        set_locked(True)
        s, j = self.ingest({"code": "222222", "sender_label": "B"})
        self.assertTrue(j["queued_while_locked"])
        self.assertEqual(self.latest(self.grant())[0], 423)
        s, p = self.req("GET", "/api/otp/pending", None, {"Authorization": "Bearer " + self.session})
        self.assertEqual(p["count"], 2); self.assertTrue(p["locked"])
        self.assertNotIn("111111", json.dumps(p))
        set_locked(False)
        gr = self.grant()
        s, j = self.latest(gr)
        self.assertEqual(s, 200)
        self.assertEqual([i["code"] for i in j["items"]], ["111111", "222222"])
        self.assertEqual(self.latest(gr)[1]["error"], "unlock_grant_replayed")
        s, j = self.latest(self.grant())
        self.assertEqual(j["count"], 0)

    def test_grant_used_by_gate_unlock_is_rejected(self):
        self.ingest({"code": "333333", "sender_label": "A"})
        now = int(time.time())
        gr = server.sign_payload({"typ": "gate_unlock_grant", "jti": "hubused", "iat": now, "exp": now + 90, "vp_status": "matched"})
        c = sqlite3.connect(GATE_DB); c.execute("INSERT OR REPLACE INTO used_unlock_grants VALUES ('hubused', ?)", (now,)); c.commit(); c.close()
        self.assertEqual(self.latest(gr)[1]["error"], "unlock_grant_replayed")

    def test_expiry(self):
        self.ingest({"code": "444444", "sender_label": "OLD", "received_at": int(time.time()) - 299})
        self.ingest({"code": "555555", "sender_label": "NEW"})
        time.sleep(1.5)
        s, j = self.latest(self.grant())
        self.assertEqual([i["code"] for i in j["items"]], ["555555"])
        c = sqlite3.connect(os.environ["PORT_DB"])
        n = c.execute("SELECT COUNT(*) FROM audit_chain WHERE event_type='port.otp.expired'").fetchone()[0]
        self.assertGreaterEqual(n, 1)
        chain = " ".join(r[0] for r in c.execute("SELECT payload_json FROM audit_chain"))
        for code in ("444444", "555555", "111111"):
            self.assertNotIn(code, chain)

    def test_rate_limit(self):
        codes = [self.ingest({"code": "666666", "sender_label": "RL"})[0] for _ in range(11)]
        self.assertEqual(codes[:10], [200] * 10)
        self.assertEqual(codes[10], 429)


if __name__ == "__main__":
    unittest.main()
