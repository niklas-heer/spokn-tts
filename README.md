<p align="center">
  <img alt="Spokn app icon" src="docs/images/icon.png" width="128">
</p>

# Spokn

A little space to listen. Select text anywhere, press **⌘⇧S**, and a quiet floating panel reads it aloud beside your work. The current sentence glows softly; the spoken word has a stronger highlight. Spokn stays visible until you dismiss it.

[Try the reader in your browser](https://spokn.nheer.io/#demo). Listen to Alba, choose a word to jump to it and change the reading speed.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/reader-dark.png">
    <img alt="Spokn's floating reader with the current sentence highlighted, a voice picker, playback controls, and a reading speed slider" src="docs/images/reader-light.png" width="720">
  </picture>
</p>

Built entirely with **Swift 6 and AppKit**: `NSPanel`, TextKit, Natural Language, and AVFoundation. No web view, JavaScript runtime, Python service, account, or cloud synthesis. Optional open source Pocket TTS voices run locally through Core ML and FluidAudio.

## Why Spokn

- **One shortcut, anywhere.** ⌘⇧S captures the selection from the frontmost app, preserving paragraphs, lists, emphasis, and links, then restores your clipboard.
- **Follow along.** Sentence and word highlights track the speech engine's real callbacks, also after changing speed. Click a word to jump there.
- **Local voices.** Pocket TTS voices such as Alba (English) and Jürgen (German) download once and run on your Mac. Apple voices remain available for other languages.
- **Reads the way it looks.** Markdown, HTML, and RTF render as headings, emphasis, lists, quotes, code, and tables before Spokn tokenizes them for speech.
- **Quiet by design.** Controls fade while you listen; hover or press a key to bring them back. Reduce Motion and VoiceOver are respected.
- **Automation.** `spokn://` URLs let launchers such as [Keywink](https://github.com/niklas-heer/Keywink) start, pause, or stop a reading.

## Install

Download the latest `Spokn-<version>-<build>.zip` from [Releases](https://github.com/niklas-heer/spokn-tts/releases), unzip it, and move `Spokn.app` to Applications. Spokn runs as a menu bar item and adds itself to your login items on first launch; **Launch at Login** in the menu turns that off.

Releases are signed with a Developer ID certificate and notarized by Apple, so the app opens without extra steps. Verify downloads against the `.sha256` file attached to each release. Spokn checks GitHub Releases for updates and offers to install them; **Check for Updates…** in the menu bar runs the check right away.

Spokn requires macOS 14 Sonoma or later on Apple Silicon.

## Use

1. Select text in another app and press **⌘⇧S**.
2. The first time, allow Spokn under **System Settings → Privacy & Security → Accessibility**. The welcome panel has an **Allow Selection Access…** button. Return to the source app and press the shortcut again.
3. Listen. **Space** pauses and resumes, **← / →** move between sentences, **Escape** stops and dismisses.

Spokn sends Copy to the source app to keep formatting and restores the prior clipboard afterwards. Accessibility selection is the fallback when Copy is unavailable; an unchanged clipboard is never read as a new selection. Without a selection, open Spokn from the menu bar and press **⌘V** to read the clipboard.

- **Speed.** The 0.5×–2× slider snaps in 0.25× steps. Highlights stay aligned after a change; the current word restarts at the new rate. Apple speech rate is nonlinear, so the multiplier describes the setting rather than an exact duration ratio.
- **Navigation.** Click a word to jump backward or forward; paused playback stays paused. Drag and double-click still select text, and **Read from Here** is in the context menu.
- **Hide After Playback** in the menu dismisses the panel after a passage finishes. It is off by default and remembered.
- **Voices.** Spokn detects the passage's dominant language and picks a matching voice, preferring Pocket voices, then premium or enhanced Apple voices. The dropdown lists voices for that language and remembers your choice per language; **Automatic** restores the best Apple voice. The speaker button previews the selection. **Download System Voices…** opens the macOS voice manager.

### Local voices

Choose **Alba · Pocket TTS**, **Jürgen · Pocket TTS**, or another Pocket voice in the dropdown. First use downloads the language pack and a shared word-timing model; progress appears in the panel and subsequent playback stays on your Mac. See [local voice details](docs/embedded-voices.md) for storage, timing, benchmarks, and attribution.

## Automation

Spokn registers the `spokn://` URL scheme, so any launcher or script can drive it:

```sh
open 'spokn://read-selection'          # read the selection of the frontmost app
open 'spokn://read?text=Hello%20there'  # read the given text
open 'spokn://paste'                    # read the clipboard
open 'spokn://toggle'                   # pause or resume
open 'spokn://stop'                     # stop and dismiss
open 'spokn://show'                     # show the panel
open 'spokn://check-updates'
```

`read-selection` works when a launcher such as Keywink is in front: Spokn reads from the last regular app you used. In Keywink, a `url` action with `spokn://read-selection` gives you a read-aloud key sequence without a second global shortcut:

```kdl
group "f" label="Functions" {
    url "r" "spokn://read-selection" label="Read selection in Spokn"
    url "s" "spokn://toggle" label="Pause or resume Spokn"
}
```

## Develop

Requires macOS 14 or later and a current Xcode or Command Line Tools for the macOS SDK. Install [mise](https://mise.jdx.dev/getting-started.html), then:

```sh
mise trust
mise install
mise run setup
mise run dev
```

`mise.toml` pins **Swift 6.4.0** (checked September 23, 2026) with toolchain signature verification and requires **mise 2026.9.5**. Swift 6 language mode and main actor isolation are enabled; the app uses the installed macOS frameworks and voices.

```sh
mise run test    # Swift Testing: Unicode, callback sessions, language, rich text, automation URLs, native layout
mise run build   # build/native/Spokn.app (ad-hoc signed, updater disabled)
mise run install # replace /Applications/Spokn.app; quit Spokn first
mise run check   # script syntax + tests + release build
mise run release # Developer ID signing, notarization, ZIP, checksum, and Sparkle appcast
```

Ad-hoc builds may need their Accessibility entry re-added after replacing the app; signed releases keep it. See [RELEASE.md](RELEASE.md) for the release process and the update feed.

Opt-in voice checks download the real models: `mise run test-pocket` verifies English and German synthesis and word timing, `mise run benchmark-voices` compares the German packs, and `mise run review-voices` renders a pronunciation corpus (see [docs/voice-review.md](docs/voice-review.md)).

## Structure

- `native/Sources/Spokn` — floating AppKit panel, rich text, language detection, speech, macOS integration, and `spokn://` automation.
- `native/Tests/SpoknTests` — speech offsets, native behavior, and automation URL tests.
- `native/Resources` — app icon (with editable SVG source) and third-party notices.
- `scripts` — app bundle packaging, version bump, installation, and signed release.
- `docs` — voice documentation and README images.
- [`website`](website/README.md) contains the browser demo and its build, test and deployment instructions.

The display and speech engine share one immutable UTF-16 text representation. Each utterance has a session identity, so stale callbacks from a stopped or replaced utterance cannot move the highlights. Sentence highlighting derives from the accepted word's sentence rather than a timer. Pocket voices use timestamps recognized from the generated audio and the actual playback position; unmatched words keep the sentence highlight rather than an estimated word timing.

## License

MIT. Pocket TTS voices and models carry their own licenses; see [docs/embedded-voices.md](docs/embedded-voices.md) and the notices bundled in the app.
