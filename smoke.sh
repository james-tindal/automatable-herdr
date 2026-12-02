#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP="${APP:-$ROOT/artifacts/herdr-app}"
AGENT="${AGENT:-$ROOT/artifacts/gpui-agent}"
LOG="${LOG:-$ROOT/smoke.log}"
[[ -x "$APP" ]] || { echo "App is missing or not executable: $APP" >&2; exit 1; }
[[ -x "$AGENT" ]] || { echo "gpui-agent is missing or not executable: $AGENT" >&2; exit 1; }
"$AGENT" launch -- "$APP" >"$LOG" 2>&1
cleanup() { "$AGENT" close; }
trap cleanup EXIT
"$AGENT" snapshot -i
