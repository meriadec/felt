#!/usr/bin/env bash
# Measure startup and frame times with the release binary (compare with docs/perf.md).
#   blood/bench.sh [--size WxH] [image]
# The micro benches of single modules: `cd blood && blood bench` (and `blood bench -k sdf`).
set -euo pipefail
cd "$(dirname "$0")/.."
blood/build.sh >/dev/null
exec blood/felt --bench "$@"
