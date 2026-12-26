"""Cuts the clips into stretches of speech and puts them together into batches for training."""

import collections
import itertools
import random
from concurrent.futures import ThreadPoolExecutor

import numpy as np
import torch

from .audio import BANDS, FRAMES_PER_SECOND
from .data import describe
from .model import DIALS, GROUP
from .text import FIRST_LETTER, GAP, ID, START

SHORTEST, LONGEST = 1.2, 16.0  # seconds
CHOICE = 1024  # stretches to choose from for a batch: the more, the better they fit together


class Cutter:
    """Cuts random stretches out of the clips and brings their numbers to about -2 to 2."""

    def __init__(self, clips, sessions, mean, std, center=None, spread=None):
        self.clips, self.sessions = clips, sessions
        self.mean, self.std = mean, std  # of the spectrogram, per band
        self.center, self.spread = center, spread  # of the dials, see measure_dials

    def cut(self, clip, rng):
        """-> dict(ids, lengths, mel, dials, session), or None if this clip has no fitting stretch"""
        ids, letters, lengths = clip.ids, clip.letters, clip.durations
        last = len(ids) - 1
        start = np.concatenate([[0], np.cumsum(lengths)])  # of every token, in frames
        pauses = [k for k in range(1, last) if ID[START] < ids[k] < FIRST_LETTER and lengths[k] >= 14]
        first, final = self.between([0, *pauses, last], start, rng)

        # Some of the silence around the stretch comes along, but the neighbour keeps four frames of it.
        before = max(1, min(int(lengths[first]) - (4 if first > 0 else 0), rng.randint(6, 24)))
        after = max(1, min(int(lengths[final]) - (4 if final < last else 0), rng.randint(16, 60)))
        speech = int(start[final] - start[first + 1])
        extra = (before + speech + after) % GROUP  # the model works on whole groups of frames
        if after > extra:
            after -= extra
        elif after - extra + GROUP <= lengths[final]:
            after += GROUP - extra
        elif before > extra:
            before -= extra
        else:
            return None
        begin, frames = int(start[first + 1]) - before, before + speech + after

        letters = letters[first : final + 1]
        ids, lengths = (x[first : final + 1].astype(np.int64) for x in (ids, lengths))
        ids[0], lengths[0], lengths[-1] = ID[START], before, after
        if ids[-1] == ID[GAP]:
            ids[-1] = ID[","]
        session, at = self.sessions[clip.session], clip.start + begin
        mel, f0 = (np.asarray(x[at : at + frames], np.float32) for x in (session.mel, session.f0))
        if len(mel) != frames or lengths.sum() != frames:
            return None
        dials = describe(mel, f0, letters, lengths)
        if self.center is not None:
            dials = np.nan_to_num((dials - self.center[clip.session]) / self.spread).clip(-4, 4)
        mel = (mel - self.mean) / self.std
        return dict(ids=ids, lengths=lengths, mel=mel, dials=dials, session=clip.session)

    @staticmethod
    def between(pauses, start, rng):
        """Two pauses that lie about a random length apart, sometimes the ends of the clip."""
        wanted = rng.uniform(SHORTEST, LONGEST) * FRAMES_PER_SECOND
        if rng.random() < 0.15:
            return pauses[0], pauses[-1]
        a = rng.randrange(len(pauses) - 1)
        b = a + 1
        while b < len(pauses) - 1 and start[pauses[b]] - start[pauses[a]] < wanted:
            b += 1
        while a > 0 and start[pauses[b]] - start[pauses[a]] < wanted:
            a -= 1
        return pauses[a], pauses[b]

    def measure_dials(self, each=20):
        """Loudness, pitch, pitch range and pace: the average of every session, which is 0 on the dials, and how much
        they usually differ from it, which is 1."""
        rng, own = random.Random(1), collections.defaultdict(list)
        for clip in self.clips:
            own[clip.session].append(clip)
        center, away = np.full((len(self.sessions), DIALS), np.nan), []
        for session, clips in own.items():
            cuts = [self.cut(clip, rng) for clip in rng.sample(clips, min(each, len(clips)))]
            dials = np.ma.masked_invalid([x["dials"] for x in cuts if x] or [[np.nan] * DIALS])
            center[session] = dials.mean(0).filled(np.nan)
            away.append(dials - center[session])
        spread = np.ma.concatenate(away).std(0).filled(1).clip(1e-3)
        return np.where(np.isnan(center), np.nanmean(center, 0), center), spread

    def batches(self, seed, most_frames):
        """Batches of at most this many frames, with stretches of similar length together. They never end, unless there
        is nothing to cut out."""
        rng, waiting = random.Random(seed), []
        while self.clips:
            pieces = [self.cut(rng.choice(self.clips), rng) for _ in range(CHOICE - len(waiting))]
            waiting = sorted([*waiting, *filter(None, pieces)], key=lambda x: len(x["mel"]))
            if not waiting:
                return
            a = b = rng.randrange(len(waiting))
            while b < len(waiting) and (b == a or (b - a + 1) * len(waiting[b]["mel"]) <= most_frames):
                b += 1
            while a > 0 and (b - a + 1) * len(waiting[b - 1]["mel"]) <= most_frames:
                a -= 1
            chosen = waiting[a:b]
            del waiting[a:b]
            yield collate(chosen)


def collate(pieces):
    """Makes a batch: one tensor for each kind of number, filled up with zeros, and masks that say what is real."""
    n = len(pieces)
    tokens = -(-max(len(x["ids"]) for x in pieces) // 16) * 16
    frames = -(-max(len(x["mel"]) for x in pieces) // 64) * 64
    batch = {k: np.zeros((n, tokens), np.int64) for k in ("ids", "lengths")}
    batch |= dict(token_mask=np.zeros((n, tokens), bool), frame_mask=np.zeros((n, frames), bool))
    batch |= dict(mel=np.zeros((n, frames, BANDS), np.float32), dials=np.zeros((n, DIALS), np.float32))
    for i, piece in enumerate(pieces):
        k, f = len(piece["ids"]), len(piece["mel"])
        for name in ("ids", "lengths"):
            batch[name][i, :k] = piece[name]
        batch["mel"][i, :f], batch["dials"][i] = piece["mel"], piece["dials"]
        batch["token_mask"][i, :k], batch["frame_mask"][i, :f] = True, True
    batch["session"] = np.array([x["session"] for x in pieces])
    # Pinned memory gets to the card faster, and nobody has to wait for it.
    return {k: torch.from_numpy(v).pin_memory() for k, v in batch.items()}


def prefetch(generators):
    """Takes turns with several generators, each of which works ahead in its own thread."""
    with ThreadPoolExecutor(len(generators)) as pool:
        waiting = collections.deque(pool.submit(next, g) for g in generators)
        for g in itertools.cycle(generators):
            batch = waiting.popleft().result()
            waiting.append(pool.submit(next, g))
            yield batch
