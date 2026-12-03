#!/usr/bin/env bash
# Run a command (inside the dev container) under a bare Xvfb: DISPLAY=:99,
# 1920x1080x24, no window manager, no TCP.
set -euo pipefail
Xvfb :99 -screen 0 1920x1080x24 -nolisten tcp >/tmp/xvfb.log 2>&1 &
xvfb=$!
trap 'kill $xvfb 2>/dev/null || true' EXIT
for _ in $(seq 50); do [ -S /tmp/.X11-unix/X99 ] && break; sleep 0.1; done
[ -S /tmp/.X11-unix/X99 ] || { echo "xvfb.sh: Xvfb did not start" >&2; cat /tmp/xvfb.log >&2; exit 1; }
export DISPLAY=:99
"$@"
