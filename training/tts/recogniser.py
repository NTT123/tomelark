"""A speech recogniser: Whisper large-v3 (Radford et al. 2022, MIT), 3 GB, downloaded the first time."""

import ctypes
import importlib.util
from pathlib import Path


def load(device):
    """device: cuda or cpu"""
    from faster_whisper import WhisperModel

    if device == "cuda":  # it doesn't find NVIDIA's libraries by itself
        for package in ("nvidia.cublas", "nvidia.cudnn"):
            for folder in importlib.util.find_spec(package).submodule_search_locations:
                for library in sorted(Path(folder).glob("lib/*.so*")):
                    ctypes.CDLL(str(library), mode=ctypes.RTLD_GLOBAL)
    return WhisperModel("large-v3", device=device, compute_type="int8" if device == "cpu" else "int8_float16")


def write_down(whisper, sound, language):
    """-> what it hears, in parts, with numbers as words. language: such as en-US"""
    if not hasattr(whisper, "digits"):
        letters = whisper.hf_tokenizer
        end = letters.token_to_id("<|endoftext|>")  # what comes after it are the points in time
        whisper.digits = [i for i in range(end) if any(c.isdigit() for c in letters.decode([i]))]
    options = dict(language=language.split("-")[0], temperature=0.0, suppress_tokens=[-1, *whisper.digits])
    return list(whisper.transcribe(sound, **options)[0])
