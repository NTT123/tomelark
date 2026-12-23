"""Learns by itself which frames of a recording belong to which letter: a forced aligner.

The aligner of Shih et al. 2021 ("RAD-TTS") and Badlani et al. 2022 ("One TTS Alignment To Rule Them All"): text and
sound are turned into vectors, a frame belongs to the token whose vector is nearest, and the order of the text has to
be kept.
"""

import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F

from .audio import BANDS
from .text import GAP, ID, MARKS, START


class Convolution(nn.Module):
    def __init__(self, size, width):
        super().__init__()
        self.norm = nn.LayerNorm(size)
        self.conv = nn.Conv1d(size, size, width, padding=width // 2, padding_mode="replicate")

    def forward(self, x, mask):
        return x + F.gelu(self.conv(self.norm(x.transpose(1, 2)).transpose(1, 2) * mask)) * mask


class Aligner(nn.Module):
    def __init__(self, tokens, size=256, out=128):
        super().__init__()
        self.letter = nn.Embedding(tokens, size)
        self.text = nn.ModuleList([Convolution(size, 5) for _ in range(3)])
        self.text_out = nn.Conv1d(size, out, 1)
        self.mel_in = nn.Conv1d(BANDS, size, 3, padding=1, padding_mode="replicate")
        self.mel = nn.ModuleList([Convolution(size, 5) for _ in range(4)])
        self.mel_out = nn.Conv1d(size, out, 1)

    def forward(self, batch):
        """-> how well every frame fits every token, [batch, frames, tokens]"""
        ids, mel, hints = batch["ids"], batch["mel"], batch["hints"]
        token_mask = torch.arange(ids.shape[1], device=ids.device)[None] < batch["tokens"][:, None]
        frame_mask = torch.arange(mel.shape[1], device=ids.device)[None] < batch["frames"][:, None]
        x = self.letter(ids).transpose(1, 2) * token_mask[:, None]
        for block in self.text:
            x = block(x, token_mask[:, None])
        x = self.text_out(x).transpose(1, 2)
        # After its end a clip goes on with its last frame, so that the edge looks like any other silence.
        last = mel.gather(1, (batch["frames"] - 1)[:, None, None].expand(-1, 1, mel.shape[2]))
        y = self.mel_in(torch.where(frame_mask[..., None], mel, last).transpose(1, 2))
        for block in self.mel:
            y = block(y, 1)
        y = self.mel_out(y).transpose(1, 2)
        with torch.autocast("cuda", enabled=False):
            x, y = x.float(), y.float()
            distance = (y * y).sum(-1, keepdim=True) + (x * x).sum(-1)[:, None] - 2 * y @ x.transpose(1, 2)
            fit = -distance / x.shape[-1] ** 0.5 + self.nudge(ids, hints)
            return fit.masked_fill(~token_mask[:, None], -1e4)

    @staticmethod
    def nudge(ids, hints):
        """Silence belongs to the marks and pauses, voiced sound does not, and "_" is short unless there is a pause."""
        silent, voiced = hints[:, :, :1], hints[:, :, 1:]
        gap = (ids == ID[GAP])[:, None].float()
        mark = torch.isin(ids, torch.tensor([ID[START], *(ID[m] for m in MARKS)], device=ids.device))[:, None].float()
        return -4 * silent * (1 - gap - mark) - 4 * voiced * mark - 1.5 * (1 - silent) * gap


def hints_of(mel, f0):
    """[frames, 2]: how silent each frame is, 0 to 1, against the clip's own noise; and whether it has a pitch."""
    energy = np.log(np.exp(mel).mean(1) + 1e-7)
    low, high = np.percentile(energy, 3), np.percentile(energy, 95)
    silent = 1 / (1 + np.exp((energy - (low + 0.28 * (high - low))) / 0.25))
    return np.stack([silent, f0 > 0], 1).astype(np.float32)


def near_diagonal(batch, width):
    """Early in training text and sound are expected to go along at the same pace."""
    ids, mel = batch["ids"], batch["mel"]
    k = torch.arange(ids.shape[1], device=ids.device)[None, None] / batch["tokens"][:, None, None]
    t = torch.arange(mel.shape[1], device=ids.device)[None, :, None] / batch["frames"][:, None, None]
    return -((k - t) ** 2) / (2 * width**2)


def path_loss(log_p, batch, loose):
    """Minus the log of the summed probability of all paths through the text, per frame: the CTC loss (Graves 2006).

    Loose: a frame may also belong to no token, at a price. Training starts that way because it finds the words
    quickly; but it leaves pauses out, so later every frame has to belong to a token.
    """
    log_p = F.pad(log_p, (1, 0), value=-1.0).log_softmax(-1) if loose else F.pad(log_p, (1, 0), value=-1e3)
    n, _, k = log_p.shape
    target = torch.arange(1, k, device=log_p.device)[None].expand(n, -1)
    lengths = batch["frames"], batch["tokens"]
    loss = F.ctc_loss(log_p.transpose(0, 1), target, *lengths, reduction="none", zero_infinity=True)
    return (loss / batch["frames"]).mean()


@torch.no_grad()
def best_path(log_p, batch):
    """The most probable way through the text that visits every token (the Viterbi path) -> the frames and the summed
    log probability of each token."""
    n, frames, k = log_p.shape
    unreachable = torch.full((n, 1), -1e9, device=log_p.device)
    score = torch.full((n, k), -1e9, device=log_p.device)
    score[:, 0] = log_p[:, 0, 0]
    moved = torch.zeros(frames, n, k, dtype=torch.bool, device=log_p.device)
    for t in range(1, frames):
        from_before = torch.cat([unreachable, score[:, :-1]], 1)
        moved[t] = from_before > score
        score = torch.maximum(from_before, score) + log_p[:, t]
    # and back from the end
    moved, log_p = moved.cpu().numpy(), log_p.float().cpu().numpy()
    length, token = batch["frames"].cpu().numpy(), batch["tokens"].cpu().numpy() - 1
    durations, scores, row = np.zeros((n, k), np.int32), np.zeros((n, k)), np.arange(n)
    for t in range(frames - 1, -1, -1):
        inside = t < length
        durations[row, token] += inside
        scores[row, token] += np.where(inside, log_p[row, t, token], 0)
        token = token - (inside & moved[t, row, token])
    assert (token == 0).all()
    return durations, scores


def grow_pauses(ids, durations, silent):
    """Gives a pause all of its silence: marks and "_" grow over the quiet frames that were left with the letters
    beside them, which keep at least two frames."""
    end = np.cumsum(durations)
    start = end - durations
    quiet = silent > 0.5
    for k in range(len(ids)):
        if not ID[START] <= ids[k] <= ID["?"]:
            continue
        a, b = start[k], end[k]
        beside = (a > 0 and quiet[a - 1]) or (b < len(quiet) and quiet[b])
        if not quiet[a:b].any() and not beside:
            continue
        if k > 0:
            while a > start[k - 1] + 2 and quiet[a - 1]:
                a -= 1
            end[k - 1] = start[k] = a
        if k + 1 < len(ids):
            while b < end[k + 1] - 2 and quiet[b]:
                b += 1
            start[k + 1] = end[k] = b
    return end - start
