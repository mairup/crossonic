#!/usr/bin/env bash
# Device harness for the cover-recovery proof.
#
# Contract with the test (see integration_test/cover_recovery_android_test.dart):
# - `creds.env` is pushed into the app's external files dir AFTER the test APK
#   is installed: a fresh install recreates the app's data dir, so a push done
#   before the install is gone by the time the app starts. The harness watches
#   for the package's dir and pushes as soon as it exists.
# - the test appends phase markers to `cover_phase.txt` in that dir:
#   `airplane-request` -> the device goes offline, `airplane-release` -> the
#   network returns, `done` -> the run is over. Every toggle is logged with its
#   wall-clock time and the device's own network state.
# - the test appends evidence lines to `cover_recovery_evidence.txt`; the
#   harness pulls the file back after the run.
#
# The emulator's Wi-Fi is host-emulated and ignores the airplane-mode flag, so
# taking the device offline also drops the radio services, exactly as airplane
# mode does on a phone: set the airplane flag, broadcast it, disable data and
# Wi-Fi. Restoring re-enables them.
#
# Usage: cover_recovery_android.sh <device-serial> [test-file]
set -u
export PATH=$PATH:/home/mai/Android/Sdk/platform-tools

REPO="$(cd "$(dirname "$0")/../.." && pwd)"
DEV="${1:?usage: cover_recovery_android.sh <device-serial> [test-file]}"
TEST="${2:-integration_test/cover_recovery_android_test.dart}"
PKG="org.crossonic.app.debug"
APPFILES="/storage/emulated/0/Android/data/$PKG/files"
RUNDIR="${RUNDIR:-/tmp/crossonic_runs/cover11b}"
SECRETS="$HOME/www/music-stack/.secrets/navidrome-aurral.env"

mkdir -p "$RUNDIR"
rm -f "$RUNDIR/harness.log" "$RUNDIR/evidence.txt" "$RUNDIR/test.log"
LOG="$RUNDIR/harness.log"

log() {
  printf '%s %s\n' "$(date -u +%H:%M:%S.%3N)" "$*" >> "$LOG"
}

# creds for the dev Navidrome. The emulator reaches the host running it at
# 10.0.2.2, so the server URL is built for the device, not the tailnet.
CREDS="$RUNDIR/creds.env"
{
  printf 'CROSSONIC_TEST_SERVER=http://10.0.2.2:4533\n'
  while IFS='=' read -r k v; do
    case "$k" in
      NAVIDROME_USER) printf 'CROSSONIC_TEST_USER=%s\n' "$v" ;;
      NAVIDROME_PASS) printf 'CROSSONIC_TEST_PASS=%s\n' "$v" ;;
    esac
  done < "$SECRETS"
} > "$CREDS"

adb -s "$DEV" shell rm -f "$APPFILES/cover_phase.txt" "$APPFILES/cover_recovery_evidence.txt" 2>/dev/null

log "harness start dev=$DEV test=$TEST pkg=$PKG"

( cd "$REPO" && /home/mai/flutter/bin/flutter test -d "$DEV" "$TEST" > "$RUNDIR/test.log" 2>&1 ) &
TEST_PID=$!

seen=0
t0=$(date -u +%s)
# A failed device test can leave the flutter tool attached to the app; the run
# is capped so the harness always returns with what it collected.
CAP=${CAP:-1800}
while :; do
  if ! kill -0 "$TEST_PID" 2>/dev/null; then break; fi
  if [ $(( $(date -u +%s) - t0 )) -gt "$CAP" ]; then
    log "run cap of ${CAP}s reached, killing the test process"
    pkill -P "$TEST_PID" 2>/dev/null
    kill "$TEST_PID" 2>/dev/null
    sleep 2
    break
  fi

  # The install recreates the app's data dir, wiping a creds.env pushed before
  # it finished, so the file is (re)pushed on any poll that finds it missing.
  if adb -s "$DEV" shell ls "$APPFILES" >/dev/null 2>&1; then
    if ! adb -s "$DEV" shell ls "$APPFILES/creds.env" >/dev/null 2>&1; then
      if adb -s "$DEV" push "$CREDS" "$APPFILES/creds.env" >>"$LOG" 2>&1; then
        log "creds.env pushed (+$(( $(date -u +%s) - t0 ))s)"
      fi
    fi
  fi

  # `flutter test` uninstalls the app when it finishes, which deletes the app's
  # data dir, so the evidence is snapshotted during the run: every poll keeps
  # the newest full copy.
  snap=$(adb -s "$DEV" exec-out "cat $APPFILES/cover_recovery_evidence.txt 2>/dev/null")
  if [ -n "$snap" ]; then
    printf '%s\n' "$snap" > "$RUNDIR/evidence.txt"
    log "evidence snapshot: $(printf '%s\n' "$snap" | wc -l) lines"
  fi

  total=$(adb -s "$DEV" shell cat "$APPFILES/cover_phase.txt" 2>/dev/null | wc -l)
  while [ "$seen" -lt "$total" ]; do
    line=$(adb -s "$DEV" shell sed -n "$((seen + 1))p" "$APPFILES/cover_phase.txt" 2>/dev/null)
    seen=$((seen + 1))
    [ -z "$line" ] && continue
    case "$line" in
      airplane-request*)
        log "marker airplane-request -> taking the device offline"
        adb -s "$DEV" shell settings put global airplane_mode_on 1
        adb -s "$DEV" shell cmd connectivity airplane-mode enable
        adb -s "$DEV" shell svc data disable
        adb -s "$DEV" shell svc wifi disable
        sleep 3
        log "airplane on: flag=$(adb -s "$DEV" shell settings get global airplane_mode_on) net='$(adb -s "$DEV" shell dumpsys connectivity | grep -m1 'Active default network')'"
        ;;
      airplane-release*)
        log "marker airplane-release -> restoring the network"
        adb -s "$DEV" shell settings put global airplane_mode_on 0
        adb -s "$DEV" shell cmd connectivity airplane-mode disable
        adb -s "$DEV" shell svc data enable
        adb -s "$DEV" shell svc wifi enable
        sleep 5
        log "airplane off: flag=$(adb -s "$DEV" shell settings get global airplane_mode_on) net='$(adb -s "$DEV" shell dumpsys connectivity | grep -m1 'Active default network')'"
        ;;
      done*)
        log "marker done"
        ;;
    esac
  done
  sleep 1
done

wait "$TEST_PID"
rc=$?
log "test exit=$rc"

snap=$(adb -s "$DEV" exec-out "cat $APPFILES/cover_recovery_evidence.txt 2>/dev/null")
[ -n "$snap" ] && printf '%s\n' "$snap" > "$RUNDIR/evidence.txt"

echo "=== harness log ==="
cat "$LOG"
echo "=== evidence ==="
cat "$RUNDIR/evidence.txt"
echo "=== test log tail ==="
tail -25 "$RUNDIR/test.log"
exit "$rc"
