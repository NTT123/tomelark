# How the app works

For developers who want to change it. The comments in the code say the rest.

## From a tap to sound

```
Player.listen                    a tap on Listen; App/Playback/Player.swift
 │
 ├─ 1 load     NovelLoader       the text of the chapter, from a folder on the web or from a Website
 ├─ 2 cut      TextSegmenter     into segments: sentences that are read, and highlighted, one by one
 ├─ 3 ask      the feeder        for the next sentences: up to 8 wait in the queue
 │             the prefetcher    if the app's voice reads: also for the rest of this chapter, and all of the next one
 ├─ 4 make     SpeechAudio       one sound file for each sentence, kept for the next time
 │              ├─ SystemVoice   the iPhone's own voices
 │              └─ Narrator      the app's voice: one sentence after another, urgent ones first
 ├─ 5 play     AVQueuePlayer
 └─ 6 follow   itemChanged       marks the sentence, saves the place, updates the lock screen
```

When the last sentence of a chapter is in the queue, the feeder goes back to step 1 with the next chapter. When that is
heard, `ReaderView.follow` turns the page.

## The app's voice

`SpeechAudio` writes out what this voice can't read, `Narrator` decides which sentence comes next, and `VoiceEngine` makes its
sound with three Core ML models:

```
Dr. Tully laughed.
 │ SpokenText       writes out numbers and short forms
Doctor Tully laughed.
 │ Tokenizer        looks up how words are spoken
^ d o c t o r _ T AH1 L IY0 _ L AE1 F T .        one token for each letter, sound and pause
 │ VoiceText        finds out how long each token lasts
 │ VoiceMel         paints the spectrogram, in 8 passes that start from noise (flow matching)
 │ VoiceSound       Vocos, a vocoder: turns it into the magnitudes and phases of frequencies
 │ InverseSTFT      turns those into sound
24,000 samples a second
```

Words are read by their sounds if the voice has a dictionary that knows them. Others stay letters, and so do those that
can be spoken in two ways, such as *read* or *doctor*.

A *spectrogram* is a picture of sound. It says for each *frame*, a hundredth of a second, how loud 100 bands of
frequencies are. The training is in Python, in [`training/`](../training/README.md), and that is also where the models are
explained.

The iPhone's *Neural Engine* runs these models about ten times as fast as its CPU. But after an installation, iOS needs a few
minutes to prepare them for it. Until then the CPU makes the sound, and so it does whenever iOS refuses the Neural Engine. The
comment "Running a model" in `VoiceEngine.swift` tells how they take turns.

## The folders

| | |
|---|---|
| `App/Novels` | what there is to read: `NovelLoader`, the websites, and the `Library` with saved novels and places |
| `App/Playback` | the steps above, from a chapter to sound |
| `App/Voice` | the app's own voice; `Model/` holds its files |
| `App/Views` | the screens |
| `App/Support` | files, and the log of playback events |
| `Tests` | a file for each part; they also show by example what the code does |
| `training` | makes a voice from recordings and writes it into `App/Voice/Model` |

## Where to change what

| | |
|---|---|
| Another website | a type like the one in `Tests/SmallSite.swift`, added to `websites` in `Website.swift`. There every chapter has a page of its own; in `Gutenberg` and `SCPWiki` the whole text is on one |
| EPUB, PDF or other files | write their chapters into a folder like [`novels/`](../novels), on the phone. `NovelLoader` can read that too, but there is no button yet to choose a file |
| How numbers and short forms are read | `SpokenText`; every language needs rules of its own |
| A sleep timer | call `Player.pause`; for the end of a chapter, in `itemChanged` |
| Colours and fonts | `Theme.swift` |
| Another voice | [`training/`](../training/README.md), then `export.py` |
| Another kind of voice | `Voice`, and `SpeechAudio.make`, which asks for its sound |

## Only the voice, in another app

Copy `App/Voice` with the files of the voice, and `App/Support`, into your project. Then three lines make speech:

```swift
let engine = try Narrator.engine()
let text = SpokenText.from("Dr. Tully rang at 9:30.", language: "en-US")
let samples = try await engine.speak(text)  // numbers from -1 to 1, 24,000 for each second
```

`Narrator.shared.render` writes a sound file instead, and takes care of what iOS allows in the background.

## What has to stay the same

| In the app | In `training/` | Tested by |
|---|---|---|
| `Tokenizer` | `tts/text.py` | `textBecomesTheSameTokens` |
| `lead`, `tail`, `group` and the inputs in `VoiceEngine` | `LEAD`, `TAIL`, `GROUP`, `spread` in `tts/model.py` | `calculatesTheSameSound` |
| `InverseSTFT` | `Vocos.sound` in `tts/vocoder.py` | `calculatesTheSameSound` |
| `VoiceEngine.Info`, the names of inputs and outputs | `export.py` | `calculatesTheSameSound` |

## Limits

- **iOS 18 or later**, because each model holds its network for several sizes (Core ML functions).
- **One voice of its own** in each copy of the app.
- **One place in each novel.** If you read or listen somewhere else in it, the app forgets the old place. There is one
  exception: after "next chapter", "previous chapter" leads back to the same sentence.
- **Without a connection** it goes on with the texts that are on the phone: a whole book from Project Gutenberg, but only
  about ten chapters of a novel from a folder.
- **Websites are read as text**, with regular expressions. The app doesn't run the JavaScript of a page or log in anywhere.
- **Written for the iPhone.** The Mac version is there for trying and testing: it has no lock screen or background sound,
  and takes no care of phone calls.
