#!/bin/sh
# Xcode Cloud post-xcodebuild step: the checks laa-app-gate's local build steps
# and testflight.sh run, so a cloud build can stand in for the local one
# (`laa-app-gate pre hortensia --cloud-build <run-id> ...`, hq/tools/APP-RELEASE.md).
#   iOS archive:  embedded Watch app and extensions present (gate "ios-products"),
#                 no weak Foundation Date.<= / Date.>= in any app/extension binary
#                 (scripts/laa/check-weak-date-ops.sh, every architecture), and the
#                 LAA display resources (scripts/laa/check-brand-bundle.py; the
#                 endpoint check only when the private release environment,
#                 LAA_RELAY_PUBLIC_URL, is set on the workflow)
#   Mac Catalyst build: no weak Date operators in the built app (gate "catalyst-weak-date")
# Test actions pass through. A failed check fails the action.
set -eu

[ "${CI_XCODEBUILD_EXIT_CODE:-0}" = "0" ] || { echo "ci_post_xcodebuild: xcodebuild failed; no checks"; exit 0; }
repo="${CI_PRIMARY_REPOSITORY_PATH:-$(cd "$(dirname "$0")/.." && pwd)}"
weak_dates() {
  find "$1" -type d \( -name '*.app' -o -name '*.appex' \) -print0 | xargs -0 "$repo/scripts/laa/check-weak-date-ops.sh"
}

case "${CI_XCODEBUILD_ACTION:-}" in
  archive)
    [ -n "${CI_ARCHIVE_PATH:-}" ] || { echo "error: archive action without CI_ARCHIVE_PATH" >&2; exit 1; }
    app="$CI_ARCHIVE_PATH/Products/Applications/Hortensia.app"
    [ -d "$app" ] || { echo "error: $app is missing from the archive" >&2; exit 1; }
    if [ "${CI_PRODUCT_PLATFORM:-iOS}" = "iOS" ]; then
      [ -d "$app/Watch/HortensiaWatch.app" ] || { echo "error: missing Hortensia.app/Watch/HortensiaWatch.app" >&2; exit 1; }
      for x in HortensiaWatchWidgets HortensiaWidgets HortensiaShareExtension HortensiaNotificationService; do
        [ -n "$(find "$app" -maxdepth 6 -type d -name "$x.appex" -print -quit)" ] || { echo "error: missing $x.appex" >&2; exit 1; }
      done
      echo "products: ok"
    fi
    weak_dates "$app"
    if [ "${CI_PRODUCT_PLATFORM:-iOS}" = "iOS" ] || [ -n "${LAA_RELAY_PUBLIC_URL:-}" ] || [ -n "${LAA_BRIDGE_URL:-}" ]; then
      if [ -n "${LAA_RELAY_PUBLIC_URL:-}" ] || [ -n "${LAA_BRIDGE_URL:-}" ]; then
        python3 "$repo/scripts/laa/check-brand-bundle.py" "$app" --require-endpoints
      else
        python3 "$repo/scripts/laa/check-brand-bundle.py" "$app"
      fi
    fi
    echo "ci_post_xcodebuild: archive checks passed"
    ;;
  build|build-for-testing)
    dd="${CI_DERIVED_DATA_PATH:-}"
    [ -n "$dd" ] || exit 0
    app="$(find "$dd/Build/Products" -maxdepth 2 -type d -name 'Hortensia.app' -path '*-maccatalyst/*' -print -quit 2>/dev/null || true)"
    [ -n "$app" ] || exit 0
    weak_dates "$app"
    echo "ci_post_xcodebuild: Mac Catalyst weak-Date check passed"
    ;;
  *) exit 0 ;;
esac
