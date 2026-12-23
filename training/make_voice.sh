#!/bin/bash
# From recordings to a voice in the app, all steps at once:
#
#   ./make_voice.sh RECORDINGS LANGUAGE "My voice" [--from VOICE.pt] [options for train.py, such as --steps 40000]
#
# RECORDINGS is a folder with sound files and metadata.csv, see prepare.py. LANGUAGE is a code such as en-US. With --from,
# the training starts from a finished voice. Everything in between is kept in work/. If it stops, the same command goes on
# from there.
set -e
recordings=$(realpath "${1:?folder with the recordings}")
language=${2:?language, such as en-US}
name=${3:?name of the voice}
shift 3
from=()
if [ "$1" = --from ]; then
    from=(--from "$(realpath "$2")")
    shift 2
fi
cd "$(dirname "$0")"

uv run prepare.py "$recordings" work "$language" "${from[@]}"
uv run align.py work
uv run train.py work "$@"
uv run check.py work/voice.pt
uv run export.py work/voice.pt --name "$name"
