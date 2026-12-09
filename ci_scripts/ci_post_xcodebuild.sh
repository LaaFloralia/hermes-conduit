#!/bin/sh
# Xcode Cloud post-xcodebuild step: the same archive checks testflight.sh runs
# before export, so a cloud archive never reaches TestFlight without them.
#   - every shipped app/extension binary: no weak Foundation Date.<= / Date.>=
#     (scripts/laa/check-weak-date-ops.sh, all architectures)
#   - iOS app: LAA display resources (scripts/laa/check-brand-bundle.py; the
#     endpoint check only when the workflow provides the private release
#     environment, LAA_RELAY_PUBLIC_URL)
# Non-archive actions (build, test) pass through.
set -eu

[ "${CI_XCODEBUILD_ACTION:-}" = "archive" ] || exit 0
[ -n "${CI_ARCHIVE_PATH:-}" ] || { echo "error: archive action without CI_ARCHIVE_PATH" >&2; exit 1; }
if [ "${CI_XCODEBUILD_EXIT_CODE:-0}" != "0" ]; then
  echo "ci_post_xcodebuild: archive failed (exit ${CI_XCODEBUILD_EXIT_CODE}); no checks"
  exit 0
fi

repo="${CI_PRIMARY_REPOSITORY_PATH:-$(cd "$(dirname "$0")/.." && pwd)}"
app="$CI_ARCHIVE_PATH/Products/Applications/Hortensia.app"
[ -d "$app" ] || { echo "error: $app is missing from the archive" >&2; exit 1; }

find "$app" -type d \( -name '*.app' -o -name '*.appex' \) -print0 \
  | xargs -0 "$repo/scripts/laa/check-weak-date-ops.sh"

if [ "${CI_PRODUCT_PLATFORM:-iOS}" = "iOS" ]; then
  if [ -n "${LAA_RELAY_PUBLIC_URL:-}" ]; then
    python3 "$repo/scripts/laa/check-brand-bundle.py" "$app" --require-endpoints
  else
    python3 "$repo/scripts/laa/check-brand-bundle.py" "$app"
  fi
fi
echo "ci_post_xcodebuild: archive checks passed"
