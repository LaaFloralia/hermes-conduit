#!/bin/bash
# Developer ID distribution: signed archive, Developer ID export, notarized app and DMG.
# Run with: /Users/laa/.config/laa/op-run-batch.sh /Users/laa/.config/laa/mac-release.env.tpl scripts/laa/mac-release.sh
# --archive-only creates an unsigned archive for build verification only.
# --from-archive <path> skips local xcodegen/xcodebuild archive and exports,
#   notarizes, and packages an existing .xcarchive (or .xcarchive.zip).
# --arm64-only (default) / --universal / LAA_MAC_ARCHS="arm64"|"arm64 x86_64"
# Catalyst tests: xcodebuild test -scheme Conduit -destination 'platform=macOS,variant=Mac Catalyst'
# The template supplies ASC_KEY, ASC_KEY_ID, ASC_ISSUER_ID and the Developer ID
# PKCS#12 as LAA_DEVID_P12_B64 with LAA_DEVID_P12_PASSWORD, plus the private
# LAA_BRIDGE_URL and LAA_RELAY_PUBLIC_URL embedded into the app.
set -euo pipefail
set +x
orig_pwd="$PWD"
cd "$(dirname "$0")/../.."
repo="$PWD"
archive_only=0
clean_dd="${LAA_RELEASE_CLEAN:-0}"
from_archive=""
arch_flag_arm64=0
arch_flag_universal=0
usage() {
    printf 'usage: %s [--archive-only] [--clean] [--from-archive <path>] [--arm64-only | --universal]\n' "$0" >&2
    exit 2
}
orig_args=("$@")
while [ "$#" -gt 0 ]; do
    case "$1" in
        --archive-only) archive_only=1 ;;
        --clean) clean_dd=1 ;;
        --arm64-only) arch_flag_arm64=1 ;;
        --universal) arch_flag_universal=1 ;;
        --from-archive)
            [ "$#" -ge 2 ] && [ -n "$2" ] || usage
            from_archive="$2"
            shift
            ;;
        --from-archive=*)
            from_archive="${1#--from-archive=}"
            [ -n "$from_archive" ] || usage
            ;;
        *)
            usage
            ;;
    esac
    shift
done
if [ "$archive_only" -eq 1 ] && [ -n "$from_archive" ]; then
    printf 'error: --archive-only cannot be combined with --from-archive\n' >&2
    exit 2
fi
if [ "$arch_flag_arm64" -eq 1 ] && [ "$arch_flag_universal" -eq 1 ]; then
    printf 'error: --arm64-only cannot be combined with --universal\n' >&2
    exit 2
fi
if [ "$arch_flag_arm64" -eq 1 ]; then
    mac_archs="arm64"
elif [ "$arch_flag_universal" -eq 1 ]; then
    mac_archs="arm64 x86_64"
else
    mac_archs="${LAA_MAC_ARCHS:-arm64}"
fi
normalized_archs=""
for arch in $mac_archs; do
    case "$arch" in
        arm64|x86_64)
            case " $normalized_archs " in
                *" $arch "*) ;;
                *) normalized_archs="${normalized_archs:+$normalized_archs }$arch" ;;
            esac
            ;;
        *)
            printf 'error: unsupported architecture in LAA_MAC_ARCHS: %s\n' "$arch" >&2
            exit 2
            ;;
    esac
done
[ -n "$normalized_archs" ] || { printf 'error: LAA_MAC_ARCHS must not be empty\n' >&2; exit 2; }
mac_archs="$normalized_archs"
export LAA_MAC_ARCHS="$mac_archs"
if [ -n "${LAA_MAC_FROM_ARCHIVE:-}" ] && { [ "${LAA_MAC_KEYCHAIN_ACTIVE:-}" = 1 ] || [ "${LAA_MAC_BUILD_PHASE:-}" = 1 ]; }; then
    from_archive="$LAA_MAC_FROM_ARCHIVE"
elif [ -n "$from_archive" ]; then
    case "$from_archive" in
        /*) ;;
        *)
            if [ -e "$orig_pwd/$from_archive" ]; then
                from_archive="$orig_pwd/$from_archive"
            else
                from_archive="$repo/$from_archive"
            fi
            ;;
    esac
    if [ -d "$from_archive" ]; then
        from_archive="$(cd "$from_archive" && pwd)"
    elif [ -f "$from_archive" ]; then
        from_archive="$(cd "$(dirname "$from_archive")" && pwd)/$(basename "$from_archive")"
    else
        printf 'error: --from-archive path does not exist: %s\n' "$from_archive" >&2
        exit 2
    fi
    export LAA_MAC_FROM_ARCHIVE="$from_archive"
fi
if [ "$archive_only" -eq 0 ]; then
    : "${LAA_BRIDGE_URL:?LAA_BRIDGE_URL must be set in the private release environment}"
    : "${LAA_RELAY_PUBLIC_URL:?LAA_RELAY_PUBLIC_URL must be set in the private release environment}"
fi
if [ "$archive_only" -eq 0 ] && [ "${LAA_MAC_KEYCHAIN_ACTIVE:-}" != 1 ] && [ "${LAA_MAC_BUILD_PHASE:-}" != 1 ]; then
    exec /usr/bin/python3 "$repo/scripts/laa/mac-signing-keychain.py" "$repo/scripts/laa/mac-release.sh" ${orig_args[@]+"${orig_args[@]}"}
fi
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=/usr/bin/false SSH_ASKPASS=/usr/bin/false GIT_CONFIG_GLOBAL=/dev/null
# Default xcodebuild parallelism: 4 on a healthy disk, 2 when internal free
# space is low (< 100 GiB) so parallel compiler jobs stay inside the storage
# guard. An explicit LAA_XCODE_JOBS always wins.
laa_build_volume=/Volumes/LAA-Build
default_jobs=4
internal_free_gib="$(/bin/df -g / 2>/dev/null | /usr/bin/awk 'NR==2 {print $4}')"
case "$internal_free_gib" in
    ''|*[!0-9]*) ;;
    *) if [ "$internal_free_gib" -lt 100 ]; then default_jobs=2; fi ;;
esac
# Recheck inside the serialized build slot. Preserve an explicit job count.
if [ -z "${LAA_XCODE_JOBS:-}" ] && [ "${LAA_MAC_BUILD_PHASE:-}" = 1 ] && [ -f "$repo/scripts/laa/release_jobs.py" ]; then
    default_jobs="$(/usr/bin/python3 "$repo/scripts/laa/release_jobs.py" "$default_jobs")"
fi
jobs="${LAA_XCODE_JOBS:-$default_jobs}"
case "$jobs" in [1-9]) ;; *) printf 'error: LAA_XCODE_JOBS must be 1-9\n' >&2; exit 2;; esac
fail() { printf 'error: %s\n' "$*" >&2; exit 1; }
redact_signing_names() {
    /usr/bin/sed -E 's/(Apple Development|Apple Distribution|Developer ID Application|Developer ID Installer|iPhone Developer|iPhone Distribution|Mac Developer): [^(]*\(/\1: <redacted> (/g; s/[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}/<redacted-id>/g; s/[[:xdigit:]]{8}-[[:xdigit:]]{16}/<redacted-id>/g; s/[[:xdigit:]]{40,}/<redacted-id>/g'
}
redact_notary_output() {
    /usr/bin/python3 -c 'import os, sys
data = sys.stdin.read()
for key in ("ASC_KEY_ID", "ASC_ISSUER_ID"):
    value = os.environ.get(key, "")
    if value:
        data = data.replace(value, "<redacted-id>")
sys.stdout.write(data)' | redact_signing_names
}
command -v xcodegen >/dev/null || [ -n "$from_archive" ] || fail 'xcodegen is required'
command -v python3 >/dev/null || fail 'python3 is required'
team="${LAA_TEAM_ID:-PAW258GB42}"
[ "$team" = PAW258GB42 ] || fail 'LAA_TEAM_ID must be PAW258GB42'
storage=/Users/laa/hq/harness/build_storage.py
slot=/Users/laa/hq/harness/build-slot.sh
derived_data="${LAA_RELEASE_DERIVED_DATA:-}"
if [ -z "$derived_data" ]; then
    # Prefer the external LAA-Build volume when it is mounted; fall back to the
    # internal cache otherwise. An explicit LAA_RELEASE_DERIVED_DATA always wins.
    if [ -d "$laa_build_volume" ] && /sbin/mount 2>/dev/null | /usr/bin/grep -F " on $laa_build_volume " >/dev/null; then
        derived_data="$laa_build_volume/Caches/release-dd/hortensia-mac"
    else
        derived_data="$HOME/Library/Caches/laa-build/release-dd/hortensia-mac"
    fi
fi

# Build + Developer ID export sub-phase: runs under build-slot.sh so the shared
# Mac mini build slot is released immediately before notarization (--wait) and DMG.
if [ "${LAA_MAC_BUILD_PHASE:-}" = 1 ]; then
    build_number="${LAA_MAC_BUILD_NUMBER:?missing LAA_MAC_BUILD_NUMBER}"
    work="${LAA_MAC_WORK:?missing LAA_MAC_WORK}"
    key_path="${LAA_MAC_KEY_PATH:-}"
    commit="${LAA_MAC_COMMIT:-unknown}"
    tree_status="${LAA_MAC_TREE_STATUS:-unknown}"
    local_spec=""
    package=""
    release_proj=""
    release_proj_name="Conduit-laa-mac"
    build_cleanup() {
        local rc=$? cleanup_failed=0
        trap - EXIT INT TERM
        [ -z "$local_spec" ] || rm -f "$local_spec" || cleanup_failed=1
        [ -z "$package" ] || rm -rf "$package" || cleanup_failed=1
        [ -z "$release_proj" ] || rm -rf "$release_proj" || cleanup_failed=1
        if [ "$cleanup_failed" -ne 0 ]; then
            printf 'error: failed to remove temporary release build files\n' >&2
            [ "$rc" -ne 0 ] || rc=1
        fi
        exit "$rc"
    }
    trap build_cleanup EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM

    auth=()
    if [ "$archive_only" -eq 0 ]; then
        [ -n "$key_path" ] && [ -s "$key_path" ] && [ -n "${ASC_KEY_ID:-}" ] && [ -n "${ASC_ISSUER_ID:-}" ] \
            || fail 'ASC_KEY_ID, ASC_ISSUER_ID and key_path are required'
        auth=(-allowProvisioningUpdates -allowProvisioningDeviceRegistration -authenticationKeyPath "$key_path" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
    fi

    if [ -n "$from_archive" ]; then
        if [ -f "$from_archive" ]; then
            /usr/bin/python3 - "$from_archive" <<'PY' || fail 'invalid --from-archive zip'
import pathlib, sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as zf:
    names = zf.namelist()
    for name in names:
        p = pathlib.PurePosixPath(name)
        if p.is_absolute() or ".." in p.parts:
            raise SystemExit(f"unsafe path in archive zip: {name}")
    if not any(part.endswith(".xcarchive") for name in names for part in pathlib.PurePosixPath(name).parts):
        raise SystemExit("zip does not contain an .xcarchive directory")
PY
            rm -rf "$work/remote-archive"
            mkdir -p "$work/remote-archive"
            /usr/bin/ditto -xk "$from_archive" "$work/remote-archive" || fail "could not extract $from_archive"
            archive=""
            while IFS= read -r candidate; do
                [ -z "$archive" ] || fail "multiple .xcarchive directories found in $from_archive"
                archive="$candidate"
            done < <(find "$work/remote-archive" -maxdepth 3 -type d -name '*.xcarchive' | sort)
            [ -n "$archive" ] && [ -d "$archive" ] || fail "no .xcarchive found inside $from_archive"
        else
            archive="$from_archive"
        fi
        [ -d "$archive" ] || fail "archive not found: $archive"
        printf 'Using prebuilt archive (%s): %s\n' "$mac_archs" "$archive"
    else
        # Auto-use cached WebRTC XCFramework on /Volumes/LAA-Build when present (B7).
        if [ -z "${LAA_WEBRTC_XCFRAMEWORK:-}" ] && [ "${LAA_WEBRTC_AUTO_CACHE:-1}" != 0 ]; then
            _default_webrtc="/Volumes/LAA-Build/Caches/hortensia-packages/artifacts/webrtc/WebRTC/WebRTC.xcframework"
            if [ -f "$_default_webrtc/Info.plist" ]; then
                LAA_WEBRTC_XCFRAMEWORK="$_default_webrtc"
            fi
        fi

        # xcodegen resolves a spec's `type: folder` resources against the spec's own
        # directory (not the include), so the release overlay stays at the repo root and
        # names project-laa.yml without a path. Always emit an isolated xcodeproj
        # (Conduit-laa-mac.xcodeproj) so shared Conduit.xcodeproj is never overwritten
        # or left pointing at a deleted WebRTC-local package.
        if [ -n "${LAA_WEBRTC_XCFRAMEWORK:-}" ]; then
            [ -d "$LAA_WEBRTC_XCFRAMEWORK" ] || fail 'LAA_WEBRTC_XCFRAMEWORK must name the pinned xcframework'
            [ -f "$LAA_WEBRTC_XCFRAMEWORK/Info.plist" ] || fail 'LAA_WEBRTC_XCFRAMEWORK must name the pinned xcframework'
            package="$work/WebRTC-local"
            rm -rf "$package"
            mkdir -p "$package"
            ln -s "$(cd "$LAA_WEBRTC_XCFRAMEWORK" && pwd)" "$package/WebRTC.xcframework"
            cat > "$package/Package.swift" <<'SWIFT'
// swift-tools-version:5.9
import PackageDescription
let package = Package(name: "WebRTC", platforms: [.iOS(.v17)], products: [.library(name: "WebRTC", targets: ["WebRTC"])], targets: [.binaryTarget(name: "WebRTC", path: "WebRTC.xcframework")])
SWIFT
        fi
        spec_candidate="$repo/project-laa-local-$build_number-$$.yml"
        [ ! -e "$spec_candidate" ] && [ ! -L "$spec_candidate" ] || fail 'temporary project spec already exists'
        local_spec="$spec_candidate"
        cat > "$local_spec" <<YAML
# Generated by scripts/laa/mac-release.sh: isolated project from project-laa.yml.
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
        xcodegen generate --spec "$local_spec" --project "$repo" >/dev/null
        rm -f "$local_spec"
        local_spec=""

        # Persistent release DerivedData (B7) — wipe only on --clean / LAA_RELEASE_CLEAN=1.
        if [ "$clean_dd" = 1 ]; then
            rm -rf "$derived_data"
        fi
        mkdir -p "$derived_data"

        # Release archives + exports need ~4 GiB headroom above the 84 GiB safety line.
        export LAA_BUILD_MIN_START_GIB="${LAA_BUILD_MIN_START_GIB:-88}"
        external_run="$(/usr/bin/python3 "$storage" create laa-mac)"
        printf '%s\n' "$external_run" > "$work/external-run.path"
        archive="$external_run/LAA.xcarchive"
        printf 'External archive: %s\n' "$archive"
        signing=()
        [ "$archive_only" -eq 1 ] && signing=(CODE_SIGNING_ALLOWED=NO)
        printf 'Archiving Mac Catalyst build %s (%s)...\n' "$build_number" "$mac_archs"
        if ! /usr/bin/python3 "$storage" guard xcodebuild archive -hideShellScriptEnvironment -project "$release_proj" -scheme Conduit -configuration Release \
            -destination 'generic/platform=macOS,variant=Mac Catalyst' -archivePath "$archive" -derivedDataPath "$derived_data" \
            -jobs "$jobs" -packageAuthorizationProvider netrc ${auth[@]+"${auth[@]}"} DEVELOPMENT_TEAM="$team" \
            CURRENT_PROJECT_VERSION="$build_number" "ARCHS=$mac_archs" ONLY_ACTIVE_ARCH=NO \
            ${signing[@]+"${signing[@]}"} 2>&1 | redact_signing_names > "$work/archive.log"; then
            fail "archive failed; see $work/archive.log"
        fi
        [ -d "$archive" ] || fail 'archive did not produce an xcarchive'
        : > "$work/.archive-complete"
        # Emit B1 commit build receipt for signed release archives only (never unsigned --archive-only).
        if [ "$archive_only" -eq 0 ] && [ -f /Users/laa/hq/harness/app_gate.py ] && [ "$commit" != unknown ]; then
            dirty_flag=()
            [ "$tree_status" = clean ] || dirty_flag=(--dirty)
            /usr/bin/python3 /Users/laa/hq/harness/app_gate.py receipt hortensia \
                --commit "$commit" --platform macos --scheme Conduit --archive "$archive" \
                ${dirty_flag[@]+"${dirty_flag[@]}"} >/dev/null 2>&1 || true
        fi
    fi
    # Keep this build's dSYMs in $work: the diagnostics the app sends carry a binary
    # UUID and an offset into __TEXT only, and the archive's workspace is temporary.
    python3 "$repo/scripts/laa/keep-dsym.py" "$archive" --platform mac --build "$build_number" \
        || echo "warning: no dSYM was kept; a crash report from build $build_number cannot be symbolised" >&2
    app="$archive/Products/Applications/Hortensia.app"
    [ -d "$app" ] || app="$archive/Products/Applications/LAA.app"
    [ -d "$app" ] || fail 'archive did not produce LAA.app or Hortensia.app'
    check_args=()
    [ "$archive_only" -eq 1 ] || check_args+=(--require-endpoints)
    python3 "$repo/scripts/laa/check-brand-bundle.py" "$app" ${check_args[@]+"${check_args[@]}"} \
        || fail 'LAA bundle inspection failed'
    date_bundles=()
    while IFS= read -r bundle; do date_bundles+=("$bundle"); done \
        < <(find "$app" -type d \( -name '*.app' -o -name '*.appex' \))
    "$repo/scripts/laa/check-weak-date-ops.sh" "${date_bundles[@]}" || fail 'weak Date comparison check failed'
    if [ "$archive_only" -eq 1 ]; then
        executable="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$app/Contents/Info.plist")"
        for architecture in $mac_archs; do
            /usr/bin/lipo -verify_arch "$architecture" "$app/Contents/MacOS/$executable" || fail "application is missing required architecture $architecture (expected: $mac_archs)"
        done
        printf 'Unsigned archive (build verification only, not for distribution): %s\n' "$archive"
        exit 0
    fi

    # Manual Developer ID export (inside build-slot so Conduit.xcodeproj & xcodebuild stay serialized).
    certificate_serial() {
        /usr/bin/security find-certificate -c "Developer ID Application" -p "$1" 2>/dev/null \
            | /usr/bin/openssl x509 -noout -serial 2>/dev/null \
            | /usr/bin/sed -n 's/^serial=//p' \
            | /usr/bin/head -n 1 || true
    }
    keychain_list="$(/usr/bin/security list-keychains -d user 2>/dev/null | /usr/bin/sed -n 's/^[[:space:]]*"\(.*\)"$/\1/p')"
    serial=""
    while IFS= read -r keychain; do
        [ -n "$keychain" ] || continue
        serial="$(certificate_serial "$keychain")"
        [ -z "$serial" ] || break
    done <<< "$keychain_list"
    [ -n "$serial" ] || fail 'no Developer ID Application certificate in the keychain search list'
    profile_json="$work/profiles.json"
    ASC_KEY_PATH="$key_path" ASC_KEY_ID="$ASC_KEY_ID" ASC_ISSUER_ID="$ASC_ISSUER_ID" \
        /usr/bin/python3 "$repo/scripts/laa/mac-profiles.py" "$profile_json" --serial "$serial" \
        || fail 'could not prepare the Developer ID provisioning profiles'
    /usr/bin/python3 - "$profile_json" "$work/ExportOptions.plist" "$team" <<'PY' || fail 'could not write ExportOptions.plist'
import json, plistlib, sys
profiles = json.load(open(sys.argv[1], encoding="utf-8"))
plistlib.dump({
    "method": "developer-id",
    "destination": "export",
    "teamID": sys.argv[3],
    "signingStyle": "manual",
    "signingCertificate": "Developer ID Application",
    "provisioningProfiles": {bundle: entry["uuid"] for bundle, entry in profiles.items()},
    "manageAppVersionAndBuildNumber": False,
}, open(sys.argv[2], "wb"))
PY
    printf 'Exporting Developer ID application...\n'
    mac_export_only=0
    [ -n "$from_archive" ] && mac_export_only=1
    if ! LAA_BUILD_EXPORT_ONLY="$mac_export_only" /usr/bin/python3 "$storage" guard xcodebuild -exportArchive -jobs "$jobs" -archivePath "$archive" -exportPath "$work/export" \
        -exportOptionsPlist "$work/ExportOptions.plist" 2>&1 | redact_signing_names > "$work/export.log"; then
        fail "export failed; see $work/export.log"
    fi
    app="$work/export/LAA.app"
    [ -d "$app" ] || app="$work/export/Hortensia.app"
    [ -d "$app" ] || fail 'export did not produce LAA.app or Hortensia.app'
    executable="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$app/Contents/Info.plist")"
    for architecture in $mac_archs; do
        /usr/bin/lipo -verify_arch "$architecture" "$app/Contents/MacOS/$executable" || fail "application is missing required architecture $architecture (expected: $mac_archs)"
    done
    exit 0
fi
archive_bundle_version() {
    /usr/bin/python3 - "$1" <<'PY'
import pathlib, plistlib, sys, zipfile
src = pathlib.Path(sys.argv[1])
def extract_version(data):
    plist = plistlib.loads(data)
    props = plist.get("ApplicationProperties") or {}
    ver = props.get("CFBundleVersion") or plist.get("CFBundleVersion") or ""
    ver = str(ver).strip()
    return ver if ver.isdigit() else ""
if src.is_dir():
    ip = src / "Info.plist"
    if ip.is_file():
        v = extract_version(ip.read_bytes())
        if v:
            print(v)
            raise SystemExit(0)
    for ap in sorted((src / "Products" / "Applications").glob("*.app/Contents/Info.plist")):
        v = extract_version(ap.read_bytes())
        if v:
            print(v)
            raise SystemExit(0)
elif src.is_file():
    with zipfile.ZipFile(src) as zf:
        for name in sorted(n for n in zf.namelist() if n.endswith(".xcarchive/Info.plist") and len(pathlib.PurePosixPath(n).parts) <= 3):
            v = extract_version(zf.read(name))
            if v:
                print(v)
                raise SystemExit(0)
        for name in sorted(n for n in zf.namelist() if n.endswith(".app/Contents/Info.plist") and ".xcarchive/Products/Applications/" in n):
            v = extract_version(zf.read(name))
            if v:
                print(v)
                raise SystemExit(0)
PY
}
if [ -n "${CURRENT_PROJECT_VERSION:-}" ]; then
    build_number="$CURRENT_PROJECT_VERSION"
elif [ -n "$from_archive" ]; then
    build_number="$(archive_bundle_version "$from_archive" 2>/dev/null || true)"
    [ -n "$build_number" ] || build_number="$(date -u +%y%m%d%H%M)"
else
    build_number="$(date -u +%y%m%d%H%M)"
fi
case "$build_number" in ''|*[!0-9]*) fail 'CURRENT_PROJECT_VERSION must contain digits only';; esac
mkdir -p "$repo/build/laa/mac"
lock="$repo/build/laa/mac/.lock"
storage=/Users/laa/hq/harness/build_storage.py
key_path=""
key_root=""
local_spec=""
external_run=""
archive=""
work=""
dmg=""
sha_file=""
archive_complete=0
dmg_complete=0
sha_complete=0
work_created=0
lock_acquired=0
cleanup() {
    local result=$? cleanup_failed=0 redaction_failed=0 identity_redacted=no
    trap - EXIT INT TERM
    if [ "$work_created" -eq 1 ]; then
        if [ -z "$from_archive" ]; then
            if [ -z "$external_run" ] && [ -f "$work/external-run.path" ]; then
                external_run="$(cat "$work/external-run.path" 2>/dev/null || true)"
                [ -z "$external_run" ] || archive="$external_run/LAA.xcarchive"
            fi
            if [ "$archive_complete" -eq 0 ] && [ -f "$work/.archive-complete" ]; then
                archive_complete=1
            fi
        fi
        [ -z "$key_root" ] || rm -rf "$key_root" || cleanup_failed=1
        [ -z "$local_spec" ] || rm -f "$local_spec" || cleanup_failed=1
        # Embedded profiles and certificates necessarily retain the identity.
        if [ -z "$from_archive" ] && [ "$archive_complete" -eq 1 ]; then
            if /usr/libexec/PlistBuddy -c 'Print :ApplicationProperties:SigningIdentity' "$archive/Info.plist" >/dev/null 2>&1; then
                if /usr/libexec/PlistBuddy -c 'Set :ApplicationProperties:SigningIdentity <redacted>' "$archive/Info.plist" >/dev/null 2>&1; then
                    identity_redacted=yes
                else
                    redaction_failed=1
                fi
            elif [ "$archive_only" -eq 0 ]; then
                printf 'warning: archive signing identity was unavailable for redaction\n' >&2
            fi
        fi
        printf 'signing-identity-redacted=%s\n' "$identity_redacted" >> "$work/build-info.log" || cleanup_failed=1
        [ -z "$external_run" ] || rm -rf "$external_run/DerivedData" || cleanup_failed=1
        rm -rf "$work/WebRTC-local" "$work/remote-archive" "$work/mb-out" "$work/dmg-root" "$work/export" "$work/app-certs" || cleanup_failed=1
        rm -f "$work/LAA.zip" "$work/profiles.json" "$work/ExportOptions.plist" "$work/notary-stderr.tmp" \
            "$work/external-run.path" "$work/.archive-complete" || cleanup_failed=1
        if [ -z "$from_archive" ]; then
            [ -z "$archive" ] || [ "$archive_complete" -eq 1 ] || rm -rf "$archive" || cleanup_failed=1
        fi
        [ -z "$external_run" ] || rmdir "$external_run" 2>/dev/null || true
        [ "$dmg_complete" -eq 1 ] || rm -f "$dmg" || cleanup_failed=1
        [ "$sha_complete" -eq 1 ] || rm -f "$sha_file" || cleanup_failed=1
        rmdir "$work" 2>/dev/null || true
    fi
    if [ "$lock_acquired" -eq 1 ]; then
        if [ -z "$from_archive" ]; then
            rm -rf "$repo/Conduit-laa-mac.xcodeproj" || cleanup_failed=1
        fi
        rm -f "$lock/pid" 2>/dev/null || true
        rmdir "$lock" 2>/dev/null || cleanup_failed=1
    fi
    if [ "$redaction_failed" -ne 0 ]; then
        printf 'error: could not redact the archive signing identity\n' >&2
        result=1
    fi
    if [ "$cleanup_failed" -ne 0 ]; then
        printf 'error: failed to remove temporary release files\n' >&2
        result=1
    fi
    exit "$result"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
acquire_lock() {
    if mkdir "$lock" 2>/dev/null; then
        printf '%s\n' "$$" > "$lock/pid"
        return 0
    fi
    local holder=""
    [ -f "$lock/pid" ] && holder="$(cat "$lock/pid" 2>/dev/null || true)"
    if [ -n "$holder" ] && case "$holder" in *[!0-9]*) false;; *) true;; esac && kill -0 "$holder" 2>/dev/null; then
        fail "another Mac release is running (pid $holder)"
    fi
    if [ -z "$holder" ] && pgrep -f 'scripts/laa/mac-release.sh' 2>/dev/null | grep -qv "^$$\$"; then
        fail 'another Mac release is running or the release lock cannot be acquired'
    fi
    printf 'warning: reclaiming stale release lock %s (dead pid %s)\n' "$lock" "${holder:-unknown}" >&2
    rm -f "$lock/pid" 2>/dev/null || true
    rmdir "$lock" 2>/dev/null || true
    mkdir "$lock" 2>/dev/null || fail 'another Mac release is running or the release lock cannot be acquired'
    printf '%s\n' "$$" > "$lock/pid"
}
acquire_lock
lock_acquired=1
if [ "$archive_only" -eq 0 ]; then
    # A Mac build must never number below one already placed: the swap keeps the
    # old app as a rollback copy, and a higher-numbered copy wins version checks.
    # Like testflight.sh, reserve numbers on this Mac; the floor also counts the
    # builds this checkout keeps and the LAA apps in /Applications (the placed app
    # and its rollback copies), which a build made elsewhere may have put there.
    last_number_file="${LAA_MAC_LAST_NUMBER_FILE:-$HOME/.local/state/laa-release-locks/laa-mac-last-number}"
    applications_dir="${LAA_MAC_APPLICATIONS_DIR:-/Applications}"
    previous=""
    if [ -f "$last_number_file" ]; then
      previous="$(cat "$last_number_file")"
      case "$previous" in ''|*[!0-9]*) fail 'last Mac build number is invalid';; esac
    fi
    raise_floor() {
      case "$1" in ''|*[!0-9]*) return 0;; esac
      if [ -z "$previous" ] || [ "$1" -gt "$previous" ]; then previous="$1"; fi
    }
    for kept in "$repo"/build/laa/mac/*/; do
      raise_floor "$(basename "$kept")"
    done
    for placed in "$applications_dir"/LAA.app "$applications_dir"/.laa-rollback-*.app; do
      [ -f "$placed/Contents/Info.plist" ] || continue
      [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$placed/Contents/Info.plist" 2>/dev/null)" = com.laa-inc.laa ] || continue
      raise_floor "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$placed/Contents/Info.plist" 2>/dev/null)"
    done
    if [ -n "$previous" ] && [ "$previous" -ge "$build_number" ]; then
      [ -z "${CURRENT_PROJECT_VERSION:-}" ] && [ -z "$from_archive" ] || fail 'CURRENT_PROJECT_VERSION / archive build number must exceed the last Mac build number reserved on this Mac'
      build_number=$((10#$previous + 1))
    fi
    mkdir -p "$(dirname "$last_number_file")"
    printf '%s\n' "$build_number" > "$last_number_file"
fi
work="$repo/build/laa/mac/$build_number"
dmg="$work/LAA-$build_number.dmg"
sha_file="$work/LAA-$build_number.sha256"
mkdir "$work" 2>/dev/null || fail "build folder already exists or could not be created: $work"
work_created=1
commit="$(git rev-parse HEAD 2>/dev/null)" || { commit=unknown; printf 'warning: git commit could not be recorded\n' >&2; }
if git_status="$(git status --porcelain 2>/dev/null)"; then
    if [ -z "$git_status" ]; then tree_status=clean; else tree_status=dirty; fi
else
    tree_status=unknown
    printf 'warning: git working-tree status could not be recorded\n' >&2
fi
{
    printf 'commit=%s\nworking-tree=%s\n' "$commit" "$tree_status"
} > "$work/build-info.log"
if [ "$archive_only" -eq 0 ]; then
    [ -n "${ASC_KEY:-}" ] && [ -n "${ASC_KEY_ID:-}" ] && [ -n "${ASC_ISSUER_ID:-}" ] || fail 'ASC_KEY, ASC_KEY_ID and ASC_ISSUER_ID are required'
    mkdir -p "$HOME/.config/laa/tmp-secrets"
    chmod 700 "$HOME/.config/laa/tmp-secrets"
    key_root="$(mktemp -d "$HOME/.config/laa/tmp-secrets/mac-auth.XXXXXX")"
    chmod 700 "$key_root"
    key_path="$key_root/AuthKey.p8"
    (umask 077; printf '%s\n' "$ASC_KEY" > "$key_path")
    unset ASC_KEY
    [ -s "$key_path" ] || fail 'the API key file is empty'
else
    unset ASC_KEY ASC_KEY_ID ASC_ISSUER_ID LAA_DEVID_P12_B64 LAA_DEVID_P12_PASSWORD
fi

# Offload heavy Release Catalyst archive compilation to AC-powered MacBook when
# Xcode Cloud is capped (or LAA_MACBOOK_COMPILE=1), keeping Developer ID signing,
# private endpoints, notarization, and DMG packaging strictly on Mac mini.
mb_helper="/Users/laa/hq/harness/macbook_archive_helper.py"
mb_bin="${LAA_MACBOOK_BUILD:-laa-macbook-build}"
if [ "$archive_only" -eq 0 ] && [ -z "$from_archive" ] && [ -f "$mb_helper" ] \
    && command -v "$mb_bin" >/dev/null 2>&1 \
    && /usr/bin/python3 "$mb_helper" should-use-macbook >/dev/null 2>&1; then
    printf 'Xcode Cloud capped / MacBook AC-ready: compiling unsigned Mac Catalyst archive (%s) on MacBook...\n' "$mac_archs"
    mb_pkg_args=()
    if [ -d "/Volumes/LAA-Build/Caches/hortensia-packages" ]; then
        mb_pkg_args=(--packages "/Volumes/LAA-Build/Caches/hortensia-packages")
    fi
    mb_fresh_args=()
    [ "$clean_dd" = 1 ] && mb_fresh_args=(--fresh-dd)
    mb_cmd="$(cat <<EOF
set -euo pipefail
export GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=/usr/bin/false SSH_ASKPASS=/usr/bin/false GIT_CONFIG_GLOBAL=/dev/null
spec="\$LAA_MB_SRC/project-laa-mac-mb-${build_number}.yml"
proj="\$LAA_MB_SRC/Conduit-laa-mac.xcodeproj"
pkg_dir=""
cleanup_mb() { rm -rf "\$spec" "\$proj" "\$pkg_dir"; }
trap cleanup_mb EXIT
cat > "\$spec" <<'YAML'
name: Conduit-laa-mac
include:
  - path: project-laa.yml
YAML
webrtc_xcf="\$LAA_MB_PACKAGES/artifacts/webrtc/WebRTC/WebRTC.xcframework"
if [ -f "\$webrtc_xcf/Info.plist" ]; then
  pkg_dir="\$LAA_MB_OUT/WebRTC-local"
  rm -rf "\$pkg_dir" && mkdir -p "\$pkg_dir"
  ln -s "\$webrtc_xcf" "\$pkg_dir/WebRTC.xcframework"
  cat > "\$pkg_dir/Package.swift" <<'SWIFT'
// swift-tools-version:5.9
import PackageDescription
let package = Package(name: "WebRTC", platforms: [.iOS(.v17)], products: [.library(name: "WebRTC", targets: ["WebRTC"])], targets: [.binaryTarget(name: "WebRTC", path: "WebRTC.xcframework")])
SWIFT
  pkg_json="\$(/usr/bin/python3 -c 'import json,sys; print(json.dumps(sys.argv[1]))' "\$pkg_dir")"
  printf 'packages:\n  WebRTC:REPLACE:\n    path: %s\n' "\$pkg_json" >> "\$spec"
fi
rm -rf "\$proj"
xcodegen generate --spec "\$spec" --project "\$LAA_MB_SRC" >/dev/null
xcodebuild archive -hideShellScriptEnvironment \
  -project "\$proj" \
  -scheme Conduit \
  -configuration Release \
  -destination 'generic/platform=macOS,variant=Mac Catalyst' \
  -archivePath "\$LAA_MB_OUT/LAA.xcarchive" \
  -derivedDataPath "\$LAA_MB_DD" \
  -clonedSourcePackagesDirPath "\$LAA_MB_PACKAGES" \
  -packageAuthorizationProvider netrc \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  DEVELOPMENT_TEAM="${team}" \
  CURRENT_PROJECT_VERSION="${build_number}" \
  "ARCHS=${mac_archs}" ONLY_ACTIVE_ARCH=NO \
  > "\$LAA_MB_OUT/archive.log" 2>&1
rm -rf "\$pkg_dir"
EOF
)"
    mb_rc=0
    env -u ASC_KEY -u ASC_KEY_ID -u ASC_ISSUER_ID -u LAA_BRIDGE_URL -u LAA_RELAY_PUBLIC_URL \
        -u LAA_DEVID_P12_B64 -u LAA_DEVID_P12_PASSWORD \
      "$mb_bin" dispatch --macbook --no-fallback-mini --mb-wait "${LAA_MB_WAIT:-600}" \
        --src "$repo" --name "hortensia-mac-${build_number}" \
        --cache-key hermes-conduit --scheme release-mac \
        --out "$work/mb-out" \
        ${mb_pkg_args[@]+"${mb_pkg_args[@]}"} \
        ${mb_fresh_args[@]+"${mb_fresh_args[@]}"} \
        --exclude node_modules --exclude /build \
        --cmd "$mb_cmd" || mb_rc=$?
    if [ "$mb_rc" -eq 0 ] && [ -d "$work/mb-out/LAA.xcarchive" ]; then
        printf 'Injecting private endpoints & pre-signing Mac Catalyst archive on Mac mini...\n'
        /usr/bin/python3 "$mb_helper" prepare-archive \
            --archive "$work/mb-out/LAA.xcarchive" --platform catalyst --repo "$repo" --team "$team" --inject-endpoints \
            || fail 'Mac mini Catalyst archive endpoint injection / pre-signing failed'
        if [ -f /Users/laa/hq/harness/app_gate.py ] && [ "$commit" != unknown ]; then
            dirty_flag=()
            [ "$tree_status" = clean ] || dirty_flag=(--dirty)
            /usr/bin/python3 /Users/laa/hq/harness/app_gate.py receipt hortensia \
                --commit "$commit" --platform macos --scheme Conduit --archive "$work/mb-out/LAA.xcarchive" \
                --source macbook+mini ${dirty_flag[@]+"${dirty_flag[@]}"} >/dev/null 2>&1 || true
        fi
        from_archive="$work/mb-out/LAA.xcarchive"
        export LAA_MAC_FROM_ARCHIVE="$from_archive"
    elif [ "$mb_rc" -eq 75 ] && [ "${LAA_MACBOOK_COMPILE:-auto}" != "1" ]; then
        printf 'warning: MacBook unavailable (exit 75); falling back to Mac mini Catalyst archive\n' >&2
        rm -rf "$work/mb-out"
    else
        if [ -f "$work/mb-out/archive.log" ]; then
            grep -E "error:|BUILD FAILED" "$work/mb-out/archive.log" | head -n 40 >&2 || true
        fi
        fail "MacBook Catalyst archive failed (exit $mb_rc); see $work/mb-out/archive.log"
    fi
fi

# Acquire the shared build slot ONLY for xcodegen + archive + Developer ID export;
# release it before Apple notarization (--wait) and DMG creation so other builds proceed.
if [ "$archive_only" -eq 1 ]; then
    slot_priority=unsigned
    slot_label=hortensia-mac-archive
else
    slot_priority=release
    slot_label=hortensia-mac-release
fi
LAA_BUILD_PRIORITY="$slot_priority" LAA_BUILD_LABEL="$slot_label" \
    /bin/bash "$slot" \
    /usr/bin/env \
        LAA_MAC_BUILD_PHASE=1 \
        LAA_MAC_BUILD_NUMBER="$build_number" \
        LAA_MAC_WORK="$work" \
        LAA_MAC_KEY_PATH="$key_path" \
        LAA_MAC_COMMIT="$commit" \
        LAA_MAC_TREE_STATUS="$tree_status" \
        LAA_RELEASE_CLEAN="$clean_dd" \
        LAA_RELEASE_DERIVED_DATA="$derived_data" \
        LAA_XCODE_JOBS="${LAA_XCODE_JOBS:-}" \
        LAA_MAC_ARCHS="$mac_archs" \
        LAA_MAC_FROM_ARCHIVE="$from_archive" \
        /bin/bash "$repo/scripts/laa/mac-release.sh" ${orig_args[@]+"${orig_args[@]}"}

if [ -z "$from_archive" ]; then
    if [ -f "$work/external-run.path" ]; then
        external_run="$(cat "$work/external-run.path")"
        archive="$external_run/LAA.xcarchive"
    fi
    [ -f "$work/.archive-complete" ] && archive_complete=1
fi
if [ "$archive_only" -eq 1 ]; then
    exit 0
fi
app="$work/export/LAA.app"
[ -d "$app" ] || app="$work/export/Hortensia.app"
[ -d "$app" ] || fail 'export did not produce LAA.app or Hortensia.app'
verify_exported_app() {
    local bundle flags
    /usr/bin/codesign --verify --deep --strict "$app" >/dev/null 2>&1 \
        || fail 'exported application failed codesign verification'
    for bundle in "$app" "$app"/Contents/{PlugIns,Extensions}/*.appex; do
        [ -d "$bundle" ] || continue
        flags="$(/usr/bin/codesign -d --verbose=4 "$bundle" 2>&1)" \
            || fail "could not read code signature flags for $(basename "$bundle")"
        /usr/bin/grep -Eq '^CodeDirectory .*flags=0x[[:xdigit:]]+\(([^, ]+,)*runtime(,[^)]*)?\)' <<<"$flags" \
            || fail "hardened runtime is missing from $(basename "$bundle")"
    done
}
verify_exported_app
# Keep the exact signed input on transfer failure. The private staging directory
# is not a release location. Reconcile Apple's status before any recovery.
mkdir -m 700 "$work/pending-notary"
ditto -c -k --keepParent "$app" "$work/LAA.zip"
mv "$work/LAA.zip" "$work/pending-notary/LAA.zip"
notarize() {
    local input="$1" result="$2" response status submission log submit_status=0
    local stderr_tmp="$work/notary-stderr.tmp" stderr_log="${result%.json}-stderr.log" details
    (umask 077; : > "$stderr_tmp") || fail 'could not create the notary diagnostic file'
    response="$(/usr/bin/xcrun notarytool submit "$input" --key "$key_path" --key-id "$ASC_KEY_ID" \
        --issuer "$ASC_ISSUER_ID" --no-s3-acceleration --wait --output-format json 2> "$stderr_tmp")" || submit_status=$?
    printf '%s\n' "$response" | redact_notary_output > "$result"
    details="$result"
    if [ -s "$stderr_tmp" ]; then
        (umask 077; redact_notary_output < "$stderr_tmp" > "$stderr_log")
        details="$result and $stderr_log"
    fi
    rm -f "$stderr_tmp"
    status="$(printf '%s' "$response" | /usr/bin/plutil -extract status raw -o - - 2>/dev/null)" || status=""
    submission="$(printf '%s' "$response" | /usr/bin/plutil -extract id raw -o - - 2>/dev/null)" || submission=""
    if [ "$submit_status" -ne 0 ] || [ "$status" != Accepted ]; then
        if [ -z "$submission" ]; then
            fail "notary submission failed or was not accepted; see $details"
        fi
        case "$submission" in *[![:xdigit:]-]*|'') fail "invalid notary submission id; see $result";; esac
        log="${result%.json}-log.json"
        if ! /usr/bin/xcrun notarytool log "$submission" --key "$key_path" --key-id "$ASC_KEY_ID" \
            --issuer "$ASC_ISSUER_ID" 2>&1 | redact_notary_output > "$log"; then
            fail "notary submission failed or was not accepted; could not retrieve details; see $details"
        fi
        fail "notary submission failed or was not accepted; see $log and $details"
    fi
}
gatekeeper() {
    local result="$1" label="$2"
    shift 2
    if /usr/sbin/spctl -a -vv "$@" 2>&1 | /usr/bin/sed '/^[[:space:]]*origin=/d' | redact_signing_names > "$result"; then
        /usr/bin/sed -n '/^source=/p' "$result"
    else
        /usr/bin/sed -n '/^source=/p' "$result"
        fail "Gatekeeper rejected $label; see $result"
    fi
}
printf 'Notarizing and stapling application...\n'
notarize "$work/pending-notary/LAA.zip" "$work/app-notary.json"
/usr/bin/xcrun stapler staple "$app"
/usr/bin/xcrun stapler validate "$app"
mv "$app" "$work/LAA.app"
app="$work/LAA.app"
gatekeeper "$work/app-gatekeeper.log" 'the application' "$app"
rm -f "$work/pending-notary/LAA.zip"
rmdir "$work/pending-notary"
stage="$work/dmg-root"
mkdir -p "$stage"
ditto "$app" "$stage/LAA.app"
ln -s /Applications "$stage/Applications"
/usr/bin/hdiutil create -volname LAA -srcfolder "$stage" -format UDZO "$dmg" >/dev/null
# Certificate 0 is the app's leaf certificate. Its SHA-1 selects exactly the
# same signing identity even when other certificates share its common name.
mkdir "$work/app-certs"
/usr/bin/codesign -d --extract-certificates="$work/app-certs/cert" "$app" >/dev/null 2>&1 \
    || fail 'could not read the exported application certificate'
[ -f "$work/app-certs/cert0" ] || fail 'exported application has no signing certificate'
identity="$(/usr/bin/openssl x509 -inform DER -in "$work/app-certs/cert0" -noout -fingerprint -sha1 2>/dev/null \
    | /usr/bin/sed -E 's/^[^=]*=//; s/://g')" || fail 'could not fingerprint the application certificate'
[ "${#identity}" -eq 40 ] || fail 'invalid application certificate fingerprint'
case "$identity" in *[![:xdigit:]]*) fail 'invalid application certificate fingerprint';; esac
if ! /usr/bin/codesign --force --timestamp --sign "$identity" "$dmg" 2>&1 | redact_signing_names; then
    fail 'could not sign the disk image'
fi
printf 'Notarizing and stapling disk image...\n'
notarize "$dmg" "$work/dmg-notary.json"
/usr/bin/xcrun stapler staple "$dmg"
/usr/bin/xcrun stapler validate "$dmg"
gatekeeper "$work/dmg-gatekeeper.log" 'the disk image' --type open --context context:primary-signature "$dmg"
(cd "$work" && /usr/bin/shasum -a 256 "$(basename "$dmg")") | /usr/bin/tee "$sha_file"
sha_complete=1
dmg_complete=1
printf 'DMG: %s\n' "$dmg"
