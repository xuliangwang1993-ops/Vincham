#!/usr/bin/env bash
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

OVERALL=0

print_status() {
  local label="$1"
  local status="$2"
  local detail="${3:-}"
  if [ -n "$detail" ]; then
    printf '[%s] %s (%s)\n' "$status" "$label" "$detail"
  else
    printf '[%s] %s\n' "$status" "$label"
  fi
}

# 1. cargo fmt --all -- --check
if cargo fmt --all -- --check; then
  print_status "cargo fmt" "PASS"
else
  print_status "cargo fmt" "FAIL"
  OVERALL=1
fi

# 2. cargo test --locked --workspace
CARGO_LOG="$(mktemp)"
(set -o pipefail; cargo test --locked --workspace 2>&1 | tee "$CARGO_LOG")
CARGO_RC=$?
CARGO_SUITES=$(grep -c '^test result:' "$CARGO_LOG" || true)
CARGO_PASSED=$(awk '/^test result:/ { for (i=1; i<=NF; i++) if ($i=="passed;") sum+=$(i-1) } END { print sum+0 }' "$CARGO_LOG")
CARGO_FAILED=$(awk '/^test result:/ { for (i=1; i<=NF; i++) if ($i=="failed;") sum+=$(i-1) } END { print sum+0 }' "$CARGO_LOG")
rm -f "$CARGO_LOG"
if [ "$CARGO_RC" -eq 0 ]; then
  print_status "cargo test --locked --workspace" "PASS" "suites=${CARGO_SUITES}, passed=${CARGO_PASSED}, failed=${CARGO_FAILED}"
else
  print_status "cargo test --locked --workspace" "FAIL" "suites=${CARGO_SUITES}, passed=${CARGO_PASSED}, failed=${CARGO_FAILED}"
  OVERALL=1
fi

# 3. apps/mobile: flutter analyze && flutter test
ANALYZE_RC=0
if (cd apps/mobile && flutter analyze); then
  print_status "flutter analyze" "PASS"
else
  print_status "flutter analyze" "FAIL"
  ANALYZE_RC=1
  OVERALL=1
fi

FLUTTER_LOG="$(mktemp)"
(set -o pipefail; cd apps/mobile && flutter test 2>&1 | tee "$FLUTTER_LOG")
FLUTTER_RC=$?
FLUTTER_SUMMARY=$(grep -Eo '\+[0-9]+( -[0-9]+)?: .*' "$FLUTTER_LOG" | tail -n 1 || true)
rm -f "$FLUTTER_LOG"
if [ "$FLUTTER_RC" -eq 0 ]; then
  print_status "flutter test" "PASS" "${FLUTTER_SUMMARY:-ok}"
else
  print_status "flutter test" "FAIL" "${FLUTTER_SUMMARY:-exit=$FLUTTER_RC}"
  OVERALL=1
fi

# 4. workers/audio-postprocess: npm test (only if node_modules exists)
if [ -d workers/audio-postprocess/node_modules ]; then
  WORKER_LOG="$(mktemp)"
  (set -o pipefail; cd workers/audio-postprocess && npm test 2>&1 | tee "$WORKER_LOG")
  WORKER_RC=$?
  rm -f "$WORKER_LOG"
  if [ "$WORKER_RC" -eq 0 ]; then
    print_status "worker npm test" "PASS"
  else
    print_status "worker npm test" "FAIL" "exit=$WORKER_RC"
    OVERALL=1
  fi
else
  print_status "worker npm test" "SKIP" "workers/audio-postprocess/node_modules missing"
fi

exit "$OVERALL"
