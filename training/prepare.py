"""Step 1: turn recordings into what the training reads.

    uv run prepare.py RECORDINGS WORK LANGUAGE [--from VOICE.pt]

RECORDINGS is a folder with sound files (wav, flac, mp3 or ogg) and a file metadata.csv that has one line for each of
them:

    file|text|session
    clips/0001.wav|It was late, and the last train had left.|january-3
    clips/0002.wav|Who would come at such an hour?|january-3

Each clip holds one or a few whole sentences, at most 30 seconds, with silence at both ends. The text must say exactly
what is spoken, with its punctuation, and with numbers written as words. Clips recorded in one go, with the same
microphone in the same room, share a session; the voice later speaks in the sound of one of them. Without the third
column every folder counts as a session.

LANGUAGE is a code such as en-US. Two more files may be in the folder:

    dictionary.txt    if the spelling of the language tells little about how words are spoken: a word and its sounds in
                      every line, such as "yacht Y AA1 T". For English there is CMUdict.
    credits.txt       whose recordings these are, and on what terms the voice may be used. This stays with the voice.

With --from, the training starts from a finished voice, and takes over its dictionary and its credits.

Only long recordings and no texts? transcribe.py makes such a folder from them.
"""

import argparse
import collections
import json
import os
import shutil
import zlib
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import numpy as np

from tts.text import Tokenizer, read_dictionary

SHORTEST, LONGEST = 0.5, 30.0  # seconds


def read_metadata(recordings):
    """-> {session: [(file, text)]}. Stops if there are mistakes, and names them."""
    path = recordings / "metadata.csv"
    try:
        lines = path.read_text(encoding="utf-8-sig").split("\n")
    except FileNotFoundError:
        raise SystemExit(f"There is no {path}. See the start of prepare.py.") from None
    except UnicodeDecodeError:
        raise SystemExit(f"{path} has letters that can't be read. Save it as UTF-8.") from None
    sessions, mistakes = collections.defaultdict(list), []
    for number, line in enumerate(lines, 1):
        file, bar, rest = (x.strip() for x in line.partition("|"))
        text, _, session = (x.strip() for x in rest.partition("|"))
        if not line.strip() or (number == 1 and file.lower() == "file"):
            continue
        if not bar:
            mistakes.append(f"line {number}: there is no | after the name of the file")
        elif not text:
            mistakes.append(f"line {number}: there is no text")
        elif not (recordings / file).is_file():
            mistakes.append(f"line {number}: there is no file {file}")
        name = "".join(c if c.isalnum() or c in "-_" else "_" for c in session or str(Path(file).parent))
        sessions[name.strip("_") or "all"].append((file, text))
    if mistakes:
        raise SystemExit("\n".join([f"Mistakes in {path} ({len(mistakes)}):", *mistakes[:10]]))
    return sessions


def stop_if_changed(work, *inputs):
    """Otherwise some of the files in `work` would be from before the change, and some from after it."""
    path, now = work / "inputs.crc", str(zlib.crc32(json.dumps(inputs).encode()))
    if path.exists() and path.read_text() != now:
        raise SystemExit(f"The recordings, texts, dictionary or --from have changed. Rename or delete {work} to go on.")
    path.write_text(now)


def prepare(recordings, out, session, clips):
    """Writes the files of one session, see tts/data.py -> (its seconds, clips left out)"""
    import torch

    from tts import audio

    torch.set_num_threads(1)
    mels, pitches, entries, start, left_out = [], [], [], 0, []
    for file, text in clips:
        sound = audio.load(recordings / file)
        frames = len(sound) // audio.HOP
        if not SHORTEST <= len(sound) / audio.RATE <= LONGEST:
            left_out.append(file)
            continue
        sound = sound[: frames * audio.HOP]
        mels.append(audio.spectrogram(sound[None])[0, :, :frames].T.half().numpy())
        pitches.append(audio.pitch(sound)[:frames].half().numpy())
        entries.append(dict(id=file, file=str((recordings / file).resolve()), text=text, start=start, frames=frames))
        start += frames
    if entries:
        np.save(out / f"{session}.mel.npy", np.concatenate(mels))
        np.save(out / f"{session}.f0.npy", np.concatenate(pitches))
        (out / f"{session}.json").write_text(json.dumps(entries, ensure_ascii=False), encoding="utf-8")
    return start / audio.FRAMES_PER_SECOND, left_out


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("recordings", type=Path)
    ap.add_argument("work", type=Path)
    ap.add_argument("language")
    ap.add_argument("--from", dest="start", type=Path, help="a finished voice to start from")
    ap.add_argument("--workers", type=int, default=max(1, (os.cpu_count() or 2) // 2))
    a = ap.parse_args()
    os.environ["OMP_NUM_THREADS"] = "1"
    out = a.work / "features"
    out.mkdir(parents=True, exist_ok=True)

    sessions = read_metadata(a.recordings)
    texts = [text for clips in sessions.values() for _, text in clips]
    dictionary, credits = a.recordings / "dictionary.txt", a.recordings / "credits.txt"
    dictionary = read_dictionary(dictionary) if dictionary.exists() else {}
    credits = credits.read_text(encoding="utf-8").strip() if credits.exists() else ""
    start = None
    if a.start:
        from tts import model

        about = model.load(a.start)[1]
        start = Tokenizer(**about.letters)
        credits = f"{credits}\n\nMade from another voice:\n\n{about.credits}".strip()
    sizes = [(a.recordings / file).stat().st_size for clips in sessions.values() for file, _ in clips]
    stop_if_changed(a.work, a.language, sessions, sizes, dictionary, start and start.about())
    if start:
        shutil.copy(a.start, a.work / "start.pt")
    (a.work / "credits.txt").write_text(credits, encoding="utf-8")

    tokenizer = Tokenizer.of(a.language, texts, dictionary, start)
    tokenizer.save(a.work / "tokenizer.json")
    print(f"{len(tokenizer.letters)} letters: {' '.join(tokenizer.letters)}")
    if tokenizer.words:
        print(f"{len(tokenizer.sounds)} sounds for {len(tokenizer.words)} words: {' '.join(tokenizer.sounds)}")

    sessions = {name: clips for name, clips in sessions.items() if not (out / f"{name}.json").exists()}
    seconds, left_out = 0, []
    with ProcessPoolExecutor(a.workers) as pool:
        jobs = [pool.submit(prepare, a.recordings, out, name, clips) for name, clips in sorted(sessions.items())]
        for i, job in enumerate(jobs, 1):
            length, others = job.result()
            seconds += length
            left_out += others
            print(f"\r{i} of {len(jobs)} sessions, {seconds / 3600:.1f} hours", end="", flush=True)
    print()
    if left_out:
        print(f"Left out {len(left_out)} clips not {SHORTEST} to {LONGEST} seconds long, such as {left_out[0]}")


if __name__ == "__main__":
    main()
