#!/usr/bin/env bash
# Rewrite tests/golden/hashes.txt from the current output (accept new rendering: look at the shots first).
#   blood/update-goldens.sh
# Regenerates golden_scripts_tests.blood, then replays every script with FELT_UPDATE_GOLDENS=1: the golden
# check records one test-out/golden/fresh/<name>.txt per image instead of comparing. The files are sorted
# by name (byte order) into the manifest, so a script that is gone drops out. Review `git diff tests/golden`.
set -euo pipefail
cd "$(dirname "$0")"
export PATH="$HOME/.blood/bin:$PATH"
./sync-vendor.sh
./gen-golden-tests.sh
rm -rf ../test-out/golden/fresh
FELT_UPDATE_GOLDENS=1 blood test golden_scripts_tests.blood
tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT
cat ../test-out/golden/fresh/*.txt | LC_ALL=C sort -t' ' -k1,1 >"$tmp"
cat "$tmp" >../tests/golden/hashes.txt
echo "wrote tests/golden/hashes.txt ($(wc -l <../tests/golden/hashes.txt) lines)"
