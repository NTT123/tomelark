"""Let a voice speak, on any computer.

    uv run speak.py VOICE.pt "What it should say, with numbers as words." out.wav [--session NAME]

Without a text it reads lines from the keyboard. It speaks in the sound of one recording session: the most typical
one, or another one with --session.
"""

import argparse

import soundfile
import torch

from tts import audio, model, vocoder
from tts.text import Tokenizer


class Speaker:
    def __init__(self, path, session=None, device=None):
        self.device = device or ("cuda" if torch.cuda.is_available() else "cpu")
        self.voice, self.about = model.load(path, self.device)
        self.tokenizer = Tokenizer(**self.about.letters)
        self.vocoder = vocoder.load(self.device)
        self.mean, self.std = (torch.as_tensor(x, device=self.device) for x in (self.about.mean, self.about.std))
        names, session = self.about.sessions, session or self.about.session
        if session not in names:
            raise SystemExit(f"This voice has no session {session!r}. It has {len(names)}: {', '.join(names[:200])}")
        self.style = self.voice.steady_style(names.index(session))

    @torch.no_grad()
    def make(self, text, **options):
        """-> ([samples], tokens, their lengths). For the options see model.generate."""
        ids = self.tokenizer.encode(text)
        mel, lengths = model.generate(self.voice, ids, self.style, **options)
        return self.vocoder(mel * self.std + self.mean).cpu(), ids, lengths.tolist()

    def say(self, text, **options):
        return self.make(text, **options)[0]


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("voice")
    ap.add_argument("text", nargs="?")
    ap.add_argument("out", nargs="?", default="out.wav")
    ap.add_argument("--session")
    a = ap.parse_args()
    speaker = Speaker(a.voice, a.session)
    text = a.text or input("text: ")
    while text:
        if any(c.isdigit() for c in text):
            print("Digits are left out. Write numbers as words; in the app, SpokenText does that.")
        soundfile.write(a.out, speaker.say(text).numpy(), audio.RATE)
        print("written to", a.out)
        text = "" if a.text else input("text: ")


if __name__ == "__main__":
    main()
