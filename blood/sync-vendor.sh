#!/bin/sh
# Blood packages may only read their own regular files: copy Felt's C vendor tree
# (stb, libdeflate) and the embedded font in. The copies are git-ignored.
set -e
cd "$(dirname "$0")"
rm -rf stb libdeflate fonts
cp -r ../vendor/stb stb
cp -r ../vendor/libdeflate libdeflate
mkdir fonts && cp ../vendor/fonts/*.ttf fonts/
