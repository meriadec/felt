#!/usr/bin/env bash
# Regenerate docs/keymap.md from the key map source (blood/core/keymap.blood). Never edit that file by hand.
#   blood/docs.sh
set -euo pipefail
cd "$(dirname "$0")"
./build.sh felt >/dev/null
./felt --keymap-md >../docs/keymap.md
echo "wrote docs/keymap.md"
