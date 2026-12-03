#!/usr/bin/env bash
# `check` in both configurations, run by `dev-docker.sh check` inside the container: the default
# build (fmt-check, unit tests, goldens, the vendored protocols), then `-Dwayland=false`
# (tools/dev/nowl-check.sh). Output cut to 200 columns: zig prints the whole compiler command
# line after an error.
set -euo pipefail
echo "== check (default, with Wayland)"
zig build check 2>&1 | cut -c1-200
echo "== check (-Dwayland=false)"
"$(dirname "$0")/nowl-check.sh"
