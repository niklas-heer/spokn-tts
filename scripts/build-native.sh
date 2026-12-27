#!/bin/bash
# Build Spokn.app from the SwiftPM product.
#   SPOKN_SIGNING_IDENTITY   "Developer ID Application: …" for a hardened, timestamped signature;
#                            unset builds an ad-hoc signed app for local use.
#   SPOKN_UPDATE_FEED_URL    HTTPS Sparkle appcast; with SPOKN_UPDATE_PUBLIC_KEY it enables the updater.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
configuration="${1:-release}"
if [[ "$configuration" != debug && "$configuration" != release ]]; then
  echo 'Usage: scripts/build-native.sh [debug|release]' >&2
  exit 1
fi
identity="${SPOKN_SIGNING_IDENTITY:-}"
feed_url="${SPOKN_UPDATE_FEED_URL:-}"
public_key="${SPOKN_UPDATE_PUBLIC_KEY:-}"
if [[ -n "$feed_url" || -n "$public_key" ]]; then
  [[ -n "$feed_url" && -n "$public_key" ]] || { echo 'Set both SPOKN_UPDATE_FEED_URL and SPOKN_UPDATE_PUBLIC_KEY, or neither.' >&2; exit 64; }
  [[ "$feed_url" == https://* ]] || { echo 'SPOKN_UPDATE_FEED_URL must use https.' >&2; exit 64; }
fi
swift build --package-path "$root" --configuration "$configuration"
bin_dir="$(swift build --package-path "$root" --configuration "$configuration" --show-bin-path)"
output_dir="$root/build/native"
mkdir -p "$output_dir"
staging="$(mktemp -d "$output_dir/.Spokn.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
app_dir="$staging/Spokn.app"
mkdir -p "$app_dir/Contents/MacOS" "$app_dir/Contents/Resources" "$app_dir/Contents/Frameworks"
cp "$bin_dir/Spokn" "$app_dir/Contents/MacOS/Spokn"
cp "$root/native/Info.plist" "$app_dir/Contents/Info.plist"
cp "$root/native/Resources/AppIcon.icns" "$app_dir/Contents/Resources/AppIcon.icns"
# SwiftPM resource bundles must travel with the executable. FluidAudio's LuxTTS dictionary
# stays out: Spokn never uses that voice, and the data comes from GPL-licensed eSpeak.
for resource in "$bin_dir"/*.bundle; do
  [[ -d "$resource" && "$resource" != *LuxTts* ]] || continue
  cp -R "$resource" "$app_dir/Contents/Resources/"
done
cp "$root/native/Resources/ThirdPartyNotices.txt" "$app_dir/Contents/Resources/"
# Sparkle is a binary framework; ship it beside the executable and point the loader at it.
cp -R "$bin_dir/Sparkle.framework" "$app_dir/Contents/Frameworks/"
install_name_tool -add_rpath "@executable_path/../Frameworks" "$app_dir/Contents/MacOS/Spokn"
chmod +x "$app_dir/Contents/MacOS/Spokn"
if [[ -n "$feed_url" ]]; then
  /usr/libexec/PlistBuddy -c "Add :SUFeedURL string $feed_url" "$app_dir/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Add :SUPublicEDKey string $public_key" "$app_dir/Contents/Info.plist"
fi
sparkle="$app_dir/Contents/Frameworks/Sparkle.framework/Versions/B"
if [[ -n "$identity" ]]; then
  # Hardened runtime needs every nested executable signed by the same team; sign inside out.
  sign=(codesign --force --sign "$identity" --options runtime --timestamp)
  "${sign[@]}" "$sparkle/XPCServices/Installer.xpc"
  "${sign[@]}" --preserve-metadata=entitlements "$sparkle/XPCServices/Downloader.xpc"
  "${sign[@]}" "$sparkle/Autoupdate"
  "${sign[@]}" "$sparkle/Updater.app"
  "${sign[@]}" "$app_dir/Contents/Frameworks/Sparkle.framework"
  "${sign[@]}" "$app_dir"
else
  codesign --force --deep --sign - "$app_dir"
fi
codesign --verify --deep --strict "$app_dir"
if [[ -d "$output_dir/Spokn.app" ]]; then
  mv "$output_dir/Spokn.app" "$staging/Previous.app"
fi
mv "$app_dir" "$output_dir/Spokn.app"
echo "Built $output_dir/Spokn.app"
