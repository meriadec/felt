#!/usr/bin/env bash
# Build the Blood felt: a release binary (opt 3, thin LTO), the the install and the shots use it.
#   blood/build.sh [OUT]       OUT defaults to blood/felt (git-ignored)
# Needs clang and lld (see docs/blood-notes.md) and `blood` on PATH (or ~/.blood/bin).
set -euo pipefail
cd "$(dirname "$0")"
export PATH="$HOME/.blood/bin:$PATH"
out="${1:-felt}"
./sync-vendor.sh
blood build felt.main --release --opt 3 --lto thin -o "$out"
echo "built $(realpath "$out") ($(stat -c %s "$out") bytes)"
