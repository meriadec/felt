#!/usr/bin/env bash
# A build with -Dwayland=false under a Wayland compositor (CA-35), on a headless sway (run through
# `zig build -Dwayland=false smoke-wl-off`, inside tools/dev/sway-headless.sh):
#   felt --capture exits 1 with "built without Wayland (-Dwayland=false)" on stderr and in a
#     notification (a fake notify-send records its arguments), shows no overlay;
#   felt IMG opens its window (XWayland) and saves, as under X11;
#   a WAYLAND_DISPLAY nobody answers on: the X11 picker (CA-7), Esc cancels it (exit 1).
set -euo pipefail
bin=${1:?usage: wl-off-smoke.sh FELT}
out=test-out/wl-off-smoke
mkdir -p "$out/bin"
find "$out" -mindepth 1 -delete
mkdir -p "$out/bin"

for tool in swaymsg xdotool magick; do
  command -v "$tool" >/dev/null || { echo "wl-off-smoke: $tool not found" >&2; exit 2; }
done

pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true' EXIT
fail() { echo "wl-off-smoke: $1" >&2; tail -n 15 "$out"/*.log >&2 || true; exit 1; }
wait_for() { # description command...
  local what=$1; shift
  for _ in $(seq 80); do "$@" >/dev/null 2>&1 && return 0; sleep 0.1; done
  fail "timeout: $what"
}
has() { grep -q "$2" "$1"; }
focused_class() {
  swaymsg -t get_tree | awk '/"focused": true/ {f=1} f && /"class":/ {gsub(/.*"class": "/, ""); gsub(/".*/, ""); print; exit}'
}
editor_focused() { [ "$(focused_class)" = felt ]; }
gone() { ! kill -0 "$1" 2>/dev/null; }

# A fake notify-send records what would be shown.
cat >"$out/bin/notify-send" <<'FAKE'
#!/bin/sh
printf '%s\n' "$*" >>"$(dirname "$0")/../notify.log"
FAKE
chmod +x "$out/bin/notify-send"
export PATH="$PWD/$out/bin:$PATH"
export XDG_CONFIG_HOME="$PWD/$out/xdg"

# The compositor's socket answers, and this felt cannot use it.
[ -S "$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY" ] || fail "the harness has no Wayland socket at $XDG_RUNTIME_DIR/$WAYLAND_DISPLAY"
status=0
timeout 10 "$bin" --capture --timing -o "$out/refused.png" 2>"$out/refused.log" || status=$?
[ "$status" = 1 ] || fail "felt --capture exited $status, expected 1"
has "$out/refused.log" 'built without Wayland (-Dwayland=false)' || fail "stderr does not say the build has no Wayland: $(cat "$out/refused.log")"
has "$out/refused.log" 'first picker frame' && fail "a picker was shown"
# notify-send is not waited for by felt: the fake may write after felt has exited.
notified() { has "$out/notify.log" 'capture failed' && has "$out/notify.log" 'built without Wayland'; }
wait_for "a notification with the message" notified
[ ! -e "$out/refused.png" ] || fail "a capture was written"

# The same with the socket given as an absolute path.
: >"$out/notify.log"
status=0
WAYLAND_DISPLAY="$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY" timeout 10 "$bin" --capture -o "$out/refused2.png" 2>"$out/refused2.log" || status=$?
[ "$status" = 1 ] && has "$out/refused2.log" 'built without Wayland' || fail "an absolute WAYLAND_DISPLAY: exit $status, $(cat "$out/refused2.log")"

# felt IMG as under X11: the editor opens on the image and Ctrl+S saves.
cp tests/fixtures/screenshot.png "$out/input.png"
"$bin" -o "$out/saved.png" "$out/input.png" 2>"$out/editor.log" &
editor=$!
pids+=($editor)
wait_for "felt IMG has the focus" editor_focused
xdotool key ctrl+s
wait_for "Ctrl+S wrote the file" test -s "$out/saved.png"
[ "$(magick identify -format '%wx%h' "$out/saved.png")" = 1200x750 ] || fail "the saved image is not 1200x750"
xdotool key Escape
wait_for "the editor exits" gone "$editor"
wait "$editor" 2>/dev/null || true

# CA-7: a display nobody answers on, unset or empty: the X11 picker, which Esc cancels.
for display in /nonexistent/felt-no-compositor wayland-nobody ""; do
  name=x11_$(printf %s "$display" | tr -c 'a-z0-9' _)
  WAYLAND_DISPLAY=$display "$bin" --capture --timing -o "$out/$name.png" 2>"$out/$name.log" &
  picker=$!
  pids+=($picker)
  wait_for "'$display': the X11 picker's first frame" has "$out/$name.log" 'first picker frame'
  has "$out/$name.log" 'built without Wayland' && fail "'$display': the Wayland message came up"
  sleep 0.3
  xdotool key Escape
  wait_for "'$display': the picker exits" gone "$picker"
  status=0
  wait "$picker" || status=$?
  [ "$status" = 1 ] || fail "'$display': Esc gave exit status $status, expected 1"
done
echo "wl-off-smoke: OK"
