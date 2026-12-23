#!/usr/bin/env bash
# Install the Blood felt as ~/.local/bin/felt-blood. Never touches ~/.local/bin/felt (the Zig one).
#   blood/install-local.sh            (FELT_PREFIX=dir changes ~/.local)
set -euo pipefail
cd "$(dirname "$0")"
prefix="${FELT_PREFIX:-$HOME/.local}"
./build.sh felt-blood
mkdir -p "$prefix/bin"
install -m 755 felt-blood "$prefix/bin/felt-blood.new"
mv -f "$prefix/bin/felt-blood.new" "$prefix/bin/felt-blood"
echo "installed $(git rev-parse --short HEAD)$(git diff --quiet HEAD || echo '+dirty') -> $prefix/bin/felt-blood"
