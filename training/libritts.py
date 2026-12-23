"""The recordings that the voice in the releases learned from: writes a metadata.csv for LibriTTS-R.

    uv run libritts.py LibriTTS_R

LibriTTS-R (Koizumi et al. 2023, CC BY 4.0) has 585 hours of English audiobooks read by 2,456 volunteers. Download
train_clean_100.tar.gz and train_clean_360.tar.gz from https://www.openslr.org/141/ (35 GB) and unpack both. Every
speaker counts as a session, so in the end you can choose who speaks.
"""

import sys
from pathlib import Path


def main():
    folder, count = Path(sys.argv[1]), 0
    with open(folder / "metadata.csv", "w", encoding="utf-8") as table:
        table.write("file|text|session\n")
        for file in sorted(folder.rglob("*.normalized.txt")):
            sound = file.with_name(file.name.replace(".normalized.txt", ".wav"))
            if sound.exists():
                text = " ".join(file.read_text(encoding="utf-8").replace("|", " ").split())
                table.write(f"{sound.relative_to(folder)}|{text}|{sound.name.split('_')[0]}\n")
                count += 1
    print(f"{count} clips, in {folder / 'metadata.csv'}")


if __name__ == "__main__":
    main()
