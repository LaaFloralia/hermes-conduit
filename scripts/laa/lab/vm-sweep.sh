#!/usr/bin/env bash
# Build, test and photograph Hortensia on a disposable cloud Mac (Grok Build
# Mac VM). Synthetic fixtures on loopback only: no secrets, no real Bridge.
# Never run it on the Mac mini, which has no simulator and builds nothing here.
#
#   scripts/laa/lab/vm-sweep.sh <expected-sha> [Target/Class ...]
#
# Leaves every result in /opt/cursor/artifacts: commit.txt, host.txt, logs,
# xcresult summaries, Result.xcresult.zip, shots-*.zip (each under 60 MB) and
# SHA256SUMS.txt. The extra arguments are unit test classes to run as well.
set -uo pipefail

[ "$(uname -s)" = Darwin ] && [ ! -d /Users/laa/hq ] || { echo "cloud Mac only" >&2; exit 64; }
EXPECTED=${1:?expected sha}; shift
ROOT=$(cd "$(dirname "$0")/../../.." && pwd); cd "$ROOT" || exit 1
unset LAA_UI_TEST_REAL_BRIDGE LAA_REAL_BRIDGE_TEST
OUT=/opt/cursor/artifacts; mkdir -p "$OUT" || { sudo mkdir -p "$OUT" && sudo chown "$(id -u)" "$OUT"; }
WORK=$(mktemp -d /tmp/laa-sweep.XXXXXX); SHOTS="$WORK/shots"; mkdir -p "$SHOTS"
SHA=$(git rev-parse HEAD); echo "$SHA" | tee "$OUT/commit.txt"
[ "$SHA" = "$EXPECTED" ] || { echo "commit mismatch: $SHA" >&2; exit 1; }
{ uname -m; sw_vers; xcodebuild -version; } | tee "$OUT/host.txt"
command -v xcodegen >/dev/null || brew install xcodegen
command -v node >/dev/null || brew install node
export DEVELOPER_DIR=${DEVELOPER_DIR:-$(xcode-select -p)}

UDID=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
rows = [(d["name"] != "iPhone 16 Pro Max", "Pro Max" not in d["name"], d["name"], d["udid"])
        for r, ds in json.load(sys.stdin)["devices"].items() if "iOS" in r for d in ds if d["name"].startswith("iPhone")]
print(sorted(rows)[0][3])')
xcrun simctl boot "$UDID" 2>/dev/null; xcrun simctl bootstatus "$UDID" -b >/dev/null
xcrun simctl list devices | grep "$UDID" | tee -a "$OUT/host.txt"

xcodegen generate --spec project-cloud.yml >/dev/null || exit 1
DD="$WORK/dd"
xcodebuild build-for-testing -IDEBuildingContinueBuildingAfterErrors=YES -project Conduit.xcodeproj -scheme HortensiaCloud \
  -destination "id=$UDID" -derivedDataPath "$DD" CODE_SIGNING_ALLOWED=NO > "$WORK/build.log" 2>&1
BUILD=$?
grep -E "error:|warning: .*(Conduit|LAAKit)/" "$WORK/build.log" | sort -u | head -80 > "$OUT/build-diagnostics.txt"
tail -400 "$WORK/build.log" > "$OUT/build-tail.log"
if [ $BUILD -ne 0 ]; then echo BUILD_FAILED | tee "$OUT/status.txt"; grep "error:" "$WORK/build.log" | sort -u | head -40; exit 1; fi

# Fixtures: the Work fixture and the lab proxy in front of it.
WORK_FIXTURE_PORT=19584 WORK_FIXTURE_TASKS=many WORK_FIXTURE_CHILDREN=1 node scripts/laa/work-ui-fixture.mjs > "$WORK/fixture.log" 2>&1 & FIX=$!
sleep 3
node scripts/laa/lab/capture-fixture.mjs 19584 > "$WORK/proxy.log" 2>&1 & PROXY=$!
trap 'kill $FIX $PROXY 2>/dev/null; xcrun simctl shutdown "$UDID" 2>/dev/null' EXIT
sleep 3
port() { python3 -c 'import json,sys; print(json.loads(open(sys.argv[1]).readline())[sys.argv[2]])' "$WORK/proxy.log" "$1"; }

RUN=$(ls "$DD"/Build/Products/*.xctestrun | head -1)
SCREENS=chat-staff,chat-thread,chat-composer,chat-group,chat-empty,work-projects,work-requirements,work-sessions,work-session-history,work-session-running,work-session-waiting,work-decisions,work-decision-detail,today,today-event,studio,studio-work,drive,settings
run_tests() { # name, then xcodebuild arguments
  local name=$1; shift
  xcodebuild test-without-building -xctestrun "$RUN" -destination "id=$UDID" -parallel-testing-enabled NO \
    -resultBundlePath "$WORK/$name.xcresult" "$@" > "$WORK/$name.log" 2>&1
  echo "$name exit=$?" | tee -a "$OUT/status.txt"
  tail -300 "$WORK/$name.log" > "$OUT/$name-tail.log"
  xcrun xcresulttool get test-results summary --path "$WORK/$name.xcresult" > "$OUT/$name-summary.json"
  xcrun xcresulttool get test-results tests --path "$WORK/$name.xcresult" > "$OUT/$name-tests.json"
}
for theme in light dark; do
  xcrun simctl ui "$UDID" appearance "$theme"
  export TEST_RUNNER_LAA_LAB_SCREENS=$SCREENS TEST_RUNNER_LAA_LAB_TRAITS="$theme,large,false,false,false,false,false" \
    TEST_RUNNER_LAA_LAB_LONG_JAPANESE=0 TEST_RUNNER_LAA_SWEEP_THEME=$theme
  for mode in normal empty loading error; do
    key=TEST_RUNNER_LAA_LAB_PORT; [ $mode = normal ] || key=${key}_$(echo $mode | tr a-z A-Z)
    export "$key=$(port $mode)"
  done
  run_tests "sweep-$theme" -only-testing:ConduitUITests/LAALabCaptureUITests -only-testing:ConduitUITests/LAADesignSweepUITests
  xcrun xcresulttool export attachments --path "$WORK/sweep-$theme.xcresult" --output-path "$WORK/att-$theme" >/dev/null
  python3 - "$WORK/att-$theme" "$SHOTS" "$theme" <<'PY'
import json, re, shutil, sys
from pathlib import Path
src, dst, theme = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3]
for test in json.loads((src / 'manifest.json').read_text()):
    for a in test['attachments']:
        name = a['suggestedHumanReadableName']
        m = re.match(r'^(lab|sweep|frames|work-pill-wait)-([a-z0-9-]+?)(?:_\d+_[0-9A-F-]+)?(\.\w+)$', name)
        if not m: continue
        stem = f'{m[1]}-{m[2]}'
        if not stem.endswith(theme): stem += '-' + theme
        shutil.copy(src / a['exportedFileName'], dst / (stem + m[3]))
PY
done
xcrun simctl ui "$UDID" appearance light

UNIT=(); for class in "$@"; do UNIT+=("-only-testing:$class"); done
if [ ${#UNIT[@]} -gt 0 ]; then
  run_tests xcresult "${UNIT[@]}"
  (cd "$WORK" && mv xcresult.xcresult Result.xcresult && ditto -c -k --keepParent Result.xcresult "$OUT/Result.xcresult.zip")
fi

# The Mac window draws itself, so no screen-recording permission is needed.
printf '#!/bin/bash\nexec "$@"\n' > "$WORK/driver"; chmod +x "$WORK/driver"
PORT=$(port normal)
LAA_MAC_SCREENS_BUILD_DRIVER="$WORK/driver" scripts/laa/mac-screens.sh --build-only --out "$WORK/mac" --build-log "$WORK/mac-build.log" > "$WORK/mac.log" 2>&1
echo "catalyst-build exit=$?" | tee -a "$OUT/status.txt"
grep -E "error:|BUILD (SUCCEEDED|FAILED)" "$WORK/mac-build.log" | sort -u | head -40 | tee -a "$OUT/build-diagnostics.txt"
COMMON="-LAA_UI_TEST_ISOLATED_BRIDGE -LAA_UI_TEST_CLEAR_WORK_STORE -CONDUIT_UI_TEST_CONNECTED_DASHBOARD https://lab-capture.invalid -LAA_UI_TEST_WORK_FIXTURE_PORT $PORT"
mac() { scripts/laa/mac-screens.sh --skip-build --self-render --out "$WORK/mac" --owner "$1" --sections "$2" --sizes 1280x820 --schemes light,dark \
  --app-args "$COMMON $3" --app-env "CONDUIT_UITEST=1 LAA_BRIDGE_DEFAULT_ADDRESS=http://127.0.0.1:$PORT" >> "$WORK/mac.log" 2>&1; }
mac chat chats "-LAA_MAC_CHAT_FIXTURE -LAA_V2_CHAT_FIXTURE rich -LAA_CAPTURE_SURFACE chat"
mac projects work "-laa-work-section projects"; mac sessions work "-laa-work-section sessions"; mac decisions work "-laa-work-section decisions"
mac plan today "-LAA_UI_TEST_TODAY_FIXTURE"; mac studio studio "-laa-studio-fixture v2"; mac drive drive ""; mac usage usage ""
for f in "$WORK"/mac/*/*.png; do [ -s "$f" ] && cp "$f" "$SHOTS/mac-$(basename "$(dirname "$f")")-$(basename "$f")"; done
tail -200 "$WORK/mac.log" > "$OUT/mac-tail.log"

ls "$SHOTS" | wc -l | tee -a "$OUT/status.txt"
python3 - "$SHOTS" "$OUT" <<'PY'
import sys, zipfile
from pathlib import Path
src, out = Path(sys.argv[1]), Path(sys.argv[2])
part, size, box = 0, 0, None
for f in sorted(src.iterdir()):
    n = f.stat().st_size
    if box is None or size + n > 50_000_000:
        if box: box.close()
        part += 1; size = 0; box = zipfile.ZipFile(out / f'shots-{part}.zip', 'w', zipfile.ZIP_STORED)
    box.write(f, f.name); size += n
if box: box.close()
PY
(cd "$OUT" && rm -f SHA256SUMS.txt && find . -type f ! -name SHA256SUMS.txt -print0 | xargs -0 shasum -a 256 > SHA256SUMS.txt)
cat "$OUT/status.txt"; ls -la "$OUT"
