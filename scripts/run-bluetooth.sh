#!/usr/bin/env bash
# Launch Pokemon Yellow with the project-local Switch 2 Bluetooth bridge.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
HELPER_PACKAGE="$ROOT/tools/procon2-mac"
HELPER="$HELPER_PACKAGE/.build/release/procon2"

if [ ! -x "$HELPER" ]; then
  command -v swift >/dev/null 2>&1 || {
    printf 'error: Swift is required to build the Bluetooth helper\n' >&2
    exit 1
  }
  printf 'Building the Switch 2 Bluetooth helper...\n'
  swift build -c release --package-path "$HELPER_PACKAGE"
fi

"$HELPER" game &
BRIDGE_PID=$!

cleanup() {
  kill "$BRIDGE_PID" 2>/dev/null || true
  wait "$BRIDGE_PID" 2>/dev/null || true
}
trap cleanup EXIT INT TERM

POKEPORT_BLE_GAMEPAD=1 "$ROOT/scripts/run.sh" --game=yellow "$@"
