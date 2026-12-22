#!/bin/bash
# Archives the LAA build (project-laa.yml), uploads it to App Store Connect and
# waits until TestFlight offers it to the LAA Internal group. This is the
# fork's TestFlight path; scripts/laa/install-on-iphone.sh is the separate
# cable-install path for a free Apple ID.
#
#   /Users/laa/.config/laa/op-run-batch.sh /Users/laa/.config/laa/asc.env.tpl \
#     scripts/laa/testflight.sh
#
# The App Store Connect key reaches this script as ASC_KEY, ASC_KEY_ID and
# ASC_ISSUER_ID from 1Password (the final wait for the build needs it either
# way). xcodebuild is given it — as a 0600 file under ~/.config/laa/tmp-secrets,
# the only form it accepts, removed however the script exits — only when Xcode
# has no Apple ID for the team; with one, the account signs (see step 2). Nothing
# prints, logs or passes the key as an argument.
#
# The private release environment also supplies LAA_BRIDGE_URL and
# LAA_RELAY_PUBLIC_URL for the generated app Info.plist.
# Other environment variables (optional):
#   CURRENT_PROJECT_VERSION  build number; must exceed both ASC max and local last;
#                            default reconciles max(UTC YYMMDDHHMM, ASC max + 1, local last + 1)
#   MARKETING_VERSION        the TestFlight version; default from project.yml
#   CONDUIT_DISPLAY_NAME     home screen name; default Hortensia
#   LAA_TEAM_ID              default PAW258GB42
#   LAA_APP_ID               App Store Connect app; default 6828276003 (LAA)
#   LAA_BETA_GROUP_ID        default 90513640-2a93-493f-952b-cf431090174f (LAA Internal)
#   LAA_EXPORT_DESTINATION   upload (default) or export, which writes the .ipa
#                            under the external build run and uploads nothing
#   ASC_WAIT_SECONDS         how long to wait for the build to be VALID (2700)
#   LAA_XCODE_JOBS           parallel build tasks (4); fewer keeps memory and swap
#                            down when internal storage is near the safety line
set -euo pipefail
set +x
: "${LAA_BRIDGE_URL:?LAA_BRIDGE_URL must be set in the private release environment}"
: "${LAA_RELAY_PUBLIC_URL:?LAA_RELAY_PUBLIC_URL must be set in the private release environment}"

cd "$(dirname "$0")/../.."
repo="$PWD"
storage=/Users/laa/hq/harness/build_storage.py
slot=/Users/laa/hq/harness/build-slot.sh
default_jobs=4
# Recheck inside the serialized build slot. Preserve an explicit job count.
if [ -z "${LAA_XCODE_JOBS:-}" ] && [ "${LAA_TF_BUILD_PHASE:-}" = 1 ] && [ -f "$repo/scripts/laa/release_jobs.py" ]; then
    default_jobs="$(/usr/bin/python3 "$repo/scripts/laa/release_jobs.py" "$default_jobs")"
fi
jobs="${LAA_XCODE_JOBS:-$default_jobs}"
case "$jobs" in [1-9]) ;; *) printf 'error: LAA_XCODE_JOBS must be 1-9\n' >&2; exit 2;; esac
clean_dd="${LAA_RELEASE_CLEAN:-0}"
for arg in "$@"; do
  case "$arg" in
    --clean) clean_dd=1 ;;
    *) echo "usage: $0 [--clean]" >&2; exit 2 ;;
  esac
done
# Serialize this app's upload, but release both locks while Apple processes it.
# The next build number is chosen only after the preceding upload has finished.
if [ "${LAA_TF_BUILD_PHASE:-}" != 1 ]; then
  lock_dir="${LAA_RELEASE_LOCK_DIR:-$HOME/.local/state/laa-release-locks}"
  mkdir -p "$lock_dir"
  result_file="$(mktemp "$lock_dir/laa-ios-result.XXXXXX")"
  trap 'rm -f "$result_file"' EXIT
  # Release archives + exports need ~4 GiB headroom above the 84 GiB safety line.
  LAA_BUILD_PRIORITY=release LAA_BUILD_LABEL=hortensia-testflight LAA_BUILD_MIN_START_GIB="${LAA_BUILD_MIN_START_GIB:-88}" \
    /usr/bin/python3 /Users/laa/hq/harness/lock_run.py "$lock_dir/laa-ios.lock" 5400 \
    /bin/bash "$slot" /usr/bin/python3 "$storage" guard \
    /usr/bin/env LAA_TF_BUILD_PHASE=1 LAA_TF_RESULT_FILE="$result_file" LAA_RELEASE_CLEAN="$clean_dd" /bin/bash "$repo/scripts/laa/testflight.sh" "$@"
  build_number="$(cat "$result_file")"
  case "$build_number" in ''|*[!0-9]*) echo 'error: build number was not returned' >&2; exit 1;; esac
  if [ "${LAA_EXPORT_DESTINATION:-upload}" = upload ]; then
    echo "Waiting for App Store Connect to finish processing build $build_number..."
    node scripts/laa/asc.mjs wait-build "${LAA_APP_ID:-6828276003}" "$build_number" "${LAA_BETA_GROUP_ID:-90513640-2a93-493f-952b-cf431090174f}"
    echo "LAA build $build_number is in TestFlight for the LAA Internal group."
  fi
  exit 0
fi
work=""
team="${LAA_TEAM_ID:-PAW258GB42}"
app_id="${LAA_APP_ID:-6828276003}"
group_id="${LAA_BETA_GROUP_ID:-90513640-2a93-493f-952b-cf431090174f}"
destination="${LAA_EXPORT_DESTINATION:-upload}"
# Monet (Dots) left the app on 2026-11-26: a leftover dot page link in the
# environment never reaches the archive.
unset LAA_DOTS_CALL_URL
key_dir="$HOME/.config/laa/tmp-secrets"
key_root=""
local_spec=""
package=""
release_proj=""
release_proj_name="Conduit-laa-ios"
options=""
archive=""
derived_touched=0
archive_started=0
archive_complete=0
export_started=0
export_complete=0

fail() { echo "error: $*" >&2; exit 1; }
redact_signing_names() {
  /usr/bin/sed -E 's/(Apple Development|Apple Distribution|Developer ID Application|Developer ID Installer|iPhone Developer|iPhone Distribution|Mac Developer): [^(]*\(/\1: <redacted> (/g; s/[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}/<redacted-id>/g; s/[[:xdigit:]]{8}-[[:xdigit:]]{16}/<redacted-id>/g; s/[[:xdigit:]]{40,}/<redacted-id>/g'
}

# Remove temporary secrets and build intermediates on success or failure.
cleanup() {
  local result=$? cleanup_failed=0
  trap - EXIT INT TERM
  [ -z "$key_root" ] || rm -rf "$key_root" || cleanup_failed=1
  [ -z "$local_spec" ] || rm -f "$local_spec" || cleanup_failed=1
  [ -z "$package" ] || rm -rf "$package" || cleanup_failed=1
  [ -z "$release_proj" ] || rm -rf "$release_proj" || cleanup_failed=1
  [ -z "$options" ] || rm -f "$options" || cleanup_failed=1
  if [ "$derived_touched" -eq 1 ] && [ -n "${work:-}" ] && [ -d "$work/DerivedData" ]; then
    rm -rf "$work/DerivedData" || cleanup_failed=1
  fi
  if [ "$archive_started" -eq 1 ] && [ "$archive_complete" -eq 0 ]; then
    rm -rf "$archive" || cleanup_failed=1
  fi
  if [ "$export_started" -eq 1 ]; then
    if [ "$export_complete" -eq 1 ] && [ -d "$work/export" ]; then
      find "$work/export" -mindepth 1 -maxdepth 1 ! \( -type f -name '*.ipa' \) -exec rm -rf {} + || cleanup_failed=1
      rmdir "$work/export" 2>/dev/null || true
    else
      rm -rf "$work/export" || cleanup_failed=1
    fi
  fi
  if [ "$cleanup_failed" -ne 0 ]; then
    echo "error: failed to remove temporary release files" >&2
    result=1
  fi
  exit "$result"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# 1. What this script cannot do without.
[ -n "${ASC_KEY:-}" ] && [ -n "${ASC_KEY_ID:-}" ] && [ -n "${ASC_ISSUER_ID:-}" ] || fail \
  "ASC_KEY, ASC_KEY_ID and ASC_ISSUER_ID must be set. Run this through
  /Users/laa/.config/laa/op-run-batch.sh /Users/laa/.config/laa/asc.env.tpl"
case "$destination" in
  upload|export) ;;
  *) fail "LAA_EXPORT_DESTINATION must be upload or export, not '$destination'" ;;
esac

# xcode-select still points at the Command Line Tools, so name the developer
# directory instead of changing a machine-wide setting.
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
xcodebuild -version >/dev/null 2>&1 || fail \
  "no usable Xcode at $DEVELOPER_DIR (xcodebuild -version failed). Install Xcode and accept its license."
command -v xcodegen >/dev/null || fail "xcodegen is missing: brew install xcodegen"
command -v node >/dev/null || fail "node is missing: the App Store Connect calls in scripts/laa/asc.mjs need it"

# SwiftPM fetches the WebRTC package from a public repository, so nothing in
# this build needs a GitHub credential — and the login keychain must not be
# consulted: a git credential helper pops a password dialog the machine can't
# answer (2026-10-29). These make such a request fail instead of prompting.
export GIT_TERMINAL_PROMPT=0
export GIT_ASKPASS=/usr/bin/false
export SSH_ASKPASS=/usr/bin/false
export GIT_CONFIG_GLOBAL=/dev/null

work="$(/usr/bin/python3 "$storage" create laa-ios)"
archive="$work/LAA.xcarchive"
echo "External build run: $work"
lock_dir="${LAA_RELEASE_LOCK_DIR:-$HOME/.local/state/laa-release-locks}"
mkdir -p "$lock_dir"
last_number_file="$lock_dir/laa-ios-last-number"
local_previous=""
if [ -f "$last_number_file" ]; then
  local_previous="$(tr -d '[:space:]' < "$last_number_file")"
  case "$local_previous" in ''|*[!0-9]*) fail 'last build number is invalid';; esac
fi
resolve_args=(resolve-build-number "$app_id")
if [ -n "${CURRENT_PROJECT_VERSION:-}" ]; then
  case "$CURRENT_PROJECT_VERSION" in
    ''|*[!0-9]*) fail "CURRENT_PROJECT_VERSION must be digits, not '$CURRENT_PROJECT_VERSION'" ;;
  esac
  resolve_args+=(--explicit "$CURRENT_PROJECT_VERSION")
else
  candidate_number="${LAA_TF_CANDIDATE_NUMBER:-$(date -u +%y%m%d%H%M)}"
  case "$candidate_number" in
    ''|*[!0-9]*) fail "candidate build number must be digits, not '$candidate_number'" ;;
  esac
  resolve_args+=(--candidate "$candidate_number")
fi
[ -z "$local_previous" ] || resolve_args+=(--local-last "$local_previous")
build_number="$(node "$repo/scripts/laa/asc.mjs" "${resolve_args[@]}")" \
  || fail "failed to reconcile build number against App Store Connect"
case "$build_number" in
  ''|*[!0-9]*) fail "reconciled build number is invalid: '$build_number'" ;;
esac
printf '%s\n' "$build_number" > "$last_number_file"
[ -n "${LAA_TF_RESULT_FILE:-}" ] || fail 'release result file is missing'
printf '%s\n' "$build_number" > "$LAA_TF_RESULT_FILE"

# 2. Which session signs this build.
#
# Xcode's automatic signing has to add the App Groups (and HealthKit) to the
# LAA App IDs the first time, and only an Apple ID added to Xcode may change an
# App ID. An App Store Connect API key can read the portal and make profiles —
# and that is what the profiles already fetched show: aps-environment set,
# application-groups empty — but a capability change is refused, which surfaces
# as "Authentication failed: Make sure a bearer token was provided…" and then
# as "Provisioning profile … doesn't support the group.com.laa-inc.laa.* App
# Group" (measured 2026-10-29: with the same key and entitlements the App IDs
# already carry, provisioning passes). So: use the Apple ID when Xcode has one
# for this team, and the key only when it doesn't.
with_account=no
if defaults read com.apple.dt.Xcode IDEProvisioningTeams 2>/dev/null | grep -q "$team"; then
  with_account=yes
fi

key_path=""
if [ "$with_account" = yes ]; then
  echo "Signing with the Apple ID Xcode has for team $team (it can add the App capabilities)"
else
  # 2b. The key, for as long as this script runs: the only form xcodebuild
  #     takes it in, removed however the script exits.
  mkdir -p "$key_dir"
  chmod 700 "$key_dir"
  key_root="$(mktemp -d "$key_dir/authkey.XXXXXX")"
  chmod 700 "$key_root"
  key_path="$key_root/AuthKey_${ASC_KEY_ID}.p8"
  (umask 077; printf '%s\n' "$ASC_KEY" > "$key_path")
  [ -s "$key_path" ] || fail "the App Store Connect key file came out empty"
  echo "Signing with the App Store Connect API key (no Apple ID in Xcode)"
fi

# 3. The project. Generated, never committed (build/ is ignored).
#
# LAA_WEBRTC_XCFRAMEWORK is the way past a SwiftPM binary-artifact download
# that never finishes (2026-10-29: on this Mac every archive stalled at
# "Checking out 153.0.0 of package 'WebRTC'" and no bytes arrived, while the
# same release zip downloaded in seconds with curl). Point it at an extracted
# WebRTC.xcframework from the release the manifest pins — release 153.0.0,
# sha256 3e3a8946f27510133e3feed04d05fa23505bbe366e977620503bfc7986c2b78f —
# and the project links that copy instead. Unset, SwiftPM resolves the
# package as usual, which is what CI does.
# Auto-use cached WebRTC XCFramework on /Volumes/LAA-Build when present (B7).
if [ -z "${LAA_WEBRTC_XCFRAMEWORK:-}" ] && [ "${LAA_WEBRTC_AUTO_CACHE:-1}" != 0 ]; then
  _default_webrtc="/Volumes/LAA-Build/Caches/hortensia-packages/artifacts/webrtc/WebRTC/WebRTC.xcframework"
  if [ -f "$_default_webrtc/Info.plist" ]; then
    LAA_WEBRTC_XCFRAMEWORK="$_default_webrtc"
  fi
fi

# Persistent release DerivedData (B7) — wipe only on --clean / LAA_RELEASE_CLEAN=1.
derived_data="${LAA_RELEASE_DERIVED_DATA:-$HOME/Library/Caches/laa-build/release-dd/hortensia-ios}"
if [ "${clean_dd:-0}" = 1 ]; then
  rm -rf "$derived_data"
fi
mkdir -p "$derived_data"

if [ -n "${LAA_WEBRTC_XCFRAMEWORK:-}" ]; then
  [ -d "$LAA_WEBRTC_XCFRAMEWORK" ] || fail "LAA_WEBRTC_XCFRAMEWORK is not a directory: $LAA_WEBRTC_XCFRAMEWORK"
  [ -f "$LAA_WEBRTC_XCFRAMEWORK/Info.plist" ] || fail "$LAA_WEBRTC_XCFRAMEWORK is not an xcframework"
  package="$work/WebRTC-local"
  rm -rf "$package"
  mkdir -p "$package"
  ln -s "$(cd "$LAA_WEBRTC_XCFRAMEWORK" && pwd)" "$package/WebRTC.xcframework"
  cat > "$package/Package.swift" <<'SWIFT'
// swift-tools-version:5.9
// The WebRTC release project.yml pins, as a package without a download.
import PackageDescription

let package = Package(
    name: "WebRTC",
    platforms: [.iOS(.v17)],
    products: [.library(name: "WebRTC", targets: ["WebRTC"])],
    targets: [.binaryTarget(name: "WebRTC", path: "WebRTC.xcframework")]
)
SWIFT
  echo "WebRTC: linking $LAA_WEBRTC_XCFRAMEWORK instead of SwiftPM's download"
fi
spec_candidate="$repo/project-laa-local-$build_number-$$.yml"
[ ! -e "$spec_candidate" ] && [ ! -L "$spec_candidate" ] || fail "temporary project spec already exists"
local_spec="$spec_candidate"
cat > "$local_spec" <<YAML
# Generated by scripts/laa/testflight.sh: isolated project from project-laa.yml.
name: $release_proj_name
include:
  - path: project-laa.yml
YAML
if [ -n "$package" ]; then
  package_yaml="$(/usr/bin/python3 -c 'import json, sys; print(json.dumps(sys.argv[1]))' "$package")"
  cat >> "$local_spec" <<YAML
packages:
  WebRTC:REPLACE:
    path: $package_yaml
YAML
fi
release_proj="$repo/$release_proj_name.xcodeproj"
rm -rf "$release_proj"
echo "Generating $(basename "$release_proj") from $(basename "$local_spec") (build $build_number)..."
# The overlay must sit at the repository root: xcodegen resolves the `type:
# folder` resource (docs/laa/assets/staff) against the top-level
# spec's directory, so a spec under build/ shifts their paths and the archive
# fails. Always emit an isolated xcodeproj (Conduit-laa-ios.xcodeproj) so
# shared Conduit.xcodeproj is never overwritten or left pointing at a deleted
# WebRTC-local package. Removed immediately after — and by the trap on exit.
xcodegen generate --spec "$local_spec" --project "$repo" >/dev/null
rm -f "$local_spec"
local_spec=""

# Resolve SwiftPM's package once, through the system git and the credential-free
# environment above: a private-repository prompt fails here, in the open, and
# the archive that follows finds the packages already checked out.
if [ -z "${LAA_WEBRTC_XCFRAMEWORK:-}" ]; then
  echo "Resolving Swift packages (no credentials consulted)..."
  if ! env -u ASC_KEY xcodebuild -resolvePackageDependencies -jobs "$jobs" \
      -project "$release_proj" \
      -scheme Conduit \
      -scmProvider system \
      -derivedDataPath "$derived_data" > "$work/resolve.log" 2>&1; then
    grep -E "error:|could not|failed" "$work/resolve.log" | head -n 10 || true
    fail "Swift package resolution failed; see $work/resolve.log (nothing prompted for a password)"
  fi
fi

rm -rf "$archive" "$work/export"
archive_started=1
auth=(-allowProvisioningUpdates)
if [ "$with_account" = no ]; then
  auth+=(
    -authenticationKeyPath "$key_path"
    -authenticationKeyID "$ASC_KEY_ID"
    -authenticationKeyIssuerID "$ASC_ISSUER_ID"
  )
fi
# Passed only when set, so project.yml's values stand otherwise. macOS's bash
# 3.2 needs the +"${...}" guard to expand an empty array under `set -u`.
extra=()
[ -n "${MARKETING_VERSION:-}" ] && extra+=(MARKETING_VERSION="$MARKETING_VERSION")
[ -n "${CONDUIT_DISPLAY_NAME:-}" ] && extra+=(CONDUIT_DISPLAY_NAME="$CONDUIT_DISPLAY_NAME")

# 4. The archive. Automatic signing registers the LAA App IDs' capabilities
#    and makes the profiles the archive needs.
echo "Archiving Release for generic iOS..."
log="$work/archive.log"
if ! env -u ASC_KEY xcodebuild archive -jobs "$jobs" -hideShellScriptEnvironment \
    -project "$release_proj" \
    -scheme Conduit \
    -configuration Release \
    -destination 'generic/platform=iOS' \
    -archivePath "$archive" \
    -derivedDataPath "$derived_data" \
    "${auth[@]}" \
    DEVELOPMENT_TEAM="$team" \
    CURRENT_PROJECT_VERSION="$build_number" \
    ${extra[@]+"${extra[@]}"} \
    2>&1 | redact_signing_names > "$log"; then
  grep -E "error:|BUILD FAILED|code signing|Provisioning" "$log" | head -n 40 || true
  fail "the archive failed; the whole log is $log"
fi
[ -d "$archive" ] || fail "xcodebuild reported success but left no $archive"
archive_complete=1
if [ -f /Users/laa/hq/harness/app_gate.py ] && commit_sha="$(git -C "$repo" rev-parse HEAD 2>/dev/null)"; then
  dirty_flag=()
  [ -z "$(git -C "$repo" status --porcelain 2>/dev/null)" ] || dirty_flag=(--dirty)
  /usr/bin/python3 /Users/laa/hq/harness/app_gate.py receipt hortensia \
    --commit "$commit_sha" --platform ios --scheme Conduit --archive "$archive" \
    ${dirty_flag[@]+"${dirty_flag[@]}"} >/dev/null 2>&1 || true
fi
echo "Archived: $archive"
echo "  version $(plutil -extract ApplicationProperties.CFBundleShortVersionString raw -o - "$archive/Info.plist" 2>/dev/null || echo '?')" \
     "build $(plutil -extract ApplicationProperties.CFBundleVersion raw -o - "$archive/Info.plist" 2>/dev/null || echo '?')"

# Keep this build's dSYMs beside the build: the diagnostics the app sends carry a
# binary UUID and an offset into __TEXT only, and this archive's workspace is
# temporary, so without the copy a report from this build can never be read back
# to a function (2026-11-29: the 11/14-11/15 device reports and the Mac Catalyst
# SIGTRAP reports could not be symbolised for exactly that reason).
python3 "$repo/scripts/laa/keep-dsym.py" "$archive" --platform ios --build "$build_number" \
  || echo "warning: no dSYM was kept; a crash report from build $build_number cannot be symbolised" >&2

# Fail before export/upload if any shipped LAA component still shows the old
# product names or a required component/resource cannot be inspected.
python3 "$repo/scripts/laa/check-brand-bundle.py" "$archive/Products/Applications/Hortensia.app" --require-endpoints \
  || fail "LAA bundle inspection failed; nothing was exported or uploaded"

# Fail before export/upload if the app or any extension imports the weak-linked
# Foundation Date.<= / Date.>= (scripts/laa/check-weak-date-ops.sh).
date_bundles=()
while IFS= read -r bundle; do date_bundles+=("$bundle"); done \
  < <(find "$archive/Products/Applications/Hortensia.app" -type d \( -name '*.app' -o -name '*.appex' \))
"$repo/scripts/laa/check-weak-date-ops.sh" "${date_bundles[@]}" \
  || fail "weak Date comparison check failed; nothing was exported or uploaded"

# 5. Export and upload. `app-store-connect` is the App Store Connect
#    destination; with `destination=upload` xcodebuild uploads the .ipa itself.
options="$work/ExportOptions.plist"
cat > "$options" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key>
    <string>app-store-connect</string>
    <key>destination</key>
    <string>$destination</string>
    <key>teamID</key>
    <string>$team</string>
    <key>signingStyle</key>
    <string>automatic</string>
    <key>uploadSymbols</key>
    <true/>
    <key>manageAppVersionAndBuildNumber</key>
    <false/>
</dict>
</plist>
PLIST
[ "$destination" = upload ] && echo "Exporting and uploading to App Store Connect..." \
  || echo "Exporting to $work/export (no upload)..."
export_log="$work/export.log"
export_started=1
if ! env -u ASC_KEY xcodebuild -exportArchive -jobs "$jobs" \
    -archivePath "$archive" \
    -exportPath "$work/export" \
    -exportOptionsPlist "$options" \
    "${auth[@]}" \
    2>&1 | redact_signing_names > "$export_log"; then
  grep -E "error:|Error|failed" "$export_log" | head -n 40 || true
  fail "the export failed; the whole log is $export_log"
fi
export_complete=1
tail -n 3 "$export_log"

if [ "$destination" != upload ]; then
  echo
  echo "Built LAA $build_number without uploading. The .ipa is under $work/export;"
  echo "upload it with LAA_EXPORT_DESTINATION=upload $0"
  exit 0
fi

# The parent releases the shared build slot before waiting for Apple processing.
