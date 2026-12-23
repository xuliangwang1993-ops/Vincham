#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
cargo build -q --locked --no-default-features -p soundtitle-core
so=$PWD/target/debug/libsoundtitle_core.so
cd apps/mobile
d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
probe(){ timeout 30 dart tool/native_probe.dart "$so" "$d" "$1" "$2"; }
probe owner fresh
probe owner restart
probe other wrong
python3 - "$d" <<'PY'
import sqlite3,sys,os,json
p=sys.argv[1]+'/soundtitle_audit.sqlite3'
assert os.stat(p).st_mode&0o777==0o600
with sqlite3.connect(p) as db:
 rows=[json.loads(r[0]) for r in db.execute('select event_json from audit_events order by sequence')]
 assert rows[0]['event_type']=='core.initialize'
 assert all(r['event_type']=='enrollment.start' for r in rows[1:])
 assert all(r['outcome']=='rejected' for r in rows[1:])
 db.execute("update audit_events set event_hash=? where sequence=1",('0'*64,))
PY
probe owner damaged
