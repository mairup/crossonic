#!/usr/bin/env bash
# Runs the native Linux local-folder integration test under Xvfb.
#
# Shape of the run: a fresh app data dir (XDG_DATA_HOME is redirected into the
# run dir, so the app starts with zero servers and no stored folder), a fixture
# music folder on the host filesystem, the first-run card's folder picker driven
# through the real GTK dialog (drive_folder_dialog.py types the path), then the
# app indexes, browses and plays that folder with no server, connects the dev
# server, syncs one song and the run asserts the card-4 layout file in the
# folder.
#
# Requires python3 with python-xlib (the dialog driver).
set -u
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
RUNS=/tmp/crossonic_runs/local_folder
MUSIC="$RUNS/music"
HOME_DIR="$RUNS/home"
EVIDENCE="$RUNS/evidence.txt"
DRIVER_LOG="$RUNS/driver.log"
DISPLAY_NUM="${CROSSONIC_TEST_DISPLAY:-:96}"

# the dev server song the sync leg downloads (Pink Floyd - In The Flesh?, a
# FLAC source, so a compressed sync stores it as the server's mp3 transcode)
SONG=5D0mLXk5bnMMudM39o8RNY
ALBUM=2TVWQodOdAB7lcVsq7vgBW
TITLE='In The Flesh?'

cd "$REPO" || exit 1

# a leftover app instance makes the new one exit (single-instance plugin)
APP_PAT="x64/debug/bundle/Cr""ossonic"
for p in $(pgrep -f "$APP_PAT" || true); do kill "$p" 2>/dev/null || true; done
sleep 1

mkdir -p "$RUNS"
rm -rf "$MUSIC" "$HOME_DIR" "$EVIDENCE" "$DRIVER_LOG"
mkdir -p "$MUSIC" "$HOME_DIR/.local/share" "$HOME_DIR/.cache" "$HOME_DIR/.config"
# the fixture library: 4 albums, 20 audio files (2 unreadable -> 18 indexed)
cp -r test/fixtures/local_library/. "$MUSIC"/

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
# force GTK's in-process folder dialog: with a live xdg-desktop-portal the
# chooser is a portal request and never appears on the Xvfb display
export GTK_USE_PORTAL=0
# fresh app state for this run, and a silent audio sink (an agent-launched
# player must never reach a speaker)
export XDG_DATA_HOME="$HOME_DIR/.local/share"
export XDG_CACHE_HOME="$HOME_DIR/.cache"
export XDG_CONFIG_HOME="$HOME_DIR/.config"
export PULSE_SINK=auto_null

export CROSSONIC_TEST_MUSIC_DIR="$MUSIC"
export CROSSONIC_TEST_EVIDENCE="$EVIDENCE"
export CROSSONIC_TEST_DRIVER_LOG="$DRIVER_LOG"
export CROSSONIC_TEST_SONG="$SONG"
export CROSSONIC_TEST_ALBUM="$ALBUM"
export CROSSONIC_TEST_TITLE="$TITLE"

# each session gets its own Xvfb — display numbers are shared
XNUM=${DISPLAY_NUM#:}
if [ ! -e "/tmp/.X11-unix/X$XNUM" ]; then
  Xvfb "$DISPLAY_NUM" -screen 0 1440x1000x24 -ac -nolisten tcp > "$RUNS/xvfb$XNUM.log" 2>&1 &
  sleep 2
fi

echo "commit=$(git rev-parse --short HEAD) music=$MUSIC display=$DISPLAY_NUM"

# the driver types the folder into the dialog while the test runs. It needs
# python-xlib, which the system interpreter ships (some PATH pythons do not).
DRIVER_PYTHON="${PYTHON:-/usr/bin/python3}"
if ! "$DRIVER_PYTHON" -c 'import Xlib' 2>/dev/null; then
  echo "driver python $DRIVER_PYTHON has no python-xlib" >&2
  exit 5
fi
"$DRIVER_PYTHON" "$REPO/integration_test/tools/drive_folder_dialog.py" > "$RUNS/driver_stdout.log" 2>&1 &
DRIVER_PID=$!

flutter test --no-pub integration_test/local_folder_linux_test.dart -d linux
rc=$?
wait "$DRIVER_PID" 2>/dev/null || true

echo "test_rc=$rc"
echo "=== driver log ==="
cat "$DRIVER_LOG" 2>/dev/null
echo "=== evidence ==="
cat "$EVIDENCE" 2>/dev/null
echo "=== folder after the run ==="
find "$MUSIC" -type f | sort
exit "$rc"
