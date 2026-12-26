"""The voice: a whole sentence at once, in three steps.

    text      tokens -> a vector for each
    lengths   how many frames each token lasts                     (flow matching, 8 passes)
    mel       the spectrogram, given the text and the lengths      (flow matching, 8 passes)

Flow matching (Lipman et al. 2023; for speech: Matcha-TTS, F5-TTS) starts from random numbers and moves them a little
towards real speech in every pass, so the voice has natural variety without a frame-by-frame loop. The sizes are
chosen for a phone: the heavy layers work on groups of four frames, 23 a second.

The model is also told which recording session a clip comes from, and how it is spoken: four "dials" for loudness,
pitch, pitch range and pace, where 0 is the average of the session and 1 a usual variation. While speaking, session and
dials stay the same for every sentence, which keeps the voice steady.

The app does what `generate` does in App/Voice/VoiceEngine.swift. GROUP, LEAD, TAIL, `spread` and `from_flow` have to be
the same there.
"""

import math
from types import SimpleNamespace

import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F

from .audio import BANDS

GROUP = 4  # frames per step of the heavy layers
PASSES = 8  # how many steps both flows take while speaking
DIALS = 4
STEADY = (0.0, -0.7, -1.4, 0.2)  # how they are set while speaking: a little lower and calmer than the average
LEAD, TAIL = 6, 34  # frames of silence before and after a sentence, at most
LOG_LENGTH_MEAN, LOG_LENGTH_STD = 1.6, 0.8  # of log(frames + 0.5): a token lasts about five frames
SIZES = dict(
    text_size=256, text_layers=6,
    length_size=192, length_layers=3,
    mel_size=448, mel_layers=8, frame_size=192,
    text_per_frame=128, style_size=64, dropout=0.05,
)  # fmt: skip


# --- layers ---


def gelu(x):
    return F.gelu(x, approximate="tanh")


def rotate(x, base=10000.0):
    """Rotary position embedding (Su et al. 2021). x: [batch, heads, time, size]"""
    time, size = x.shape[2], x.shape[3]
    speeds = base ** (-torch.arange(0, size, 2, device=x.device, dtype=torch.float32) / size)
    angle = torch.arange(time, device=x.device, dtype=torch.float32)[:, None] * speeds
    cos, sin = angle.cos().to(x.dtype), angle.sin().to(x.dtype)
    a, b = x[..., : size // 2], x[..., size // 2 :]
    return torch.cat([a * cos - b * sin, a * sin + b * cos], -1)


def start_at_zero(*layers):
    """A layer whose output starts at zero leaves its block out at first, which makes training calmer."""
    for layer in layers:
        nn.init.zeros_(layer.weight)
        nn.init.zeros_(layer.bias)


class Block(nn.Module):
    """Attention over the whole sentence, a short convolution, then a feed-forward layer. With `conditioned`, attention
    and feed-forward are also shifted and scaled by the time and the style (as in DiT, Peebles & Xie 2023). `TimeStyle`
    works that out for all blocks together, and `own` is what this one adds to it.

    At first a block does nothing, because the last weights of its layers start at zero. The factors behind them have to
    start at one: if both were zero, neither would ever learn."""

    def __init__(self, size, wider, width, conditioned=False, dropout=0.0):
        super().__init__()
        self.heads, self.dropout = size // 64, dropout
        self.norm1 = nn.LayerNorm(size, elementwise_affine=not conditioned)
        self.qkv = nn.Linear(size, 3 * size, bias=False)
        self.proj = nn.Linear(size, size)
        self.conv = nn.Conv1d(size, size, width, padding=width // 2, groups=size)
        self.norm2 = nn.LayerNorm(size, elementwise_affine=not conditioned)
        self.up, self.down = nn.Linear(size, wider * size), nn.Linear(wider * size, size)
        start_at_zero(self.proj, self.conv, self.down)
        no_change = torch.tensor([0.0, 0, 1, 0, 0, 1])[:, None]  # shift, scale and factor, twice
        self.own = nn.Parameter(no_change.repeat(1, size)) if conditioned else None

    def forward(self, x, mask, attend, condition=None):
        """x [batch, time, size], mask [batch, time, 1], attend [batch, 1, 1, time], condition [batch, 6, size]"""
        shift1 = scale1 = shift2 = scale2 = 0.0
        gate1 = gate2 = 1.0
        if condition is not None:
            shift1, scale1, gate1, shift2, scale2, gate2 = (condition + self.own).unsqueeze(2).unbind(1)
        batch, time, size = x.shape
        h = self.norm1(x) * (1 + scale1) + shift1
        q, k, v = self.qkv(h).view(batch, time, 3, self.heads, size // self.heads).permute(2, 0, 3, 1, 4)
        dropout = self.dropout if self.training else 0.0
        h = F.scaled_dot_product_attention(rotate(q), rotate(k), v, attn_mask=attend, dropout_p=dropout)
        h = self.proj(h.transpose(1, 2).reshape(batch, time, size))
        x = x + gate1 * F.dropout(h, dropout) * mask
        x = x + self.conv((x * mask).transpose(1, 2)).transpose(1, 2)
        h = self.norm2(x) * (1 + scale2) + shift2
        return x + gate2 * F.dropout(self.down(gelu(self.up(h))), dropout) * mask


class ConvNext(nn.Module):
    """A convolution over time and a feed-forward layer, for single frames (Liu et al. 2022)."""

    def __init__(self, size, wider=3, width=7):
        super().__init__()
        self.conv = nn.Conv1d(size, size, width, padding=width // 2, groups=size)
        self.norm = nn.LayerNorm(size)
        self.up, self.down = nn.Linear(size, wider * size), nn.Linear(wider * size, size)
        start_at_zero(self.down)

    def forward(self, x, mask):
        h = self.conv((x * mask).transpose(1, 2)).transpose(1, 2)
        return x + self.down(gelu(self.up(self.norm(h)))) * mask


class TimeStyle(nn.Module):
    """The time of the pass and the style -> what every conditioned block adds its own values to."""

    def __init__(self, size, style):
        super().__init__()
        self.size = size
        self.a, self.b, self.style = nn.Linear(128, size), nn.Linear(size, size), nn.Linear(style, size)
        self.out = nn.Linear(size, 6 * size)
        start_at_zero(self.out)

    def forward(self, t, style):
        speeds = torch.exp(-math.log(1e4) * torch.arange(64, device=t.device) / 64)
        waves = 1000 * t[:, None].float() * speeds
        h = self.b(F.silu(self.a(torch.cat([waves.cos(), waves.sin()], -1).to(self.a.weight.dtype))))
        h = F.silu(h + self.style(style))
        return h, self.out(h).view(-1, 6, self.size)


class Final(nn.Module):
    def __init__(self, size, out):
        super().__init__()
        self.norm = nn.LayerNorm(size, elementwise_affine=False)
        self.ada, self.out = nn.Linear(size, 2 * size), nn.Linear(size, out)
        start_at_zero(self.ada)

    def forward(self, x, time):
        shift, scale = self.ada(time).unsqueeze(1).chunk(2, -1)
        return self.out(self.norm(x) * (1 + scale) + shift)


# --- the three parts ---


class TextEncoder(nn.Module):
    def __init__(self, tokens, size, layers, style, dropout):
        super().__init__()
        self.letter = nn.Embedding(tokens, size)
        nn.init.normal_(self.letter.weight, std=0.3)
        self.style = nn.Linear(style, size)
        self.blocks = nn.ModuleList([Block(size, 4, 5, dropout=dropout) for _ in range(layers)])
        self.norm = nn.LayerNorm(size)

    def forward(self, ids, style, mask):
        m = mask[..., None].float()
        x = (self.letter(ids) + self.style(style)[:, None]) * m
        for block in self.blocks:
            x = block(x, m, mask[:, None, None])
        return self.norm(x) * m


class LengthFlow(nn.Module):
    """One number per token: the logarithm of its length."""

    def __init__(self, text, size, layers, style):
        super().__init__()
        self.inp, self.text = nn.Linear(1, size), nn.Linear(text, size)
        self.time = TimeStyle(size, style)
        self.blocks = nn.ModuleList([Block(size, 3, 5, conditioned=True) for _ in range(layers)])
        self.final = Final(size, 1)

    def forward(self, x, t, text, style, mask):
        """x [batch, tokens] at time t -> which way to move it"""
        m = mask[..., None].float()
        time, condition = self.time(t, style)
        h = (self.inp(x[..., None]) + self.text(text)) * m
        for block in self.blocks:
            h = block(h, m, mask[:, None, None], condition)
        return self.final(h, time)[..., 0] * mask


class MelFlow(nn.Module):
    """The spectrogram: light layers on single frames around heavy ones on groups of four."""

    def __init__(self, text, size, layers, frame_size, style):
        super().__init__()
        self.inp, self.cond = nn.Linear(BANDS, frame_size), nn.Linear(text, frame_size)
        self.pre = nn.ModuleList([ConvNext(frame_size)])
        self.down = nn.Linear(GROUP * frame_size, size)
        self.time = TimeStyle(size, style)
        self.blocks = nn.ModuleList([Block(size, 3, 7, conditioned=True) for _ in range(layers)])
        self.final = Final(size, GROUP * frame_size)
        self.post = nn.ModuleList([ConvNext(frame_size) for _ in range(2)])
        self.norm, self.out = nn.LayerNorm(frame_size), nn.Linear(frame_size, BANDS)
        start_at_zero(self.out)

    def forward(self, x, t, text, style, mask):
        """x [batch, frames, 100] at time t, text [batch, frames, size] -> which way to move x. frames % 4 must be 0."""
        batch, frames, _ = x.shape
        m = mask[..., None].float()
        h = (self.inp(x) + self.cond(text)) * m
        for block in self.pre:
            h = block(h, m)
        groups = mask[:, ::GROUP]
        gm = groups[..., None].float()
        y = self.down(h.reshape(batch, frames // GROUP, -1)) * gm
        time, condition = self.time(t, style)
        for block in self.blocks:
            y = block(y, gm, groups[:, None, None], condition)
        h = h + self.final(y, time).reshape(batch, frames, -1) * m
        for block in self.post:
            h = block(h, m)
        return self.out(self.norm(h)) * m


class Voice(nn.Module):
    def __init__(self, sessions, tokens, **sizes):
        """sessions, tokens: how many there are"""
        super().__init__()
        self.args = dict(sessions=sessions, tokens=tokens, **(SIZES | sizes))
        s = SimpleNamespace(**self.args)
        self.any_session = sessions  # the row after the last session stands for "any of them"
        self.session = nn.Embedding(sessions + 1, s.style_size)
        nn.init.normal_(self.session.weight, std=0.1)
        self.dials = nn.Linear(2 * DIALS, s.style_size)
        self.text = TextEncoder(tokens, s.text_size, s.text_layers, s.style_size, s.dropout)
        self.to_frames = nn.Linear(s.text_size, s.text_per_frame)
        self.place = nn.Linear(4, s.text_per_frame)
        self.length = LengthFlow(s.text_size, s.length_size, s.length_layers, s.style_size)
        self.mel = MelFlow(s.text_per_frame, s.mel_size, s.mel_layers, s.frame_size, s.style_size)

    def style(self, session, dials, known):
        """session [batch], dials [batch, 4] of about -2 to 2, known [batch, 4] with 1 where a dial is given"""
        return self.session(session) + self.dials(torch.cat([dials * known, known], -1))

    def steady_style(self, session):
        """The one style that all sentences are spoken in: the sound of one session, and the dials set for good."""
        dials = torch.tensor([STEADY], device=self.session.weight.device)
        return self.style(torch.tensor([session], device=dials.device), dials, torch.ones_like(dials)).detach()

    def spread(self, text, lengths, frames):
        """Every frame gets the vector of its token, and where in the token it lies."""
        count = torch.arange(frames, device=text.device)[None].expand(len(text), -1)
        end = lengths.cumsum(1)
        token = torch.searchsorted(end, count.contiguous(), right=True).clamp(max=text.shape[1] - 1)
        length = lengths.gather(1, token).float()
        i = count - (end - lengths).gather(1, token)
        place = [(i + 0.5) / length.clamp(min=1), (i.float() / 10).clamp(max=3), ((length - 1 - i) / 10).clamp(0, 3)]
        place = torch.stack([*place, length.clamp(min=1).log() / 3], -1)
        vectors = self.to_frames(text)
        own = vectors.gather(1, token[..., None].expand(-1, -1, vectors.shape[-1]))
        return own + self.place(place.to(vectors.dtype))


def to_flow(lengths):
    return ((lengths.float() + 0.5).log() - LOG_LENGTH_MEAN) / LOG_LENGTH_STD


def from_flow(x):
    return (x * LOG_LENGTH_STD + LOG_LENGTH_MEAN).exp() - 0.5


# --- training ---


def random_times(n, device):
    """Mostly the middle of the way, some of everywhere."""
    middle = torch.sigmoid(torch.randn(n, device=device))
    return torch.where(torch.rand(n, device=device) < 0.2, torch.rand(n, device=device), middle)


def speaking_times(n, device):
    """The eight times at which the voice paints while it speaks, all equally often. It never has to know the others."""
    return ((torch.randperm(n, device=device) + torch.randint(PASSES, (1,), device=device)) % PASSES) / PASSES


def losses(voice, batch, forget=0.05):
    """How far off the two flows are -> (spectrogram, lengths).

    The batch has ids, lengths and token_mask [batch, tokens], mel [batch, frames, 100], frame_mask, session,
    dials. Now and then the session or a dial is hidden, so that the voice can also speak without them."""
    n, device = len(batch["ids"]), batch["ids"].device
    session = torch.where(torch.rand(n, device=device) < forget, voice.any_session, batch["session"])
    any_known, each_known = torch.rand(n, 1, device=device) >= forget, torch.rand(n, DIALS, device=device) >= forget
    style = voice.style(session, batch["dials"], (any_known & each_known).float())
    text = voice.text(batch["ids"], style, batch["token_mask"])

    # lengths; the text encoder learns from them too, but gently
    goal = to_flow(batch["lengths"])
    noise, t = torch.randn_like(goal), random_times(n, device)
    gentle = 0.1 * text + 0.9 * text.detach()
    move = voice.length(torch.lerp(noise, goal, t[:, None]), t, gentle, style, batch["token_mask"])
    mask = batch["token_mask"].float()
    length_loss = ((move - (goal - noise)) ** 2 * mask).sum() / mask.sum()

    # spectrogram
    per_frame = voice.spread(text, batch["lengths"], batch["mel"].shape[1])
    goal = batch["mel"]
    noise, t = torch.randn_like(goal), speaking_times(n, device)
    move = voice.mel(torch.lerp(noise, goal, t[:, None, None]), t, per_frame, style, batch["frame_mask"])
    mask = batch["frame_mask"].float()
    mel_loss = (((move - (goal - noise)) ** 2).mean(-1) * mask).sum() / mask.sum()
    return mel_loss, length_loss


# --- speaking ---


@torch.no_grad()
def generate(voice, ids, style, temperature=0.8, length_temperature=0.6, seed=0, lengths=None, noise=None):
    """One sentence -> (its spectrogram [frames, 100], the frames of every token).

    temperature: how much variety; 0 would always give the same flat average. lengths, noise: given from outside instead
    of made here, for comparisons."""
    device = style.device
    ids = torch.as_tensor(list(ids), device=device)[None]
    generator = torch.Generator(device).manual_seed(seed)

    def random(which, *shape):
        return noise[which][: shape[0]].to(device) if noise else torch.randn(*shape, device=device, generator=generator)

    def flow(x, move):
        for i in range(PASSES):
            x = x + move(x, torch.full((1,), i / PASSES, device=device)) / PASSES
        return x

    mask = torch.ones_like(ids, dtype=torch.bool)
    text = voice.text(ids, style, mask)
    start = random(0, ids.shape[1])[None] * length_temperature
    if lengths is None:
        x = flow(start, lambda x, t: voice.length(x, t, text, style, mask))
        lengths = from_flow(x).round().clamp(min=1).long()
        lengths[0, 0].clamp_(max=LEAD)
        lengths[0, -1].clamp_(max=TAIL)
    else:
        lengths = torch.as_tensor(lengths, device=device)[None].clone()
    lengths[0, -1] += -lengths.sum() % GROUP

    frames = int(lengths.sum())
    mask = torch.ones(1, frames, dtype=torch.bool, device=device)
    per_frame = voice.spread(text, lengths, frames)
    start = random(1, frames, BANDS)[None] * temperature
    mel = flow(start, lambda x, t: voice.mel(x, t, per_frame, style, mask))
    return mel[0], lengths[0]


# --- files ---


def save(voice, path, **about):
    """A finished voice, in 16-bit numbers. about: its letters, sessions, mean and std of the spectrogram, ..."""
    weights = {k: v.detach().cpu().half() for k, v in voice.state_dict().items()}
    about = {k: torch.from_numpy(v) if isinstance(v, np.ndarray) else v for k, v in about.items()}
    torch.save(dict(args=voice.args, weights=weights, **about), path)


def load(path, device="cpu"):
    """-> (voice, what was saved about it)"""
    about = torch.load(path, map_location="cpu", weights_only=True)  # never runs code from a stranger's file
    voice = Voice(**about.pop("args"))
    weights = about.pop("weights")
    weights.pop("no_text", None)  # in voices of version 1.0
    voice.load_state_dict({k: v.float() for k, v in weights.items()})
    return voice.eval().to(device), SimpleNamespace(**about)
