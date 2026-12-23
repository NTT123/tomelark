"""How steady is a voice? It reads some sentences, each by itself, and this measures how much they differ.

    uv run check.py VOICE.pt [SENTENCES.txt] [--session NAME]

SENTENCES.txt has one in every line, such as hard_words.txt: English words that aren't spoken as they are written.
Without it they are up to 24 sentences that the training has put aside.

Loudness, pitch and timbre are compared from one sentence to the next, after taking out what the words themselves
explain. The sentences are kept as sound files in VOICE.check: listen to them. word_errors.py tells how clear they are.
"""

import argparse
from pathlib import Path

import numpy as np
import soundfile

from speak import Speaker
from tts import audio
from tts.text import FIRST_LETTER


def voice_of(sentences):
    """What is special about each sentence: (loudness in dB, pitch in semitones, timbre in dB for 100 bands).

    Every frame is compared with the average of all frames with the same letter, so what is left hardly depends on the
    words. sentences: [(spectrogram, pitch in Hz, ids, lengths)]"""
    rows = []
    for number, (mel, f0, ids, lengths) in enumerate(sentences):
        ids = np.repeat(ids, lengths)
        n = min(len(ids), len(mel), len(f0))
        note = 12 * np.log2(np.maximum(f0[:n], 1) / 100)
        rows.append((np.full(n, number), ids[:n], audio.DB * mel[:n], note, f0[:n] > 0))
    sentence, ids, mel, note, voiced = (np.concatenate(x) for x in zip(*rows))
    speech = ids >= FIRST_LETTER
    voiced &= speech
    voiced &= np.abs(note - np.median(note[voiced])) < 9  # further away it is a mistake of the pitch tracker
    for i in np.unique(ids):
        mel[ids == i] -= mel[ids == i].mean(0)
        if voiced[ids == i].any():
            note[(ids == i) & voiced] -= note[(ids == i) & voiced].mean()
    own = [sentence == n for n in range(len(sentences))]
    timbre = np.stack([mel[x & speech].mean(0) for x in own])
    pitch = np.array([note[x & voiced].mean() if (x & voiced).any() else 0 for x in own])
    loudness = timbre.mean(1)
    return loudness, pitch, timbre - loudness[:, None]


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("voice", type=Path)
    ap.add_argument("sentences", nargs="?", type=Path)
    ap.add_argument("--session")
    a = ap.parse_args()
    sentences = a.sentences or a.voice.parent / "sentences.txt"
    texts = sentences.read_text(encoding="utf-8").splitlines() if sentences.exists() else []
    texts = [t.strip() for t in texts if t.strip()]
    if not texts:
        raise SystemExit("There are no sentences to read. Pass a file that has one in every line.")
    folder = a.voice.with_suffix(".check")
    folder.mkdir(exist_ok=True)
    (folder / "texts.txt").write_text("\n".join(texts), encoding="utf-8")
    speaker = Speaker(a.voice, a.session)
    speaker.tokenizer.save(folder / "tokenizer.json")
    made = []
    for i, text in enumerate(texts):
        sound, ids, lengths = speaker.make(text, seed=i)
        soundfile.write(folder / f"{i:03d}.wav", sound.clamp(-1, 1).numpy(), audio.RATE)
        made.append((audio.spectrogram(sound[None])[0].T.numpy(), audio.pitch(sound).numpy(), ids, lengths))

    seconds = sum(len(mel) for mel, *_ in made) / audio.FRAMES_PER_SECOND
    print(f"{len(texts)} sentences, {seconds:.0f} seconds, in {folder}")
    if len(texts) < 2:
        return
    loudness, pitch, timbre = voice_of(made)
    next_to = np.sqrt((np.diff(timbre, axis=0) ** 2).mean(1)).mean()
    print(f"from one sentence to the next: loudness {np.abs(np.diff(loudness)).mean():.2f} dB, "
          f"pitch {np.abs(np.diff(pitch)).mean():.2f} semitones, timbre {next_to:.2f} dB")  # fmt: skip


if __name__ == "__main__":
    main()
