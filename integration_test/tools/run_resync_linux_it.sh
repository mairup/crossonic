#!/usr/bin/env bash
# Runs the native Linux re-sync provenance integration test under Xvfb.
#
# Shape of the run: a fresh app data dir (XDG_DATA_HOME redirected into the run
# dir, so the app starts with zero servers), a real login against the test
# server, one song downloaded into the sync folder, its transfer record dropped
# (the fresh-import state), then a re-sync. The test asserts the matcher keeps
# the song downloaded with zero re-downloads (mtime + sha256 evidence).
set -u
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
RUNS=/tmp/crossonic_runs/resync_provenance
HOME_DIR="$RUNS/home"
EVIDENCE="$RUNS/evidence.txt"
DISPLAY_NUM="${CROSSONIC_TEST_DISPLAY:-:97}"

cd "$REPO" || exit 1
export PATH="/home/mai/flutter/bin:$PATH"

# a leftover instance of THIS binary makes the new one exit (single-instance
# plugin keys on /tmp/<binary>.pid)
BINARY_NAME="${CROSSONIC_TEST_BINARY:-Crossonic}"
APP_PAT="x64/debug/bundle/${BINARY_NAME}\$"
for p in $(pgrep -f "$APP_PAT" || true); do kill "$p" 2>/dev/null || true; done
rm -f "/tmp/${BINARY_NAME}.pid" "/tmp/${BINARY_NAME}.pid.lock"
sleep 1

mkdir -p "$RUNS"
rm -rf "$HOME_DIR" "$EVIDENCE"
mkdir -p "$HOME_DIR/.local/share" "$HOME_DIR/.cache" "$HOME_DIR/.config"

# credentials straight from the secrets file, never printed
while IFS='=' read -r k v; do
  case "$k" in
    user) export CROSSONIC_TEST_USER="$v" ;;
    password) export CROSSONIC_TEST_PASS="$v" ;;
    server) export CROSSONIC_TEST_SERVER="$v" ;;
  esac
done < /home/mai/.secrets-crossonic-test

# the song under test: "Accuracy" (137 s, mp3) from the test server
export CROSSONIC_TEST_SONG="${CROSSONIC_TEST_SONG:-2YwdWiJTn4ULoK0yaeprAU}"

export DISPLAY="$DISPLAY_NUM"
export XDG_RUNTIME_DIR=/run/user/1000
export DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus
export GTK_USE_PORTAL=0
# fresh app state for this run, and a silent audio sink (an agent-launched
# player must never reach a speaker)
export XDG_DATA_HOME="$HOME_DIR/.local/share"
export XDG_CACHE_HOME="$HOME_DIR/.cache"
export XDG_CONFIG_HOME="$HOME_DIR/.config"
export PULSE_SINK=auto_null
export CROSSONIC_TEST_EVIDENCE="$EVIDENCE"

# each session gets its own Xvfb — display numbers are shared
XNUM=${DISPLAY_NUM#:}
if [ ! -e "/tmp/.X11-unix/X$XNUM" ]; then
  Xvfb "$DISPLAY_NUM" -screen 0 1440x1000x24 -ac -nolisten tcp > "$RUNS/xvfb$XNUM.log" 2>&1 &
  sleep 2
fi

echo "commit=$(git rev-parse --short HEAD) display=$DISPLAY_NUM song=$CROSSONIC_TEST_SONG"

# a bare Xvfb has no window manager, so map the window while the test runs
MAPPER_PYTHON="${PYTHON:-/usr/bin/python3}"
if "$MAPPER_PYTHON" -c 'import Xlib' 2>/dev/null; then
  "$MAPPER_PYTHON" "$REPO/integration_test/tools/map_app_windows.py" \
    "$DISPLAY_NUM" > "$RUNS/mapper.log" 2>&1 &
  MAPPER_PID=$!
else
  echo "no python-xlib: the app window will stay unmapped" >&2
  MAPPER_PID=
fi

flutter test --no-pub integration_test/resync_provenance_test.dart -d linux
rc=$?
if [ -n "$MAPPER_PID" ]; then kill "$MAPPER_PID" 2>/dev/null || true; fi

echo "test_rc=$rc"
echo "=== evidence ==="
cat "$EVIDENCE" 2>/dev/null
exit "$rc"