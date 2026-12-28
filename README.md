<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/header-dark.png">
    <img alt="Spokn. Hear any text on your Mac and follow along. A lake at sunset, with the word “follow” marked as the reader does it." src="docs/images/header-light.png">
  </picture>
</p>

<p align="center">
  <a href="https://spokn.nheer.io/#demo">Try it in your browser</a> ·
  <a href="https://spokn.nheer.io/#voices">Hear the voices</a> ·
  <a href="#install">Install</a> ·
  <a href="https://spokn.nheer.io/changelog/">What’s new</a>
</p>

Select text in any Mac app and press **⌘⇧S**. A small floating panel reads it aloud beside your work. The text looks like it did where you copied it. A marker moves with the voice from word to word, and the page follows along.

```sh
brew install --cask niklas-heer/tap/spokn
```

Spokn is free and open source. It needs macOS 14 or later and a Mac with Apple silicon. The voices run on your Mac, so there is no account and your text stays with you.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/reader-dark.png">
    <img alt="Spokn's floating reader: a page of text with the current sentence tinted and the spoken word marked, above one row of controls" src="docs/images/reader-light.png" width="640">
  </picture>
</p>

## Why Spokn

- **One shortcut, anywhere.** ⌘⇧S captures the selection from the frontmost app, preserving paragraphs, lists, emphasis, and links, then restores your clipboard.
- **Starts at once.** The voice speaks about a tenth of a second after you ask for it, and jumping to another word takes no longer.
- **Guides your eyes.** The marker follows the audio you hear, at every speed. The line being read stays in the middle of the page. Scroll away and the page stays where you put it; **Follow** takes you back.
- **Natural voices, on your Mac.** Voices for 24 languages download once and then work offline. If you prefer not to download anything, an Apple voice reads.
- **Looks like the original.** Fonts, colours, code, tables, quotes and pictures survive the copy. Colours move only as far as they must to stay readable in light and dark. Markdown is laid out too.
- **Says what you see.** Shortcuts, units, versions and numbers are spoken in full, while the text on screen stays untouched.
- **Quiet by design.** One row of controls that never moves the text. Reduce Motion, Increase Contrast and VoiceOver are respected.
- **Automation.** `spokn://` URLs let launchers such as [Keywink](https://github.com/niklas-heer/Keywink) start, pause, or stop a reading.

## Install

With [Homebrew](https://brew.sh):

```sh
brew install --cask niklas-heer/tap/spokn
```

Or download the latest `Spokn-<version>-<build>.zip` from [Releases](https://github.com/niklas-heer/spokn-tts/releases), unzip it, and move `Spokn.app` to Applications. Spokn runs as a menu bar item and adds itself to your login items on first launch; **Launch at Login** in the menu turns that off.

Releases are signed with a Developer ID certificate and notarized by Apple, so the app opens without extra steps. Verify downloads against the `.sha256` file attached to each release. Spokn checks GitHub Releases for updates and offers to install them; **Check for Updates…** in the menu bar runs the check right away.

Spokn requires macOS 14 Sonoma or later on Apple silicon.

## Use

1. Select text in another app and press **⌘⇧S**.
2. The first time, allow Spokn under **System Settings → Privacy & Security → Accessibility**. The welcome panel has an **Allow Selection Access…** button. Return to the source app and press the shortcut again.
3. Listen. **Space** pauses and resumes, **← / →** move between sentences, **Escape** stops and closes.

Spokn sends Copy to the source app to keep formatting and restores the prior clipboard afterwards. Accessibility selection is the fallback when Copy is unavailable; an unchanged clipboard is never read as a new selection. Without a selection, open Spokn from the menu bar and press **⌘V** to read the clipboard.

- **Speed.** 0.5× to 2× in steps of 0.25×. Natural voices change speed in mid-word without changing pitch. Apple voices restart the current word, and their multiplier describes the setting rather than an exact duration.
- **Navigation.** Click a word to jump there; a paused reading stays paused. **⌘-click** opens a link. Drag and double-click still select text, and **Read from Here** is in the context menu.
- **Window.** Drag its edges to resize it, or any empty part to move it. Spokn remembers the place for each display. **⌘+**, **⌘−** and **⌘0** change the text size.
- **Hide After Playback** in the menu dismisses the panel after a passage finishes. It is off by default and remembered.
- **Voices.** Spokn detects the language of the text and uses the best voice you have for it: a natural voice if one is downloaded, otherwise the best Apple voice. Click the voice name to hear samples, choose another voice or download one. Your choice is remembered per language.

| Key | Action |
| --- | --- |
| Space, ←, → | Play or pause, previous and next sentence |
| ⌘L | Follow the voice again after scrolling |
| ⌘⇧V, ⌘R | Voices, reading speed |
| ⌘+, ⌘−, ⌘0 | Text size |
| ⌘V | Read the clipboard |
| Esc | Close a list, then stop and close |

### Natural voices

The best voices for English and German are ZONOS3-Mini’s, a download of 1.4 GB. Supertonic is smaller and speaks 24 languages. Pick a natural voice in the list and Spokn downloads it, if it needs one together with a model that times the words. The current voice keeps reading until the new one is ready. See [voice details](docs/embedded-voices.md) for the engines, sizes, measurements and licences.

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

Opt-in voice checks download the real models: `mise run test-voices` measures start, jumps and double speed in English and German without sound, and `mise run review-voices` renders a pronunciation corpus (see [docs/voice-review.md](docs/voice-review.md)).

## Structure

Spokn is written in **Swift 6 and AppKit**: `NSPanel`, TextKit, Natural Language and AVFoundation. It has no web view, JavaScript runtime or Python service. ZONOS3-Mini runs on the GPU through Spokn’s own Metal code. Supertonic and Pocket TTS run through Core ML and FluidAudio.

- `native/Sources/Spokn`: floating AppKit panel, rich text, language detection, speech, macOS integration, and `spokn://` automation.
- `native/Sources/Zonos`: ZONOS3-Mini on the GPU: download, language model, codec and word times.
- `native/Tests/SpoknTests`: speech offsets, native behavior, and automation URL tests.
- `native/Resources`: app icon (with editable SVG source) and third-party notices.
- `scripts`: app bundle packaging, version bump, installation, and signed release.
- `docs`: voice documentation, README images and the [source of the header](docs/header).
- [`website`](website/README.md) contains the browser demo and its build, test and deployment instructions.

The display and speech engine share one immutable UTF-16 text representation. Each utterance has a session identity, so stale callbacks from a stopped or replaced utterance cannot move the highlights. ZONOS3-Mini knows when it says each word. Other natural voices are timed by a recognizer that listens to the finished audio. The marker follows the position you hear, not the position being generated. A word the recognizer missed keeps the sentence mark instead of a guessed time.

## License

MIT. The voices and models carry their own licenses; see [docs/embedded-voices.md](docs/embedded-voices.md) and the notices bundled in the app.
