"""The vocoder, which turns a spectrogram into sound in one pass: Vocos (Siuzdak 2023,
https://github.com/gemelo-ai/vocos).

It is used as published, trained on many voices. This is the same network, written out so that it can go to the phone.
Copyright (c) 2023 Charactr Inc., under the same MIT licence as this project.
"""

import torch
import torch.nn as nn
import torch.nn.functional as F

from .audio import BANDS, HOP

URL = "https://huggingface.co/charactr/vocos-mel-24khz/resolve/main/pytorch_model.bin"  # 54 MB
WINDOW = 1024
BINS = WINDOW // 2 + 1


class Block(nn.Module):
    def __init__(self, size, inner):
        super().__init__()
        self.dwconv = nn.Conv1d(size, size, 7, padding=3, groups=size)
        self.norm = nn.LayerNorm(size, eps=1e-6)
        self.pwconv1, self.pwconv2 = nn.Linear(size, inner), nn.Linear(inner, size)
        self.gamma = nn.Parameter(torch.ones(size))

    def forward(self, x):
        h = self.pwconv1(self.norm(self.dwconv(x).transpose(1, 2)))
        return x + (self.gamma * self.pwconv2(F.gelu(h, approximate="tanh"))).transpose(1, 2)


class Vocos(nn.Module):
    def __init__(self, size=512, inner=1536, layers=8):
        super().__init__()
        self.embed = nn.Conv1d(BANDS, size, 7, padding=3)
        self.norm = nn.LayerNorm(size, eps=1e-6)
        self.convnext = nn.ModuleList([Block(size, inner) for _ in range(layers)])
        self.final_layer_norm = nn.LayerNorm(size, eps=1e-6)
        self.out = nn.Linear(size, 2 * BINS)
        self.register_buffer("window", torch.hann_window(WINDOW), persistent=False)

    def spectrum(self, mel, mask=1.0):
        """[1, frames, 100] -> [1, frames, 1026]: the log-magnitudes of 513 frequencies, then their phases"""
        x = self.norm(self.embed(mel.transpose(1, 2)).transpose(1, 2)).transpose(1, 2) * mask
        for block in self.convnext:
            x = block(x) * mask
        return self.out(self.final_layer_norm(x.transpose(1, 2)))

    def sound(self, spectrum):
        """-> [samples], 256 for every frame but the last"""
        magnitude, phase = spectrum[0].T.float().chunk(2)
        waves = torch.polar(magnitude.exp().clamp(max=100), phase)
        return torch.istft(waves, WINDOW, HOP, WINDOW, self.window, center=True)

    def forward(self, mel):
        """[frames, 100] -> [samples]"""
        return self.sound(self.spectrum(mel[None]))


def load(device="cpu"):
    """The published network. It is downloaded the first time and kept in ~/.cache/torch."""
    published = torch.hub.load_state_dict_from_url(
        URL, map_location="cpu", file_name="vocos-mel-24khz.bin", weights_only=True
    )
    skip = ("feature_extractor", "head.istft")
    weights = {
        k.replace("backbone.", "").replace("head.", ""): v for k, v in published.items() if not k.startswith(skip)
    }
    vocos = Vocos()
    vocos.load_state_dict(weights)
    return vocos.eval().to(device)
