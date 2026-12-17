#!/usr/bin/env bash
# Boot an isolated PocketScribe backend and run the Flutter end-to-end suite.
# Usage: scripts/run-flutter-e2e.sh [--device <id>] [--host <ipv4-or-hostname>] [-- <flutter test args>]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

DEVICE=""
HOST=""
EXTRA=()

usage() {
  echo "usage: scripts/run-flutter-e2e.sh [--device <id>] [--host <ipv4-or-hostname>] [-- <flutter test args>]" >&2
  exit 2
}

while [ $# -gt 0 ]; do
  case "$1" in
    --device)
      [ $# -ge 2 ] || usage
      DEVICE="$2"
      shift 2
      ;;
    --host)
      [ $# -ge 2 ] || usage
      HOST="$2"
      shift 2
      ;;
    --)
      shift
      EXTRA=("$@")
      break
      ;;
    *)
      usage
      ;;
  esac
done

if [ -n "$HOST" ] && ! printf '%s' "$HOST" | grep -Eq '^[A-Za-z0-9._-]+$'; then
  echo "error: --host must be a hostname or IPv4 address, with no scheme, port, or slash" >&2
  usage
fi

pick_python() {
  local candidate
  for candidate in "$ROOT/backend/.venv/bin/python" "$ROOT/.venv/bin/python"; do
    if [ -x "$candidate" ] && "$candidate" -c "import fastapi, sqlmodel, uvicorn" >/dev/null 2>&1; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  if command -v python3 >/dev/null 2>&1 && python3 -c "import fastapi, sqlmodel, uvicorn" >/dev/null 2>&1; then
    printf '%s\n' python3
    return 0
  fi
  if command -v python >/dev/null 2>&1 && python -c "import fastapi, sqlmodel, uvicorn" >/dev/null 2>&1; then
    printf '%s\n' python
    return 0
  fi
  if command -v uv >/dev/null 2>&1; then
    printf '%s\n' uv
    return 0
  fi
  echo "ERROR: No Python environment with fastapi/sqlmodel/uvicorn found (checked backend/.venv, .venv, python3, python, uv)." >&2
  return 1
}

PY="$(pick_python)"

run_python() {
  if [ "$PY" = "uv" ]; then
    uv run --no-project --python 3.12 --with-requirements "$ROOT/backend/requirements.txt" python "$@"
  else
    "$PY" "$@"
  fi
}

lan_ip() {
  if [ -n "$HOST" ]; then
    printf '%s\n' "$HOST"
    return 0
  fi
  local ip="" iface=""
  if [ "$(uname -s)" = "Darwin" ]; then
    iface="$(route -n get 1.1.1.1 2>/dev/null | awk '/interface:/{print $2; exit}')"
    if [ -n "$iface" ]; then
      ip="$(ipconfig getifaddr "$iface" 2>/dev/null || true)"
    fi
    if [ -z "$ip" ]; then
      ip="$(ipconfig getifaddr en0 2>/dev/null || true)"
    fi
    if [ -z "$ip" ]; then
      ip="$(ipconfig getifaddr en1 2>/dev/null || true)"
    fi
  else
    ip="$(ip route get 1.1.1.1 2>/dev/null | awk '{for (i = 1; i <= NF; i++) if ($i == "src") { print $(i + 1); exit }}')"
  fi
  if [ -z "$ip" ]; then
    echo "Unable to detect host LAN IP; pass --host <ip>" >&2
    return 1
  fi
  printf '%s\n' "$ip"
}

# host | ios-simulator | android-emulator | physical
TARGET="host"
if [ -n "$DEVICE" ]; then
  if printf '%s' "$DEVICE" | grep -Eq '^emulator-'; then
    TARGET="android-emulator"
  else
    DEVICES_JSON="$(cd "$ROOT/app" && flutter devices --machine 2>/dev/null || true)"
    PARSED="$(printf '%s' "$DEVICES_JSON" | run_python -c '
import json, sys
raw = sys.stdin.read()
start = raw.find("[")
if start < 0:
    start = raw.find("{")
if start < 0:
    sys.exit(3)
data = json.loads(raw[start:])
if isinstance(data, dict):
    data = data.get("devices") or []
want = sys.argv[1]
for device in data:
    if device.get("id") != want:
        continue
    platform = str(device.get("targetPlatform") or "")
    emulator = "1" if device.get("emulator") else "0"
    print(emulator + "\t" + platform)
    sys.exit(0)
sys.exit(2)
' "$DEVICE")" || {
      echo "error: device '$DEVICE' was not found in flutter devices" >&2
      exit 1
    }
    EMU="${PARSED%%$'\t'*}"
    PLATFORM="${PARSED#*$'\t'}"
    if [ "$EMU" = "1" ] && printf '%s' "$PLATFORM" | grep -Eq '^ios'; then
      TARGET="ios-simulator"
    elif [ "$EMU" = "1" ] && printf '%s' "$PLATFORM" | grep -Eq '^android'; then
      TARGET="android-emulator"
    elif [ "$EMU" = "0" ]; then
      TARGET="physical"
    else
      echo "error: cannot classify device '$DEVICE' ($PLATFORM)" >&2
      exit 1
    fi
  fi
fi

case "$TARGET" in
  host|ios-simulator)
    BIND="127.0.0.1"
    ORIGIN_HOST="127.0.0.1"
    ;;
  android-emulator)
    BIND="127.0.0.1"
    ORIGIN_HOST="10.0.2.2"
    ;;
  physical)
    BIND="0.0.0.0"
    ORIGIN_HOST="$(lan_ip)"
    ;;
esac

PORT="$(run_python -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')"
ORIGIN="http://${ORIGIN_HOST}:${PORT}"
E2E_DATA_DIR="$(mktemp -d "${TMPDIR:-/tmp}/ps-e2e-data.XXXXXX")"
echo "E2E_DATA_DIR=$E2E_DATA_DIR"
LOG="$(mktemp "${TMPDIR:-/tmp}/ps-e2e-log.XXXXXX")"
SECRET_KEY="$(run_python -c 'import secrets; print(secrets.token_hex(32))')"
UVICORN_PID=""

cleanup() {
  local code=$?
  set +e
  if [ -n "$UVICORN_PID" ]; then
    kill "$UVICORN_PID" >/dev/null 2>&1
    wait "$UVICORN_PID" >/dev/null 2>&1
  fi
  if [ -n "${E2E_DATA_DIR:-}" ] && [ -d "$E2E_DATA_DIR" ]; then
    rm -rf "$E2E_DATA_DIR"
  fi
  rm -f "$LOG"
  exit "$code"
}
trap cleanup EXIT

(
  cd "$ROOT/backend"
  export DATA_DIR="$E2E_DATA_DIR"
  export TRANSCRIBE_ENGINE=mock
  export LLM_ENGINE=mock
  export ALLOW_REGISTRATION=true
  export SECRET_KEY="$SECRET_KEY"
  if [ "$PY" = "uv" ]; then
    exec uv run --no-project --python 3.12 --with-requirements "$ROOT/backend/requirements.txt" \
      python -m uvicorn app.main:app --host "$BIND" --port "$PORT"
  else
    exec "$PY" -m uvicorn app.main:app --host "$BIND" --port "$PORT"
  fi
) >"$LOG" 2>&1 &
UVICORN_PID=$!

ready=0
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30; do
  if ! kill -0 "$UVICORN_PID" >/dev/null 2>&1; then
    echo "uvicorn exited before /health returned 200" >&2
    tail -n 40 "$LOG" >&2 || true
    exit 1
  fi
  code="$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:${PORT}/health" || true)"
  if [ "$code" = "200" ]; then
    ready=1
    break
  fi
  sleep 1
done
if [ "$ready" -ne 1 ]; then
  echo "timed out waiting for $ORIGIN/health" >&2
  tail -n 40 "$LOG" >&2 || true
  exit 1
fi

echo "PS_E2E_ORIGIN=$ORIGIN"
set +e
if [ -n "$DEVICE" ]; then
  if [ "${#EXTRA[@]}" -gt 0 ]; then
    (cd "$ROOT/app" && flutter test integration_test/end_to_end_test.dart -d "$DEVICE" --dart-define="PS_E2E_ORIGIN=$ORIGIN" "${EXTRA[@]}")
  else
    (cd "$ROOT/app" && flutter test integration_test/end_to_end_test.dart -d "$DEVICE" --dart-define="PS_E2E_ORIGIN=$ORIGIN")
  fi
else
  # Live binding: the host suite talks to a real server, and the fake-async
  # test clock never delivers those socket completions.
  if [ "${#EXTRA[@]}" -gt 0 ]; then
    (cd "$ROOT/app" && FLUTTER_TEST=false flutter test test/e2e/end_to_end_host_test.dart --dart-define="PS_E2E_ORIGIN=$ORIGIN" "${EXTRA[@]}")
  else
    (cd "$ROOT/app" && FLUTTER_TEST=false flutter test test/e2e/end_to_end_host_test.dart --dart-define="PS_E2E_ORIGIN=$ORIGIN")
  fi
fi
test_code=$?
set -e
if ! kill -0 "$UVICORN_PID" >/dev/null 2>&1; then
  echo "uvicorn exited during the end-to-end run" >&2
  tail -n 40 "$LOG" >&2 || true
  exit 1
fi
exit "$test_code"
