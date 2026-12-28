# Releasing Spokn

Releases are prepared on a Mac with the Developer ID certificate and uploaded to this repository's GitHub Releases by hand. CI only tests and builds; it never signs or publishes.

## Prerequisites

- The pinned Swift toolchain (`mise install`) and a current Xcode or Command Line Tools for `codesign`, `notarytool`, and `stapler`.
- A `Developer ID Application` certificate in the login Keychain.
- A `notarytool` Keychain profile. Spokn defaults to the `keywink-notary` profile shared with Keywink; create it once with `xcrun notarytool store-credentials keywink-notary`, or set `SPOKN_NOTARY_PROFILE`.
- The Sparkle EdDSA key in the login Keychain (`generate_keys`, account `ed25519`). One key signs updates for every app; keep an exported copy (`generate_keys -x <file>`) in a password manager, never in a repository. Without it, installed copies cannot verify future updates.

## Steps

1. Start from a clean checkout. Add the version to the [changelog](website/public/changelog/index.html). The website build stops if it is missing. Set the version and a build number higher than the last release, then verify:

   ```sh
   scripts/bump-version.sh 0.4.0 9
   mise run check
   ```

   Commit the version change. `mise run release` refuses to run with uncommitted tracked changes.

2. Prepare the signed, notarized artifacts:

   ```sh
   mise run release
   ```

   This builds `Spokn.app` with the hardened runtime, signs Sparkle's nested helpers and the app with the Developer ID, submits the app to Apple, staples the ticket, and writes:

   ```text
   build/release/artifacts/Spokn-<version>-<build>.zip
   build/release/artifacts/Spokn-<version>-<build>.zip.sha256
   build/release/artifacts/appcast.xml
   ```

   The appcast contains this release only, signed with the Sparkle key. Installed copies fetch `https://github.com/niklas-heer/spokn-tts/releases/latest/download/appcast.xml`, which GitHub redirects to the newest release's asset, so every older version updates straight to the latest one. Override `SPOKN_UPDATE_FEED_URL`, `SPOKN_UPDATE_PUBLIC_KEY`, `SPOKN_SIGNING_IDENTITY`, or `SPOKN_SPARKLE_ACCOUNT` only for a different distribution.

3. Tag, push, and publish the release with all three files. The appcast must be attached, or installed apps stop seeing updates:

   ```sh
   git tag -a v0.4.0 -m "Spokn 0.4.0"
   git push origin v0.4.0
   gh release create v0.4.0 \
     build/release/artifacts/Spokn-0.4.0-9.zip \
     build/release/artifacts/Spokn-0.4.0-9.zip.sha256 \
     build/release/artifacts/appcast.xml \
     --title "Spokn 0.4.0" --notes "…"
   ```

4. Update the website with `mise run deploy-site` (see [website/README.md](website/README.md)). The [Homebrew tap](https://github.com/niklas-heer/homebrew-tap) finds the release within an hour, tests it and opens a pull request. Merge it.

5. Verify: download the ZIP, unzip it, and run `spctl --assess --type execute Spokn.app`. From an installed older build, choose **Check for Updates…** in the menu bar.

## Local builds

`mise run build`, `mise run dev`, and `mise run install` produce ad-hoc signed apps without an update feed; they show **Spokn Releases…** instead of **Check for Updates…**. An ad-hoc build may need its Accessibility entry re-added after replacing the app.
