#!/usr/bin/env bash
# Run a command (inside the dev container) under a headless sway: pixman renderer,
# no GPU, no input device (the seat starts with no capability: use virtual ones),
# XWayland on demand. Exports XDG_RUNTIME_DIR (short: a socket path is limited to
# 108 bytes), WAYLAND_DISPLAY, SWAYSOCK and DISPLAY.
set -euo pipefail
cd "$(dirname "$0")/../.."
conf=$PWD/tools/dev/sway-headless.conf
export XDG_RUNTIME_DIR
XDG_RUNTIME_DIR=$(mktemp -d /tmp/fw.XXXXXX)
export WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1
log=$XDG_RUNTIME_DIR/sway.log
sway -c "$conf" >"$log" 2>&1 &
sway=$!
trap 'kill $sway 2>/dev/null || true' EXIT
for _ in $(seq 100); do
  [ -n "$(find "$XDG_RUNTIME_DIR" -maxdepth 1 -name 'sway-ipc.*.sock' -print -quit)" ] && break
  sleep 0.1
done
SWAYSOCK=$(find "$XDG_RUNTIME_DIR" -maxdepth 1 -name 'sway-ipc.*.sock' -print -quit)
[ -n "$SWAYSOCK" ] || { echo "sway-headless: sway did not start" >&2; cat "$log" >&2; exit 1; }
export SWAYSOCK
WAYLAND_DISPLAY=$(basename "$(find "$XDG_RUNTIME_DIR" -maxdepth 1 -name 'wayland-*' ! -name '*.lock' -print -quit)")
export WAYLAND_DISPLAY
# wlroots listens on the X socket at startup (XWayland itself starts on the first client).
for _ in $(seq 50); do [ -S /tmp/.X11-unix/X0 ] && break; sleep 0.1; done
x=$(find /tmp/.X11-unix -maxdepth 1 -name 'X[0-9]*' -print -quit | sed 's|.*/X|:|')
[ -n "$x" ] || { echo "sway-headless: no XWayland socket in /tmp/.X11-unix" >&2; cat "$log" >&2; exit 1; }
export DISPLAY=$x
swaymsg -t get_outputs >/dev/null
"$@"
