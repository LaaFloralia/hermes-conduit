#!/bin/sh
# Validate and package every Apple-hosted Background Assets manifest in
# scripts/laa/asset-packs/*.json (except registry.json). Output goes to a work
# directory; nothing is uploaded to App Store Connect by this script.
set -eu

repo=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
manifests_dir="$repo/scripts/laa/asset-packs"
out_dir=${1:-"$repo/work/background-assets-$(date +%Y%m%d)"}
mkdir -p "$out_dir"

found=0
for manifest in "$manifests_dir"/*.json; do
  [ -f "$manifest" ] || continue
  case "$(basename "$manifest")" in
    registry.json) continue ;;
  esac
  found=1
  name=$(basename "$manifest" .json)
  echo "evaluate $name"
  xcrun ba-package evaluate "$manifest" > "$out_dir/$name.files.txt"
  echo "package $name"
  xcrun ba-package package "$manifest" --output-path "$out_dir/$name.aar"
done

if [ "$found" -eq 0 ]; then
  echo "no asset-pack manifests found in $manifests_dir" >&2
  exit 1
fi
echo "asset packs written to $out_dir"
