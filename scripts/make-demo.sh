#!/bin/sh
# Render tests/scripts/demo.txt to site/demo.{webm,mp4}, site/poster.jpg and
# assets/screenshot.png (needs ffmpeg). The poster is the first frame, so the page
# does not flash the end of the video; the README image is the last frame, the
# same on every run. The site shows these files; CI does not rebuild them.
set -eu
cd "$(dirname "$0")/.."
frames=$(mktemp -d)
trap 'rm -rf "$frames"' EXIT
mise exec -- zig build run -Doptimize=ReleaseFast -- --headless \
  --script tests/scripts/demo.txt --frames-dir "$frames" tests/fixtures/motor/1-stator.png
ffmpeg -v error -y -framerate 60 -i "$frames/%05d.png" \
  -c:v libvpx-vp9 -crf 38 -b:v 0 -vf scale=2560:-2 -pix_fmt yuv420p -an site/demo.webm
ffmpeg -v error -y -framerate 60 -i "$frames/%05d.png" \
  -c:v libx264 -crf 28 -preset slower -vf scale=2560:-2 -pix_fmt yuv420p -movflags +faststart -an site/demo.mp4
last=$(ls "$frames" | tail -1)
ffmpeg -v error -y -i "$frames/00001.png" -q:v 4 site/poster.jpg
ffmpeg -v error -y -i "$frames/$last" -vf scale=2560:-2 assets/screenshot.png
ls -l assets/screenshot.png site/demo.webm site/demo.mp4 site/poster.jpg
