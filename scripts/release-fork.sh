#!/usr/bin/env bash
# Crossonic fork release pipeline. DEPLOYMENTS ARE NOT AUTOMATED (user rule
# 2026-11-10): there is no timer on any host. An agent runs
#   CROSSONIC_REPO=~/www/crossonic-pipeline bash scripts/release-fork.sh [--dry-run]
# on command, from an agent host (nab9; g14 only while it is up), in the
# dedicated pipeline worktree — a detached checkout the pipeline owns. Coding
# sessions work in ~/Documents/Projects/crossonic; their uncommitted files never
# reach this pipeline, and the pipeline never checks a branch out from under them.
# The script is still the single deploy path and resolves its own toolchain, so
# it does not hardcode one host's SDK layout.
#
# RULES (user-mandated, 2026-11-06):
# - Development happens on the dev branch; agents test on the DEV web deployment
#   https://crossonic.mairup.space (mai-ai crossonic-dev container, :4535).
# - main = production. A merge to main must be production-ready (gate + review +
#   verified on the dev deployment). Merging to main deploys the PROD web client
#   (https://music.mairup.space, crossonic container :4534) and bumps the version
#   tag: this script creates tag v<pubspec version> on the main merge and publishes
#   a Forgejo release with fork-signed APKs so phones auto-update.
#
# Jobs:
# - DEV WEB SYNC: origin/dev HEAD moved -> gate on dev, build web --wasm, deploy to
#   mai-ai ~/www/music-stack/crossonic-dev (crossonic.mairup.space), cache-busted.
# - PROD WEB SYNC: origin/main HEAD moved -> gate on main, deploy to ~/www/music-stack/
#   crossonic (music.mairup.space), cache-busted, README provenance updated.
# - APP RELEASE: tag v<pubspec version> missing on origin/main after a main merge ->
#   create+push it, then publish the Forgejo release with the 3 APKs + web zip.
#   Asset names Crossonic-<version>-android-<arch>.apk (arm64v8/arm32v7/x64) are
#   matched EXACTLY by the in-app updater; every APK must verify CN=Crossonic Fork.
# A deploy is DONE only when the public host serves the deployed build: the pod unit
# is restarted, the served ?v= is read back from the container port and then from
# the public flutter_bootstrap.js, the public version.json is asserted to name the
# deployed commit (it is stamped there at deploy time — the +build alone cannot
# identify a build), and the host's assetlinks.json is asserted. An
# HTTP 200 from a build that is not the deployed one is a FAIL and the state file
# stays unwritten, so the next fire retries the deploy.
#
# APP HOST (single source of truth, 2026-11-10; share host split out
# 2026-11-24): the app's hosts are build configuration, never a literal. Two
# files, one per target, each carrying three keys:
#   config/app_host.json       dev   APP_HOST=crossonic.mairup.space
#                                    ALT_HOST=music.mairup.space
#   config/app_host.prod.json  prod  APP_HOST=music.mairup.space, ALT_HOST=""
#   both                             SHARE_HOST=music.mairup.space
# APP_HOST (+ ALT_HOST) is what the build CLAIMS: its Android intent filter, and
# the deployment whose assetlinks.json verification matches. SHARE_HOST is what
# its share links CARRY: the canonical, user-facing host, the same in every
# target. They are separate on purpose: a beta build claims the dev host for its
# own deep links, and if it also shared that host every link it handed out
# opened the test deployment (shipped that way in beta+40).
# Every build reads ONE file on both sides: --dart-define-from-file defines
# APP_HOST/ALT_HOST/SHARE_HOST for lib/utils/app_host.dart (the link builder
# reads only SHARE_HOST), APP_HOST_FILE is parsed by android/app/build.gradle
# and fills the intent-filter hosts. A build must be made with both, from the
# same file:
#   dev  web : APP_HOST_FILE=config/app_host.json flutter build web --wasm \
#            --dart-define-from-file config/app_host.json
#   prod apk : APP_HOST_FILE=config/app_host.prod.json flutter build apk \
#            --split-per-abi --dart-define-from-file config/app_host.prod.json
# The web app shares from its own origin, so a web bundle carries no host: the
# deploy step asserts the config file it builds with names the host it deploys
# to. Every APK's manifest is asserted to claim its config's hosts, and every
# published APK and the Linux libapp.so are asserted to carry SHARE_HOST (read
# back out of the artefact, so a build made with the wrong file cannot ship).
# A plain build with no APP_HOST_FILE gets the dev host in the manifest and no
# share link on native (documented fallback, not a crash).
# Every claimed host must serve /.well-known/assetlinks.json declaring the fork
# signing cert (CN=Crossonic Fork, package org.crossonic.app); both music and
# crossonic do, and the deploy gate asserts the file for the host it deploys to.
# Fails safe: the gate blocks every deploy/release; failures notify Mai via Talk DM.
# Idempotent via state files under ~/.local/state/crossonic-release/, log release.log.
set -uo pipefail

# Run from any agent host. ~/bin/crossonic-dev-env.sh exports JAVA_HOME, PATH
# (flutter, dart, keytool), ANDROID_HOME and FLUTTER; an explicit FLUTTER,
# CROSSONIC_ENV or CROSSONIC_REPO in the environment still wins. Nothing below
# may assume one host's layout: g14 keeps Flutter in /opt/flutter, nab9 in
# ~/flutter with JDK 21 + Android SDK 36, and apksigner lives in
# build-tools/<ver>/, which is on no host's default PATH.
ENV_FILE="${CROSSONIC_ENV:-$HOME/bin/crossonic-dev-env.sh}"
[ -f "$ENV_FILE" ] && . "$ENV_FILE"
REPO="${CROSSONIC_REPO:-$HOME/Documents/Projects/crossonic}"
resolve_bin() { # $1 = name, rest = fallback paths -> absolute path, else nothing
  local name=$1 path found; shift
  if found=$(command -v "$name" 2>/dev/null); then printf '%s' "$found"; return 0; fi
  for path in "$@"; do
    [ -n "$path" ] && [ -x "$path" ] && { printf '%s' "$path"; return 0; }
  done
  return 1
}
BUILD_TOOLS=$(ls -1d "${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Android/Sdk}}"/build-tools/*/ 2>/dev/null | sort -V | tail -1)
FLUTTER=$(resolve_bin flutter "${FLUTTER:-}" "$HOME/flutter/bin/flutter" /opt/flutter/bin/flutter) || true
DART=""
[ -n "$FLUTTER" ] && { DART=$(resolve_bin dart "$(dirname "$(dirname "$FLUTTER")")/bin/dart") || true; }
APKSIGNER=$(resolve_bin apksigner "${BUILD_TOOLS:+${BUILD_TOOLS}apksigner}" "$HOME/Android/Sdk/build-tools/36.0.0/apksigner") || true
STATE="$HOME/.local/state/crossonic-release"
LOG="$STATE/release.log"
# The music stack (navidrome, crossonic, crossonic-dev, ...) moved to nab9 on
# 2026-11-22; mai-ai keeps a disabled rollback tree that still holds an old
# crossonic-dev container. Deploying there left this host's public check
# failing while the stale container answered on a port nobody serves: the web
# deploy target is nab9, the host whose pod units are the live ones.
DEPLOY_HOST=nab9
DEPLOY=/home/mai/www/music-stack/crossonic
DEV_DEPLOY=/home/mai/www/music-stack/crossonic-dev
FORGEJO_ENV="$HOME/mind-core/.secrets/forgejo.env"
# The API endpoint is configurable but defaults to the Forgejo the clone is
# published to; a host without it in the environment must not abort the
# publish step (set -u made the missing value a hard error once).
FORGEJO_API_URL="${FORGEJO_API_URL:-https://git.mairup.space}"
# app-link verification: the assetlinks.json a host serves must name this package
# and the signing cert the APKs are built with (android/key.properties -> these)
PKG=org.crossonic.app
KEYSTORE="$HOME/keystores/crossonic-fork.jks"
KEYPASS="$HOME/keystores/crossonic-fork.password"
# The app hosts are build configuration, not literals: every build gets one of
# these files via --dart-define-from-file (which defines APP_HOST and SHARE_HOST
# for lib/utils/app_host.dart) and the same file via APP_HOST_FILE, which
# android/app/build.gradle parses to fill the intent-filter hosts. The two
# sides can therefore never disagree about what the build claims, and the share
# host is asserted from the artefact before anything is published. Every host a
# config names must serve /.well-known/assetlinks.json for the fork signing
# cert.
APP_HOST_DEV=config/app_host.json
APP_HOST_PROD=config/app_host.prod.json
# a dev beta release carries the 4 files the updater asks for (3 APKs + the
# AppImage) and nothing else: the names the release ships are exactly the names
# UpdaterAndroid/UpdaterLinuxAppImage build from the tag, so "is the beta
# published" is answered by this count
BETA_ASSETS=4

mkdir -p "$STATE"
exec > >(tee -a "$LOG") 2>&1
log() { echo "[$(date '+%F %T')] $*"; }

notify() { # best-effort Talk DM to Mai via nab9's Nextcloud; never fatal
  local msg="$1"
  ssh -n -o ConnectTimeout=8 nab9 "NC_PASS=\$(cat /home/mai/.mind-secrets-nc 2>/dev/null); [ -n \"\$NC_PASS\" ] && curl -s --max-time 8 -u hermes:\"\$NC_PASS\" -H 'OCS-APIRequest: true' --data-urlencode 'message=$msg' http://192.168.5.69:33080/ocs/v2.php/apps/spreed/api/v1/chat/mhahoo5k" >/dev/null 2>&1 || true
}

DRY=0
[ "${1:-}" = "--dry-run" ] && DRY=1

dev_beta_tag() { # $1 = pubspec version -> v<base>-beta+<build>, empty without +build
  # the prerelease suffix goes BEFORE the build metadata: Version.parse splits
  # "+build" off first, so this form keeps the build as the revision and marks
  # the tag as a prerelease
  local ver=$1 base build
  base=${ver%%+*}
  build=${ver##*+}
  [ "$base" != "$ver" ] && [ -n "$build" ] && printf 'v%s-beta+%s' "$base" "$build"
}

forgejo_token() { # prints the API token, empty when unavailable
  [ -f "$FORGEJO_ENV" ] && . "$FORGEJO_ENV"
  printf '%s' "${FORGEJO_API_TOKEN:-${FORGEJO_TOKEN:-}}"
}

release_lookup() { # $1 = tag -> HTTP status of the release lookup, body in $STATE/release-<tag>.json
  # the caller decides what a non-200 means: 404 is "not published yet", any
  # other status is an API problem and must not be read as "missing", or a
  # transient error would turn into a rebuild-and-fail loop
  curl -s -o "$STATE/release-$1.json" -w '%{http_code}' --max-time 15 \
    -H "Authorization: token $(forgejo_token)" \
    "$FORGEJO_API_URL/api/v1/repos/mai/crossonic/releases/tags/$1"
}

release_asset_names() { # $1 = tag -> asset names of that tag's release, space separated
  jq -r '[(.assets // [])[].name] | join(" ")' "$STATE/release-$1.json" 2>/dev/null || true
}

release_asset_count() { # $1 = tag -> number of assets on that tag's release
  jq -r '(.assets // []) | length' "$STATE/release-$1.json" 2>/dev/null || echo 0
}

beta_complete() { # $1 = tag -> 0 when the beta release exists with every asset
  local code count
  code=$(release_lookup "$1")
  if [ "$code" = "404" ]; then
    return 1
  fi
  if [ "$code" != "200" ]; then
    # release_lookup's contract: only 404 means missing. A 5xx/000 answer is
    # a transient API failure, not an absent release — rebuilding every APK
    # on it spends a full build to republish a release that already exists.
    log "WARN: Forgejo release lookup for $1 answered ${code:-000} — not rebuilding the beta this run"
    return 0
  fi
  count=$(release_asset_count "$1")
  if [ "${count:-0}" -lt "$BETA_ASSETS" ]; then
    log "beta $1 carries ${count:-0} of $BETA_ASSETS assets — completing it"
    return 1
  fi
  return 0
}

release_tags() { # full-version release tags merged into main, oldest first
  # prerelease tags are in the same namespace and `sort -V` orders
  # v0.5.3-beta+30 above v0.5.3+24, so a beta that was merged into main would be
  # taken for the newest release and the release would be published under a
  # prerelease tag with beta asset names
  git tag -l 'v*' --merged origin/main | grep -v -- '-' | sort -V || true
}

release_bullets() { # $1 = target_ref, $2 = prev_ref (optional)
  # concise, hash-free bullet list of non-merge, non-bump commits since the
  # previous tag; shared by the body and the title so they never disagree
  local target=$1 prev=${2:-}
  if [ -z "$prev" ]; then
    prev=$(git describe --tags --abbrev=0 "${target}^" 2>/dev/null || true)
  fi
  local log_args=(--no-merges --format='- %s')
  if [ -n "$prev" ]; then
    log_args+=("${prev}..${target}")
  else
    log_args+=(-n 20 "$target")
  fi
  git log "${log_args[@]}" | grep -Ev '^- Bump (the dev \+build|version)\b' || true
}

# The release TITLE must describe the build, never echo the tag: a beta tester
# browsing the release list sees "v0.5.3-beta+41" and learns nothing about
# what is in it. The title comes from the same commit subjects as the body —
# the newest change first, word-truncated to keep it short. The in-app
# updater matches asset names, never the title, so naming is safe. Curated
# notes (RELEASE_NOTES/_FILE) come with a curated title (RELEASE_NAME).
release_title() { # $1 = kind (beta|stable), $2 = tag, $3 = target_ref, $4 = prev_ref (optional)
  # two local statements: bash expands ALL right-hand sides of one local before
  # assigning any, so ver=${tag#v} in one line reads an unset tag under set -u
  local kind=$1 tag=$2 target=$3 prev=${4:-} summary first
  local ver=${tag#v}
  if [ -n "${RELEASE_NAME:-}" ]; then printf '%s\n' "$RELEASE_NAME"; return 0; fi
  first=$(release_bullets "$target" "$prev" | sed -n '1s/^- //p')
  if [ -z "$first" ]; then
    if [ "$kind" = beta ]; then summary="Maintenance rebuild (build number bump)"
    else summary="Maintenance release"; fi
  else
    summary=$first
    if [ ${#summary} -gt 60 ]; then
      summary=${summary:0:60}
      summary=${summary% *}
    fi
  fi
  if [ "$kind" = beta ]; then
    printf 'Crossonic beta %s — %s\n' "$ver" "$summary"
  else
    printf 'Crossonic %s — %s\n' "$ver" "$summary"
  fi
}

build_release_body() { # $1 = kind (beta|stable), $2 = tag, $3 = target_ref, $4 = prev_ref (optional)
  # Callers can pass curated release notes via RELEASE_NOTES_FILE or RELEASE_NOTES.
  # Otherwise generate a concise, hash-free bullet list of non-merge, non-bump commits
  # since the previous tag.
  local kind=$1 tag=$2 target=$3 prev=${4:-}
  if [ -n "${RELEASE_NOTES_FILE:-}" ] && [ -f "$RELEASE_NOTES_FILE" ]; then
    cat "$RELEASE_NOTES_FILE"
    return 0
  fi
  if [ -n "${RELEASE_NOTES:-}" ]; then
    printf '%s\n' "$RELEASE_NOTES"
    return 0
  fi
  local bullets
  bullets=$(release_bullets "$target" "$prev")
  local header
  if [ "$kind" = "beta" ]; then
    header="Beta build from the \`dev\` branch. Enable Beta updates in Settings -> Updates to install in-app, or download below."
    if [ -z "$bullets" ]; then
      bullets="- Maintenance rebuild${prev:+ of \`$prev\`} with build number bumped (no app changes)."
    fi
  else
    header="Release \`$tag\`."
    if [ -z "$bullets" ]; then
      bullets="- Maintenance release of \`$tag\`."
    fi
  fi
  printf '%s\n\n%s\n' "$header" "$bullets"
}

# A host without the toolchain must fail here, loudly, and not minutes later as
# "gate prep failed" inside the pipeline (that is how the g14-only FLUTTER path
# surfaced on nab9).
preflight() {
  local bad="" t
  [ -n "$FLUTTER" ] && [ -x "$FLUTTER" ] || bad="$bad flutter"
  [ -n "$DART" ] && [ -x "$DART" ] || bad="$bad dart"
  [ -n "$APKSIGNER" ] && [ -x "$APKSIGNER" ] || bad="$bad apksigner"
  for t in keytool jq curl unzip python3 ssh scp; do
    command -v "$t" >/dev/null 2>&1 || bad="$bad $t"
  done
  if [ -n "$bad" ]; then
    log "FATAL: toolchain incomplete on $(hostname): missing$bad"
    log "       ENV_FILE=$ENV_FILE FLUTTER=${FLUTTER:-unset} ANDROID_HOME=${ANDROID_HOME:-unset}"
    notify "⚠️ crossonic pipeline: cannot run on $(hostname) — missing$bad"
    exit 1
  fi
  log "toolchain: flutter=$FLUTTER dart=$DART apksigner=$APKSIGNER jdk=${JAVA_HOME:-system}"
}
preflight

# The pipeline tree owns no branch and no session work, so any tracked-file
# change in it is the previous gate's build residue: pub get rewrites
# pubspec.lock, a build rewrites the generated plugin registrants. The 2026-12-03
# run proved what that residue costs: the post-deploy checkout of origin/main
# died on those files, and the next run aborted at the dirty-tree guard. The
# pipeline discards its own residue before moving HEAD. The guard below stays for
# the shared clone: a coding session's uncommitted files must never be silently
# discarded, and a linked worktree is exactly the tree the pipeline owns.
sync_head() { # $1 = ref to move HEAD to
  git checkout -- . 2>/dev/null
  git checkout -q --detach "$1"
}

cd "$REPO" || { log "FATAL: no $REPO"; exit 1; }
# This clone is a dedicated pipeline worktree checked out detached: it owns no
# branch, so the sync below moves HEAD commit by commit without ever touching a
# branch a coding session has checked out, and there is no branch to restore on exit.
if [ "$(git rev-parse --git-dir)" != "$(git rev-parse --git-common-dir)" ]; then
  git checkout -- .
fi
if ! git diff --quiet || ! git diff --cached --quiet; then
  log "FATAL: dirty working tree — aborting"
  notify "⚠️ crossonic release pipeline aborted: dirty working tree in $REPO"
  exit 1
fi

# the fork signing cert in the colon-separated uppercase form Android and Google's
# digital-asset-link verifier require
FP=$(keytool -list -v -keystore "$KEYSTORE" -storepass "$(cat "$KEYPASS" 2>/dev/null)" 2>/dev/null | sed -n 's/^[[:space:]]*SHA256: //p' | head -1)

# explicit refspecs + --prune: tags deleted on the remote (e.g. mis-versioned
# ones removed in a cleanup) must disappear locally too, otherwise NEWEST_TAG
# keeps resolving to the stale tag and no new release is ever published
# (--tags --prune-tags alone does not prune when remote.origin.fetch is unset)
git fetch --prune --quiet origin "+refs/heads/*:refs/remotes/origin/*" "+refs/tags/*:refs/tags/*" || { log "FATAL: fetch origin failed"; notify "⚠️ crossonic pipeline: git fetch failed"; exit 1; }
MAIN_SHA=$(git rev-parse origin/main)
DEV_SHA=$(git rev-parse origin/dev)
LAST_MAIN=$(cat "$STATE/last_main" 2>/dev/null || echo "")
LAST_DEV=$(cat "$STATE/last_dev" 2>/dev/null || echo "")
LAST_TAG=$(cat "$STATE/last_tag" 2>/dev/null || echo "")

NEED_DEV=0; NEED_WEB=0; NEED_APP=0; NEED_DEV_BETA=0
[ "$DEV_SHA" != "$LAST_DEV" ] && NEED_DEV=1
[ "$MAIN_SHA" != "$LAST_MAIN" ] && NEED_WEB=1
# a tag pushed by a previous run (or by hand) without a published app release
# still needs publish_app, so it must be part of the nothing-to-do check
NEWEST_TAG=$(release_tags | tail -1)
[ -n "$NEWEST_TAG" ] && [ "$NEWEST_TAG" != "$LAST_TAG" ] && NEED_APP=1
# the dev beta of the deployed dev build; the published release is the source of
# truth, so a run that died after the dev deploy — or in the middle of the asset
# upload — still completes it
DEV_VER=$(git show origin/dev:pubspec.yaml | sed -n 's/^version: //p' | head -1)
DEV_BETA_TAG=$(dev_beta_tag "$DEV_VER")
if [ -n "$DEV_BETA_TAG" ]; then
  if [ -z "$(forgejo_token)" ]; then
    log "FATAL: no Forgejo token in $FORGEJO_ENV — the dev beta channel cannot publish"
    notify "⚠️ crossonic pipeline: no Forgejo token, dev beta $DEV_BETA_TAG not published"
    exit 1
  fi
  beta_complete "$DEV_BETA_TAG" || NEED_DEV_BETA=1
fi

if [ "$NEED_DEV" -eq 0 ] && [ "$NEED_WEB" -eq 0 ] && [ "$NEED_APP" -eq 0 ] && [ "$NEED_DEV_BETA" -eq 0 ]; then
  log "nothing to do (dev ${DEV_SHA:0:7} $DEV_VER, main ${MAIN_SHA:0:7}, $LAST_TAG published, $DEV_BETA_TAG published)"
  exit 0
fi

gate() { # $1 = app host config the build and the tests are configured with
  local hostfile=$1
  log "gate: pub get + build_runner"
  if ! { $FLUTTER pub get >/dev/null && "$DART" run build_runner build --delete-conflicting-outputs >/dev/null; }; then
    log "FATAL: gate prep failed"; notify "⚠️ crossonic pipeline: gate prep failed"; return 1
  fi
  log "gate: flutter analyze"
  if ! $FLUTTER analyze > "$STATE/analyze.log" 2>&1; then
    if grep -q "error •" "$STATE/analyze.log"; then
      log "FATAL: analyze has errors (see $STATE/analyze.log)"
      notify "⚠️ crossonic pipeline: analyze errors on origin/main — release blocked"
      return 1
    fi
  fi
  # the share-link tests assert the host comes from the build config, so the
  # suite is run with the same define the build gets
  log "gate: flutter test"
  if ! $FLUTTER test --dart-define-from-file "$hostfile" 2>&1 | tee "$STATE/test.log" | grep -q "All tests passed!"; then
    log "FATAL: tests failed (see $STATE/test.log)"
    notify "⚠️ crossonic pipeline: tests failed on origin/main — release blocked"
    return 1
  fi
  log "gate passed"
}

build_web_zip() { # $1 = app host config file, $2 = served server picker config, $3 = optional suffix (e.g. -dev)
  local hostfile=$1
  local servers=${2:-config/web_servers.dev.json}
  local suffix=${3:-}
  local zipname="Crossonic-$VER-web$suffix.zip"
  local sumname="Crossonic-$VER$suffix-SHA256SUMS.txt"
  # APP_HOST_FILE is what android/app/build.gradle reads for the intent
  # filter; --dart-define-from-file is what lib/utils/app_host.dart reads.
  # One file, both sides.
  export APP_HOST_FILE="$hostfile"
  $FLUTTER build web --wasm --dart-define-from-file "$hostfile" >/dev/null || { log "FATAL: web build failed"; notify "⚠️ crossonic pipeline: web build failed"; return 1; }
  # The picker is per deployment: the dev client offers the dev host, the prod
  # client its own. web/config.json in the repo is only the fallback a manual
  # build ships; the pipeline writes the right one into the bundle.
  cp "$servers" build/web/config.json || { log "FATAL: could not place $servers into build/web"; return 1; }
  ( cd build/web && python3 -m zipfile -c "$STATE/$zipname" . )
  # checksum lines must carry the bare filename: the file is verified with
  # sha256sum -c on mai-ai, where the local absolute path does not exist
  (cd "$STATE" && sha256sum "$zipname" > "$sumname")
}

bust_bootstrap() { # $1 = remote dir, $2 = sha to bake in; quote-free sed (remote shell is fish)
  # -n is load-bearing: the service runs this script via `git show | bash`, so
  # the script itself is bash's stdin and an ssh without -n would consume the
  # rest of it, silently truncating the run after the first deploy
  ssh -n "$DEPLOY_HOST" "cd $1/web && sed -i -e 's|\?v=[a-zA-Z0-9]\{3,\}|?v=TMP|g' -e 's|main\.dart\.js\([^a-z]\)|main.dart.js?v=$2\1|g' -e 's|main\.dart\.mjs\([^a-z]\)|main.dart.mjs?v=$2\1|g' -e 's|main\.dart\.wasm\([^a-z]\)|main.dart.wasm?v=$2\1|g' -e 's|?v=TMP|?v=$2|g' flutter_bootstrap.js"
}

served_sha() { # $1 = URL of flutter_bootstrap.js -> the entry ref that host is serving
  curl -s --max-time 15 "$1" | grep -o 'main\.dart\.js?v=[0-9a-f]\{3,\}' | head -1
}

stamp_version() { # $1 = remote dir, $2 = sha the deployed build was made from
  # Flutter emits build/web/version.json from the pubspec version, so it cannot
  # tell two builds of the same +build apart, and the +build is a release
  # counter rather than a recency measure. Stamp the deployed commit into the
  # file at deploy time so "which build is this host serving" is answered by the
  # deploy itself.
  local rdir=$1 sha=$2 out="$STATE/version-$(basename "$rdir").json"
  if ! python3 - build/web/version.json "$out" "$sha" <<'PY'
import datetime, json, sys

src, dst, sha = sys.argv[1:4]
try:
    data = json.load(open(src))
except Exception as exc:
    # refuse rather than stamp a file that has lost version/build_number: the
    # deployed version.json is what answers "which build is this host serving"
    sys.exit("cannot read %s: %s" % (src, exc))
data["git_sha"] = sha
data["git_sha_short"] = sha[:7]
data["deployed_at"] = datetime.datetime.now(
    datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
json.dump(data, open(dst, "w"), sort_keys=True)
PY
  then
    log "FATAL: could not stamp $out from build/web/version.json"
    notify "⚠️ crossonic pipeline: could not stamp version.json (no deploy state written)"
    return 1
  fi
  scp -q "$out" "$DEPLOY_HOST:$rdir/web/version.json" || {
    log "FATAL: scp of stamped version.json to $rdir/web failed"
    notify "⚠️ crossonic pipeline: version.json stamp did not reach $rdir"
    return 1; }
}

assert_version_json() { # $1 = public base URL, $2 = sha, $3 = label
  local body
  body=$(curl -s --max-time 15 "${1}version.json")
  if ! printf '%s' "$body" | grep -q "\"git_sha\": \"$2\""; then
    log "FATAL: $3 version.json does not name the deployed commit $2 (served: ${body:-nothing})"
    notify "⚠️ crossonic pipeline: $3 version.json does not carry the deployed sha"
    return 1
  fi
  log "$3 version.json names git_sha=$2 (${body})"
}

assert_assetlinks() { # $1 = public base URL, $2 = label
  # A stale or malformed app-link file silently breaks every share link, so it is
  # asserted like the served build. Android requires: HTTP 200, NO redirect (the
  # Google verifier refuses redirects), a JSON list whose FIRST element has
  # relation + target at TOP level (the wrapped asset_statements shape is
  # invisible to Android), the fork package, and the fork signing cert in the
  # colon-separated uppercase form.
  local url=$1 label=$2
  local out code redir reason body="$STATE/assetlinks-$label.json"
  out=$(curl -s -o "$body" -w '%{http_code} %{redirect_url}' --max-time 15 "${url}.well-known/assetlinks.json")
  code=${out% *}; redir=${out#* }
  if [ "$code" != "200" ] || [ -n "$redir" ]; then
    log "FATAL: $label assetlinks.json http=${code:-000} redirect=${redir:-none} at ${url}.well-known/assetlinks.json (Android requires 200 with no redirect)"
    notify "⚠️ crossonic pipeline: $label assetlinks.json is not served at ${url} (http=${code:-000}, redirect=${redir:-none})"
    return 1
  fi
  reason=$(python3 - "$body" "$PKG" "$FP" <<'PY'
import json, sys
path, pkg, fp = sys.argv[1:4]
norm = lambda s: s.replace(":", "").replace(" ", "").upper()
try:
    d = json.load(open(path))
except Exception as exc:
    print("is not valid JSON (%s)" % exc); sys.exit(1)
if not isinstance(d, list) or not d:
    print("is not a JSON list"); sys.exit(1)
e = d[0]
if "relation" not in e or "target" not in e:
    print("nests relation/target instead of putting them at top level (the asset_statements wrapper is invisible to Android)"); sys.exit(1)
if e["target"].get("package_name") != pkg:
    print("names package %r, expected %s" % (e["target"].get("package_name"), pkg)); sys.exit(1)
fps = e["target"].get("sha256_cert_fingerprints") or []
if not fps:
    print("has no sha256_cert_fingerprints"); sys.exit(1)
if fp:
    if not any(norm(f) == norm(fp) for f in fps):
        print("names cert %s, not the fork signing cert %s" % (fps, fp)); sys.exit(1)
    if not any(f == fp for f in fps):
        print("writes cert %s, which is not the colon-separated uppercase form Android requires" % fps); sys.exit(1)
sys.exit(0)
PY
)
  if [ -n "$reason" ]; then
    log "FATAL: $label assetlinks.json $reason (expected package $PKG, cert ${FP:-keytool unavailable})"
    notify "⚠️ crossonic pipeline: $label assetlinks.json invalid for $PKG: $reason"
    return 1
  fi
  log "$label assetlinks.json ok: $PKG, cert ${FP:0:8}…, 200 with no redirect"
}

deploy_web_to() { # $1 = remote dir, $2 = sha, $3 = public base URL, $4 = state file, $5 = label, $6 = pod unit, $7 = container port, $8 = app host config
  local rdir=$1 sha=$2 url=$3 statef=$4 label=$5 unit=$6 port=$7 hostfile=$8
  # the config the build is made with must name the host this function
  # deploys to. A web bundle carries no host (the web app shares from its own
  # origin), so this match is the web-side guarantee: the same file also
  # fills the Android intent filter, and the deployment at that host is the
  # one that must serve assetlinks.json.
  local host
  host=$(jq -r '.APP_HOST' "$hostfile")
  if [ "$(printf '%s' "$url" | sed 's|https://||; s|/.*||')" != "$host" ]; then
    log "FATAL: $label deploys to $url but $hostfile configures $host"
    notify "⚠️ crossonic pipeline: $label deploy target does not match the app host config"
    return 1
  fi
  # the picker config follows the deployment: prod offers its own host only
  local servers=config/web_servers.dev.json
  [ "$hostfile" = "$APP_HOST_PROD" ] && servers=config/web_servers.prod.json
  local suffix=""
  [ "$label" = "dev" ] && suffix="-dev"
  local zipname="Crossonic-$VER-web$suffix.zip"
  local sumname="Crossonic-$VER$suffix-SHA256SUMS.txt"
  build_web_zip "$hostfile" "$servers" "$suffix" || return 1
  if [ "$DRY" -eq 1 ]; then log "DRY: $label web $VER built, not deployed"; return 0; fi
  scp -q "$STATE/$zipname" "$STATE/$sumname" "$DEPLOY_HOST:$rdir/"
  # -n as in bust_bootstrap: keep ssh from eating the piped script on stdin
  if ! ssh -n "$DEPLOY_HOST" "cd $rdir && sha256sum -c '$sumname' && unzip -oq '$zipname' -d web"; then
    log "FATAL: $label deploy to mai-ai failed"; notify "⚠️ crossonic pipeline: $label web deploy failed"; return 1
  fi
  stamp_version "$rdir" "$sha" || return 1
  log "$label version.json stamped with the deployed commit ${sha:0:7}"
  if ! bust_bootstrap "$rdir" "$sha"; then
    log "WARN: $label cache-bust patch failed"; notify "⚠️ crossonic pipeline: $label cache-bust failed"
  else
    log "$label cache-busted entry files with v=$sha"
  fi
  # unzip replaces the entry files as new inodes, and the running pod can keep
  # answering from the previous build (2026-11-10: two dev deploys logged
  # "web check: 200" while the container served an 08:34 build). Restart the
  # unit, then read the served build back from the container port and the public
  # URL. The state file is written only once the public host answers with the
  # deployed sha, so a deploy that did not reach the browser is retried next fire.
  if ! ssh -n "$DEPLOY_HOST" "systemctl --user restart '$unit'"; then
    log "FATAL: $label pod restart command failed ($unit)"; notify "⚠️ crossonic pipeline: $label pod restart failed ($unit)"; return 1
  fi
  local i active=0 served=""
  for i in 1 2 3 4 5 6 7 8 9 10; do
    sleep 5
    if ssh -n "$DEPLOY_HOST" "systemctl --user is-active --quiet '$unit'"; then active=1; break; fi
  done
  if [ "$active" -eq 0 ]; then
    log "FATAL: $label pod $unit is not active after restart"
    notify "⚠️ crossonic pipeline: $label pod $unit did not come back after restart"
    return 1
  fi
  log "$label pod $unit restarted (active)"
  for i in 1 2 3 4 5 6 7 8 9 10; do
    served=$(ssh -n "$DEPLOY_HOST" "curl -s --max-time 5 'http://127.0.0.1:$port/flutter_bootstrap.js'" | grep -o 'main\.dart\.js?v=[0-9a-f]\{3,\}' | head -1)
    [ "$served" = "main.dart.js?v=$sha" ] && break
    sleep 5
  done
  if [ "$served" != "main.dart.js?v=$sha" ]; then
    log "FATAL: $label pod $unit serves ${served:-nothing} on :$port after restart, expected ?v=$sha"
    log "$label state file $statef left unwritten — the next fire retries"
    notify "⚠️ crossonic pipeline: $label pod serves ${served#*?v=} on :$port after restart, expected ${sha:0:7}"
    return 1
  fi
  log "$label container :$port serves main.dart.js?v=$sha"
  served=$(served_sha "${url}flutter_bootstrap.js")
  if [ "$served" != "main.dart.js?v=$sha" ]; then
    log "FATAL: $label deploy did not reach the browser — expected ?v=$sha, ${url} serves ${served:-nothing}"
    log "$label state file $statef left unwritten — the next fire retries"
    notify "⚠️ crossonic pipeline: $label deploy is not live at ${url} — expected ?v=${sha:0:7}, served ${served#*?v=}"
    return 1
  fi
  log "$label content check: ${url} serves main.dart.js?v=$sha"
  assert_version_json "$url" "$sha" "$label" || return 1
  assert_assetlinks "$url" "$label" || return 1
  echo "$sha" > "$STATE/$statef"
  log "$label web $VER deployed from $label ${sha:0:7}"
}

deploy_web() { # prod: music.mairup.space (crossonic container :4534)
  deploy_web_to "$DEPLOY" "$MAIN_SHA" "https://music.mairup.space/" last_main prod "podman-compose@crossonic.service" 4534 "$APP_HOST_PROD" || return 1
  scp -q "$DEPLOY_HOST:$DEPLOY/README.md" "$STATE/README.md"
  python3 - "$STATE/README.md" "$VER" "$MAIN_SHA" "$(cut -d' ' -f1 "$STATE/Crossonic-$VER-SHA256SUMS.txt")" <<'PY'
import re, sys
path, ver, sha, zsha = sys.argv[1:5]
text = open(path).read()
new = ("- Deployed version: **v%s** — `Crossonic-%s-web.zip`, sha256\n  `%s` (`%s-SHA256SUMS.txt` kept alongside).\n"
       "  Built from the fork `git.mairup.space/mai/crossonic`, commit `%s`." %
       (ver, ver, zsha, ver, sha))
text, n = re.subn(r"- Deployed version:.*?(?=\n- )", new, text, count=1, flags=re.S)
if n == 0:
    sys.exit(1)
open(path, "w").write(text)
PY
  scp -q "$STATE/README.md" "$DEPLOY_HOST:$DEPLOY/README.md"
}

deploy_dev_web() { # dev: crossonic.mairup.space (crossonic-dev container :4535)
  sync_head origin/dev || { log "FATAL: sync to origin/dev failed"; return 1; }
  gate "$APP_HOST_DEV" || return 1
  VER=$(grep -m1 '^version:' pubspec.yaml | sed 's/version: //')
  deploy_web_to "$DEV_DEPLOY" "$DEV_SHA" "https://crossonic.mairup.space/" last_dev dev "podman-compose@crossonic-dev.service" 4535 "$APP_HOST_DEV"
}

assert_share_host() { # $1 = APK or bare libapp.so, $2 = canonical share host, $3 = tag
  local artefact=$1 want=$2 tag=$3
  # The share host is read back out of the compiled artefact, not from the
  # config: a build made with the wrong file (or with a future config that
  # shares its own host) fails here instead of reaching a phone. Dart literals
  # land in libapp.so as plain ASCII, so no encoding sweep is needed.
  if ! python3 - "$artefact" "$want" <<'PY'
import sys, zipfile
path, want = sys.argv[1], sys.argv[2]
if path.endswith(".apk"):
    with zipfile.ZipFile(path) as z:
        libs = [n for n in z.namelist() if n.endswith("libapp.so")]
        if not libs:
            sys.exit(1)
        data = b"".join(z.read(n) for n in libs)
else:
    data = open(path, "rb").read()
sys.exit(0 if want.encode() in data else 1)
PY
  then
    log "FATAL: $artefact does not carry share host $want — refusing to publish it"
    notify "⚠️ crossonic pipeline: share host check failed for $tag"
    return 1
  fi
}

assert_apks() { # $1 = dir with APKs, $2 = app host config, $3 = tag
  local dir=$1 hostfile=$2 tag=$3 a want alt share
  want=$(jq -r '.APP_HOST' "$hostfile")
  alt=$(jq -r '.ALT_HOST // ""' "$hostfile")
  [ -n "$alt" ] || alt=$want
  share=$(jq -r '.SHARE_HOST' "$hostfile")
  for a in "$dir"/*.apk; do
    # signing provenance: every APK must carry the fork key, never strip/replace
    "$APKSIGNER" verify --print-certs "$a" 2>/dev/null | grep -q "CN=Crossonic Fork" || {
      log "FATAL: $a not signed by CN=Crossonic Fork — aborting release";
      notify "⚠️ crossonic pipeline: APK signing check failed for $tag"; return 1; }
    # the intent filter must claim every host its config names; a manifest
    # built from the other config opens the browser instead of the app.
    # Android stores manifest strings as UTF-16 in the binary XML, so match
    # both encodings.
    if ! python3 - "$a" "$want" "$alt" <<'PY'
import sys, zipfile
apk, want, alt = sys.argv[1], sys.argv[2], sys.argv[3]
m = zipfile.ZipFile(apk).read("AndroidManifest.xml")
def has(h):
    return any(h.encode(e) in m for e in ("utf-8", "utf-16-le", "utf-16-be"))
sys.exit(0 if has(want) and has(alt) else 1)
PY
    then
      log "FATAL: $a intent filter does not claim $want + $alt"
      notify "⚠️ crossonic pipeline: APK host mismatch in $tag"; return 1; fi
    assert_share_host "$a" "$share" "$tag" || return 1
  done
}

build_apks() { # $1 = app host config, $2 = version in the asset names, $3 = output dir, $4 = tag, $5 = build name (optional)
  local hostfile=$1 ver=$2 out=$3 tag=$4 bname=${5:-} bargs=""
  # a beta build names itself a prerelease (0.5.3-beta) while its tag carries the
  # build: the installed app then parses as 0.5.3-beta+23, which the release of
  # the same dev build (0.5.3+23) outranks — without it a tester holding the beta
  # would never be offered the release and would stay on the dev app host
  [ -n "$bname" ] && bargs="--build-name=$bname"
  export APP_HOST_FILE="$hostfile"
  $FLUTTER build apk --split-per-abi $bargs --dart-define-from-file "$hostfile" >/dev/null || { log "FATAL: apk build failed"; notify "⚠️ crossonic pipeline: apk build failed"; return 1; }
  mkdir -p "$out"
  cp build/app/outputs/flutter-apk/app-arm64-v8a-release.apk "$out/Crossonic-$ver-android-arm64v8.apk"
  cp build/app/outputs/flutter-apk/app-armeabi-v7a-release.apk "$out/Crossonic-$ver-android-arm32v7.apk"
  cp build/app/outputs/flutter-apk/app-x86_64-release.apk "$out/Crossonic-$ver-android-x64.apk"
  assert_apks "$out" "$hostfile" "$tag"
}

build_appimage() { # $1 = app host config, $2 = version in the file name, $3 = output dir, $4 = tag, $5 = build name (optional)
  local hostfile=$1 ver=$2 out=$3 tag=$4 libmpv_dir="$STATE/libmpv" bname=${5:-} bargs=""
  # see build_apks: a beta bundle must report itself as a prerelease, so the
  # release of the same dev build outranks it in the updater
  [ -n "$bname" ] && bargs="--build-name=$bname"
  log "building linux release bundle"
  $FLUTTER build linux --release $bargs --dart-define-from-file "$hostfile" >/dev/null || { log "FATAL: linux build failed"; notify "⚠️ crossonic pipeline: linux build failed"; return 1; }
  # the AppImage ships the same link builder: check the share host before it is
  # packaged, so the Linux build cannot publish the dev host either
  assert_share_host build/linux/x64/release/bundle/lib/libapp.so "$(jq -r '.SHARE_HOST' "$hostfile")" "$tag" || return 1
  # The AppImage bundles an audio-only LGPL libmpv built from source
  # (scripts/libmpv/build.sh). A host's own libmpv is a different soname/ABI,
  # and /tmp does not survive a reboot, so the build is cached in $STATE and
  # made once per host. Without it the AppImage step failed and the release
  # was never published.
  if [ ! -f "$libmpv_dir/libmpv.so.2" ]; then
    rm -rf "$libmpv_dir"
    log "building libmpv for the AppImage (one-off per host, cached in $libmpv_dir)"
    ./scripts/libmpv/build.sh "$libmpv_dir" >/dev/null 2>&1 || {
      log "FATAL: libmpv build failed - no AppImage, release not published"
      notify "libmpv build failed for $tag"; return 1; }
  fi
  ./scripts/appimage/build.sh "$ver" "$libmpv_dir" || {
    log "FATAL: AppImage build failed - release not published"
    notify "AppImage build failed for $tag"; return 1; }
  mv "Crossonic-$ver-linux-x86-64.AppImage" "$out/Crossonic-$ver-linux-x86-64.AppImage"
}

publish_dev_beta() { # open beta channel: the Forgejo prerelease of the dev build
  local tag=$DEV_BETA_TAG
  local ver=${tag#v}                 # 0.5.3-beta+23, the tag's own form
  local out="$STATE/$tag"
  # The assets are named from the tag and NOTHING else: the updater builds
  # "<app>-<Version.toString()>-android-<arch>.apk" out of the tag it found, and
  # Version.toString() prints the prerelease label before the build
  # (0.5.3-beta+23), so the tag's own form IS what it asks for. A second copy
  # under a different spelling is dead weight: the release page then shows two
  # copies of every file and nobody can tell which one updates a phone.
  # the build names itself the prerelease (0.5.3-beta) while the tag carries the
  # build number
  local bname=${ver%%+*}
  # a beta build is the dev app for its own deep links: the dev config claims
  # crossonic.mairup.space (the host that serves the matching assetlinks.json)
  # and also the canonical host, so links it shares land back in the app. Its
  # SHARE_HOST is the canonical one in every config — a beta hands out
  # production links, never links into the test deployment.
  build_apks "$APP_HOST_DEV" "$ver" "$out" "$tag" "$bname" || return 1
  build_appimage "$APP_HOST_DEV" "$ver" "$out" "$tag" "$bname" || return 1

  if [ "$DRY" -eq 1 ]; then log "DRY: beta $tag built, not published"; return 0; fi
  # the tag carries the dev commit, so it is pushed before the release: the
  # download URLs are tag-based and a release page needs a commit to point at.
  # The push is unconditional: a run that created the tag and died before the
  # push would leave the local ref standing, and a guard on the local ref
  # alone would never push it — the release then 404s on every asset.
  if ! git rev-parse -q --verify "refs/tags/$tag" >/dev/null; then
    git tag -a "$tag" -m "Crossonic fork dev beta $tag" "$DEV_SHA" \
      || { log "FATAL: could not create tag $tag"; notify "⚠️ crossonic pipeline: beta tag creation failed ($tag)"; return 1; }
    log "created tag $tag on ${DEV_SHA:0:7}"
  fi
  git push -q origin "$tag" \
    || { log "FATAL: could not push tag $tag"; notify "⚠️ crossonic pipeline: beta tag push failed ($tag)"; return 1; }
  # an existing release is COMPLETED, never recreated: Forgejo rejects a
  # duplicate tag_name, and a run that died in the middle of the asset upload
  # would otherwise leave a beta that no run can ever finish
  local id="" have=" "
  if [ "$(release_lookup "$tag")" = "200" ]; then
    id=$(jq -r '.id' "$STATE/release-$tag.json")
    have=" $(release_asset_names "$tag") "
    log "release $tag exists (id $id) — completing its assets"
  fi
  if [ -z "$id" ]; then
    local body name
    body=$(build_release_body beta "$tag" "$DEV_SHA")
    name=$(release_title beta "$tag" "$DEV_SHA")
    id=$(curl -s -X POST -H "Authorization: token $(forgejo_token)" -H "Content-Type: application/json" \
      -d "$(jq -n --arg tag "$tag" --arg name "$name" --arg body "$body" --arg target "$DEV_SHA" '{tag_name:$tag, target_commitish:$target, name:$name, body:$body, draft:false, prerelease:true}')" \
      "$FORGEJO_API_URL/api/v1/repos/mai/crossonic/releases" | jq -r '.id // empty')
    if [ -z "$id" ] && [ "$(release_lookup "$tag")" = "200" ]; then
      # the create lost a race or its response: adopt the release it made
      id=$(jq -r '.id' "$STATE/release-$tag.json")
      have=" $(release_asset_names "$tag") "
      log "adopted the existing release $tag (id $id)"
    fi
  fi
  if [ -z "$id" ] || [ "$id" = "null" ]; then
    log "FATAL: Forgejo release create failed for $tag"
    notify "⚠️ crossonic pipeline: beta release create failed ($tag)"
    return 1
  fi
  local n
  for a in "$out"/Crossonic-*-android-*.apk "$out"/Crossonic-*-linux-x86-64.AppImage; do
    [ -f "$a" ] || continue
    n=$(basename "$a")
    case "$have" in *" $n "*) log "asset $n already attached"; continue ;; esac
    if ! curl -s -X POST -H "Authorization: token $(forgejo_token)" \
        -F "attachment=@$a" -F "name=$n" \
        "$FORGEJO_API_URL/api/v1/repos/mai/crossonic/releases/$id/assets" | jq -e '.name' >/dev/null; then
      log "FATAL: asset upload failed for $a"
      notify "⚠️ crossonic pipeline: beta asset upload failed ($tag)"
      return 1
    fi
  done
  # published means complete, and the next run decides by this count
  release_lookup "$tag" >/dev/null
  local count
  count=$(release_asset_count "$tag")
  if [ "${count:-0}" -lt "$BETA_ASSETS" ]; then
    log "FATAL: release $tag carries ${count:-0} of $BETA_ASSETS assets"
    notify "⚠️ crossonic pipeline: beta $tag published with ${count:-0} of $BETA_ASSETS assets"
    return 1
  fi
  echo "$tag" > "$STATE/last_dev_beta"
  log "beta $tag published (Forgejo id $id, $count assets, dev $(git rev-parse --short "$DEV_SHA"))"
}

publish_app() {
  local tag=$NEWEST_TAG
  local ver=${NEWEST_TAG#v}
  local out="$STATE/$tag"
  # released APKs are the prod app: the prod host config drives both the link
  # builder and the intent filter, and the release is only valid if the APK's
  # manifest carries that host
  build_apks "$APP_HOST_PROD" "$ver" "$out" "$tag" || return 1
  build_appimage "$APP_HOST_PROD" "$ver" "$out" "$tag" || return 1

  local ver_base="${ver%%+*}"
  if [ "$ver_base" != "$ver" ]; then
    cp "$out/Crossonic-$ver-linux-x86-64.AppImage" "$out/Crossonic-$ver_base-linux-x86-64.AppImage"
    for a in "$out"/Crossonic-$ver-android-*.apk; do
      # rewrite only the FILE name: substituting on the whole path hits the
      # directory first ($STATE/v0.5.3+21 -> $STATE/v0.5.3), which either does
      # not exist or makes the copy its own source
      local n
      n=$(basename "$a")
      cp "$a" "$out/${n/$ver/$ver_base}"
    done
  fi

  [ -f "$STATE/Crossonic-$VER-web.zip" ] || build_web_zip "$APP_HOST_PROD" config/web_servers.prod.json || return 1
  if [ "$DRY" -eq 1 ]; then log "DRY: release $tag not published"; return 0; fi
  source "$FORGEJO_ENV"
  # forgejo.env exports FORGEJO_TOKEN. An earlier revision of this script read
  # FORGEJO_API_TOKEN, which nothing sets, so the publish died under set -u
  # after the APKs were already built. Accept either name, fail with a reason.
  local tok="${FORGEJO_API_TOKEN:-${FORGEJO_TOKEN:-}}"
  if [ -z "$tok" ]; then
    log "FATAL: no Forgejo token in $FORGEJO_ENV (expected FORGEJO_TOKEN)"
    notify "no Forgejo token - release $tag not published"
    return 1
  fi
  local body name
  body=$(build_release_body stable "$tag" origin/main "$LAST_TAG")
  name=$(release_title stable "$tag" origin/main "$LAST_TAG")
  local id
  id=$(curl -s -X POST -H "Authorization: token $tok" -H "Content-Type: application/json" \
    -d "$(jq -n --arg tag "$tag" --arg name "$name" --arg body "$body" '{tag_name:$tag, name:$name, body:$body, draft:false, prerelease:false}')" \
    "$FORGEJO_API_URL/api/v1/repos/mai/crossonic/releases" | jq '.id')
  if [ -z "$id" ] || [ "$id" = "null" ]; then
    log "FATAL: Forgejo release create failed"; notify "⚠️ crossonic pipeline: Forgejo release create failed for $tag"; return 1
  fi
  for a in "$out"/Crossonic-*-android-*.apk "$out"/Crossonic-*-linux-x86-64.AppImage "$STATE/Crossonic-$VER-web.zip"; do
    if [ -f "$a" ]; then
      if ! curl -s -X POST -H "Authorization: token $tok" \
          -F "attachment=@$a" -F "name=$(basename "$a")" \
          "$FORGEJO_API_URL/api/v1/repos/mai/crossonic/releases/$id/assets" | jq -e '.name' >/dev/null; then
        log "FATAL: asset upload failed for $a"; notify "⚠️ crossonic pipeline: asset upload failed for $tag"; return 1
      fi
    fi
  done
  echo "$tag" > "$STATE/last_tag"
  log "release $tag published (Forgejo id $id, $(git rev-parse --short "$tag"))"
}

[ "$NEED_DEV" -eq 1 ] && { deploy_dev_web || exit 1; }

sync_head origin/main || { log "FATAL: sync to origin/main failed"; exit 1; }
VER=$(grep -m1 '^version:' pubspec.yaml | sed 's/version: //')

if [ "$NEED_WEB" -eq 1 ]; then
  gate "$APP_HOST_PROD" || exit 1
  deploy_web || exit 1
  # rule: a main merge bumps the version tag -> create v<pubspec version> on the
  # merge commit if missing, then publish the app release for it
  if ! git rev-parse -q --verify "refs/tags/v$VER" >/dev/null; then
    if [ "$DRY" -eq 1 ]; then
      log "DRY: would tag v$VER on ${MAIN_SHA:0:7}"
    else
      git tag -a "v$VER" -m "Crossonic fork release v$VER" "$MAIN_SHA" && git push -q origin "v$VER" \
        || { log "FATAL: could not push tag v$VER"; notify "⚠️ crossonic pipeline: tag push failed"; exit 1; }
      log "created tag v$VER on ${MAIN_SHA:0:7}"
    fi
  fi
fi

# recompute after a tag created above so publish_app runs in the same run
NEWEST_TAG=$(release_tags | tail -1)
[ -n "$NEWEST_TAG" ] && [ "$NEWEST_TAG" != "$LAST_TAG" ] && NEED_APP=1

[ "$NEED_APP" -eq 1 ] && { publish_app || exit 1; }

if [ "$NEED_DEV_BETA" -eq 1 ]; then
  # The open beta channel runs LAST and builds from the dev tree, which this run
  # has not necessarily prepared (the release path left it on main): a fault in
  # the dev channel — a broken linux build, a failed upload — must never keep a
  # production release from being deployed and published.
  sync_head origin/dev || { log "FATAL: sync to origin/dev failed"; exit 1; }
  gate "$APP_HOST_DEV" || exit 1
  publish_dev_beta || exit 1
fi
log "run complete"
