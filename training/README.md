# Train a voice

This makes a voice from recordings of people reading, and puts it into the app. The voice is a neural network with 26
million parameters, small enough to run on the phone itself. There are two ways:

- **[Start from the voice in the releases](#half-an-hour-of-one-speaker).** For another speaker of English, half an hour of
  reading is enough, and a few minutes of computing.
- **[Start from nothing](#any-language-any-number-of-speakers),** in any language that is written with letters; two have been
  tried so far. After 3.5 hours of recordings a voice can be understood. The more, the better: the one in the releases
  learned from 201 hours.

## What you need

- **Recordings that you have the right to use.** If somebody else is reading, ask before you copy their voice.
- **A Linux computer with an NVIDIA graphics card** (8 GB of its memory are enough) and [uv](https://docs.astral.sh/uv/),
  which installs everything else. The first time it downloads about 10 GB. Every hour of recordings takes 70 MB more. For
  half an hour of recordings, a rented computer will do: you need it for an hour or two.
- **A Mac with Xcode** to build the app afterwards.

Get the code on the Linux computer. All commands below are for this folder, `training/`:

```bash
git clone https://github.com/NTT123/tomelark.git
cd tomelark/training
```

## Half an hour of one speaker

1. **Record** somebody who reads from a book: in a quiet room, always just as far from the microphone, and in the way in
   which the voice should read later. Put the sound files (WAV, M4A, MP3 and most others) into a folder.
2. **Cut the recordings into sentences.** A speech recogniser writes down what is said:

   ```bash
   uv run transcribe.py RECORDINGS my_recordings en-US
   ```

3. **Correct the texts** in `my_recordings/metadata.csv`. In our trial, one clip in six had a wrong word, often a name, and
   every wrong word teaches the voice a wrong sound. This takes about an hour, because you have to hear every clip once.
4. **Train,** starting from the voice in the releases:

   ```bash
   curl -LO https://github.com/NTT123/tomelark/releases/latest/download/voice.pt
   ./make_voice.sh my_recordings en-US "My voice" --from voice.pt
   ```

5. **Listen:**

   ```bash
   uv run speak.py work/voice.pt "The colonel kept his yacht near the harbor." out.wav
   ```

6. **Put it into the app:** copy the folders `App/Voice/Model` and `Tests/Fixtures/voice` to the Mac, into the same places.
   There, `swift run` lets you hear the voice, and `swift test` checks that the app makes the same sound as this code.

`make_voice.sh` does all the [steps](#the-steps) below. If it stops, the same command goes on from there. What it has done
so far is in the folder `work`: rename or delete that before you make another voice, or after you have changed a text.

**What to expect.** We tried this with three volunteers from LibriTTS-R whom the voice in the releases had never heard, with
half an hour each and without correcting a word. The new voices sound like their speakers: to a program that recognises
people by their voices, each is about as close to its speaker as the speaker's own clips are to one another. One speaks as
clearly as the voice in the releases, the others a little less, see [below](#is-it-good). Corrected texts and more
recordings should help.

## Any language, any number of speakers

If you have clips and their texts, put the sound files (WAV, FLAC, MP3 or OGG) and a file `metadata.csv` into one folder,
with one line for each clip. `transcribe.py`, see above, makes such a folder from long recordings.

```
file|text|session
clips/0001.wav|It was late, and the last train had left.|january-3
clips/0002.wav|Who would come at such an hour?|january-3
```

- A clip is one or a few whole sentences, up to 30 seconds, with a little silence at both ends.
- The text says exactly what is spoken, with its punctuation, and with numbers written as words.
- A *session* is a set of clips recorded in one go: same speaker, same microphone, same room. The voice learns how each one
  sounds and later always speaks like one of them. Without this column every folder is a session.

Two more files may be in the folder:

- `dictionary.txt`, if the spelling doesn't tell how words are spoken, as in English. It has a word and its sounds in every
  line. Any names will do for the sounds:

  ```
  colonel K ER1 N AH0 L
  yacht Y AA1 T
  ```

- `credits.txt`, which says whose recordings these are and on what terms the voice may be used, such as
  [`speaker1.txt`](speaker1.txt). It stays with the voice, and the app shows it in the settings.

Then train, from nothing, or with `--from` and a finished voice that speaks the same language:

```bash
./make_voice.sh my_recordings fr-FR "Ma voix"
```

## The steps

| | | 27 minutes, `--from` | 243 hours, from nothing |
|---|---|---|---|
| `uv run prepare.py my_recordings work en-US` | spectrograms and pitch of all clips | 10 seconds | 8 minutes |
| `uv run align.py work` | finds out when every letter is spoken | 1 minute | 5 minutes |
| `uv run train.py work` | trains the voice, `work/voice.pt` | 2 minutes, 3,000 steps | 40 minutes, 50,000 steps |
| `uv run check.py work/voice.pt` | reads some sentences and measures how steady the voice is | 10 seconds | 10 seconds |
| `uv run export.py work/voice.pt --name "My voice"` | writes the voice into the app | 90 seconds | 90 seconds |

The times are from an RTX 5090 and 16 processor cores. With `--from`, the first step needs it too.

- **Choose who speaks:** the voice sounds like its most typical session. Try others with `--session NAME` in `speak.py` and
  `check.py`, and pass the one you like to `export.py`.
- **Few recordings:** use fewer `--steps`. With 3.5 hours, a voice made from nothing was as clear after 10,000 as after
  50,000.
- **Less memory:** `--frames 16000` for `train.py`, and more `--steps`.

## Is it good?

Listen first. Two programs give numbers, which help to compare one voice with another:

```bash
uv run check.py work/voice.pt hard_words.txt
uv run word_errors.py work/voice.check
```

The first reads the sentences in `hard_words.txt`, English ones full of words that aren't spoken as they are written, and
measures how much loudness, pitch and timbre change from one sentence to the next. The second counts the words that a speech
recogniser hears differently:

| | `hard_words.txt`, 242 words | the whole novel here, 7,054 words |
|---|---|---|
| the voice in the releases | 0.4% | 0.8% |
| three voices from half an hour each | 0%, 0.4% and 1.7% | 0.7%, 1.0% and 2.0% |

A voice that had only learned to read by letters made a *surgeon* of the sergeant.

## The voice in the releases

*Speaker 1* is an English voice, a man's. It learned from the clean parts of
[LibriTTS-R](https://www.openslr.org/141/) (Koizumi et al. 2023, licence CC BY 4.0), audiobooks that 1,150 volunteers read
for LibriVox: the 201 of their 243 hours in which text and sound fit best. To make it again, you need 100 GB of disk space.
Download `train_clean_100.tar.gz` and `train_clean_360.tar.gz` (35 GB), unpack them and run:

```bash
uv run libritts.py LibriTTS_R
cp speaker1.txt LibriTTS_R/credits.txt
curl -L https://raw.githubusercontent.com/cmusphinx/cmudict/master/cmudict.dict | grep -v "^st " > LibriTTS_R/dictionary.txt
./make_voice.sh LibriTTS_R en-US "Speaker 1"
uv run export.py work/voice.pt --name "Speaker 1" --session 3486
```

The dictionary is [CMUdict](https://github.com/cmusphinx/cmudict), without its entry for "St.", which would make every saint
a street. The last line picks a speaker who ends sentences clearly.

It reads clearly: of the 7,000 words of the novel in this project, a speech recogniser wrote 0.8% differently. Almost half
of those only sound the same, such as *ferry* and *fairy*, or are spelled in another way. That novel is easy to read. Names,
and rare words that aren't in the dictionary, are its weak point.

You may use it under the [MIT licence](../LICENSE), also as the start of your own voice. Its credits have to stay with it,
and the programs here take care of that.

## How it works

1. **Text** (`tts/text.py`). Every letter is a token of its own, and so is every pause. There are no rules, so nothing here is
   made for one language: the voice learns from the recordings how the letters are spoken. Words in the dictionary are read
   by their sounds instead. While training, half of them are still shown by their letters, so the voice can also read words
   that are in no dictionary. Common words that can be spoken in two ways, such as *read*, stay letters, and the sentence
   decides.
2. **Alignment** (`tts/aligner.py`). A small network learns which stretch of a clip belongs to which token.
3. **The voice** (`tts/model.py`). It decides how long each token lasts, then paints the *spectrogram* of the whole sentence:
   a picture that says for each *frame*, a hundredth of a second, how loud 100 bands of frequencies are. Both use flow
   matching: they start from random numbers and move them towards speech in 8 steps. For the spectrogram, the voice practises
   only these eight. The heavy layers look at groups of four frames, which makes them light enough for a phone.
4. **The sound** (`tts/vocoder.py`). [Vocos](https://github.com/gemelo-ai/vocos), as published, turns the spectrogram into
   sound.

The network is also told which session a clip is from, by a vector for each of them (a *speaker embedding*), and how loud,
high, lively and fast it is spoken (its *dials*). In the app all of this stays the same, and so do the random numbers, so
every sentence comes out in the same voice.

`export.py` writes Core ML models that the Neural Engine can run, also while the app is in the background. On an iPhone 16e
the processor alone makes speech 12 times faster than it plays, and the Neural Engine is several times as fast as that.
[docs/architecture.md](../docs/architecture.md) shows how the app uses them, and which parts of the code there have to match
the ones here.

## Built on

- Flow matching for speech: [Matcha-TTS](https://arxiv.org/abs/2309.03199), [F5-TTS](https://arxiv.org/abs/2410.06885),
  [SupertonicTTS](https://arxiv.org/abs/2503.23108)
- Letters and sounds in one voice: [Deep Voice 3](https://arxiv.org/abs/1710.07654)
- How English words are spoken: [CMUdict](https://github.com/cmusphinx/cmudict), BSD licence, © Carnegie Mellon University
- The sound generator: [Vocos](https://arxiv.org/abs/2306.00814), MIT licence, downloaded the first time (54 MB)
- The speech recogniser: [Whisper](https://arxiv.org/abs/2212.04356) large-v3, MIT licence, downloaded the first time (3 GB)
- The optimizer: [Muon](https://kellerjordan.github.io/posts/muon/)
