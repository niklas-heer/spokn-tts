#!/bin/bash
# Set the marketing version and build number in native/Info.plist.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
if [[ $# -ne 2 ]]; then
  echo "Usage: scripts/bump-version.sh <marketing-version> <build-number>" >&2
  exit 64
fi
version="$1"; build="$2"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo 'Marketing version must look like 0.4.0' >&2; exit 64; }
[[ "$build" =~ ^[1-9][0-9]*$ ]] || { echo 'Build number must be a positive integer' >&2; exit 64; }
plist="$root/native/Info.plist"
current="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist")"
(( build > current )) || { echo "Build number must exceed the current $current so Sparkle sees an update." >&2; exit 65; }
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" "$plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $build" "$plist"
echo "Set Spokn version to $version ($build)"
