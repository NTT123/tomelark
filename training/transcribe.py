# /// script
# requires-python = ">=3.12,<3.13"
# dependencies = [
#     "faster-whisper==1.2.1",
#     "ctranslate2==4.8.2",
#     "av<19",
#     "nvidia-cublas-cu12==12.8.4.1; sys_platform == 'linux'",
#     "nvidia-cudnn-cu12==9.10.2.21; sys_platform == 'linux'",
#     "soundfile",
# ]
# ///
"""Step 0, only if you have long recordings and no texts: cut them into sentences and write down what is said.

    uv run transcribe.py RECORDINGS OUT LANGUAGE

RECORDINGS is a folder with sound files, one for each recording session, LANGUAGE a code such as en-US. OUT becomes a
folder that prepare.py can read. The recordings are cut where the speaker pauses, and a speech recogniser writes the
text of every clip. It makes mistakes, in about one clip of six, and every wrong word teaches the voice a wrong sound:
listen to the clips and correct OUT/metadata.csv.
"""

import argparse
from pathlib import Path

import soundfile
from faster_whisper import decode_audio
from faster_whisper.vad import VadOptions, get_speech_timestamps

from tts import recogniser

RATE = 24000
SOUNDS = (".wav", ".flac", ".mp3", ".m4a", ".m4b", ".aac", ".ogg", ".opus", ".aif", ".aiff")
SHORTEST, LONGEST = 1.0, 20.0  # seconds
PAUSE = 0.45  # seconds of silence between two clips: longer than at most commas, shorter than after most sentences
SURE = -0.5  # clips whose text the recogniser is less sure of are left out (mean logarithm of its probabilities)


def cut(whisper, sound, small, language):
    """The same recording at 24 and at 16 kHz -> clips and their texts"""
    options = VadOptions(min_silence_duration_ms=int(1000 * PAUSE), max_speech_duration_s=LONGEST, speech_pad_ms=200)
    for piece in get_speech_timestamps(small, options):
        start, end = piece["start"], piece["end"]
        parts = recogniser.write_down(whisper, small[start:end], language)
        if end - start > 16000 * SHORTEST and parts and min(part.avg_logprob for part in parts) > SURE:
            text = " ".join(part.text.strip() for part in parts).replace("|", " ")
            yield sound[start * RATE // 16000 : end * RATE // 16000], text


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("recordings", type=Path)
    ap.add_argument("out", type=Path)
    ap.add_argument("language")
    ap.add_argument("--device", default="cuda", choices=["cuda", "cpu"], help="cpu takes a lot of time")
    a = ap.parse_args()
    table = a.out / "metadata.csv"
    if table.exists():
        raise SystemExit(
            f"{table} is already there, perhaps with your corrections. Rename or delete it to start again."
        )
    files = [f for f in sorted(a.recordings.rglob("*")) if f.suffix.lower() in SOUNDS]
    if not files:
        raise SystemExit(f"There are no sound files in {a.recordings}.")
    whisper, rows = recogniser.load(a.device), ["file|text|session"]
    for file in files:
        sound, small = decode_audio(str(file), sampling_rate=RATE), decode_audio(str(file), sampling_rate=16000)
        session, kept = "-".join(file.relative_to(a.recordings).with_suffix("").parts), 0
        (a.out / session).mkdir(parents=True, exist_ok=True)
        for i, (clip, text) in enumerate(cut(whisper, sound, small, a.language)):
            soundfile.write(a.out / session / f"{i:04d}.flac", clip, RATE)
            rows.append(f"{session}/{i:04d}.flac|{text}|{session}")
            kept += len(clip)
        print(f"{file.name}: kept {kept / RATE / 60:.1f} of {len(sound) / RATE / 60:.1f} minutes", flush=True)
    table.write_text("\n".join(rows) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
