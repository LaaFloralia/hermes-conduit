#!/bin/sh
# Xcode Cloud post-clone step for the HortensiaCloud workflow.
#
# The repo keeps *.xcodeproj out of git, so this generates the LAA project with
# the shared HortensiaCloud scheme (project-cloud.yml) and resolves its Swift
# packages from the pinned ci_scripts/Package.resolved.
#
# Fixture only: the run must never reach the real Bridge or Hermes.
set -eu

for name in LAA_UI_TEST_REAL_BRIDGE LAA_REAL_BRIDGE_TEST; do
  if env | grep -q "^${name}="; then
    echo "error: ${name} is set; Xcode Cloud runs are fixture-only" >&2
    exit 1
  fi
done

repo="${CI_PRIMARY_REPOSITORY_PATH:-$(cd "$(dirname "$0")/.." && pwd)}"
cd "$repo"

if ! command -v xcodegen >/dev/null 2>&1; then
  HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 brew install xcodegen
fi
xcodegen --version
xcodegen generate --spec project-cloud.yml

scheme="Conduit.xcodeproj/xcshareddata/xcschemes/HortensiaCloud.xcscheme"
[ -f "$scheme" ] || { echo "error: $scheme was not generated" >&2; exit 1; }

# Xcode Cloud turns automatic package resolution off, so the generated project
# needs the pinned Package.resolved (kept beside this script; refresh it with
# `xcodegen generate --spec project-cloud.yml && xcodebuild
# -resolvePackageDependencies -project Conduit.xcodeproj -scheme HortensiaCloud`
# when a package changes).
resolved="Conduit.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
mkdir -p "$(dirname "$resolved")"
cp ci_scripts/Package.resolved "$resolved"
xcodebuild -resolvePackageDependencies -project Conduit.xcodeproj -scheme HortensiaCloud
echo "ci_post_clone: project-cloud.yml generated, packages resolved"
