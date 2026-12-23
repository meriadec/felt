#!/usr/bin/env bash
# Build the Blood felt: a release binary (opt 3, thin LTO), the twin of `zig build -Doptimize=ReleaseFast`.
#   blood/build.sh [OUT]       OUT defaults to blood/felt-blood (git-ignored)
# Needs clang and lld (see docs/blood-port.md) and `blood` on PATH (or ~/.blood/bin).
set -euo pipefail
cd "$(dirname "$0")"
export PATH="$HOME/.blood/bin:$PATH"
out="${1:-felt-blood}"
./sync-vendor.sh
blood build felt.main --release --opt 3 --lto thin -o "$out"
echo "built $(realpath "$out") ($(stat -c %s "$out") bytes)"
