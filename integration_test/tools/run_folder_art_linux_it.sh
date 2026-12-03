#!/usr/bin/env bash
# Runs the folder-art integration test on the native Linux desktop build.
#
# Shape of the run: a fresh app data dir (XDG_DATA_HOME redirected into the run
# dir, so the app starts with zero servers and no stored folder) and a music
# folder copied from the fixtures, plus one album of untagged rips carrying a
# standalone cover.jpg. The app scans the folder with dart:io, the test asserts
# the folder cover reached every track of that album (one cover id, one cache
# entry), the album page renders it, embedded art still wins, and the layout
# writer drops a real cover.jpg next to a song it writes.
set -u
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
RUNS=/tmp/crossonic_runs/folder_art
MUSIC="$RUNS/music"
HOME_DIR="$RUNS/home"
EVIDENCE="$RUNS/evidence.txt"
DISPLAY_NUM="${CROSSONIC_TEST_DISPLAY:-:97}"

cd "$REPO" || exit 1

# a leftover app instance makes the new one exit (single-instance plugin)
APP_PAT="x64/debug/bundle/Cr""ossonic"
for p in $(pgrep -f "$APP_PAT" || true); do kill "$p" 2>/dev/null || true; done
sleep 1

mkdir -p "$RUNS"
rm -rf "$MUSIC" "$HOME_DIR" "$EVIDENCE"
mkdir -p "$MUSIC" "$HOME_DIR/.local/share" "$HOME_DIR/.cache" "$HOME_DIR/.config"
cp -r test/fixtures/local_library/. "$MUSIC"/

# The Solo EP fixture files carry no embedded art: an album of untagged rips.
# It gets one standalone cover.jpg (a 64x64 JPEG, embedded as base64).
UNTAGGED="$MUSIC/Other Artist/Solo EP (2022)"
base64 -d > "$UNTAGGED/cover.jpg" <<'JPEG'
/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAUDBAQEAwUEBAQFBQUGBwwIBwcHBw8LCwkMEQ8SEhEPERETFhwXExQaFRERGCEYGh0dHx8fExciJCIeJBweHx7/2wBDAQUFBQcGBw4ICA4eFBEUHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh7/wAARCABAAEADASIAAhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEAAwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSExBhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9oADAMBAAIRAxEAPwDzeiiiv0U+NCiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKAP/Z
JPEG

# The embedded-art album also gets a (different) standalone cover: the embedded
# tag must still win on a desktop scan.
cp "$UNTAGGED/cover.jpg" "$MUSIC/Test Artist/First Album (2019)/cover.jpg"

export DISPLAY="$DISPLAY_NUM"
export XDG_RUNTIME_DIR=/run/user/1000
export DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus
export GTK_USE_PORTAL=0
export XDG_DATA_HOME="$HOME_DIR/.local/share"
export XDG_CACHE_HOME="$HOME_DIR/.cache"
export XDG_CONFIG_HOME="$HOME_DIR/.config"
# an agent-launched player must never reach a speaker
export PULSE_SINK=auto_null

export CROSSONIC_TEST_MUSIC_DIR="$MUSIC"
export CROSSONIC_TEST_EVIDENCE="$EVIDENCE"

XNUM=${DISPLAY_NUM#:}
if [ ! -e "/tmp/.X11-unix/X$XNUM" ]; then
  Xvfb "$DISPLAY_NUM" -screen 0 1440x1000x24 -ac -nolisten tcp > "$RUNS/xvfb$XNUM.log" 2>&1 &
  sleep 2
fi

echo "commit=$(git rev-parse --short HEAD) music=$MUSIC display=$DISPLAY_NUM"

flutter test --no-pub integration_test/folder_art_linux_test.dart -d linux
rc=$?

echo "test_rc=$rc"
echo "=== evidence ==="
cat "$EVIDENCE" 2>/dev/null
echo "=== album folders ==="
find "$MUSIC" -name "cover.jpg" -printf '%p %s bytes\n' | sort
exit "$rc"
