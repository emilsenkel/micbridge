#!/bin/zsh
# Starts the mic server. Run this from inside a terminal app that already has
# microphone permission (macOS gives no prompt to processes started over SSH).
set -e
cd "$(dirname "$0")/.."
if [[ ! -x build/miccap ]]; then
  echo "build/miccap missing, run: make" >&2
  exit 1
fi
exec /usr/bin/python3 capture/micserver.py
