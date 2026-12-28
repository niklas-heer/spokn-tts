# Spokn website

[Try the reader](https://spokn.nheer.io/#demo). Choose a word to start there, or press Play. While paused, choosing a word moves the highlight and keeps playback paused. The previous and next buttons jump between sentences. Change the speed from 0.5× to 2× in 0.25× steps.

With the page focused, Space toggles playback and the left and right arrows change sentences. Tab into the text to move between words with the arrows and choose one with Enter. Eight samples let visitors hear the English and German voices. Only one recording plays at a time. Without JavaScript, the browser provides audio controls, the samples are links and the transcript stays visible.

The [changelog](public/changelog/index.html) lists every release. Add an entry with the id `v<version>` before a release. The build stops if the version in [Info.plist](../native/Info.plist) has none.

## Build and test

Use Node.js 24 or later and npm from the repository root. Building needs no Swift compiler or voice models. The build copies the icon and screenshots from [docs/images](../docs/images) and draws the waveform from [peaks.json](peaks.json).

```sh
mise run site
npm install --prefix website --no-save --package-lock=false playwright@1.63.0 axe-core@4.10.3
website/node_modules/.bin/playwright install chromium webkit
mise run test-site
```

The browser tests serve files from `website/dist` with the production content security policy. They check playback, jumps, speed, keyboard and touch controls, narrow screens, accessibility and event requests. Playwright intercepts the requests locally.

The Worker serves byte ranges for the recordings so browsers can jump to a word. The static host returned the full recording even when WebKit asked for two bytes. The browser tests use the same Worker code locally. Keep the clips short because the Worker reads one into memory to serve a range.

## Recordings and timing

Spokn's own engine made all recordings with [ZONOS3-Mini](../docs/embedded-voices.md) on December 28, 2026, in 44.1 kHz mono. June reads the [passage](public/june.m4a), and each voice introduces itself in [voices](public/voices). All have a loudness of -20 LUFS and are AAC files with 96 kbit/s. A second speech model wrote them down again, word for word.

The engine notes when it says each word. These times are in [reader.js](public/reader.js), and [peaks.json](peaks.json) has the heights of the 168 bars of the waveform. The browser uses the actual audio position at every speed. When replacing the passage, replace both too. A new recording has another pace.

The footer of the site names the recordings behind the voices and their licences. See also [Spokn’s notices](../native/Resources/ThirdPartyNotices.txt).

## Daily totals

The browser sends an empty same-origin POST for each action at most once per page. It skips hidden pages, automation, Do Not Track and Global Privacy Control. The Worker checks the origin, headers, body and rate limit. Only the fixed name reaches the private counter. No passage, word choice, position, speed, cookie or referrer goes with it.

| Action | When it counts |
| --- | --- |
| `view` | The page becomes visible |
| `play` | Playback starts |
| `seek` | Someone chooses a word or jumps between sentences |
| `speed` | Someone moves the speed slider |
| `install` | Someone opens the release page or copies the Homebrew command successfully |
| `docs` | Someone opens the local voice guide or automation instructions |
| `github` | Someone opens the repository |

## Deploy

Deploy the private receiver with its `SpoknMetrics` entrypoint first. Check the Worker configuration with a placeholder.

```sh
COUNTER_SERVICE=example-counters node website/deploy.mjs --dry-run
```

Sign in to Wrangler for the account that owns the domain. Set `COUNTER_SERVICE` to the private Worker name. The build writes the binding to the ignored `website/.wrangler/production.json`. Check that the host is free before the first deployment.

```sh
mise run deploy-site
node website/browser.test.cjs --live
```

The live test blocks browser counts and sends one Do Not Track request to check routing. Verify one regular page view in the daily totals. To roll back, restore the previous version of the `spokn` Worker before changing the private receiver.
