# Spokn website

[Try the reader](https://spokn.nheer.io/#demo). Choose a word to start there, or press Play. While paused, choosing a word moves the highlight and keeps playback paused. The previous and next buttons jump between sentences. Change the speed from 0.5× to 2× in 0.25× steps.

With the page focused, Space toggles playback and the left and right arrows change sentences. Tab into the text to move between words with the arrows and choose one with Enter. Without JavaScript, the browser provides audio controls and the transcript stays visible.

## Build and test

Use Node.js 24 or later and npm from the repository root. Building needs no Swift compiler or voice models. The build copies the icon and screenshots from [docs/images](../docs/images) and draws the waveform from the recording.

```sh
mise run site
npm install --prefix website --no-save --package-lock=false playwright@1.63.0 axe-core@4.10.3
website/node_modules/.bin/playwright install chromium webkit
mise run test-site
```

The browser tests serve files from `website/dist` with the production content security policy. They check playback, jumps, speed, keyboard and touch controls, narrow screens, accessibility and event requests. Playwright intercepts the requests locally.

The Worker serves byte ranges for `/alba.wav` so browsers can jump to a word. The static host returned the full recording even when WebKit asked for two bytes. The browser tests use the same Worker code locally. Keep this clip short because the Worker reads it into memory to serve a range.

## Recording and timing

Spokn generated both clips in [the pronunciation review](../docs/voice-review.md) using the [English examples](../native/Tests/SpoknTests/VoiceReviewTests.swift). The 14-second [sample](public/alba.wav) joins `en-ordinary-raw-2-1.wav` and `en-shortcut-expanded-2-1.wav` with 320 milliseconds of silence. The recording uses 24 kHz mono, 16-bit PCM.

[Fluid Inference](https://huggingface.co/FluidInference/pocket-tts-coreml) converted [Kyutai Pocket TTS](https://github.com/kyutai-labs/pocket-tts) to Core ML. [Alba MacKenna](https://huggingface.co/kyutai/tts-voices#alba-mackenna) made the source recordings for the Alba voice. [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) covers the model weights and source recordings. See [Spokn’s notices](../native/Resources/ThirdPartyNotices.txt).

The word timings come from a local transcription with [Parakeet TDT v3](https://huggingface.co/mlx-community/parakeet-tdt-0.6b-v3) and `parakeet-mlx` 0.8.2. The first token of each word supplies the time in [reader.js](public/reader.js). Timings are approximate. The browser uses the actual audio position at every speed. When replacing the clip, regenerate the timings too. Fresh synthesis can change the pace.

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
