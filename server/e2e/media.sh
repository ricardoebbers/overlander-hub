#!/usr/bin/env bash
# After a run: turns each test's main video into a short GIF for the PR
# (artifacts/gifs/<test-dir>.gif). Full videos stay in test-results/.
set -euo pipefail
cd "$(dirname "$0")"

if ! command -v ffmpeg >/dev/null; then
  echo "ffmpeg not found: skipping GIFs (screenshots and videos are unaffected)"
  exit 0
fi

mkdir -p artifacts/gifs
shopt -s nullglob
for video in test-results/*/video.webm test-results/*/*-video/*.webm; do
  test_dir="${video#test-results/}"
  test_dir="${test_dir%%/*}"
  case "$video" in
    */video.webm) name="$test_dir" ;;
    *) name="$test_dir-$(basename "$(dirname "$video")")" ;;
  esac
  ffmpeg -loglevel error -y -t 30 -i "$video" \
    -vf "fps=6,scale=min(640\\,iw):-2:flags=lanczos,split[a][b];[a]palettegen=max_colors=96[p];[b][p]paletteuse=dither=bayer" \
    "artifacts/gifs/$name.gif"
done
du -h artifacts/gifs/*.gif
