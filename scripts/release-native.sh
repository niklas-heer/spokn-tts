#!/bin/bash
# Prepare a Developer ID signed, notarized Spokn release with its Sparkle appcast.
# Publishing the GitHub release stays a separate, deliberate step (see RELEASE.md).
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
identity="${SPOKN_SIGNING_IDENTITY:-Developer ID Application}"
profile="${SPOKN_NOTARY_PROFILE:-keywink-notary}"
feed_url="${SPOKN_UPDATE_FEED_URL:-https://github.com/niklas-heer/spokn-tts/releases/latest/download/appcast.xml}"
public_key="${SPOKN_UPDATE_PUBLIC_KEY:-SL638YLPjJQuUkrCa0p26d1nfMoa69+ymt0mzNQDscA=}"
sparkle_account="${SPOKN_SPARKLE_ACCOUNT:-ed25519}"
artifact_dir="${SPOKN_ARTIFACT_DIR:-build/release/artifacts}"

if ! git diff --quiet || ! git diff --cached --quiet; then
  echo 'Tracked files must be clean before preparing a release.' >&2
  exit 65
fi
security find-identity -v -p codesigning | grep -q "$identity" || { echo "No signing identity matching '$identity' in the keychain." >&2; exit 64; }

SPOKN_SIGNING_IDENTITY="$identity" SPOKN_UPDATE_FEED_URL="$feed_url" SPOKN_UPDATE_PUBLIC_KEY="$public_key" \
  bash scripts/build-native.sh release
app="build/native/Spokn.app"
plist="$app/Contents/Info.plist"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist")" == com.niklasheer.spokn ]] || { echo 'Unexpected bundle identifier.' >&2; exit 65; }
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")"
build="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist")"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$build" =~ ^[1-9][0-9]*$ ]] || { echo "Refusing to package invalid version $version ($build)." >&2; exit 65; }
artifact="$artifact_dir/Spokn-$version-$build.zip"
if [[ -e "$artifact" || -e "$artifact.sha256" ]]; then
  echo "Release artifact already exists for $version ($build) in $artifact_dir" >&2
  exit 73
fi

temporary="$(mktemp -d "${TMPDIR:-/tmp}/spokn-release.XXXXXX")"
trap 'rm -rf "$temporary"' EXIT
ditto -c -k --sequesterRsrc --keepParent "$app" "$temporary/Spokn-notarization.zip"
xcrun notarytool submit "$temporary/Spokn-notarization.zip" --keychain-profile "$profile" --wait
xcrun stapler staple "$app"
xcrun stapler validate "$app"
spctl --assess --type execute --verbose "$app"

mkdir -p "$artifact_dir"
ditto -c -k --sequesterRsrc --keepParent "$app" "$artifact"
(cd "$artifact_dir" && shasum -a 256 "$(basename "$artifact")" > "$(basename "$artifact").sha256")

# The appcast lists only this release: every installed version updates straight to the newest one.
tools="$root/.build/artifacts/sparkle/Sparkle/bin"
mkdir -p "$temporary/appcast"
# generate_appcast would add to the file of the last release.
rm -f "$artifact_dir/appcast.xml"
cp "$artifact" "$temporary/appcast/"
"$tools/generate_appcast" --account "$sparkle_account" \
  --download-url-prefix "https://github.com/niklas-heer/spokn-tts/releases/download/v$version/" \
  --link "https://github.com/niklas-heer/spokn-tts/releases/tag/v$version" \
  -o "$artifact_dir/appcast.xml" "$temporary/appcast"
"$tools/sign_update" --account "$sparkle_account" --verify "$artifact" \
  "$(sed -n 's/.*sparkle:edSignature="\([^"]*\)".*/\1/p' "$artifact_dir/appcast.xml" | head -1)"

echo "Prepared notarized release artifacts:"
echo "  $artifact"
echo "  $artifact.sha256"
echo "  $artifact_dir/appcast.xml"
echo "Publish with: gh release create v$version $artifact $artifact.sha256 $artifact_dir/appcast.xml --title 'Spokn $version' --notes-file <notes>"
