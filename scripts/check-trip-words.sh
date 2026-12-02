#!/usr/bin/env bash
# DV-05: refuse a commit that mentions any real-trip word.
# The word list sits OUTSIDE this repo, one entry per line, matched case-insensitively.
# Point TRIP_WORDS_FILE at it; the default is ~/.config/overlander-hub/trip-words.txt.
set -euo pipefail

blocklist="${TRIP_WORDS_FILE:-$HOME/.config/overlander-hub/trip-words.txt}"

if [[ ! -f "$blocklist" ]]; then
  echo "trip-words: no list at $blocklist; nothing checked" >&2
  exit 0
fi

if [[ $# -eq 0 ]]; then
  exit 0
fi

if grep -n -i -F -f <(grep -v '^[[:space:]]*$' "$blocklist") -- "$@"; then
  echo "trip-words: the lines above contain real-trip words. Commit refused." >&2
  exit 1
fi
