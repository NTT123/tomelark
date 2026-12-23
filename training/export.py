"""Step 4: put the voice into the app.

    uv run export.py VOICE.pt --name "My voice" [--session NAME]

Writes the voice into App/Voice/Model, as voice.json and three Core ML models, and examples for the app's tests:

    VoiceText    the tokens of a sentence -> the length and the vector of each
    VoiceMel     one of the passes that make the spectrogram
    VoiceSound   the spectrogram -> the spectrum of every frame, from which the app makes the sound

A voice with a dictionary also gets pronunciations.txt, sorted, so that the app finds a word without reading all of it.
CREDITS.txt holds the credits of the voice, see prepare.py, and the licence of Vocos. The app shows it in the settings.

Core ML is fast only with fixed sizes. So every model holds the same network for several lengths, as functions named
n128, n256 and so on, with its numbers stored once. This needs iOS 18. The app takes the next larger one and masks the
rest.
"""

import argparse
import json
import logging
import random
import re
import shutil
import tempfile
import warnings
import zlib
from pathlib import Path

import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F

from speak import Speaker
from tts import model
from tts.audio import BANDS

# Core ML Tools warns at length that it can't run models on Linux and doesn't know this PyTorch. Neither matters here.
logging.getLogger("coremltools").setLevel(logging.ERROR)
warnings.filterwarnings("ignore")
import coremltools as ct  # noqa: E402

TOKENS = (128, 256, 384, 512, 768)
FRAMES = (512, 768, 1024, 1280, 1536, 2048, 2560, 3072, 4096)


def attention(q, k, v, attn_mask, dropout_p):
    """Written out, because Core ML's own attention is half as fast on the processor."""
    return (q @ k.transpose(-1, -2) * q.shape[-1] ** -0.5).masked_fill(~attn_mask, -1e4).softmax(-1) @ v


class Table(nn.Module):
    """Stands in for model.TimeStyle: what it says in every pass, worked out beforehand."""

    def __init__(self, time_style, style, passes):
        super().__init__()
        rows = [time_style(torch.tensor([i / passes]), style) for i in range(passes)]
        self.register_buffer("time", torch.cat([time for time, _ in rows]).detach())
        self.register_buffer("condition", torch.cat([condition.flatten(1) for _, condition in rows]).detach())

    def forward(self, which, _):
        return which @ self.time, (which @ self.condition).view(1, 6, -1)


class TextPart(nn.Module):
    def __init__(self, voice, style, passes):
        super().__init__()
        self.voice, self.passes = voice, passes
        self.register_buffer("style", style)
        self.register_buffer("which", torch.eye(passes))

    def forward(self, ids, mask, x):
        """All are [1, tokens]; x is noise, which the passes turn into the lengths."""
        mask = mask > 0.5
        text = self.voice.text(ids, self.style, mask)
        for i in range(self.passes):
            x = x + self.voice.length(x, self.which[i : i + 1], text, self.style, mask) / self.passes
        return x, self.voice.to_frames(text)


class MelPart(nn.Module):
    def __init__(self, voice, style, passes):
        super().__init__()
        self.voice, self.passes = voice, passes
        self.register_buffer("style", style)

    def forward(self, x, text, place, mask, which):
        """x, text and place are [1, frames, ...]; which has a 1 for this pass -> x after this pass"""
        per_frame = text + self.voice.place(place)
        return x + self.voice.mel(x, which, per_frame, self.style, mask > 0.5) / self.passes


class SoundPart(nn.Module):
    def __init__(self, vocoder, mean, std):
        super().__init__()
        self.vocoder = vocoder
        self.register_buffer("mean", mean)
        self.register_buffer("std", std)

    def forward(self, x, mask):
        return self.vocoder.spectrum((x * self.std + self.mean) * mask[..., None], mask[:, None])


def convert(part, path, sizes, inputs, outputs):
    """Saves `part` for all sizes as one model, in 16-bit numbers. inputs(size) -> {name: example}"""
    whole = ct.utils.MultiFunctionDescriptor()
    with tempfile.TemporaryDirectory() as folder:
        for size in sizes:
            examples = inputs(size)
            traced = torch.jit.trace(part.eval(), tuple(examples.values()))
            kinds = {name: np.float16 if x.is_floating_point() else np.int32 for name, x in examples.items()}
            ct.convert(
                traced,
                inputs=[ct.TensorType(name, x.shape, dtype=kinds[name]) for name, x in examples.items()],
                outputs=[ct.TensorType(name, dtype=np.float16) for name in outputs],
                minimum_deployment_target=ct.target.iOS18,
                compute_precision=ct.precision.FLOAT16,
                skip_model_load=True,
            ).save(f"{folder}/{size}.mlpackage")
            whole.add_function(f"{folder}/{size}.mlpackage", src_function_name="main", target_function_name=f"n{size}")
        whole.default_function_name = f"n{sizes[0]}"
        shutil.rmtree(path, ignore_errors=True)
        ct.utils.save_multifunction(whole, str(path))
    print("written:", path)


def nonsense(letters, rng, words, between):
    """Random letters, with one of `between` after each word."""
    return "".join("".join(rng.choices(letters, k=rng.randint(1, 9))) + rng.choice(between) for _ in range(words))


def write_text_examples(tokenizer, path):
    """Texts and their tokens. App/Voice/Tokenizer.swift must give the same ones as tts/text.py."""
    rng, rows, known = random.Random(1), [], sorted(tokenizer.words)
    odd = ", . ... ! ? - ; : … ?! “ ” ( ) — ' ’ 天地 ß ñ é ö Ω ² _ 👋🏽 a.b x-y o'clock d’Or café Zoë’s".split()
    odd += "؟ ، । Cæsar Œuvre Smørrebrød ŁÓDŹ ﬁnd Ａ".split()
    between = [" "] * 40 + odd + [f"{x} " for x in odd] + [f" {x}" for x in odd] + [f" {x} " for x in odd]
    for i in range(200):
        text = nonsense(tokenizer.letters, rng, rng.randint(1, 20), between)
        text += " ".join(rng.choice(known) + rng.choice(["", "", "'s", "’s", ","]) for _ in range(5 if known else 0))
        text = [text, text.upper(), text.title()][i % 3]
        rows.append(json.dumps(dict(text=text, ids=tokenizer.encode(text)), ensure_ascii=False))
    path.write_text("[\n" + ",\n".join(rows) + "\n]\n", encoding="utf-8")


def write_sound_example(speaker, folder, options):
    """What the voice makes of one sentence from given random numbers. The app must arrive at the same."""
    text = nonsense(speaker.tokenizer.letters, random.Random(2), 24, [" "] * 5 + [", "]) + "."
    ids = speaker.tokenizer.encode(text)
    generator = torch.Generator().manual_seed(5)
    noise = torch.randn(TOKENS[-1], generator=generator), torch.randn(FRAMES[-1], BANDS, generator=generator)
    mel, lengths = model.generate(speaker.voice, ids, speaker.style, noise=noise, **options)
    numbers = dict(
        lengthNoise=noise[0][: len(lengths)] * options["length_temperature"],
        lengths=lengths,
        melNoise=noise[1][: len(mel)] * options["temperature"],
        mel=mel,
        samples=speaker.say(text, noise=noise, **options),
    )
    (folder / "text.txt").write_text(text, encoding="utf-8")
    for name, x in numbers.items():
        x.numpy().astype("<f4").tofile(folder / f"{name}.f32")


def write_credits(own, path):
    """own: those of the voice. The licence of this project is also that of Vocos, with another name in it."""
    vocos = "VoiceSound, its last step, is Vocos by Hubert Siuzdak, https://github.com/gemelo-ai/vocos, licence:"
    mit = (Path(__file__).parent.parent / "LICENSE").read_text(encoding="utf-8")
    mit = re.sub(r"Copyright .*", "Copyright (c) 2023 Charactr Inc.", mit)
    path.write_text(f"{own}\n\n{vocos}\n\n{mit}", encoding="utf-8")


@torch.no_grad()
def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("voice")
    ap.add_argument("--name", required=True, help="what the app calls it")
    ap.add_argument("--session", help="speak in the sound of this recording session, not the most typical one")
    ap.add_argument("--app", type=Path, default=Path(__file__).parent.parent, help="the folder of the Xcode project")
    ap.add_argument("--passes", type=int, default=8)
    ap.add_argument("--temperature", type=float, default=0.8)
    ap.add_argument("--length-temperature", type=float, default=0.6)
    a = ap.parse_args()
    out = a.app / "App" / "Voice" / "Model"
    out.mkdir(parents=True, exist_ok=True)

    speaker = Speaker(a.voice, a.session, device="cpu")
    voice, style = speaker.voice, speaker.style
    options = dict(passes=a.passes, temperature=a.temperature, length_temperature=a.length_temperature)
    examples = a.app / "Tests" / "Fixtures" / "voice"
    examples.mkdir(parents=True, exist_ok=True)
    write_sound_example(speaker, examples, options)
    write_text_examples(speaker.tokenizer, examples / "texts.json")

    F.scaled_dot_product_attention = attention
    voice.length.time = Table(voice.length.time, style, a.passes)
    voice.mel.time = Table(voice.mel.time, style, a.passes)

    def text_inputs(n):
        whole = torch.ones(1, n, dtype=torch.int32)
        return dict(ids=whole, mask=torch.ones(1, n), noise=torch.randn(1, n))

    def mel_inputs(n):
        first = F.one_hot(torch.tensor([0]), a.passes).float()
        size = voice.to_frames.out_features
        numbers = dict(mel=torch.randn(1, n, BANDS), text=torch.randn(1, n, size), place=torch.rand(1, n, 4))
        return numbers | {"mask": torch.ones(1, n), "pass": first}

    def sound_inputs(n):
        return dict(mel=torch.randn(1, n, BANDS), mask=torch.ones(1, n))

    text = TextPart(voice, style, a.passes)
    mel = MelPart(voice, style, a.passes)
    sound = SoundPart(speaker.vocoder, speaker.mean, speaker.std)
    convert(text, out / "VoiceText.mlpackage", TOKENS, text_inputs, ["lengths", "vectors"])
    convert(mel, out / "VoiceMel.mlpackage", FRAMES, mel_inputs, ["next"])
    convert(sound, out / "VoiceSound.mlpackage", FRAMES, sound_inputs, ["spectrum"])

    # The names are those of VoiceEngine.Info in the app.
    about = dict(name=a.name, passes=a.passes, temperature=a.temperature, lengthTemperature=a.length_temperature)
    about |= speaker.tokenizer.about()
    lines = sorted(" ".join([word, *sounds]).encode() for word, sounds in about.pop("words").items())
    (out / "pronunciations.txt").unlink(missing_ok=True)
    if lines:
        (out / "pronunciations.txt").write_bytes(b"\n".join(lines))
    about |= dict(logLengthMean=model.LOG_LENGTH_MEAN, logLengthStd=model.LOG_LENGTH_STD)
    about |= dict(tokenSizes=TOKENS, frameSizes=FRAMES)
    # The app keeps finished sentences on disk. This number tells it when they no longer fit.
    check = zlib.crc32(json.dumps(about).encode() + b"".join(lines))
    for x in [style, *voice.state_dict().values(), *speaker.vocoder.state_dict().values()]:
        check = zlib.crc32(x.contiguous().numpy().tobytes(), check)
    about["version"] = check
    (out / "voice.json").write_text(json.dumps(about, ensure_ascii=False), encoding="utf-8")
    write_credits(speaker.about.credits or a.name, out / "CREDITS.txt")
    print("written:", out / "voice.json")
    print("Now copy App/Voice/Model and Tests/Fixtures/voice to the same places on the Mac, and build the app there.")


if __name__ == "__main__":
    main()
