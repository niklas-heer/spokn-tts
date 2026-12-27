# Natural voices

Spokn's natural voices run inside the app through Core ML and [FluidAudio 0.18.8](https://github.com/FluidInference/FluidAudio/releases/tag/v0.18.8), pinned in SwiftPM. There is no Python service, subprocess, cloud synthesis, account or API key.

## Two engines

| | Pocket TTS | Supertonic 3 |
| --- | --- | --- |
| Made by | Kyutai | Supertone |
| Used first for | English | every other language |
| Also available for | German, French, Spanish, Italian, Portuguese | English |
| How it speaks | streams 80 ms at a time | a clause at a time, many times faster than real time |
| Download | about 450 MB per language (French about 720 MB) | about 210 MB for all languages |
| Licence of the weights | CC BY 4.0 | BigScience Open RAIL-M, with use restrictions |

Both share one [Parakeet v3](https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml) model that times the words, about 470 MB. Supertonic knows 31 languages. Spokn offers the 24 that Parakeet also understands, because a voice without word marks would break the promise of the panel.

Supertone publishes its voices as F1 to M5 with a description. Spokn gives them names: Nora is F3, Lina F5, Ada F1, Emil M4, Theo M5 and Jonas M3.

Models live in `~/Library/Application Support/Spokn/Models`. After the download they work offline. Delete the folder to free the space.

## From text to sound

1. **What to say.** `SpokenText` writes out shortcuts, units, versions, numbers and symbols for the voice and keeps a map back to the displayed characters. The text on screen never changes.
2. **Whole sentences.** `SpeechPlan` cuts the text at sentence ends, at most 260 characters at a time. Cutting earlier would make a comma sound like a full stop.
3. **Sound first.** `NeuralReader` hands the first piece of audio to the output as soon as the engine delivers it. Generation runs ahead for up to 90 seconds of listening.
4. **Nothing twice.** Finished speech stays in memory, up to 96 MB, so a jump back or a pause costs nothing. A jump to a part that isn't spoken yet starts there and fills the gap later.
5. **Word times.** The recognizer listens to the audio, also while a sentence is still growing, and `WordAlignment` matches what it heard with what was said. A word it missed keeps the sentence mark. Spokn doesn't guess times from the length of the text.
6. **The clock.** `EngineOutput` counts the samples that left the buffer and subtracts the delay of the speed unit and the audio device. The marker therefore follows what you hear, also over Bluetooth.

Speech nobody can recognize is made again once, but only before it's played. If the output device changes, playback goes on there. When the Mac goes to sleep, Spokn pauses.

## Measured

December 27, 2026, on an M2 Pro with macOS 27.2, optimized build, output muted. "Before" is Spokn 0.4.0 with FluidAudio 0.15.7 and Pocket voices.

| From the request to the first sound | Before | Now |
| --- | --- | --- |
| English, warm voice, new text | 5.9 s | 0.06 s |
| German, warm voice, new text | 4.9 to 5.2 s | 0.09 s |
| Jump to a word that isn't spoken yet, English | 4.1 s | 0.05 s |
| Jump to a word that was spoken already | 4.1 to 4.6 s | 0.01 to 0.02 s |

At double speed from a standing start neither language ran out of audio. The very first use of a voice takes longer, because macOS compiles the model for the Mac. Spokn does that at the end of the download, and it loads the last voice in the background when it launches, which takes about 4 seconds.

`mise run test-voices` repeats these measurements. They are single runs on one Mac, not a guarantee.

## Attribution

Pocket TTS is by Kyutai. Alba's source recordings are by Alba MacKenna (CC BY 4.0); other voices are documented in [Kyutai's voice catalog](https://huggingface.co/kyutai/tts-voices). Supertonic 3 is by Supertone. Parakeet is by NVIDIA. The Core ML conversions are by Fluid Inference, and FluidAudio is Apache 2.0. The notices and licence texts travel inside the app as `ThirdPartyNotices.txt`.
