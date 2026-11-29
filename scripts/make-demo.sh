#!/bin/sh
# Render tests/scripts/demo.txt to site/demo.{webm,mp4} and site/poster.jpg
# (needs ffmpeg). The site shows these files; CI does not rebuild them.
set -eu
cd "$(dirname "$0")/.."
frames=$(mktemp -d)
trap 'rm -rf "$frames"' EXIT
mise exec -- zig build run -Doptimize=ReleaseFast -- --headless \
  --script tests/scripts/demo.txt --frames-dir "$frames" tests/fixtures/screenshot.png
ffmpeg -v error -y -framerate 30 -i "$frames/%05d.png" \
  -c:v libvpx-vp9 -crf 36 -b:v 0 -pix_fmt yuv420p -an site/demo.webm
ffmpeg -v error -y -framerate 30 -i "$frames/%05d.png" \
  -c:v libx264 -crf 26 -preset slower -pix_fmt yuv420p -movflags +faststart -an site/demo.mp4
last=$(ls "$frames" | tail -1)
ffmpeg -v error -y -i "$frames/$last" -q:v 4 site/poster.jpg
ls -l site/demo.webm site/demo.mp4 site/poster.jpg
