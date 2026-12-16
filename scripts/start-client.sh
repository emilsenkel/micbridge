#!/bin/zsh
# Pulls the mic stream from the capturing Mac into a loopback device.
# Usage: MIC_HOST=<ip> [MIC_DEVICE="BlackHole 2ch"] scripts/start-client.sh
set -e
cd "$(dirname "$0")/.."
: "${MIC_HOST:?set MIC_HOST to the capturing Mac's address}"
MIC_PORT="${MIC_PORT:-8765}"
MIC_DEVICE="${MIC_DEVICE:-BlackHole 2ch}"
if [[ ! -x build/micplay ]]; then
  echo "build/micplay missing, run: make" >&2
  exit 1
fi
while true; do
  /usr/bin/nc "$MIC_HOST" "$MIC_PORT" | build/micplay "$MIC_DEVICE"
  sleep 2
done
