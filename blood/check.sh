#!/usr/bin/env bash
# Everything a commit needs: typecheck + all tests (unit tests, the golden replays against
# tests/golden/hashes.txt, the keymap doc freshness). Run it before every commit; CI runs this script.
#   blood/check.sh
# Blood has no formatter: there is no format check. The tests run in parallel, natively (-O0).
set -euo pipefail
cd "$(dirname "$0")"
export PATH="$HOME/.blood/bin:$PATH"
./sync-vendor.sh
blood check
blood test
