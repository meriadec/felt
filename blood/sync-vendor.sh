#!/bin/sh
# Blood packages may only read their own regular files: copy Felt's C vendor tree
# (stb, libdeflate) and the embedded font in. The copies are git-ignored. A copy that is
# already equal stays untouched (a build or a test that runs now does not lose its files).
set -e
cd "$(dirname "$0")"
sync() { # sync SRC DST
  if ! diff -rq "$1" "$2" >/dev/null 2>&1; then
    rm -rf "$2.new" && cp -r "$1" "$2.new" && rm -rf "$2" && mv "$2.new" "$2"
  fi
}
sync ../vendor/stb stb
sync ../vendor/libdeflate libdeflate
sync ../vendor/fonts fonts
