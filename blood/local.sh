#!/usr/bin/env bash
# Install the current tree as the user's `felt`, so the real binary always matches the code. Run it after
# every change. The post-commit hook (.githooks/post-commit) runs it too.
#   blood/local.sh                  (FELT_PREFIX=dir changes ~/.local)
# Installs, under the prefix: bin/felt (release build, replaced atomically: a running felt keeps working),
# share/applications/felt.desktop, share/icons/hicolor/scalable/apps/felt.svg and
# share/icons/hicolor/<N>x<N>/apps/felt.png (N = 16 32 48 64 128 256 512).
set -euo pipefail
cd "$(dirname "$0")"
prefix="${FELT_PREFIX:-$HOME/.local}"
./build.sh felt
mkdir -p "$prefix/bin" "$prefix/share/applications" "$prefix/share/icons/hicolor/scalable/apps"
install -m 755 felt "$prefix/bin/felt.new"
mv -f "$prefix/bin/felt.new" "$prefix/bin/felt"
install -m 644 ../assets/felt.desktop "$prefix/share/applications/felt.desktop"
install -m 644 ../assets/felt-icon.svg "$prefix/share/icons/hicolor/scalable/apps/felt.svg"
for n in 16 32 48 64 128 256 512; do
  mkdir -p "$prefix/share/icons/hicolor/${n}x${n}/apps"
  install -m 644 "../assets/icons/felt-$n.png" "$prefix/share/icons/hicolor/${n}x${n}/apps/felt.png"
done
echo "installed $(git rev-parse --short HEAD)$(git diff --quiet HEAD || echo '+dirty') -> $prefix/bin/felt"
