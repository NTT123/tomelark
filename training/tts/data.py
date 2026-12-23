"""The prepared recordings of one voice, in a work folder.

`prepare.py` writes tokenizer.json, and for every recording session:
    features/SESSION.json      one entry per clip: id, file, text, start (its first frame) and frames
    features/SESSION.mel.npy   the spectrograms of all clips one after another, [frames, 100], 16-bit
    features/SESSION.f0.npy    the pitch in Hz, [frames], 0 where there is none
and `align.py` adds:
    features/SESSION.dur.npz   how many frames every token lasts, and how well the text fits the sound
"""

import collections
import json
import random
import resource
import zlib
from dataclasses import dataclass
from pathlib import Path

import numpy as np

from .audio import FRAMES_PER_SECOND
from .text import FIRST_LETTER, Tokenizer


@dataclass(eq=False)
class Clip:
    id: str
    file: str
    text: str
    session: int
    start: int  # its first frame in the session
    frames: int
    ids: np.ndarray  # tokens, see text.py
    letters: np.ndarray  # how many letters of the text every token stands for
    durations: np.ndarray | None = None  # frames of every token
    fit: float = 0.0  # how well the text fits the sound: the higher the better

    @property
    def held_out(self):
        """One clip in fifty is never trained on, to see how the voice does on sentences it doesn't know."""
        return zlib.crc32(self.id.encode()) % 50 == 0


class Session:
    """One recording session. Its arrays stay on disk and are read as needed."""

    def __init__(self, folder, name):
        self.name = name
        self.mel = np.load(folder / f"{name}.mel.npy", mmap_mode="r")
        self.f0 = np.load(folder / f"{name}.f0.npy", mmap_mode="r")


def load(work, aligned=True):
    """-> (clips, sessions, tokenizer), always in the same order. Clips with other letters or digits are left out."""
    most = resource.getrlimit(resource.RLIMIT_NOFILE)[1]
    resource.setrlimit(resource.RLIMIT_NOFILE, (most, most))  # every session keeps two files open
    folder = Path(work) / "features"
    names = sorted(f.stem for f in folder.glob("*.json"))
    if not names:
        raise SystemExit(f"Nothing in {folder}. Run prepare.py first.")
    tokenizer = Tokenizer.load(Path(work) / "tokenizer.json")
    clips, left_out = [], []
    for number, name in enumerate(names):
        lengths = load_durations(folder / f"{name}.dur.npz") if aligned else {}
        for entry in json.loads((folder / f"{name}.json").read_text(encoding="utf-8")):
            if not tokenizer.fits(entry["text"]):
                left_out.append(entry["id"])
                continue
            if aligned and entry["id"] not in lengths:
                continue
            ids, letters = tokenizer.tokens(entry["text"], random.Random(entry["id"]))
            clip = Clip(**entry, session=number, ids=np.array(ids, np.int16), letters=np.array(letters, np.float32))
            if aligned:
                clip.durations, clip.fit = lengths[clip.id]
            clips.append(clip)
    if left_out and not aligned:
        print(f"Left out {len(left_out)} clips with digits or rare letters, such as {left_out[0]}")
    if not clips:
        raise SystemExit("No clip is left. Run align.py first." if aligned else "No clip has a text that can be read.")
    return clips, [Session(folder, name) for name in names], tokenizer


def hours(clips):
    return sum(c.frames for c in clips) / FRAMES_PER_SECOND / 3600


def save_durations(path, clips, durations, scores):
    ids, offsets = np.array([c.id for c in clips]), np.cumsum([0] + [len(d) for d in durations])
    durations, scores = np.concatenate(durations).astype(np.int16), np.concatenate(scores).astype(np.float32)
    np.savez(path, id=ids, offset=offsets, dur=durations, score=scores)


def load_durations(path):
    """-> {clip id: (durations, fit)}"""
    if not path.exists():
        return {}
    z = np.load(path)
    dur, score, offset = z["dur"], z["score"], z["offset"]
    spans = [slice(a, b) for a, b in zip(offset, offset[1:])]
    return {str(id): (dur[s], float(score[s].sum() / max(1, dur[s].sum()))) for id, s in zip(z["id"], spans)}


def mel_of(clip, sessions):
    return np.asarray(sessions[clip.session].mel[clip.start : clip.start + clip.frames], np.float32)


def pitch_of(clip, sessions):
    return np.asarray(sessions[clip.session].f0[clip.start : clip.start + clip.frames], np.float32)


def describe(mel, f0, letters, durations):
    """How a stretch of speech is spoken: loudness, pitch, pitch range and pace. Not a number where it has no pitch."""
    speech = np.repeat(letters > 0, durations)
    voiced = np.log(f0[f0 > 0])
    pitch = [voiced.mean(), voiced.std()] if len(voiced) > 10 else [np.nan, np.nan]
    loudness = mel[speech].mean() if speech.any() else np.nan
    return np.array([loudness, *pitch, letters.sum() / max(1, speech.sum())], np.float32)


def most_typical(clips, sessions, each=30):
    """The best session to speak in: silent pauses, and loudness, pitch and brightness like most sessions."""
    rng, own = random.Random(0), collections.defaultdict(list)
    for c in clips:
        own[c.session].append(c)
    enough = np.median([len(x) for x in own.values()]) / 4
    numbers, rows = [n for n, x in own.items() if len(x) >= enough], []
    for n in numbers:
        some = rng.sample(own[n], min(each, len(own[n])))
        mel = np.concatenate([mel_of(c, sessions) for c in some])
        f0 = np.concatenate([pitch_of(c, sessions) for c in some])
        speech = np.concatenate([np.repeat(c.ids >= FIRST_LETTER, c.durations) for c in some])
        spoken, level = mel[speech].mean(0), mel.mean(1)
        noise = np.percentile(level, 3) - np.percentile(level, 95)
        rows.append([spoken.mean(), np.median(np.log(f0[f0 > 0])), spoken[60:].mean() - spoken[:30].mean(), noise])
    away = (np.array(rows) - np.median(rows, 0)) / np.std(rows, 0).clip(1e-6)
    away[:, 3] = away[:, 3].clip(0)  # less noise than usual is no fault
    return sessions[numbers[np.abs(away).sum(1).argmin()]].name
