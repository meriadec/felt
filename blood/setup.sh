#!/usr/bin/env bash
# Fresh clone: install the Blood compiler pinned in blood/package.blood (`toolchain`) into ~/.blood,
# with Blood's own installer, and check that clang and lld (the linker: GNU ld fails with a TLS mismatch)
# are there. Then add `export PATH="$HOME/.blood/bin:$PATH"` to the shell profile (mise tasks do it).
#   blood/setup.sh
# On Debian or Ubuntu: sudo apt install clang lld   (needs clang 16 or newer; a build also needs the
# libx11-dev and libxext-dev headers, and xclip at run time for the clipboard).
set -euo pipefail
cd "$(dirname "$0")"
export PATH="$HOME/.blood/bin:$PATH"
want=$(sed -n 's/^ *toolchain: *"\(.*\)".*/\1/p' package.blood)
[ -n "$want" ] || { echo "setup: no toolchain pin in blood/package.blood" >&2; exit 1; }
if ! command -v blood >/dev/null || ! blood --version | grep -q "^blood $want "; then
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  curl -fsSL -o "$tmp/install.sh" https://github.com/anomalyco/blood/raw/HEAD/tools/install/install.sh
  sh "$tmp/install.sh" --version "$want"
fi
for tool in clang ld.lld; do
  command -v "$tool" >/dev/null || echo "setup: $tool not found (sudo apt install clang lld)" >&2
done
blood --version
