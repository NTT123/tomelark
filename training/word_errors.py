# /// script
# requires-python = ">=3.12,<3.13"
# dependencies = [
#     "faster-whisper==1.2.1",
#     "ctranslate2==4.8.2",
#     "av<19",
#     "nvidia-cublas-cu12==12.8.4.1; sys_platform == 'linux'",
#     "nvidia-cudnn-cu12==9.10.2.21; sys_platform == 'linux'",
# ]
# ///
"""How clearly does a voice speak? A speech recogniser writes down what check.py made, and this counts the wrong words:
the word error rate.

    uv run word_errors.py VOICE.check [--device cpu]

The recogniser makes mistakes of its own, and it may spell a word in another way. So the number says little by itself,
but it shows whether one voice is clearer than another.
"""

import argparse
from pathlib import Path

from tts import recogniser
from tts.text import MARKS, Tokenizer, split


def wrong_words(a, b):
    """-> (how many words have to be added, left out or replaced to turn a into b, how many there are)"""
    row = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        above, row = row, [i]
        for j, y in enumerate(b, 1):
            row.append(min(above[j] + 1, row[j - 1] + 1, above[j - 1] + (x != y)))
    return row[-1], len(a)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("folder", type=Path)
    ap.add_argument("--device", default="cuda", choices=["cuda", "cpu"])
    a = ap.parse_args()
    whisper = recogniser.load(a.device)
    language = Tokenizer.load(a.folder / "tokenizer.json").language
    wrong = total = 0
    for i, said in enumerate((a.folder / "texts.txt").read_text(encoding="utf-8").splitlines()):
        parts = recogniser.write_down(whisper, str(a.folder / f"{i:03d}.wav"), language)
        heard = " ".join(p.text.strip() for p in parts)
        mistakes, words = wrong_words(*([w for w in split(t) if w not in MARKS] for t in (said, heard)))
        wrong, total = wrong + mistakes, total + words
        if mistakes:
            print(f"{i:03d}  {said}\n     {heard}")
    print(f"words the recogniser got wrong: {wrong} of {total}, {100 * wrong / total:.1f}%")


if __name__ == "__main__":
    main()
