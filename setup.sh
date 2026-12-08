#!/usr/bin/env bash
# One-time setup for the video-frame-review skill (macOS + Homebrew).
# Installs the command-line tools, a Python 3.12 env with the music models,
# and the whisper speech model (~465 MB). Total download ~2 GB.
set -euo pipefail
cd "$(dirname "$0")"

brew install ffmpeg yt-dlp whisper-cpp chromaprint uv

uv venv --python 3.12 .venv
uv pip install --python .venv/bin/python -r requirements.txt

mkdir -p models
if [ ! -f models/ggml-small.bin ]; then
  curl -L -o models/ggml-small.bin \
    https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small.bin
fi

chmod +x scripts/*.sh scripts/*.py
echo "Done. The CLAP music model (~600 MB) downloads on first use of 'music'."
