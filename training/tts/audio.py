"""The spectrogram (the same one the Vocos sound generator was trained on) and a simple pitch tracker."""

import math
from functools import cache

import soundfile
import torch
import torch.nn.functional as F
import torchaudio

RATE = 24000  # samples per second
HOP = 256  # samples per frame, so there are 93.75 frames per second
BANDS = 100
FRAMES_PER_SECOND = RATE / HOP
DB = 20 / math.log(10)  # the spectrogram holds natural logarithms; times this they are decibels


def load(path):
    """A sound file (wav, flac, mp3 or ogg) -> [samples], one channel, 24 kHz."""
    try:
        sound, rate = soundfile.read(path, dtype="float32", always_2d=True)
    except soundfile.LibsndfileError as problem:
        raise SystemExit(f"{path} can't be read. Turn it into wav or flac first, for example with ffmpeg.") from problem
    return torchaudio.functional.resample(torch.from_numpy(sound).mean(1), rate, RATE)


@cache
def mel_transform(device):
    mel = torchaudio.transforms.MelSpectrogram(RATE, 1024, hop_length=HOP, n_mels=BANDS, center=True, power=1)
    return mel.to(device)


def spectrogram(sound):
    """[batch, samples] -> [batch, 100, samples // 256 + 1], the natural logarithm of the magnitude in each band"""
    return mel_transform(sound.device)(sound).clamp(min=1e-7).log()


def pitch(sound, lowest=60.0, highest=420.0, window=1024, threshold=0.6):
    """[samples] -> pitch in Hz for every frame, 0 where the sound has none.

    By autocorrelation: for each frame, the lag at which the sound looks most like itself. Longer lags pay a small
    price, which avoids octave errors, and a median over five frames removes single mistakes.
    """
    short, long = int(RATE / highest), int(RATE / lowest)
    spectrum = torch.fft.rfft(sound)  # hiss is not a pitch: keep what is below about 900 Hz
    hz = torch.arange(len(spectrum)) * RATE / len(sound)
    sound = torch.fft.irfft(spectrum / (1 + (hz / 900) ** 8), len(sound))

    pad = (window + long) // 2
    frames = F.pad(sound, (pad, pad)).unfold(0, window + long, HOP)
    frames = frames - frames.mean(1, keepdim=True)
    size = 1 << math.ceil(math.log2(2 * window + long))
    start, whole = torch.fft.rfft(frames[:, :window], size), torch.fft.rfft(frames, size)
    likeness = torch.fft.irfft(start.conj() * whole, size)[:, : long + 1]
    energy = torch.cumsum(F.pad(frames * frames, (1, 0)), 1)
    first = energy[:, window : window + 1] - energy[:, :1]
    lagged = energy[:, window : window + long + 1] - energy[:, : long + 1]
    likeness = likeness / torch.sqrt(first * lagged + 1e-6)

    price = 0.12 * torch.arange(short, long + 1) / long
    lag = (likeness[:, short:] - price).argmax(1) + short
    best = likeness.gather(1, lag[:, None])[:, 0]
    lag = lag.clamp(1, long - 1)
    before, here, after = (likeness.gather(1, (lag + d)[:, None])[:, 0] for d in (-1, 0, 1))
    shift = (0.5 * (before - after) / (before - 2 * here + after - 1e-9)).clamp(-0.5, 0.5)  # between two lags
    hz = torch.where((best > threshold) & (first[:, 0] > 5e-3), RATE / (lag + shift), 0.0)
    return F.pad(hz, (2, 2)).unfold(0, 5, 1).median(1).values
