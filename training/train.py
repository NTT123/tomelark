"""Step 3: train the voice.

    uv run train.py WORK [--steps 50000]

Needs an NVIDIA graphics card with 8 GB; 50,000 steps take 40 minutes on an RTX 5090. WORK/voice.pt is the voice so
far, so you can listen while it trains. Stop at any time: the same command goes on from the last save.

If prepare.py was given a finished voice to start from, 3,000 steps are enough.

It prints how far off the voice is, for the spectrogram (mel) and for the lengths of the tokens. "held_out" is the same
for sentences that it never trains on. With few recordings that number soon gets worse, although the voice doesn't:
listen, or count wrong words with word_errors.py.
"""

import argparse
import copy
import itertools
import json
import math
import os
import random
import shutil
import time
import warnings
from pathlib import Path

import numpy as np
import torch

from tts import data, model
from tts.audio import FRAMES_PER_SECOND
from tts.batches import Cutter, prefetch
from tts.muon import Muon
from tts.text import Tokenizer

warnings.filterwarnings("ignore", module="triton")  # about a setting that makes no difference here
WARM_UP, SAVE_EVERY, REPORT_EVERY = 500, 2000, 200


def optimizers(voice):
    """Muon for the large matrices, and AdamW for everything else: small layers, convolutions, tables of vectors."""
    tables = {id(voice.text.letter.weight), id(voice.session.weight)}
    matrices = [p for p in voice.parameters() if p.ndim == 2 and min(p.shape) >= 64 and id(p) not in tables]
    taken = {id(p) for p in matrices}
    rest = [p for p in voice.parameters() if id(p) not in taken]
    decayed = dict(params=[p for p in rest if p.ndim >= 2], weight_decay=0.01)
    plain = dict(params=[p for p in rest if p.ndim < 2], weight_decay=0.0)
    return [
        Muon(matrices, lr=2e-3),
        torch.optim.AdamW([decayed, plain], lr=3e-3, betas=(0.9, 0.99), fused=True),
    ]


def start_from(path, voice, tokenizer):
    """Takes over everything that another voice has learned, except its sessions. -> its mean and std"""
    other, about = model.load(path, "cuda")
    fresh = voice.state_dict()  # for the layers of older voices that never learned: all their last weights are zero
    weights = {name: x if x.any() else fresh[name].clone() for name, x in other.state_dict().items()}
    weights["session.weight"] = weights["session.weight"][-1:] + 0.1 * voice.session.weight.detach()
    theirs, known = weights["text.letter.weight"], Tokenizer(**about.letters).id
    ours = weights["text.letter.weight"] = voice.text.letter.weight.detach().clone()
    for token, i in tokenizer.id.items():
        if token in known:
            ours[i] = theirs[known[token]]
    voice.load_state_dict(weights)
    return about.mean.numpy(), about.std.numpy()


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("work", type=Path)
    ap.add_argument("--steps", type=int, help="50,000, or 3,000 if it starts from a finished voice")
    ap.add_argument("--frames", type=int, default=48_000, help="frames in a batch; fewer if memory runs out")
    ap.add_argument("--keep", type=float, help="part of the clips to use, the ones whose text fits best: 0.93, or 1")
    a = ap.parse_args()
    start = a.work / "start.pt" if (a.work / "start.pt").exists() else None  # from prepare.py
    a.steps, a.keep = a.steps or (3_000 if start else 50_000), a.keep or (1 if start else 0.93)
    # The batches differ in size, and without this a lot of memory would be lost between them.
    os.environ.setdefault("PYTORCH_ALLOC_CONF", "expandable_segments:True")
    torch.manual_seed(0)
    torch.backends.cuda.matmul.allow_tf32 = True

    clips, sessions, tokenizer = data.load(a.work)
    worst = np.quantile([c.fit for c in clips], 1 - a.keep)
    clips = [c for c in clips if c.fit >= worst]
    train, held_out = [c for c in clips if not c.held_out], [c for c in clips if c.held_out]
    voice = model.Voice(len(sessions), len(tokenizer.id)).cuda()
    aligner = torch.load(a.work / "aligner.pt", weights_only=False)
    mean, std = start_from(start, voice, tokenizer) if start else (aligner["mean"], aligner["std"])
    center, spread = Cutter(train, sessions, mean, std).measure_dials()
    average = copy.deepcopy(voice).eval()  # exponential moving average of the last few thousand steps: this one speaks
    opts = optimizers(voice)
    if shutil.which("cc"):
        for block in voice.modules():
            if isinstance(block, (model.Block, model.ConvNext)):
                block.compile(dynamic=True)
    else:
        print("There is no C compiler (cc) here. It works without, but every step takes longer and more memory.")
    base = [group["lr"] * (0.3 if start else 1.0) for o in opts for group in o.param_groups]

    step, saved = 0, a.work / "training.pt"
    if saved.exists():
        s = torch.load(saved, map_location="cuda", weights_only=False)
        step, center, spread = s["step"], s["center"], s["spread"]
        voice.load_state_dict(s["voice"])
        average.load_state_dict(s["average"])
        for o, state in zip(opts, s["optimizers"]):
            o.load_state_dict(state)

    names, best = [s.name for s in sessions], data.most_typical(train, sessions)
    unknown = [c.text for c in held_out if 2 < c.frames / FRAMES_PER_SECOND < 10]
    unknown = random.Random(0).sample(unknown, min(24, len(unknown)))
    (a.work / "sentences.txt").write_text("\n".join(unknown), encoding="utf-8")  # for check.py

    def save():
        state = dict(voice=voice.state_dict(), average=average.state_dict(), optimizers=[o.state_dict() for o in opts])
        torch.save(dict(state, step=step, center=center, spread=spread), saved.with_suffix(".tmp"))
        saved.with_suffix(".tmp").replace(saved)
        about = dict(sessions=names, session=best, mean=mean, std=std, center=center, spread=spread, step=step)
        about |= dict(letters=tokenizer.about(), credits=(a.work / "credits.txt").read_text(encoding="utf-8"))
        model.save(average, a.work / "voice.pt", **about)

    def report(**numbers):
        line = json.dumps(dict(step=step, **numbers))
        print(line, flush=True)
        with open(a.work / "log.jsonl", "a") as f:
            f.write(line + "\n")

    cutter = Cutter(train, sessions, mean, std, center, spread)
    batches = prefetch([cutter.batches(1000 * step + i, a.frames) for i in range(4)])
    tests = Cutter(held_out, sessions, mean, std, center, spread).batches(123, a.frames)
    tests = [to_gpu(batch) for batch in itertools.islice(tests, 6)]
    print(f"{data.hours(train):.1f} hours in {len(train)} clips and {len(sessions)} sessions, {len(held_out)} held out")
    print(f"From step {step} to {a.steps}.", flush=True)

    def test():
        """The errors on sentences it never trained on, with the same random numbers every time."""
        with torch.no_grad(), torch.autocast("cuda", torch.bfloat16), torch.random.fork_rng(devices=[0]):
            torch.manual_seed(7)
            errors = [torch.stack(model.losses(average, batch, forget=0.0)) for batch in tests for _ in range(2)]
        if errors:
            mel, length = torch.stack(errors).mean(0).tolist()
            report(held_out_mel=round(mel, 4), held_out_length=round(length, 4))

    if start and step == 0:
        test()
    # The learning rate falls along a cosine. From nothing, training ends five eighths of the way down, at a third
    # of the full rate: with lower rates than that, the voice only memorised its recordings.
    way = 1 if start else 0.625
    first = {name: p.detach().clone() for name, p in voice.named_parameters()}
    total, since = torch.zeros(2, device="cuda"), time.time()
    while step < a.steps:
        rate = min(1, (step + 1) / WARM_UP) * (0.03 + 0.97 * 0.5 * (1 + math.cos(math.pi * way * step / a.steps)))
        for group, lr in zip([g for o in opts for g in o.param_groups], base):
            group["lr"] = lr * rate
        with torch.autocast("cuda", torch.bfloat16):
            mel_loss, length_loss = model.losses(voice, to_gpu(next(batches)))
        for o in opts:
            o.zero_grad(set_to_none=True)
        (mel_loss + 0.3 * length_loss).backward()
        torch.nn.utils.clip_grad_norm_(voice.parameters(), 2.0)
        for o in opts:
            o.step()
        step += 1
        with torch.no_grad():
            follow = 1 - min(0.9995, (step + 1) / (step + 20))
            torch._foreach_lerp_(list(average.parameters()), list(voice.parameters()), follow)
            total += torch.stack([mel_loss, length_loss])

        if first and step % 100 == 0:  # a wrong start can leave layers without any effect, and the losses don't tell
            asleep = [name for name, p in voice.named_parameters() if torch.equal(p, first[name])]
            assert not asleep, f"These don't learn: {asleep}"
            first = None
        if step % REPORT_EVERY == 0:
            mel, length = (total / REPORT_EVERY).tolist()
            now = time.time()
            report(mel=round(mel, 4), length=round(length, 4), steps_per_second=round(REPORT_EVERY / (now - since), 1))
            total.zero_()
            since = now
        if step % SAVE_EVERY == 0 and step < a.steps:
            save()
            test()
            since = time.time()
    save()
    test()


def to_gpu(batch):
    return {k: v.cuda(non_blocking=True) for k, v in batch.items()}


if __name__ == "__main__":
    main()
