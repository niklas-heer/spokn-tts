# Natural voices

Spokn's natural voices run inside the app. ZONOS3-Mini runs on the GPU through Spokn's own Metal code. The other two run through Core ML and [FluidAudio 0.18.8](https://github.com/FluidInference/FluidAudio/releases/tag/v0.18.8), pinned in SwiftPM. There is no Python service, subprocess, cloud synthesis, account or API key.

## Three engines

| | ZONOS3-Mini | Supertonic 3 | Pocket TTS |
| --- | --- | --- | --- |
| Made by | Zyphra | Supertone | Kyutai |
| Languages in Spokn | English, German | 24 | English, German, French, Spanish, Italian, Portuguese |
| Order | first in its languages | second, first in all others | last |
| How it speaks | streams a third of a second or more at a time | a clause at a time | streams 80 ms at a time |
| Word times | knows them itself | needs the recognizer | needs the recognizer |
| Download | about 1.4 GB, once | about 210 MB for all languages | about 450 MB per language (French about 720 MB) |
| Licence of the weights | Apache 2.0 | BigScience Open RAIL-M, with use restrictions (no impersonation or harassment, and published recordings must say that a machine speaks) | CC BY 4.0 |

Spokn itself needs a Mac with Apple silicon, and every one of them can run all three. ZONOS3-Mini speaks 43 languages; Spokn offers the two in which we compared it.

Supertonic and Pocket share one [Parakeet v3](https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml) model that times the words, about 470 MB. Supertonic knows 31 languages. Spokn offers the 24 that Parakeet also understands, because a voice without word marks would break the promise of the panel.

In English, Pocket offers Alba, Jane and Michael. Kyutai publishes more voices, but the recordings behind some of them, Cosette for example, don't allow commercial use. Spokn leaves those out, and somebody who had chosen one gets the automatic voice.

Supertone publishes its voices as F1 to M5 with a description. Spokn gives them names: Nora is F3, Lina F5, Ada F1, Emil M4, Theo M5 and Jonas M3.

### The ZONOS3-Mini voices

The model turns 192 numbers into a voice. Zyphra's own sample voices have no clear licence, so Spokn brings eight of its own, made from recordings that anybody may use:

| Voice | Language | Made from | Licence |
| --- | --- | --- | --- |
| Mara | German | CML-TTS readers AliceG and Christina Lindgruen, mixed | CC BY 4.0 |
| Ida | German | CML-TTS readers Christina Lindgruen and Katharina Glowalla, mixed | CC BY 4.0 |
| Anton | German | CML-TTS reader Traxxo and VCTK speaker p345, mixed | CC BY 4.0 |
| Hannes | German | Thorsten-Voice and VCTK speaker p232, mixed | CC0, CC BY 4.0 |
| June | English | VCTK speaker p318 | CC BY 4.0 |
| Ruth | English | rhasspy's Voice Dataset, Kathleen | CC0 |
| Henry | English | VCTK speaker p232 | CC BY 4.0 |
| Owen | English | VCTK speaker p284 | CC BY 4.0 |

The English voices follow one speaker each. All of these people recorded their speech for speech synthesis or read public domain books for LibriVox.

### Why these engines

ZONOS3-Mini came last and won. Spokn's author heard it next to the best newer models and to the voices below, and preferred it. It says German loanwords correctly without any help, sounds at 44.1 kHz, and its licence allows everything Spokn does. It is also the biggest download, so Supertonic stays as the small choice.

Before that, in December 2026, we compared Pocket, Supertonic 3, Kokoro v3, Phonon and Apple's Premium voices on ten sentences, a story and a technical text per language. A speech recognizer counted misread characters, and three programs (UTMOS, NISQA, DNSMOS) predicted how a listener would rate the sound from 1 to 5.

| | Misread characters | UTMOS | Computing time per second of speech |
| --- | --- | --- | --- |
| German, Supertonic F3 | 0.4 % | 4.04 | 0.013 s |
| German, Pocket Jürgen | 1.2 % | 3.22 | 0.27 s |
| German, Apple Anna Premium | 0.5 % | 3.21 | |
| English, Pocket Alba | 0.2 % | 4.38 | 0.26 s |
| English, Supertonic F3 | 0 % | 4.48 | 0.013 s |
| English, Apple Jamie Premium | 0.2 % | 3.69 | |

In German Supertonic leads clearly. In English the best voices are too close for a program to rank them. Spokn's author listened to both engines in both languages and preferred Supertonic, so it comes before Pocket everywhere. It also needs less space and is about twenty times faster. No program replaces an ear, and none of these was trained for German, so treat the numbers as a hint.

The order only matters while you haven't chosen a voice. Whoever has picked a Pocket voice keeps it, and a downloaded voice goes on reading until a better one is there too.

Models live in `~/Library/Application Support/Spokn/Models`. After the download they work offline. Delete the folder to free the space.

## From text to sound

1. **What to say.** `SpokenText` writes out shortcuts, units, versions, numbers and symbols for the voice and keeps a map back to the displayed characters. It also joins words that a line break cut in two. The text on screen never changes.
2. **Whole sentences.** `SpeechPlan` cuts the text at sentence ends, at most 260 characters at a time. Cutting earlier would make a comma sound like a full stop. A border never falls inside something the voice reads as one, such as "27. Dezember", "z. B." or "Johann S. Bach". The sentence mark follows the same borders.
3. **Sound first.** `NeuralReader` hands the first piece of audio to the output as soon as the engine delivers it. Generation runs ahead for up to 90 seconds of listening.
4. **Nothing twice.** Finished speech stays in memory, up to 96 MB, so a jump back or a pause costs nothing. A jump to a part that isn't spoken yet starts there and fills the gap later.
5. **Word times.** ZONOS3-Mini notes them while it speaks (see below). For the other engines the recognizer listens to the audio, also while a sentence is still growing, and `WordAlignment` matches what it heard with what was said. A word it missed keeps the sentence mark. Spokn doesn't guess times from the length of the text, and a jump to a place without a time speaks from there again.
6. **The clock.** `EngineOutput` counts the samples that left the buffer and subtracts the delay of the speed unit and the audio device. The marker therefore follows what you hear, also over Bluetooth.

Speech nobody can recognize is made again once, but only before it's played. If the voice falls behind, playback waits once until 0.8 seconds are ready instead of stuttering. If you choose another output device, playback goes on there. If the headphones disappear or the Mac goes to sleep, Spokn pauses.

## ZONOS3-Mini on the GPU

The code is in `native/Sources/Zonos`. It has no dependencies: the GPU programs are Swift strings that macOS compiles when the voice loads, so building Spokn needs no Metal toolchain.

- **`ZonosFiles`** downloads a fixed version of [the MLX conversion](https://huggingface.co/mlx-community/ZONOS3-Mini), checks its SHA-256 and packs it. The packed files are 1.05 GB. The GPU reads them where they lie, so macOS can drop the pages when memory is short. A download that stops goes on where it was. A file that turns out to be damaged is removed, and Retry downloads it again.
- **`Backbone`** is the language model. It writes 15 rows of ten sound codes per second of speech, one row in about 1.4 ms. Zyphra's reference code on MLX needs 6.6 to 8.5 ms.
- **`Codec`** and **`Synthesis`** turn the rows into sound while the next ones are being written. The first piece is small and the later ones grow. Until the voice is heard, only one batch of rows waits for the GPU, because everything in that queue comes before the sound.
- **`Polish`** removes the silence and the breath before the first word, evens out the pause at the end and rounds off peaks.
- **`WordClock`** finds out when each word is said.

We compared every layer with Zyphra's code. The scores differ by less than 0.1 %, because some tables have 16 bits instead of 32 and the biggest matrix has 8.

### Keeping it on the text

Without settings the model likes to go on talking after a short text: in about 80 % of our takes of sentences such as "Das ist gut." it added words. Zyphra's code does the same. The model takes a loudness, a highest frequency and a speaking rate, and with a fixed loudness and a rate it stops where the text does: 1 of 1,200 short takes and none of 576 longer ones came out much too long or short. `ZonosText.pace` holds the rate. Very short texts get a slower one.

### Word times without a recognizer

While the model speaks, some of its attention heads follow the text like a finger on a page. Three of them do that reliably, each looking ahead by its own time. Their middle value is a good guess, except around pauses, where they run ahead. There the sound helps: a pause ends exactly where a word starts. `WordClock` therefore looks for the words that fit all pauses best, and commas and full stops count as a hint.

We checked it with a forced aligner (torchaudio's `MMS_FA`), a program that finds given words in a recording:

| 3,888 words, all eight voices | |
| --- | --- |
| Half of the words are closer than | 0.04 s |
| Closer than 0.15 s | 95.7 % |
| Closer than 0.3 s | 99.5 % |

So these voices don't need the 470 MB recognizer, and the first word is marked as soon as it sounds.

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

On an M2 Pro with macOS 27.2, optimized build, output muted. ZONOS3-Mini on December 28, 2026, the others the day before. "Spokn 0.4.0" used Pocket voices with FluidAudio 0.15.7.

The first sound is the moment the first sample leaves Spokn's buffer. The audio device adds a few milliseconds, Bluetooth headphones more.

| From the request to the first sound | ZONOS3-Mini | Supertonic | Spokn 0.4.0 |
| --- | --- | --- | --- |
| English, new text | 0.07 s | 0.05 s | 5.9 s |
| German, new text | 0.08 s | 0.07 s | 4.9 to 5.2 s |
| English, right after launching Spokn | 0.2 s | 1.1 s | 11.2 s |
| German, right after launching Spokn | 0.2 s | 0.3 s | 9.7 s |
| Jump to a word that isn't spoken yet | 0.07 s | 0.01 to 0.07 s | 4.1 to 4.6 s |
| Jump to a word that was spoken already | 0.01 to 0.02 s | 0.01 s | 4.1 to 4.6 s |
| First word marked, English and German | with the sound | after 0.39 s and 0.15 s | |

ZONOS3-Mini speaks 23 to 28 times faster than real time. With Supertonic and Pocket a word can only be marked once the recognizer has heard it, so until then the panel outlines the word where reading starts.

At double speed from a standing start neither language ran out of audio, and ZONOS3-Mini marked every word.

The first use of Supertonic or Pocket takes longer, because macOS compiles their models for the Mac. Spokn does that at the end of the download. After an update of macOS it can happen once more; the voice speaks at once and the word marks follow some seconds later. At launch Spokn loads the last voice in the background.

`mise run test-voices` repeats these measurements with the first voice of each language; `SPOKN_VERIFY_ENGINE=supertonic` picks another engine. Nothing else should use the GPU meanwhile. They are single runs on one Mac, not a guarantee.

## Attribution

Pocket TTS is by Kyutai. Alba's source recordings are by Alba MacKenna (CC BY 4.0); other voices are documented in [Kyutai's voice catalog](https://huggingface.co/kyutai/tts-voices). Supertonic 3 is by Supertone. Parakeet is by NVIDIA. The Core ML conversions are by Fluid Inference, and FluidAudio is Apache 2.0. The notices and licence texts travel inside the app as `ThirdPartyNotices.txt`.
