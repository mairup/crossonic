#!/usr/bin/env bash
# Device harness for the SAF layout proof (see
# integration_test/sync_layout_saf_android_test.dart).
#
# Contract with the test:
# - the test waits for `saf_layout_fixture.mp3` in the app's external files dir
#   and appends phase lines to `saf_layout_evidence.txt` there. A fresh install
#   recreates the app's data dir, so the fixture is pushed as soon as the dir
#   exists, not before.
# - the test opens the platform folder picker through the app's own bridge and
#   polls the stored setting. The picker is a native activity, so this script
#   drives it with uiautomator: the target folder is selected by name, its
#   "Use this folder" button is confirmed, and the grant is allowed.
# - the folder is created here: scoped storage gives the app no write access to
#   /sdcard outside the tree the user picks.
#
# Usage: run_sync_layout_android.sh <device-serial> [test-file]
set -u
export PATH=$PATH:/home/mai/Android/Sdk/platform-tools

REPO="$(cd "$(dirname "$0")/../.." && pwd)"
DEV="${1:?usage: run_sync_layout_android.sh <device-serial> [test-file]}"
TEST="${2:-integration_test/sync_layout_saf_android_test.dart}"
PKG="org.crossonic.app.debug"
APPFILES="/storage/emulated/0/Android/data/$PKG/files"
RUNDIR="${RUNDIR:-/tmp/crossonic_runs/saf_layout}"
FIXTURE="$REPO/test/fixtures/local_library/Test Artist/Second Album (2021)/01 - Alpha.mp3"
TARGET_NAME="CrossonicSync"
TARGET="/sdcard/Music/$TARGET_NAME"

mkdir -p "$RUNDIR"
rm -f "$RUNDIR/harness.log" "$RUNDIR/evidence.txt" "$RUNDIR/test.log"
LOG="$RUNDIR/harness.log"
log() { printf '%s %s\n' "$(date -u +%H:%M:%S)" "$*" | tee -a "$LOG"; }

adb -s "$DEV" wait-for-device
log "harness start dev=$DEV test=$TEST"

# the folder the picker selects, empty for a run that proves the layout alone
adb -s "$DEV" shell mkdir -p "$TARGET"
adb -s "$DEV" shell rm -rf "$TARGET"/* 2>/dev/null
log "target folder $TARGET ready"

( cd "$REPO" && flutter test -d "$DEV" "$TEST" > "$RUNDIR/test.log" 2>&1 ) &
TEST_PID=$!

# Dumps the current window and taps the first node whose text/content-desc
# contains $1. Returns 1 when nothing matches.
tap_text() {
  local want="$1" xy
  adb -s "$DEV" shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1 || return 1
  adb -s "$DEV" pull /sdcard/ui.xml "$RUNDIR/ui.xml" >/dev/null 2>&1 || return 1
  xy=$(python3 - "$RUNDIR/ui.xml" "$want" <<'PY'
import re, sys, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    sys.exit(0)
want = sys.argv[2].lower()
exact, partial = [], []
for node in root.iter('node'):
    texts = [(node.get('text') or '').strip().lower(),
             (node.get('content-desc') or '').strip().lower()]
    bounds = re.findall(r'\d+', node.get('bounds') or '')
    if len(bounds) != 4:
        continue
    xy = ((int(bounds[0]) + int(bounds[2])) // 2,
          (int(bounds[1]) + int(bounds[3])) // 2)
    if want in texts:
        exact.append(xy)
    elif any(want in t for t in texts if t):
        partial.append(xy)
# an exact label is the control; a substring hit is often the dialog title
hits = exact or partial
if hits:
    print(*hits[0])
PY
)
  [ -z "$xy" ] && return 1
  log "tap '$want' at $xy"
  adb -s "$DEV" shell input tap $xy
  return 0
}

# The picker is walked from its roots in fixed stages, so the driver can never
# accept a remembered parent folder: roots -> device -> Music -> the target ->
# "Use this folder" -> "Allow".
STAGE_NAMES=("roots" "device" "Music" "target" "use this folder" "allow")
STAGE_LABELS=(
  "Show roots"
  "Pixel 8 Pro|Internal storage"
  "Music"
  "$TARGET_NAME"
  "Use this folder"
  "Allow"
)
stage=0
picker_seen=0

cap=$(( $(date -u +%s) + ${CAP:-1800} ))
while :; do
  if ! kill -0 "$TEST_PID" 2>/dev/null; then break; fi
  if [ "$(date -u +%s)" -gt "$cap" ]; then
    log "run cap reached, stopping the test process"
    pkill -P "$TEST_PID" 2>/dev/null
    kill "$TEST_PID" 2>/dev/null
    sleep 2
    break
  fi

  # the install recreates the app data dir, so push as soon as it is there
  # the install recreates the app's data dir, wiping anything pushed before it
  # finished, so the fixture is pushed on every pass that finds it missing
  if adb -s "$DEV" shell ls "$APPFILES" >/dev/null 2>&1; then
    if ! adb -s "$DEV" shell ls "$APPFILES/saf_layout_fixture.mp3" >/dev/null 2>&1; then
      if adb -s "$DEV" push "$FIXTURE" "$APPFILES/saf_layout_fixture.mp3" >>"$LOG" 2>&1; then
        log "fixture pushed"
      fi
    fi
  fi

  # the picker is the resumed activity while the app waits for a grant
  # Android 14+ prints topResumedActivity/ResumedActivity; the old
  # mResumedActivity key is gone, and matching only that never sees the picker
  resumed=$(adb -s "$DEV" shell dumpsys activity activities 2>/dev/null \
    | grep -m1 -oE 'topResumedActivity=.*|ResumedActivity:.*' || true)
  case "$resumed" in
    *documentsui*|*DocumentsUI*)
      if [ "$picker_seen" -eq 0 ]; then
        log "picker opened: $resumed"
        picker_seen=1
      fi
      if [ "$stage" -lt "${#STAGE_LABELS[@]}" ]; then
        # a stage may accept any of several labels ("Pixel 8 Pro" or
        # "Internal storage"); try each until one is on screen
        IFS='|' read -r -a candidates <<< "${STAGE_LABELS[$stage]}"
        for label in "${candidates[@]}"; do
          if tap_text "$label"; then
            log "stage ${STAGE_NAMES[$stage]} done ('$label')"
            stage=$((stage + 1))
            break
          fi
        done
      fi
      ;;
    *"$PKG"*) [ "$picker_seen" -eq 1 ] && log "picker closed, app foreground" ;;
  esac

  # evidence is snapshotted during the run: flutter test uninstalls the app at
  # the end, which deletes the app's data dir
  snap=$(adb -s "$DEV" exec-out "cat $APPFILES/saf_layout_evidence.txt 2>/dev/null")
  if [ -n "$snap" ]; then printf '%s\n' "$snap" > "$RUNDIR/evidence.txt"; fi

  sleep 2
done

wait "$TEST_PID"; rc=$?
log "test exit=$rc"

snap=$(adb -s "$DEV" exec-out "cat $APPFILES/saf_layout_evidence.txt 2>/dev/null")
[ -n "$snap" ] && printf '%s\n' "$snap" > "$RUNDIR/evidence.txt"

# the picked folder on the device, as the filesystem sees it: the tree the app
# wrote is the same structure a plain folder holds
adb -s "$DEV" shell find "$TARGET" -type f 2>/dev/null | sort > "$RUNDIR/tree.txt"

echo "=== harness log ==="; cat "$LOG"
echo "=== evidence ==="; cat "$RUNDIR/evidence.txt" 2>/dev/null
echo "=== device folder ==="; cat "$RUNDIR/tree.txt" 2>/dev/null
echo "=== test log tail ==="; tail -25 "$RUNDIR/test.log"
exit "$rc"
