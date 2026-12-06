#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_PATH="$ROOT_DIR/dist/SonoKeep.app"
APP_BIN="$APP_PATH/Contents/MacOS/SonoKeep"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
ARTIFACTS_DIR="$ROOT_DIR/dist/qa-artifacts"

LIBRARY_PATH=""
REBUILD=0
KEEP_TEMP=0

usage() {
    cat <<'EOF'
Usage: scripts/run-real-world-qa.sh [options] [library_path]

Safely launches dist/SonoKeep.app in an isolated temporary SONOKEEP_DATA_DIR
(never modifying ~/Library/Application Support/SonoKeep or source audio files),
measures cold launch, idle CPU/RSS, idle network sockets, AppleScript & URL routing,
captures Dark/Light Mode screenshots, and quits cleanly.

Options:
  --library <path>   Optional local music folder to index in .nonDestructive mode
                     (defaults to isolated demo library fixture when omitted)
  --rebuild          Rebuild dist/SonoKeep.app in release configuration before QA
  --keep-temp        Keep the temporary SONOKEEP_DATA_DIR and logs after exit
  -h, --help         Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --library)
            if [[ $# -lt 2 ]]; then
                echo "ERROR: --library requires a path argument." >&2
                exit 2
            fi
            LIBRARY_PATH="$2"
            shift 2
            ;;
        --library=*)
            LIBRARY_PATH="${1#--library=}"
            shift
            ;;
        --rebuild)
            REBUILD=1
            shift
            ;;
        --keep-temp)
            KEEP_TEMP=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        -*)
            echo "ERROR: Unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
        *)
            if [[ -z "$LIBRARY_PATH" ]]; then
                LIBRARY_PATH="$1"
                shift
            else
                echo "ERROR: Unexpected positional argument: $1" >&2
                exit 2
            fi
            ;;
    esac
done

if [[ -n "$LIBRARY_PATH" ]]; then
    if [[ ! -d "$LIBRARY_PATH" ]]; then
        echo "ERROR: Library folder does not exist: $LIBRARY_PATH" >&2
        exit 2
    fi
    LIBRARY_PATH="$(cd "$LIBRARY_PATH" && pwd)"
fi

if [[ -d "/Applications/Xcode.app/Contents/Developer" ]]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

if [[ "$REBUILD" -eq 1 || ! -x "$APP_BIN" ]]; then
    echo "==> Building release bundle via scripts/package-app.sh release..."
    "$ROOT_DIR/scripts/package-app.sh" release
fi

if [[ ! -d "$APP_PATH" || ! -x "$APP_BIN" ]]; then
    echo "ERROR: App bundle missing at $APP_PATH" >&2
    exit 1
fi

echo "==> Verifying bundle integrity..."
plutil -lint "$APP_PATH/Contents/Info.plist"
xmllint --noout "$APP_PATH/Contents/Resources/SonoKeep.sdef"
codesign --verify --deep --strict "$APP_PATH"

if pgrep -x "SonoKeep" >/dev/null 2>&1; then
    echo "ERROR: Another SonoKeep instance is already running. Quit it before running isolated QA." >&2
    exit 1
fi

QA_TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/sonokeep-qa.XXXXXX")"
QA_DATA_DIR="$QA_TMP_DIR/data"
QA_LOG_DARK="$QA_TMP_DIR/sonokeep-dark.log"
QA_LOG_LIGHT="$QA_TMP_DIR/sonokeep-light.log"
WINCHECK_BIN="$QA_TMP_DIR/wincheck"
mkdir -p "$QA_DATA_DIR" "$ARTIFACTS_DIR"

APP_PID=""
cleanup() {
    local exit_code=$?
    if [[ -n "${APP_PID:-}" ]] && kill -0 "$APP_PID" 2>/dev/null; then
        osascript -e "tell application \"$APP_PATH\" to quit" >/dev/null 2>&1 || true
        for _ in $(seq 1 20); do
            if ! kill -0 "$APP_PID" 2>/dev/null; then
                break
            fi
            sleep 0.25
        done
        if kill -0 "$APP_PID" 2>/dev/null; then
            kill -TERM "$APP_PID" 2>/dev/null || true
            sleep 0.5
            kill -KILL "$APP_PID" 2>/dev/null || true
        fi
    fi
    if [[ "$KEEP_TEMP" -eq 1 ]]; then
        echo "==> Preserved temp QA dir: $QA_TMP_DIR"
    else
        rm -rf "$QA_TMP_DIR"
    fi
    exit "$exit_code"
}
trap cleanup EXIT INT TERM

# Compile tiny native CoreGraphics window-ID inspector before launch (in-process polling avoids fork overhead)
cat > "$QA_TMP_DIR/wincheck.swift" <<'SWIFT'
import CoreGraphics
import Darwin
import Foundation

guard CommandLine.arguments.count > 1, let targetPID = Int32(CommandLine.arguments[1]) else {
    exit(1)
}
let timeoutMs = CommandLine.arguments.count > 2 ? (Int(CommandLine.arguments[2]) ?? 0) : 0
let start = DispatchTime.now().uptimeNanoseconds

func findWindowID() -> UInt32? {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    for win in list {
        guard let ownerPID = win[kCGWindowOwnerPID as String] as? Int32, ownerPID == targetPID,
              let layer = win[kCGWindowLayer as String] as? Int, layer == 0,
              let bounds = win[kCGWindowBounds as String] as? [String: Any],
              let width = bounds["Width"] as? Double, width >= 400,
              let height = bounds["Height"] as? Double, height >= 300,
              let wid = win[kCGWindowNumber as String] as? UInt32 else {
            continue
        }
        return wid
    }
    return nil
}

while true {
    if let wid = findWindowID() {
        print(wid)
        exit(0)
    }
    if timeoutMs <= 0 {
        exit(1)
    }
    if kill(targetPID, 0) != 0 {
        exit(1)
    }
    let elapsedMs = Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
    if elapsedMs >= timeoutMs {
        exit(1)
    }
    usleep(20_000)
}
SWIFT
swiftc -O "$QA_TMP_DIR/wincheck.swift" -o "$WINCHECK_BIN"

now_ms() {
    perl -MTime::HiRes=time -e 'printf "%.0f\n", time() * 1000'
}

wait_for_window_id() {
    local pid="$1"
    local timeout_iters="${2:-160}"
    local timeout_ms=$((timeout_iters * 50))
    "$WINCHECK_BIN" "$pid" "$timeout_ms" 2>/dev/null || return 1
}

wait_for_clean_exit() {
    local pid="$1"
    for _ in $(seq 1 30); do
        if ! kill -0 "$pid" 2>/dev/null; then
            wait "$pid" 2>/dev/null || true
            return 0
        fi
        sleep 0.2
    done
    return 1
}

echo "==> Registering $APP_PATH with LaunchServices..."
if [[ -x "$LSREGISTER" ]]; then
    "$LSREGISTER" -f "$APP_PATH"
fi

# Determine launch mode
LAUNCH_ARGS=("--data-dir" "$QA_DATA_DIR" "--suppress-onboarding")
if [[ -n "$LIBRARY_PATH" ]]; then
    MODE_LABEL="custom-library ($LIBRARY_PATH)"
    RSS_LIMIT_MB=350
    LAUNCH_ARGS+=("--scan-folder" "$LIBRARY_PATH")
else
    MODE_LABEL="demo-library"
    RSS_LIMIT_MB=180
    LAUNCH_ARGS+=("--demo-library")
fi

echo "==> Launching dist/SonoKeep.app in Dark Mode [$MODE_LABEL]..."
echo "    Isolated SONOKEEP_DATA_DIR: $QA_DATA_DIR"

DARK_FALLBACK_PNG="$QA_TMP_DIR/dark-fallback.png"
LIGHT_FALLBACK_PNG="$QA_TMP_DIR/light-fallback.png"

LAUNCH_START_MS="$(now_ms)"
if [[ -n "$LIBRARY_PATH" ]]; then
    SONOKEEP_DATA_DIR="$QA_DATA_DIR" \
    SONOKEEP_SUPPRESS_ONBOARDING="1" \
    SONOKEEP_SCAN_FOLDER="$LIBRARY_PATH" \
    SONOKEEP_APPEARANCE="dark" \
    SONOKEEP_SCREENSHOT_PATH="$DARK_FALLBACK_PNG" \
        "$APP_BIN" "${LAUNCH_ARGS[@]}" >"$QA_LOG_DARK" 2>&1 &
else
    SONOKEEP_DATA_DIR="$QA_DATA_DIR" \
    SONOKEEP_SUPPRESS_ONBOARDING="1" \
    SONOKEEP_DEMO_LIBRARY="1" \
    SONOKEEP_APPEARANCE="dark" \
    SONOKEEP_SCREENSHOT_PATH="$DARK_FALLBACK_PNG" \
        "$APP_BIN" "${LAUNCH_ARGS[@]}" >"$QA_LOG_DARK" 2>&1 &
fi
APP_PID=$!

DARK_WIN_ID="$(wait_for_window_id "$APP_PID" 160 || true)"
LAUNCH_END_MS="$(now_ms)"
if [[ -z "$DARK_WIN_ID" ]]; then
    echo "ERROR: SonoKeep window failed to appear within timeout." >&2
    cat "$QA_LOG_DARK" >&2 || true
    exit 1
fi

COLD_LAUNCH_MS=$((LAUNCH_END_MS - LAUNCH_START_MS))
COLD_LAUNCH_SEC="$(awk "BEGIN { printf \"%.3f\", $COLD_LAUNCH_MS / 1000.0 }")"

# Verify AppleScript dictionary responds as part of launch readiness
PLAYER_STATE=""
for _ in $(seq 1 40); do
    PLAYER_STATE="$(osascript -e "tell application \"$APP_PATH\" to get player state as string" 2>/dev/null || true)"
    if [[ -n "$PLAYER_STATE" ]]; then
        break
    fi
    sleep 0.05
done

if [[ -z "$PLAYER_STATE" ]]; then
    echo "ERROR: AppleScript did not respond after launch." >&2
    cat "$QA_LOG_DARK" >&2 || true
    exit 1
fi

echo "    Cold launch time: ${COLD_LAUNCH_SEC}s (threshold: < 3.0s), windowID=${DARK_WIN_ID}"
awk "BEGIN { exit !($COLD_LAUNCH_SEC < 3.0) }" || {
    echo "ERROR: Cold launch time ${COLD_LAUNCH_SEC}s exceeded 3.0s threshold." >&2
    exit 1
}

echo "==> Waiting for startup indexing to settle before resource measurement..."
if [[ -n "$LIBRARY_PATH" ]]; then
    sleep 4
    # Wait up to 30s for large folder scans to settle
    for _ in $(seq 1 30); do
        CUR_CPU="$(ps -p "$APP_PID" -o %cpu= | tr -d ' ')"
        if awk "BEGIN { exit !($CUR_CPU < 2.0) }"; then
            break
        fi
        sleep 1
    done
else
    # Wait for demo WAV synthesis + initial UI settle and ps decay window
    sleep 5
    for _ in $(seq 1 12); do
        CUR_CPU="$(ps -p "$APP_PID" -o %cpu= | tr -d ' ')"
        if awk "BEGIN { exit !($CUR_CPU < 2.0) }"; then
            break
        fi
        sleep 1
    done
fi

CPU_SAMPLE_1="$(ps -p "$APP_PID" -o %cpu= | tr -d ' ')"
sleep 1
CPU_SAMPLE_2="$(ps -p "$APP_PID" -o %cpu= | tr -d ' ')"
IDLE_CPU="$(awk "BEGIN { printf \"%.2f\", ($CPU_SAMPLE_1 + $CPU_SAMPLE_2) / 2.0 }")"
RSS_KB="$(ps -p "$APP_PID" -o rss= | tr -d ' ')"
IDLE_RSS_MB="$(awk "BEGIN { printf \"%.1f\", $RSS_KB / 1024.0 }")"
IDLE_SOCKETS_OUT="$(lsof -a -nP -p "$APP_PID" -i 2>/dev/null || true)"
IDLE_SOCKETS_COUNT="$(printf '%s\n' "$IDLE_SOCKETS_OUT" | awk 'NR > 1 && NF > 0 { c++ } END { print c + 0 }')"

echo "    Idle CPU: ${IDLE_CPU}% (samples: ${CPU_SAMPLE_1}%, ${CPU_SAMPLE_2}%; threshold: < 2.0%)"
echo "    Idle RSS: ${IDLE_RSS_MB} MB (threshold: < ${RSS_LIMIT_MB} MB)"
echo "    Idle Network Sockets: ${IDLE_SOCKETS_COUNT} (threshold: == 0)"

awk "BEGIN { exit !($IDLE_CPU < 2.0) }" || {
    echo "ERROR: Idle CPU ${IDLE_CPU}% exceeded 2.0% threshold." >&2
    exit 1
}
awk "BEGIN { exit !($IDLE_RSS_MB < $RSS_LIMIT_MB) }" || {
    echo "ERROR: Idle RSS ${IDLE_RSS_MB} MB exceeded ${RSS_LIMIT_MB} MB threshold." >&2
    exit 1
}
if [[ "$IDLE_SOCKETS_COUNT" -ne 0 ]]; then
    echo "ERROR: Expected 0 idle network sockets, found ${IDLE_SOCKETS_COUNT}:" >&2
    echo "$IDLE_SOCKETS_OUT" >&2
    exit 1
fi

echo "==> Running live AppleScript checks..."
AS_STATE="$(osascript -e "tell application \"$APP_PATH\" to get player state as string")"
echo "    Initial player state: $AS_STATE"
if [[ "$AS_STATE" != "stopped" ]]; then
    echo "ERROR: Expected initial player state 'stopped', got '$AS_STATE'" >&2
    exit 1
fi

if [[ -z "$LIBRARY_PATH" ]]; then
    AS_SEARCH="$(osascript -e "tell application \"$APP_PATH\" to search \"Beethoven\"")"
    echo "    search \"Beethoven\": $AS_SEARCH"
    if [[ "$AS_SEARCH" != *"Beethoven"* && "$AS_SEARCH" != *"Symphony"* ]]; then
        echo "ERROR: Expected Beethoven search hit in demo library, got: $AS_SEARCH" >&2
        exit 1
    fi
else
    AS_SEARCH="$(osascript -e "tell application \"$APP_PATH\" to search \"a\"")"
    echo "    search \"a\": $AS_SEARCH"
fi

osascript -e "tell application \"$APP_PATH\" to play"
sleep 0.6
AS_PLAYING="$(osascript -e "tell application \"$APP_PATH\" to get player state as string")"
echo "    After play -> player state: $AS_PLAYING"
if [[ "$AS_PLAYING" != "playing" ]]; then
    echo "ERROR: Expected player state 'playing' after play command, got '$AS_PLAYING'" >&2
    exit 1
fi

AS_TRACK_INFO="$(osascript -e "tell application \"$APP_PATH\" to get {name, artist, album} of current track")"
echo "    current track: $AS_TRACK_INFO"
if [[ -z "$AS_TRACK_INFO" ]]; then
    echo "ERROR: Expected non-empty current track metadata while playing." >&2
    exit 1
fi

osascript -e "tell application \"$APP_PATH\" to stop"
sleep 0.4
AS_STOPPED="$(osascript -e "tell application \"$APP_PATH\" to get player state as string")"
echo "    After stop -> player state: $AS_STOPPED"
if [[ "$AS_STOPPED" != "stopped" ]]; then
    echo "ERROR: Expected player state 'stopped' after stop command, got '$AS_STOPPED'" >&2
    exit 1
fi

echo "==> Running live sonokeep:// URL routing checks..."
open "sonokeep://controls/playpause"
sleep 0.7
URL_PLAYING="$(osascript -e "tell application \"$APP_PATH\" to get player state as string")"
echo "    sonokeep://controls/playpause -> player state: $URL_PLAYING"
if [[ "$URL_PLAYING" != "playing" ]]; then
    echo "ERROR: Expected 'playing' after sonokeep://controls/playpause, got '$URL_PLAYING'" >&2
    exit 1
fi

open "sonokeep://search?q=flac"
sleep 0.5
if ! kill -0 "$APP_PID" 2>/dev/null; then
    echo "ERROR: App crashed after sonokeep://search?q=flac" >&2
    exit 1
fi

open "sonokeep://controls/stop"
sleep 0.6
URL_STOPPED="$(osascript -e "tell application \"$APP_PATH\" to get player state as string")"
echo "    sonokeep://controls/stop -> player state: $URL_STOPPED"
if [[ "$URL_STOPPED" != "stopped" ]]; then
    echo "ERROR: Expected 'stopped' after sonokeep://controls/stop, got '$URL_STOPPED'" >&2
    exit 1
fi

echo "==> Capturing Dark Mode screenshot..."
osascript -e "tell application \"$APP_PATH\" to activate" >/dev/null 2>&1 || true
sleep 0.5
DARK_WIN_ID="$("$WINCHECK_BIN" "$APP_PID" 2>/dev/null || echo "$DARK_WIN_ID")"
DARK_PNG="$ARTIFACTS_DIR/sonokeep-dark.png"
rm -f "$DARK_PNG"
if screencapture -x -l "$DARK_WIN_ID" "$DARK_PNG" 2>/dev/null && [[ -s "$DARK_PNG" ]]; then
    echo "    Saved Dark Mode screenshot: $DARK_PNG"
elif [[ -s "$DARK_FALLBACK_PNG" ]]; then
    cp "$DARK_FALLBACK_PNG" "$DARK_PNG"
    echo "    Saved Dark Mode screenshot (in-window fallback): $DARK_PNG"
else
    echo "    WARNING: Could not capture Dark Mode screenshot (grant Screen Recording permission to capture via screencapture)."
fi

echo "==> Quitting Dark Mode instance cleanly via AppleScript..."
osascript -e "tell application \"$APP_PATH\" to quit"
wait_for_clean_exit "$APP_PID" || {
    echo "ERROR: Dark Mode SonoKeep process $APP_PID did not exit cleanly after quit." >&2
    exit 1
}
APP_PID=""
echo "    Clean exit verified."

echo "==> Launching dist/SonoKeep.app in Light Mode for visual inspection..."
SONOKEEP_DATA_DIR="$QA_DATA_DIR" \
SONOKEEP_SUPPRESS_ONBOARDING="1" \
SONOKEEP_APPEARANCE="light" \
SONOKEEP_SCREENSHOT_PATH="$LIGHT_FALLBACK_PNG" \
    "$APP_BIN" --data-dir "$QA_DATA_DIR" --suppress-onboarding >"$QA_LOG_LIGHT" 2>&1 &
APP_PID=$!

LIGHT_WIN_ID="$(wait_for_window_id "$APP_PID" 160 || true)"
if [[ -z "$LIGHT_WIN_ID" ]]; then
    echo "ERROR: Light Mode SonoKeep window failed to appear." >&2
    cat "$QA_LOG_LIGHT" >&2 || true
    exit 1
fi

sleep 1.8
osascript -e "tell application \"$APP_PATH\" to activate" >/dev/null 2>&1 || true
sleep 0.5
LIGHT_WIN_ID="$("$WINCHECK_BIN" "$APP_PID" 2>/dev/null || echo "$LIGHT_WIN_ID")"
LIGHT_PNG="$ARTIFACTS_DIR/sonokeep-light.png"
rm -f "$LIGHT_PNG"
if screencapture -x -l "$LIGHT_WIN_ID" "$LIGHT_PNG" 2>/dev/null && [[ -s "$LIGHT_PNG" ]]; then
    echo "    Saved Light Mode screenshot: $LIGHT_PNG"
elif [[ -s "$LIGHT_FALLBACK_PNG" ]]; then
    cp "$LIGHT_FALLBACK_PNG" "$LIGHT_PNG"
    echo "    Saved Light Mode screenshot (in-window fallback): $LIGHT_PNG"
else
    echo "    WARNING: Could not capture Light Mode screenshot."
fi

echo "==> Quitting Light Mode instance cleanly via AppleScript..."
osascript -e "tell application \"$APP_PATH\" to quit"
wait_for_clean_exit "$APP_PID" || {
    echo "ERROR: Light Mode SonoKeep process $APP_PID did not exit cleanly after quit." >&2
    exit 1
}
APP_PID=""

echo ""
echo "================ SonoKeep Real-World QA Summary ================"
echo "Mode                 : $MODE_LABEL"
echo "Cold Launch Time     : ${COLD_LAUNCH_SEC}s  (< 3.0s PASS)"
echo "Idle CPU             : ${IDLE_CPU}%       (< 2.0% PASS)"
echo "Idle RSS Memory      : ${IDLE_RSS_MB} MB  (< ${RSS_LIMIT_MB} MB PASS)"
echo "Idle Network Sockets : ${IDLE_SOCKETS_COUNT}         (== 0 PASS)"
echo "AppleScript Checks   : PASS (state, search, play, current track, stop, quit)"
echo "URL Routing Checks   : PASS (playpause, search, stop)"
echo "Screenshots          : $ARTIFACTS_DIR"
echo "================================================================"
