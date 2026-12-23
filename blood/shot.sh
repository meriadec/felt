#!/usr/bin/env bash
# Render golden scripts headless to test-out/shots/<name>.{frame,export}.png, to look at the UI.
#   blood/shot.sh [NAME...] [--size WxH] [--tag TAG]
# NAME is a script of tests/scripts (no .txt); none: all of them. --size WxH replays on that screen size and
# gives the files a .WxH suffix. --tag TAG gives them a .TAG suffix: image readers may cache a path, so use a
# new tag for each look. Builds blood/felt first (release; the pixels equal the tests').
set -euo pipefail
cd "$(dirname "$0")/.."
names=() size= tag=
while [ $# -gt 0 ]; do
  case $1 in
    --size) size=${2:?--size needs WxH}; shift 2 ;;
    --tag) tag=${2:?--tag needs a tag}; shift 2 ;;
    -h|--help) sed -n '2,6p' "$0" | cut -c3-; exit 0 ;;
    -*) echo "shot: unknown option $1" >&2; exit 2 ;;
    *) names+=("$(basename "$1" .txt)"); shift ;;
  esac
done
if [ ${#names[@]} -eq 0 ]; then
  for f in tests/scripts/*.txt; do names+=("$(basename "$f" .txt)"); done
fi
blood/build.sh >/dev/null
mkdir -p test-out/shots
for name in "${names[@]}"; do
  [ -f "tests/scripts/$name.txt" ] || { echo "shot: no script tests/scripts/$name.txt" >&2; exit 2; }
  stem=$name
  [ -z "$size" ] || stem=$stem.$size
  [ -z "$tag" ] || stem=$stem.$tag
  args=(--headless --script "tests/scripts/$name.txt" --frame-out "test-out/shots/$stem.frame.png" --export-out "test-out/shots/$stem.export.png")
  [ -z "$size" ] || args+=(--size "$size")
  blood/felt "${args[@]}" tests/fixtures/screenshot.png
done
echo "wrote ${#names[@]} script(s) to test-out/shots/"
