#!/usr/bin/env bash
# `zig build check` (fmt-check, unit tests, golden replays) in the default configuration, run by
# `dev-docker.sh check` inside the container. Output cut to 200 columns: zig prints the whole
# compiler command line after an error.
set -euo pipefail
zig build check 2>&1 | cut -c1-200
