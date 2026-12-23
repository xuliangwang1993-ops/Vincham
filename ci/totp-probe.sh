#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
cargo build -q --locked --no-default-features -p soundtitle-core
so=$PWD/target/debug/libsoundtitle_core.so
cd apps/mobile
base=$(mktemp -d); trap 'rm -rf "$base"' EXIT
key=$(python3 -c 'import base64;print(base64.b64encode(bytes([7]*32)).decode())')
other=$(python3 -c 'import base64;print(base64.b64encode(bytes([9]*32)).decode())')
probe(){ timeout 60 dart tool/totp_probe.dart "$so" "$@" | grep -E '^(PASS|ACCOUNT) '; }

d1=$base/one
account=$(probe "$d1" dev-a "$key" fresh | awk '/^ACCOUNT/{print $2}')
test -n "$account"
probe "$d1" dev-a "$key" restart "$account" | grep -q '^PASS restart$'
probe "$d1" dev-a "$other" wrongkey | grep -q '^PASS wrongkey$'
probe "$d1" dev-b "$key" wrongdevice | grep -q '^PASS wrongdevice$'
probe "$d1" dev-a "$key" remove "$account" | grep -q '^PASS remove$'

d2=$base/two
probe "$d2" dev-a "$key" seed >/dev/null
python3 - "$d2" <<'PY'
import sqlite3,sys
p=sys.argv[1]+'/soundtitle_totp.sqlite3'
with sqlite3.connect(p) as db:
    db.execute("UPDATE totp_accounts SET secret_ciphertext = zeroblob(length(secret_ciphertext))")
PY
probe "$d2" dev-a "$key" damaged | grep -q '^PASS damaged$'

python3 - "$d1" "$d2" <<'PY'
import os,sys
for root in sys.argv[1:]:
    p=root+'/soundtitle_totp.sqlite3'
    assert os.stat(p).st_mode & 0o777 == 0o600
    assert os.stat(root).st_mode & 0o777 == 0o700
    data=open(p,'rb').read()
    assert b'GEZDGNBV' not in data and b'12345678901234567890' not in data
PY
echo "totp probe ok"
