import base64
import hashlib
import unittest

from server import ConfigError, OtpRelayStore, ServerConfig


class OtpRelayServerTest(unittest.TestCase):
    def setUp(self) -> None:
        self.raw_token = "test-ingest-token-only"
        self.now = 1000.0
        self.config = ServerConfig.from_env(
            {
                "OTP_INGEST_TOKEN_SHA256": hashlib.sha256(
                    self.raw_token.encode("utf-8")
                ).hexdigest(),
                "OTP_ENCRYPTION_KEY_B64": base64.b64encode(b"0123456789abcdef").decode(
                    "ascii"
                ),
                "OTP_TTL_SECONDS": "300",
                "OTP_RATE_LIMIT_PER_MIN": "5",
            }
        )
        self.store = OtpRelayStore(
            self.config,
            grant_verifier=lambda g: g == "rust-issued-grant-1",
            clock=lambda: self.now,
        )

    def test_missing_env_fails_fast(self) -> None:
        with self.assertRaises(ConfigError):
            ServerConfig.from_env({})

    def test_ingest_rejects_full_text(self) -> None:
        status, body = self.store.ingest(
            self.raw_token,
            {
                "code": "123456",
                "sender_label": "Bank",
                "received_at": self.now,
                "body": "Your full SMS text 123456",
            },
        )
        self.assertEqual(status, 400)
        self.assertEqual(body["error"], "unexpected_fields_rejected")

    def test_locked_423_queue_then_fifo_one_time_read_and_redaction(self) -> None:
        # Primary channel: iPhone shortcut
        s1, _ = self.store.ingest(
            self.raw_token,
            {
                "code": "111222",
                "sender_label": "AppA",
                "received_at": self.now,
                "source": "iphone-shortcut",
            },
        )
        # Fallback channel: Grok Bot iMessage relay
        s2, _ = self.store.ingest(
            self.raw_token,
            {
                "code": "333444",
                "sender_label": "AppB",
                "received_at": self.now + 1,
                "source": "grok-relay",
            },
        )
        self.assertEqual(s1, 202)
        self.assertEqual(s2, 202)

        # Locked returns 423
        status, body = self.store.read_latest("rust-issued-grant-1")
        self.assertEqual(status, 423)
        self.assertEqual(body["pending"], 2)

        # Unlock and read in FIFO order, one-time
        self.store.set_locked(False)
        st, b1 = self.store.read_latest("rust-issued-grant-1")
        self.assertEqual(st, 200)
        self.assertEqual(b1["code"], "111222")
        st, b2 = self.store.read_latest("rust-issued-grant-1")
        self.assertEqual(st, 200)
        self.assertEqual(b2["code"], "333444")
        st, _ = self.store.read_latest("rust-issued-grant-1")
        self.assertEqual(st, 404)

        # Audit log never contains plaintext OTP
        audit_text = str(self.store.audit_log())
        self.assertNotIn("111222", audit_text)
        self.assertNotIn("333444", audit_text)

    def test_ttl_expiration_and_rate_limit(self) -> None:
        self.store.ingest(
            self.raw_token,
            {"code": "654321", "sender_label": "Bank", "received_at": self.now},
        )
        self.now += 301
        _, pending = self.store.pending()
        self.assertEqual(pending["pending"], 0)

        # Rate limit of 5 per minute
        for i in range(5):
            st, _ = self.store.ingest(
                self.raw_token,
                {"code": f"10000{i}", "sender_label": "RL", "received_at": self.now},
            )
            self.assertEqual(st, 202)
        st, _ = self.store.ingest(
            self.raw_token,
            {"code": "100009", "sender_label": "RL", "received_at": self.now},
        )
        self.assertEqual(st, 429)


if __name__ == "__main__":
    unittest.main()
