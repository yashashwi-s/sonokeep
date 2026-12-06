#!/usr/bin/env bash
# SonoKeep Zero-Network Soak Verification Script
# Launches dist/SonoKeep.app in a clean isolated data directory (default settings:
# Last.fm OFF, ListenBrainz OFF, Discord OFF, tag writing OFF, no telemetry)
# and samples `lsof -nP -i -a -p <pid>` periodically to prove 0 idle network sockets.
#
# Usage:
#   ./scripts/verify-zero-network-soak.sh [--duration 1800] [--interval 5] [--app dist/SonoKeep.app] [--scan-folder /path] [--log /path/to/log]

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_BUNDLE="$ROOT_DIR/dist/SonoKeep.app"
DURATION_SEC=1800
INTERVAL_SEC=5
SCAN_FOLDER=""
LOG_FILE=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --duration) DURATION_SEC="$2"; shift 2 ;;
        --interval) INTERVAL_SEC="$2"; shift 2 ;;
        --app) APP_BUNDLE="$2"; shift 2 ;;
        --scan-folder) SCAN_FOLDER="$2"; shift 2 ;;
        --log) LOG_FILE="$2"; shift 2 ;;
        *) echo "Unknown option: $1" >&2; exit 2 ;;
    esac
done

APP_BIN="$APP_BUNDLE/Contents/MacOS/SonoKeep"
if [[ ! -x "$APP_BIN" ]]; then
    echo "ERROR: SonoKeep executable not found at $APP_BIN" >&2
    echo "Run ./scripts/package-app.sh release first." >&2
    exit 1
fi

TEMP_DATA_DIR="$(mktemp -d "${TMPDIR:-/tmp}/sonokeep-netsoak-XXXXXX")"
APP_PID=""

cleanup() {
    if [[ -n "$APP_PID" ]] && kill -0 "$APP_PID" 2>/dev/null; then
        kill "$APP_PID" 2>/dev/null || true
        sleep 1
        kill -9 "$APP_PID" 2>/dev/null || true
    fi
    rm -rf "$TEMP_DATA_DIR"
}
trap cleanup EXIT INT TERM

emit() {
    if [[ -n "$LOG_FILE" ]]; then
        printf '%s\n' "$1" | tee -a "$LOG_FILE"
    else
        printf '%s\n' "$1"
    fi
}

if [[ -n "$LOG_FILE" ]]; then
    mkdir -p "$(dirname "$LOG_FILE")"
    : > "$LOG_FILE"
fi

emit "=== SonoKeep Zero-Network Soak Audit ==="
emit "StartedUTC: $(date -u +"%Y-%m-%dT%H:%M:%SZ")"
emit "AppBinary: $APP_BIN"
emit "IsolatedDataDir: $TEMP_DATA_DIR"
emit "DurationSec: $DURATION_SEC | SampleIntervalSec: $INTERVAL_SEC"
if [[ -n "$SCAN_FOLDER" ]]; then
    emit "ScanFolder: $SCAN_FOLDER"
else
    emit "ScanFolder: <none (default first-run clean state)>"
fi

LAUNCH_ENV=(
    "SONOKEEP_DATA_DIR=$TEMP_DATA_DIR"
)
if [[ -n "$SCAN_FOLDER" ]]; then
    LAUNCH_ENV+=("SONOKEEP_SCAN_FOLDER=$SCAN_FOLDER")
fi

env "${LAUNCH_ENV[@]}" "$APP_BIN" >/dev/null 2>&1 &
APP_PID=$!
emit "Launched SonoKeep PID=$APP_PID"

# Give the process 1s to initialize
sleep 1
if ! kill -0 "$APP_PID" 2>/dev/null; then
    emit "ERROR: SonoKeep exited unexpectedly right after launch."
    exit 1
fi

SAMPLES=0
TOTAL_SOCKETS=0
NONZERO_SAMPLES=0
ELAPSED=0

while (( ELAPSED <= DURATION_SEC )); do
    if ! kill -0 "$APP_PID" 2>/dev/null; then
        emit "ERROR: SonoKeep PID=$APP_PID exited prematurely at t=${ELAPSED}s."
        exit 1
    fi
    TS="$(date -u +"%H:%M:%SZ")"
    LSOF_OUT="$(lsof -nP -i -a -p "$APP_PID" 2>/dev/null || true)"
    if [[ -z "$LSOF_OUT" ]]; then
        SOCK_COUNT=0
    else
        # Subtract header line
        SOCK_COUNT="$(printf '%s\n' "$LSOF_OUT" | tail -n +2 | grep -c . || true)"
    fi
    SAMPLES=$((SAMPLES + 1))
    TOTAL_SOCKETS=$((TOTAL_SOCKETS + SOCK_COUNT))
    if (( SOCK_COUNT > 0 )); then
        NONZERO_SAMPLES=$((NONZERO_SAMPLES + 1))
        emit "[t=${ELAPSED}s $TS] sockets=$SOCK_COUNT (NON-ZERO!)"
        emit "$LSOF_OUT"
    else
        emit "[t=${ELAPSED}s $TS] lsof -nP -i -a -p $APP_PID -> 0 sockets"
    fi

    if (( ELAPSED >= DURATION_SEC )); then
        break
    fi
    SLEEP_STEP="$INTERVAL_SEC"
    if (( ELAPSED + SLEEP_STEP > DURATION_SEC )); then
        SLEEP_STEP=$((DURATION_SEC - ELAPSED))
    fi
    sleep "$SLEEP_STEP"
    ELAPSED=$((ELAPSED + SLEEP_STEP))
done

emit ""
emit "--- Summary ---"
emit "FinishedUTC: $(date -u +"%Y-%m-%dT%H:%M:%SZ")"
emit "TotalSamples: $SAMPLES"
emit "NonZeroSamples: $NONZERO_SAMPLES"
emit "TotalObservedSockets: $TOTAL_SOCKETS"
if (( NONZERO_SAMPLES == 0 )); then
    emit "RESULT: PASS (0 network sockets observed across $SAMPLES samples over ${DURATION_SEC}s)"
    exit 0
else
    emit "RESULT: FAIL ($NONZERO_SAMPLES samples had open network sockets)"
    exit 1
fi
