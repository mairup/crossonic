#!/usr/bin/env bash
# Device harness for the re-sync provenance proof (Android emulator).
#
# Contract with the test (integration_test/resync_provenance_test.dart):
# - the test loads SONG/SERVER/USER/PASS/EVIDENCE from `resync_config.txt`
#   (KEY=*** lines) in the app's external files dir, waiting up to 180 s
#   for it. A fresh install recreates the app's data dir, so the config is
#   pushed as soon as the dir exists, not before.
# - the test appends evidence lines to `resync_evidence.txt` in that same
#   dir; this script snapshots it during the run, because `flutter test`
#   uninstalls the app when the test returns, deleting the data dir.
#
# Usage: run_resync_android.sh <device-serial> [test-file]
set -u
export PATH=$PATH:/home/mai/Android/Sdk/platform-tools

REPO="$(cd "$(dirname "$0")/../.." && pwd)"
DEV="${1:?usage: run_resync_android.sh <device-serial> [test-file]}"
TEST="${2:-integration_test/resync_provenance_test.dart}"
PKG="org.crossonic.app.debug"
APPFILES="/storage/emulated/0/Android/data/$PKG/files"
RUNDIR="${RUNDIR:-/tmp/crossonic_runs/resync_provenance_android}"
SECRETS="${SECRETS:-/home/mai/.secrets-crossonic-test}"

mkdir -p "$RUNDIR"
rm -f "$RUNDIR/harness.log" "$RUNDIR/evidence.txt" "$RUNDIR/test.log"
LOG="$RUNDIR/harness.log"
log() { printf '%s %s\n' "$(date -u +%H:%M:%S)" "$*" | tee -a "$LOG"; }

adb -s "$DEV" wait-for-device
log "harness start dev=$DEV test=$TEST"

# clean app state: a leftover login/download record would skew the proof
adb -s "$DEV" shell pm clear "$PKG" >/dev/null 2>&1 && log "app data cleared"
adb -s "$DEV" shell pm clear org.crossonic.app >/dev/null 2>&1 || true

# build the config from the secrets file; never printed, never committed
CONF="$RUNDIR/resync_config.txt"
: > "$CONF"
while IFS='=' read -r k v; do
  case "$k" in
    user) echo "USER=$v" >> "$CONF" ;;
    password) echo "PASS=*** >> "$CONF" ;;
    server) [ -n "$v" ] && echo "SERVER=$v" >> "$CONF" ;;
  esac
done < "$SECRETS"
echo "SONG=${CROSSONIC_TEST_SONG:-2YwdWiJTn4ULoK0yaeprAU}" >> "$CONF"
echo "EVIDENCE=$APPFILES/resync_evidence.txt" >> "$CONF"
log "config built ($(grep -c . "$CONF") keys)"

( cd "$REPO" && /home/mai/flutter/bin/flutter test --no-pub -d "$DEV" "$TEST" > "$RUNDIR/test.log" 2>&1 ) &
TEST_PID=$!
log "flutter test started pid=$TEST_PID"

cap=$(( $(date +%s) + ${CAP:-2400} ))
pushed=0
while :; do
  if ! kill -0 "$TEST_PID" 2>/dev/null; then break; fi
  if [ "$(date +%s)" -gt "$cap" ]; then
    log "run cap reached, stopping the test process"
    pkill -P "$TEST_PID" 2>/dev/null
    kill "$TEST_PID" 2>/dev/null
    sleep 2
    break
  fi

  # the install recreates the app data dir, so push as soon as it is there
  # and again whenever it went missing (a re-install wipes it)
  if adb -s "$DEV" shell ls "$APPFILES" >/dev/null 2>&1; then
    if ! adb -s "$DEV" shell ls "$APPFILES/resync_config.txt" >/dev/null 2>&1; then
      if adb -s "$DEV" push "$CONF" "$APPFILES/resync_config.txt" >>"$LOG" 2>&1; then
        pushed=$((pushed + 1))
        log "config pushed (#$pushed)"
      fi
    fi
  fi

  # evidence is snapshotted during the run: flutter test uninstalls at the end
  snap=$(adb -s "$DEV" exec-out "cat $APPFILES/resync_evidence.txt 2>/dev/null")
  if [ -n "$snap" ]; then printf '%s\n' "$snap" > "$RUNDIR/evidence.txt"; fi

  sleep 2
done

wait "$TEST_PID"; rc=$?
log "test exit=$rc"

snap=$(adb -s "$DEV" exec-out "cat $APPFILES/resync_evidence.txt 2>/dev/null")
[ -n "$snap" ] && printf '%s\n' "$snap" > "$RUNDIR/evidence.txt"

echo "=== harness log ==="; cat "$LOG"
echo "=== evidence ==="; cat "$RUNDIR/evidence.txt" 2>/dev/null
echo "=== test log tail ==="; tail -30 "$RUNDIR/test.log"
exit "$rc"