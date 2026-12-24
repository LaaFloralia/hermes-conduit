#!/usr/bin/env bash
# Record the launch film's app footage on a disposable cloud Mac (Grok Build Mac VM): one movie per
# LAALaunchFilmUITests shot, with the wall-clock time of every action beside it. Synthetic fixtures on
# loopback only: no secrets, no real Bridge. Never run it on the Mac mini.
#
#   scripts/laa/lab/vm-film.sh <expected-sha> [Target/Class ...]
#
# Leaves /opt/cursor/artifacts: commit.txt, host.txt, status.txt, marks.json, film-*.mp4, stills.zip,
# build and test logs, unit results, SHA256SUMS.txt.
set -uo pipefail
[ "$(uname -s)" = Darwin ] && [ ! -d /Users/laa/hq ] || { echo "cloud Mac only" >&2; exit 64; }
EXPECTED=${1:?expected sha}; shift
ROOT=$(cd "$(dirname "$0")/../../.." && pwd); cd "$ROOT" || exit 1
unset LAA_UI_TEST_REAL_BRIDGE LAA_REAL_BRIDGE_TEST
OUT=/opt/cursor/artifacts; mkdir -p "$OUT" || { sudo mkdir -p "$OUT" && sudo chown "$(id -u)" "$OUT"; }
WORK=$(mktemp -d /tmp/laa-film.XXXXXX); mkdir -p "$WORK/stills"
SHA=$(git rev-parse HEAD); echo "$SHA" | tee "$OUT/commit.txt"
[ "$SHA" = "$EXPECTED" ] || { echo "commit mismatch: $SHA" >&2; exit 1; }
{ uname -m; sw_vers; xcodebuild -version; } | tee "$OUT/host.txt"
command -v xcodegen >/dev/null || brew install xcodegen
command -v node >/dev/null || brew install node
command -v ffmpeg >/dev/null || brew install ffmpeg

# The films are framed for a 440 pt phone, and one machine came with an iPhone 18 Pro only.
xcrun simctl list devices available | grep -q "Pro Max" ||
  xcrun simctl create "iPhone 16 Pro Max" com.apple.CoreSimulator.SimDeviceType.iPhone-16-Pro-Max ||
  xcrun simctl create "iPhone 18 Pro Max" com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro-Max
UDID=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
rows = [(d["name"] != "iPhone 16 Pro Max", "Pro Max" not in d["name"], d["name"], d["udid"])
        for r, ds in json.load(sys.stdin)["devices"].items() if "iOS" in r for d in ds if d["name"].startswith("iPhone")]
print(sorted(rows)[0][3])')
xcrun simctl boot "$UDID" 2>/dev/null; xcrun simctl bootstatus "$UDID" -b >/dev/null
xcrun simctl list devices | grep "$UDID" | tee -a "$OUT/host.txt"
xcrun simctl status_bar "$UDID" override --time 9:41 --batteryState charged --batteryLevel 100 --wifiBars 3 --cellularBars 4

xcodegen generate --spec project-cloud.yml >/dev/null || exit 1
xcodebuild build-for-testing -IDEBuildingContinueBuildingAfterErrors=YES -project Conduit.xcodeproj -scheme HortensiaCloud \
  -destination "id=$UDID" -derivedDataPath "$WORK/dd" CODE_SIGNING_ALLOWED=NO > "$WORK/build.log" 2>&1
BUILD=$?
grep -E "error:|warning: .*(Conduit|LAAKit)/" "$WORK/build.log" | sort -u | head -80 > "$OUT/build-diagnostics.txt"
[ -s "$OUT/build-diagnostics.txt" ] || echo "none" > "$OUT/build-diagnostics.txt"
tail -200 "$WORK/build.log" > "$OUT/build-tail.log"
if [ $BUILD -ne 0 ]; then echo BUILD_FAILED | tee "$OUT/status.txt"; grep "error:" "$WORK/build.log" | sort -u | head -40; exit 1; fi

WORK_FIXTURE_PORT=19584 WORK_FIXTURE_TASKS=many WORK_FIXTURE_CHILDREN=1 node scripts/laa/work-ui-fixture.mjs > "$WORK/fixture.log" 2>&1 & FIX=$!
sleep 3
node scripts/laa/lab/capture-fixture.mjs 19584 > "$WORK/proxy.log" 2>&1 & PROXY=$!
trap 'kill $FIX $PROXY 2>/dev/null; xcrun simctl shutdown "$UDID" 2>/dev/null' EXIT
sleep 3
TEST_RUNNER_LAA_LAB_PORT=$(python3 -c 'import json,sys; print(json.loads(open(sys.argv[1]).readline())["normal"])' "$WORK/proxy.log")
export TEST_RUNNER_LAA_LAB_PORT
RUN=$(ls "$WORK/dd"/Build/Products/*.xctestrun | head -1)
runner() { xcodebuild test-without-building -xctestrun "$RUN" -destination "id=$UDID" -parallel-testing-enabled NO "$@"; }

shoot() { # theme shot
  local theme=$1 shot=$2 name="film-$2-$1" t0
  export TEST_RUNNER_LAA_SWEEP_THEME=$theme
  xcrun simctl io "$UDID" recordVideo --codec h264 --force "$WORK/$name.mov" 2> "$WORK/$name.rec" & local rec=$!
  for _ in $(seq 1 50); do grep -q "Recording started" "$WORK/$name.rec" && break; sleep 0.1; done
  t0=$(python3 -c 'import time; print(time.time())')
  runner -resultBundlePath "$WORK/$name.xcresult" "-only-testing:ConduitUITests/LAALaunchFilmUITests/testFilm$shot" > "$WORK/$name.log" 2>&1
  echo "$name exit=$?" | tee -a "$OUT/status.txt"
  kill -INT $rec; wait $rec 2>/dev/null
  echo "$name $t0" >> "$WORK/starts.txt"
  grep -h "FILM_MARK" "$WORK/$name.log" | sed "s/^.*FILM_MARK /$name /" >> "$WORK/marks.txt"
  grep -hE "error:|failed" "$WORK/$name.log" | grep -v IDELaunchParametersSnapshot | head -12 >> "$OUT/film-errors.txt"
  xcrun xcresulttool export attachments --path "$WORK/$name.xcresult" --output-path "$WORK/att-$name" >/dev/null 2>&1
  python3 - "$WORK/att-$name" "$WORK/stills" <<'PY'
import json, re, shutil, sys
from pathlib import Path
src, dst = map(Path, sys.argv[1:])
if (src / 'manifest.json').exists():
    for test in json.loads((src / 'manifest.json').read_text()):
        for a in test['attachments']:
            m = re.match(r'^(film-[a-z0-9-]+?)(?:_\d+_[0-9A-F-]+)?(\.\w+)$', a['suggestedHumanReadableName'])
            if m: shutil.copy(src / a['exportedFileName'], dst / (m[1] + m[2]))
PY
  # simctl writes a frame only when the screen changes: a constant 60 fps makes it cuttable.
  ffmpeg -v error -y -i "$WORK/$name.mov" -vf fps=60 -c:v libx264 -preset medium -crf 14 -pix_fmt yuv420p "$OUT/$name.mp4"
}
for theme in ${LAA_FILM_THEMES:-light dark}; do
  xcrun simctl ui "$UDID" appearance "$theme"
  for shot in ${LAA_FILM_SHOTS:-Parcel Tabs Cassette Deck Plan Chat Refresh Call Work Screens Theme Fields}; do shoot "$theme" "$shot"; done
done
xcrun simctl ui "$UDID" appearance light

UNIT=(); for class in "$@"; do UNIT+=("-only-testing:$class"); done
if [ ${#UNIT[@]} -gt 0 ]; then
  runner -resultBundlePath "$WORK/Result.xcresult" "${UNIT[@]}" > "$WORK/unit.log" 2>&1
  echo "unit exit=$?" | tee -a "$OUT/status.txt"
  tail -200 "$WORK/unit.log" > "$OUT/unit-tail.log"
  xcrun xcresulttool get test-results summary --path "$WORK/Result.xcresult" > "$OUT/xcresult-summary.json"
  xcrun xcresulttool get test-results tests --path "$WORK/Result.xcresult" > "$OUT/xcresult-tests.json"
  (cd "$WORK" && ditto -c -k --keepParent Result.xcresult "$OUT/Result.xcresult.zip")
fi
python3 - "$WORK/starts.txt" "$WORK/marks.txt" "$OUT/marks.json" <<'PY'
import json, sys
from pathlib import Path
starts = {n: float(t) for n, t in (l.split() for l in Path(sys.argv[1]).read_text().splitlines())}
marks = {n: [] for n in starts}
for line in Path(sys.argv[2]).read_text().splitlines() if Path(sys.argv[2]).exists() else []:
    parts = line.split(); marks[parts[0]].append([parts[-2], round(float(parts[-1]) - starts[parts[0]], 3)])
Path(sys.argv[3]).write_text(json.dumps(marks, indent=1))
PY
[ -s "$OUT/film-errors.txt" ] || echo "none" > "$OUT/film-errors.txt"
(cd "$WORK/stills" && zip -q -0 -r "$OUT/stills.zip" .)
(cd "$OUT" && rm -f SHA256SUMS.txt && find . -type f ! -name SHA256SUMS.txt ! -path './.*/*' -print0 | xargs -0 shasum -a 256 > SHA256SUMS.txt)
cat "$OUT/status.txt"; ls -la "$OUT"
