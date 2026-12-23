"""Step 2: find out when every letter is spoken (forced alignment).

    uv run align.py WORK

A small network learns which stretch of a clip belongs to which letter of its text, just from seeing many clips
(WORK/aligner.pt, five minutes on an RTX 5090). Then it writes the length of every letter of every clip.
"""

import argparse
import random
import time
from pathlib import Path

import numpy as np
import torch

from tts import data
from tts.aligner import Aligner, best_path, grow_pauses, hints_of, near_diagonal, path_loss
from tts.batches import prefetch


def collate(clips, sessions, mean, std):
    """One tensor for each kind of number, filled up with zeros."""
    tokens, frames = np.array([len(c.ids) for c in clips]), np.array([c.frames for c in clips])
    n, k, f = len(clips), tokens.max(), frames.max()
    ids = np.zeros((n, k), np.int64)
    mel, hints = np.zeros((n, f, len(mean)), np.float32), np.zeros((n, f, 2), np.float32)
    for i, c in enumerate(clips):
        own = data.mel_of(c, sessions)
        ids[i, : len(c.ids)] = c.ids
        mel[i, : c.frames], hints[i, : c.frames] = (own - mean) / std, hints_of(own, data.pitch_of(c, sessions))
    batch = dict(ids=ids, mel=mel, hints=hints, tokens=tokens, frames=frames)
    return {name: torch.from_numpy(x) for name, x in batch.items()}


def random_batches(clips, sessions, mean, std, seed, size=24):
    rng = random.Random(seed)
    while True:  # clips of similar length together
        chosen = sorted(rng.sample(clips, min(len(clips), 4 * size)), key=lambda c: c.frames)
        first = rng.randrange(max(1, len(chosen) // size)) * size
        yield collate(chosen[first : first + size], sessions, mean, std)


def train(aligner, clips, sessions, steps):
    clips = [c for c in clips if 1.5 * len(c.ids) < c.frames < 1900] or clips
    sample = np.concatenate([data.mel_of(c, sessions) for c in random.Random(0).sample(clips, min(len(clips), 300))])
    mean, std = sample.mean(0), sample.std(0)
    optimizer = torch.optim.AdamW(aligner.parameters(), 1e-3, betas=(0.9, 0.98), weight_decay=1e-3, fused=True)
    batches = prefetch([random_batches(clips, sessions, mean, std, seed) for seed in range(3)])
    total, since = 0.0, time.time()
    for step in range(1, steps + 1):
        batch = {k: v.cuda(non_blocking=True) for k, v in next(batches).items()}
        for group in optimizer.param_groups:
            group["lr"] = 1e-3 * min(1, step / 200) * (1 - 0.9 * step / steps)
        with torch.autocast("cuda", torch.bfloat16):
            fit = aligner(batch)
        if step <= 1000:  # at first, help: text and sound go along at about the same pace
            fit = fit + near_diagonal(batch, 0.05 + 0.5 * min(1, step / 700)) * (1 - step / 1000)
        loss = path_loss(fit.log_softmax(-1), batch, loose=step <= 1500)
        optimizer.zero_grad(set_to_none=True)
        loss.backward()
        torch.nn.utils.clip_grad_norm_(aligner.parameters(), 1.0)
        optimizer.step()
        total += loss.detach()
        if step % 500 == 0:
            speed = 500 / (time.time() - since)
            print(f"step {step}: loss {total.item() / 500:.4f}, {speed:.0f} steps a second", flush=True)
            total, since = 0.0, time.time()
    return dict(weights=aligner.state_dict(), mean=mean, std=std)


@torch.no_grad()
def align(aligner, clips, sessions, mean, std, most_frames=80_000):
    """-> for every clip (frames of every token, summed log probability of every token)"""
    clips = sorted(clips, key=lambda c: c.frames)
    found = {}
    while clips:
        size = 1
        while size < min(48, len(clips)) and (size + 1) * clips[size].frames <= most_frames:
            size += 1
        some, clips = clips[:size], clips[size:]
        batch = collate(some, sessions, mean, std)
        with torch.autocast("cuda", torch.bfloat16):
            fit = aligner({k: v.cuda() for k, v in batch.items()})
        durations, scores = best_path(fit.log_softmax(-1), batch)
        for i, c in enumerate(some):
            k = len(c.ids)
            found[c.id] = grow_pauses(c.ids, durations[i, :k], batch["hints"][i, : c.frames, 0].numpy()), scores[i, :k]
            assert found[c.id][0].min() >= 1 and found[c.id][0].sum() == c.frames
    return found


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("work", type=Path)
    ap.add_argument("--steps", type=int, default=9000)
    a = ap.parse_args()
    torch.manual_seed(0)
    torch.backends.cuda.matmul.allow_tf32 = True
    clips, sessions, tokenizer = data.load(a.work, aligned=False)
    print(f"{data.hours(clips):.1f} hours in {len(clips)} clips and {len(sessions)} sessions", flush=True)

    aligner, path = Aligner(len(tokenizer.id)).cuda(), a.work / "aligner.pt"
    if not path.exists():
        torch.save(train(aligner, clips, sessions, a.steps), path)
    learned = torch.load(path, weights_only=False)
    aligner.load_state_dict(learned["weights"])
    aligner.eval()

    for number, session in enumerate(sessions):
        out = a.work / "features" / f"{session.name}.dur.npz"
        own = [c for c in clips if c.session == number and c.frames >= len(c.ids) + 4]
        if out.exists() or not own:
            continue
        found = align(aligner, own, sessions, learned["mean"], learned["std"])
        data.save_durations(out, own, *zip(*(found[c.id] for c in own)))
        print(f"\r{number + 1} of {len(sessions)} sessions", end="", flush=True)
    print()


if __name__ == "__main__":
    main()
