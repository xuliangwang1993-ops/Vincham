#!/usr/bin/env python3
"""Asserts gatemcp exposes no tool that reads OTP / verification codes."""
import json, os, sys, urllib.request

URL = os.environ.get("GATEMCP_URL", "http://127.0.0.1:8851/mcp")
EXPECTED = {"gate_list_apps", "soundtitle_voice_status", "gate_lock_status", "gate_bridge_call",
            "gate_voice_resolve", "gate_mic_assign", "gate_mic_reclaim"}
FORBIDDEN = ("otp", "sms", "imessage", "verification_code", "code_read", "read_code", "inbox")

def token():
    for line in open("/etc/gate-mcp.env"):
        if line.startswith("GATE_MCP_TOKEN="):
            return line.split("=", 1)[1].strip().strip('"').strip("'")
    return ""

def rpc(method, params=None, session=None):
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params or {}}).encode()
    h = {"Content-Type": "application/json", "Accept": "application/json, text/event-stream",
         "Authorization": "Bearer " + token()}
    if session:
        h["Mcp-Session-Id"] = session
    req = urllib.request.Request(URL, data=body, headers=h, method="POST")
    with urllib.request.urlopen(req, timeout=15) as r:
        raw = r.read().decode()
        sid = r.headers.get("Mcp-Session-Id")
    if raw.lstrip().startswith("event:") or "\ndata:" in raw or raw.startswith("data:"):
        raw = [l[5:] for l in raw.splitlines() if l.startswith("data:")][-1]
    return json.loads(raw), sid

_, sid = rpc("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "otp-test", "version": "1"}})
try:
    body = json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}).encode()
    h = {"Content-Type": "application/json", "Accept": "application/json, text/event-stream", "Authorization": "Bearer " + token()}
    if sid: h["Mcp-Session-Id"] = sid
    urllib.request.urlopen(urllib.request.Request(URL, data=body, headers=h, method="POST"), timeout=10).read()
except Exception:
    pass
res, _ = rpc("tools/list", {}, sid)
names = sorted(t["name"] for t in res["result"]["tools"])
print("tools:", names)
bad = [n for n in names if any(f in n.lower() for f in FORBIDDEN)]
descs = json.dumps(res["result"]["tools"], ensure_ascii=False).lower()
assert not bad, "code-reading tool found: %r" % bad
assert set(names) == EXPECTED, "tool set changed: %r" % names
assert "/api/otp" not in descs and "otp" not in descs
# calling a hypothetical otp tool must fail
try:
    r2, _ = rpc("tools/call", {"name": "otp_latest", "arguments": {}}, sid)
    assert "error" in r2 or r2.get("result", {}).get("isError"), r2
    print("tools/call otp_latest ->", json.dumps(r2, ensure_ascii=False)[:160])
except urllib.error.HTTPError as e:
    print("tools/call otp_latest -> HTTP", e.code)
print("PASS: gatemcp has no OTP/code-reading tool")
