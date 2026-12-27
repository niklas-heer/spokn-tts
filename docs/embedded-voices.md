# Natural voices

Spokn's natural voices run inside the app through Core ML and [FluidAudio 0.18.8](https://github.com/FluidInference/FluidAudio/releases/tag/v0.18.8), pinned in SwiftPM. There is no Python service, subprocess, cloud synthesis, account or API key.

## Two engines

| | Pocket TTS | Supertonic 3 |
| --- | --- | --- |
| Made by | Kyutai | Supertone |
| Languages | English, German, French, Spanish, Italian, Portuguese | 24 |
| Order | second | first in every language |
| How it speaks | streams 80 ms at a time | a clause at a time, many times faster than real time |
| Download | about 450 MB per language (French about 720 MB) | about 210 MB for all languages |
| Licence of the weights | CC BY 4.0 | BigScience Open RAIL-M, with use restrictions (no impersonation or harassment, and published recordings must say that a machine speaks) |

Both share one [Parakeet v3](https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml) model that times the words, about 470 MB. Supertonic knows 31 languages. Spokn offers the 24 that Parakeet also understands, because a voice without word marks would break the promise of the panel.

In English, Pocket offers Alba, Jane and Michael. Kyutai publishes more voices, but the recordings behind some of them, Cosette for example, don't allow commercial use. Spokn leaves those out, and somebody who had chosen one gets the automatic voice.

Supertone publishes its voices as F1 to M5 with a description. Spokn gives them names: Nora is F3, Lina F5, Ada F1, Emil M4, Theo M5 and Jonas M3.

### Why these engines

In December 2026 we compared Pocket, Supertonic 3, Kokoro v3, Phonon and Apple's Premium voices on ten sentences, a story and a technical text per language. A speech recognizer counted misread characters, and three programs (UTMOS, NISQA, DNSMOS) predicted how a listener would rate the sound from 1 to 5.

| | Misread characters | UTMOS | Computing time per second of speech |
| --- | --- | --- | --- |
| German, Supertonic F3 | 0.4 % | 4.04 | 0.013 s |
| German, Pocket Jürgen | 1.2 % | 3.22 | 0.27 s |
| German, Apple Anna Premium | 0.5 % | 3.21 | |
| English, Pocket Alba | 0.2 % | 4.38 | 0.26 s |
| English, Supertonic F3 | 0 % | 4.48 | 0.013 s |
| English, Apple Jamie Premium | 0.2 % | 3.69 | |

In German Supertonic leads clearly. In English the best voices are too close for a program to rank them. Spokn's author listened to both engines in both languages and preferred Supertonic, so it comes first everywhere. It also needs less space and is about twenty times faster. No program replaces an ear, and none of these was trained for German, so treat the numbers as a hint.

The order only matters while you haven't chosen a voice. Whoever has picked a Pocket voice keeps it, and a downloaded Pocket voice goes on reading until a Supertonic voice is there too.

Models live in `~/Library/Application Support/Spokn/Models`. After the download they work offline. Delete the folder to free the space.

## From text to sound

1. **What to say.** `SpokenText` writes out shortcuts, units, versions, numbers and symbols for the voice and keeps a map back to the displayed characters. It also joins words that a line break cut in two. The text on screen never changes.
2. **Whole sentences.** `SpeechPlan` cuts the text at sentence ends, at most 260 characters at a time. Cutting earlier would make a comma sound like a full stop. A border never falls inside something the voice reads as one, such as "27. Dezember", "z. B." or "Johann S. Bach". The sentence mark follows the same borders.
3. **Sound first.** `NeuralReader` hands the first piece of audio to the output as soon as the engine delivers it. Generation runs ahead for up to 90 seconds of listening.
4. **Nothing twice.** Finished speech stays in memory, up to 96 MB, so a jump back or a pause costs nothing. A jump to a part that isn't spoken yet starts there and fills the gap later.
5. **Word times.** The recognizer listens to the audio, also while a sentence is still growing, and `WordAlignment` matches what it heard with what was said. A word it missed keeps the sentence mark. Spokn doesn't guess times from the length of the text, and a jump to a place without a time speaks from there again.
6. **The clock.** `EngineOutput` counts the samples that left the buffer and subtracts the delay of the speed unit and the audio device. The marker therefore follows what you hear, also over Bluetooth.

Speech nobody can recognize is made again once, but only before it's played. If the voice falls behind, playback waits once until 0.8 seconds are ready instead of stuttering. If you choose another output device, playback goes on there. If the headphones disappear or the Mac goes to sleep, Spokn pauses.

## German words in Supertonic

Supertonic reads letters. It has no dictionary and no phonemes, so it can't be told how a word sounds. Common German words come out right. Loanwords often don't: it says "beige" with a hard "g", and "Code" ends in an extra "e".

Three steps in `SupertonicText.swift` and `SpeechEngines.swift` work around that. They only change what the engine gets. The screen, the marks and the word timer keep the original text.

1. **Characters.** The model has no token for some characters, for example „ and ẞ. Spokn replaces them with ones it knows.
2. **Respelling.** `GermanRespelling` writes a word the way it sounds: "besch", "Kohd". Abbreviations get the names of their letters: "PDF" becomes "Peh-Deh-Eff". This applies to German only.
3. **Breaths.** The model sees 128 characters at a time. `ClauseSplitter` cuts longer sentences into pieces of similar length, at punctuation where it can, and never inside a number or a name.

Spokn also uses the model's own speed for German. FluidAudio speaks 5 % faster by default. We compared both on 60 German sentences, with 900 recordings or more for each. At the faster speed 10.1 % of the words came out wrong, at the model's own 8.9 %. English didn't change, so it keeps the default. More computing steps, 10 or 12 instead of 8, made no difference either.

### Add a word

Add a row to the table in `GermanRespelling`, for example `*Trainer* = Träner`. A `*` allows more letters on that side, so this row also covers "Fußballtrainer" and "Trainerbank". Leave it out if the word hides in others: "Burger" is part of "Hamburger", "Etage" of "Anreisetage". The tests list more of these traps.

Many spellings that look right sound worse, so compare before you add one. We let two judges decide, because each has a weakness:

- A phoneme recognizer (`facebook/wav2vec2-lv-60-espeak-cv-ft`) writes down the sounds. We compare them with the ones in a dictionary. It doesn't notice when a word sounds stilted.
- A speech recognizer (Parakeet, the one that times the words) writes down the word. It forgives a wrong sound if it can guess what was meant, and it writes "Besch" when somebody says "beige" correctly.

Put the word into two sentences, let two voices say each of them twice or more, and do that for the original and for every new spelling. The model speaks a little differently every time. Keep the spelling that is closest to the dictionary and still understood. If the original was fine, leave it alone. Then listen to it.

In December 2026 we made eight recordings of each word before and after. The phoneme recognizer heard a clearly wrong word in 54 % of them before and in 9 % after. The speech recognizer understood 63 % before and 68 % after. "Clearly wrong" means that more than about a fifth of the sounds were off. A person hasn't listened to every row yet, so trust your ear if one sounds odd.

Some words are still not right: "Jeep", "Häuschen", "Bug" and "Pager" stay as they are, and "Genre", "Teint" and "Rendezvous" are only better than before. "Montage" stays because the word also means Mondays. English inside a German text isn't respelled: a word next to "the", "of" or "this" keeps its letters.

## Measured

December 27, 2026, on an M2 Pro with macOS 27.2, optimized build, output muted. "Before" is Spokn 0.4.0 with FluidAudio 0.15.7 and Pocket voices.

The first sound is the moment the first sample leaves Spokn's buffer. The audio device adds a few milliseconds, Bluetooth headphones more.

| From the request to the first sound | Before | Now |
| --- | --- | --- |
| English, new text | 5.9 s | 0.05 s |
| German, new text | 4.9 to 5.2 s | 0.07 s |
| English, right after launching Spokn | 11.2 s | 1.1 s |
| German, right after launching Spokn | 9.7 s | 0.3 s |
| Jump to a word that isn't spoken yet | 4.1 to 4.6 s | 0.01 to 0.07 s |
| Jump to a word that was spoken already | 4.1 to 4.6 s | 0.01 s |

The first word was marked after 0.39 s in English and 0.15 s in German. A word can only be marked once the recognizer has heard it, so until then the panel outlines the word where reading starts.

At double speed from a standing start neither language ran out of audio. The very first use of a voice takes longer, because macOS compiles the models for the Mac. Spokn does that at the end of the download. After an update of macOS it can happen once more; the voice speaks at once and the word marks follow some seconds later. At launch Spokn loads the last voice in the background.

`mise run test-voices` repeats these measurements. They are single runs on one Mac, not a guarantee.

## Attribution

Pocket TTS is by Kyutai. Alba's source recordings are by Alba MacKenna (CC BY 4.0); other voices are documented in [Kyutai's voice catalog](https://huggingface.co/kyutai/tts-voices). Supertonic 3 is by Supertone. Parakeet is by NVIDIA. The Core ML conversions are by Fluid Inference, and FluidAudio is Apache 2.0. The notices and licence texts travel inside the app as `ThirdPartyNotices.txt`.
