#!/usr/bin/env bash
# Requires python3 with python-xlib (pip install python-xlib): the driver sends
# the save dialog's keystrokes and clicks through XTEST.
# Runs the native Linux save-to-disk integration test under Xvfb. The app opens
# a real GTK save dialog; drive_save_dialog.py types the target path into it
# while the test runs, and the test asserts the file the app wrote there.
set -u
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
RUNS=/tmp/crossonic_runs
SAVE_DIR="$RUNS/save_out"
EVIDENCE="$RUNS/save_linux_evidence.txt"
DRIVER_LOG="$RUNS/save_driver.log"
DISPLAY_NUM="${CROSSONIC_TEST_DISPLAY:-:97}"

# FLAC source song; its save is the server's mp3-320 transcode, named
# 'Pink Floyd - In The Flesh.mp3' (the app strips the '?' from the title)
ALBUM=2TVWQodOdAB7lcVsq7vgBW
SONG=5D0mLXk5bnMMudM39o8RNY
TITLE='In The Flesh?'
EXPECT='Pink Floyd - In The Flesh.mp3'

cd "$REPO" || exit 1
source "$HOME/bin/crossonic-dev-env.sh"

# a leftover app instance makes the new one exit (single-instance plugin)
APP_PAT="x64/debug/bundle/Cr""ossonic"
for p in $(pgrep -f "$APP_PAT" || true); do kill "$p" 2>/dev/null || true; done
sleep 1

mkdir -p "$RUNS" "$SAVE_DIR"
rm -f "$SAVE_DIR"/* "$EVIDENCE" "$DRIVER_LOG"

# credentials straight from the secrets file, never printed
while IFS='=' read -r k v; do
  case "$k" in
    user) export CROSSONIC_TEST_USER="$v" ;;
    password) export CROSSONIC_TEST_PASS="$v" ;;
    server) export CROSSONIC_TEST_SERVER="$v" ;;
  esac
done < /home/mai/.secrets-crossonic-test

export DISPLAY="$DISPLAY_NUM"
export XDG_RUNTIME_DIR=/run/user/1000
export DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus
# force GTK's in-process save dialog: with a live xdg-desktop-portal the native
# chooser is a portal request and never appears on the Xvfb display
export GTK_USE_PORTAL=0
export CROSSONIC_TEST_ALBUM="$ALBUM"
export CROSSONIC_TEST_SONG="$SONG"
export CROSSONIC_TEST_TITLE="$TITLE"
export CROSSONIC_TEST_EXPECT_NAME="$EXPECT"
export CROSSONIC_TEST_SAVE_DIR="$SAVE_DIR"
export CROSSONIC_TEST_SAVE_PATH="$SAVE_DIR/$EXPECT"
export CROSSONIC_TEST_EVIDENCE="$EVIDENCE"
export CROSSONIC_TEST_DRIVER_LOG="$DRIVER_LOG"

# each session gets its own Xvfb — display numbers are shared
XNUM=${DISPLAY_NUM#:}
if [ ! -e "/tmp/.X11-unix/X$XNUM" ]; then
  Xvfb "$DISPLAY_NUM" -screen 0 1280x900x24 -ac -nolisten tcp > "$RUNS/xvfb$XNUM.log" 2>&1 &
  sleep 2
fi

echo "commit=$(git rev-parse --short HEAD) song=$SONG target=$SAVE_DIR/$EXPECT display=$DISPLAY_NUM"

# the driver types into the dialog while the test runs
"${PYTHON:-python3}" "$REPO/integration_test/tools/drive_save_dialog.py" > "$RUNS/driver_stdout.log" 2>&1 &
DRIVER_PID=$!

flutter test --no-pub integration_test/save_to_disk_linux_test.dart -d linux
rc=$?
wait "$DRIVER_PID" 2>/dev/null || true

echo "test_rc=$rc"
echo "=== driver log ==="
cat "$DRIVER_LOG" 2>/dev/null
echo "=== evidence ==="
cat "$EVIDENCE" 2>/dev/null
echo "=== saved dir ==="
ls -la "$SAVE_DIR"
exit $rc
