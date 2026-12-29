#!/usr/bin/env python3
"""Loopback proxy: Vincham Port Flutter app -> Gate Hub.

Listens on 127.0.0.1:8856 only. nginx exposes it at /port-app/hub/ behind
HTTP basic auth. The Gate Hub bearer token is read from /etc/gate-hub.env on
the server and injected here; it is never sent to the browser.

Only an allowlist of Gate Hub endpoints is forwarded.
"""
import hmac
import json
import os
import re
import sys
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HOST = "127.0.0.1"
PORT = int(os.environ.get("PORT_APP_PROXY_PORT", "8856"))
HUB = os.environ.get("GATE_HUB_UPSTREAM", "http://127.0.0.1:8853")
ENV_FILE = os.environ.get("GATE_HUB_ENV", "/etc/gate-hub.env")
ACCESS_FILE = os.environ.get("PORT_APP_ACCESS", "/etc/port-app-proxy.env")

ALLOW = {
    ("GET", "/api/mic"),
    ("GET", "/api/apps"),
    ("GET", "/api/catalog"),
    ("POST", "/api/mic/assign"),
    ("POST", "/api/mic/reclaim"),
    ("POST", "/api/voice/resolve"),
    ("POST", "/api/connect"),
}


def read_env(path):
    out = {}
    try:
        with open(path, encoding="utf-8") as f:
            for line in f:
                line = line.strip()
                if not line or line.startswith("#") or "=" not in line:
                    continue
                k, v = line.split("=", 1)
                out[k.strip()] = v.strip().strip('"').strip("'")
    except OSError:
        pass
    return out


class Handler(BaseHTTPRequestHandler):
    server_version = "port-app-proxy/1.0"

    def log_message(self, fmt, *args):
        sys.stderr.write("%s - %s\n" % (self.address_string(), fmt % args))

    def _send(self, code, body, ctype="application/json; charset=utf-8"):
        data = body if isinstance(body, bytes) else json.dumps(body, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(data)

    def _access_ok(self):
        # Defence in depth: nginx sets X-Port-App-Access after basic auth.
        expected = read_env(ACCESS_FILE).get("PORT_APP_PROXY_SECRET", "")
        got = self.headers.get("X-Port-App-Access") or ""
        return bool(expected) and hmac.compare_digest(got, expected)

    def _route(self):
        path = self.path.split("?", 1)[0]
        query = self.path.split("?", 1)[1] if "?" in self.path else ""
        path = re.sub(r"/+$", "", path) or "/"
        return path, query

    def _handle(self, method):
        if not self._access_ok():
            return self._send(403, {"ok": False, "error": "forbidden"})
        path, query = self._route()
        if path == "/healthz":
            return self._send(200, {"ok": True, "service": "port-app-proxy"})
        if (method, path) not in ALLOW:
            return self._send(404, {"ok": False, "error": "not_allowed"})
        token = read_env(ENV_FILE).get("GATE_HUB_TOKEN", "")
        if not token:
            return self._send(503, {"ok": False, "error": "hub_token_missing"})
        length = int(self.headers.get("Content-Length") or 0)
        if length > 256 * 1024:
            return self._send(413, {"ok": False, "error": "too_large"})
        body = self.rfile.read(length) if length else None
        url = HUB + path + (("?" + query) if query and path == "/api/catalog" else "")
        req = urllib.request.Request(url, data=body, method=method)
        req.add_header("Authorization", "Bearer " + token)
        req.add_header("Accept", "application/json")
        if body is not None:
            req.add_header("Content-Type", "application/json")
        try:
            with urllib.request.urlopen(req, timeout=40) as resp:
                return self._send(resp.status, resp.read())
        except urllib.error.HTTPError as e:
            return self._send(e.code, e.read() or b"{}")
        except Exception:
            return self._send(502, {"ok": False, "error": "hub_unreachable"})

    def do_GET(self):
        self._handle("GET")

    def do_POST(self):
        self._handle("POST")


if __name__ == "__main__":
    ThreadingHTTPServer((HOST, PORT), Handler).serve_forever()
