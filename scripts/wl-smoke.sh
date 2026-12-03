#!/usr/bin/env bash
# Wayland smoke test on a headless sway (run it through `zig build smoke-wl` inside
# tools/dev/sway-headless.sh: WAYLAND_DISPLAY, SWAYSOCK and DISPLAY must be set).
# Checks the harness itself, then the clipboard:
#   1. a REAL drag by the virtual pointer (tools/wl-pointer) is seen by a Wayland
#      client (tools/wl-watch): enter, press at the start, motions, release at the end;
#   2. wtype reaches that client (its keycodes are its own keymap's, not evdev's) and the
#      client closes the keymap fd it gets;
#   3. the editor (an XWayland client) has the focus in sway's tree BEFORE xdotool types
#      (xdotool does not reach Wayland clients, and keys sent early are lost); Ctrl+C
#      leaves an image/png that wl-paste sees after felt exits; Ctrl+S saves; Esc quits;
#   4. the outputs and their layout (wl_output, xdg-output), copied natively with
#      ext-image-copy-capture: one 1x output,
#      then a 2x one on its right (composite at S = 2).
set -euo pipefail
bin=${1:?usage: wl-smoke.sh FELT WL-POINTER WL-WATCH WL-SHOT}
pointer=${2:?}
watch=${3:?}
shot=${4:?}
out=test-out/wl-smoke
mkdir -p "$out"
find "$out" -mindepth 1 -delete

for tool in swaymsg wtype xdotool wl-paste magick; do
  command -v "$tool" >/dev/null || { echo "wl-smoke: $tool not found" >&2; exit 2; }
done
for v in WAYLAND_DISPLAY SWAYSOCK DISPLAY; do
  [ -n "${!v:-}" ] || { echo "wl-smoke: $v is not set (run through tools/dev/sway-headless.sh)" >&2; exit 2; }
done

pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true' EXIT
fail() { echo "wl-smoke: $1" >&2; tail -n 20 "$out"/*.log >&2 || true; exit 1; }
wait_for() { # description command...
  local what=$1; shift
  for _ in $(seq 50); do "$@" >/dev/null 2>&1 && return 0; sleep 0.1; done
  fail "timeout: $what"
}
logged() { grep -q "$1" "$out/watch.log"; }
key_presses() { [ "$(grep -c '^key [0-9]* press' "$out/watch.log" || true)" -ge "$1" ]; }
# Class of the focused window in sway's tree (empty if none): a leaf prints
# "focused": true before its window_properties.
focused_class() {
  swaymsg -t get_tree | awk '/"focused": true/ {f=1} f && /"class":/ {gsub(/.*"class": "/, ""); gsub(/".*/, ""); print; exit}'
}
near() { [ "$(( $1 > $2 ? $1 - $2 : $2 - $1 ))" -le 1 ]; } # layout px: rounding of 1

# 1. A real drag.
"$watch" 2>"$out/watch.log" &
pids+=($!)
wait_for "wl-watch ready" logged '^ready$'
"$pointer" drag 400 300 800 600
wait_for "the release reaches the client" logged '^button 272 release'
read -r _ _ _ px py <<<"$(grep -m1 '^button 272 press' "$out/watch.log")"
read -r _ _ _ rx ry <<<"$(grep -m1 '^button 272 release' "$out/watch.log")"
near "$px" 400 && near "$py" 300 || fail "press at $px,$py, expected 400,300"
near "$rx" 800 && near "$ry" 600 || fail "release at $rx,$ry, expected 800,600"
motions=$(grep -c '^motion' "$out/watch.log" || true)
[ "$motions" -ge 8 ] || fail "$motions motions during the drag, expected at least 8"

# 2. wtype in headless, to the focused client. wtype builds its own keymap and numbers the
# keys it uses in order (the first is 1, the second 2): it proves delivery, not evdev
# codes (Tab is 15 on a real keyboard).
wtype -s 400 -k Escape -s 100 -k Tab
wait_for "two key presses from wtype" key_presses 2
logged '^keymap closed' || fail "the keymap fd was not closed"
kill "${pids[0]}"; wait "${pids[0]}" 2>/dev/null || true

# 3. The editor through XWayland.
cp tests/fixtures/screenshot.png "$out/input.png"
XDG_CONFIG_HOME="$PWD/$out/xdg" "$bin" -o "$out/saved.png" "$out/input.png" 2>"$out/editor.log" &
editor=$!
pids+=($editor)
editor_focused() { [ "$(focused_class)" = felt ]; }
wait_for "the editor has the focus in sway's tree" editor_focused
xdotool key ctrl+c
wait_for "Ctrl+C: image/png on the Wayland clipboard" bash -c "wl-paste --list-types | grep -qx image/png"
xdotool key ctrl+s
wait_for "Ctrl+S wrote the file" test -s "$out/saved.png"
sleep 0.2
xdotool key Escape
for _ in $(seq 30); do kill -0 "$editor" 2>/dev/null || break; sleep 0.1; done
if kill -0 "$editor" 2>/dev/null; then fail "the editor did not quit on Esc"; fi
[ "$(magick identify -format '%wx%h' "$out/saved.png")" = "1200x750" ] || fail "saved image is not 1200x750"
# felt is gone: the clipboard is served by wl-copy alone.
wl-paste --list-types | grep -qx image/png || fail "image/png left the clipboard when felt exited"
pgrep -x wl-copy >/dev/null || fail "no wl-copy process serves the clipboard (xclip path taken?)"
# 4. Outputs and layout from the real compositor: one 1x output, then a 2x one on its right;
# ext-image-copy-capture copies each at its native size, in the swaybg colour (#336699).
screens() { # log file: the layout lines of a fresh wl-watch
  "$watch" 2>"$1" &
  local w=$!
  for _ in $(seq 50); do grep -q '^ready$' "$1" && break; sleep 0.1; done
  kill $w; wait $w 2>/dev/null || true
}
shots() { # log file: wait until every output shows the background (swaybg paints late)
  for _ in $(seq 50); do
    "$shot" 2>"$1" && ! grep -qv 'first=0xFF336699 center=0xFF336699$' "$1" && return 0
    sleep 0.1
  done
  fail "copies are not the background colour: $(cat "$1")"
}
shots "$out/shots1.log"
grep -qx 'shot HEADLESS-1 1920x1080 transform=0 logical=1920x1080 native=1920x1080 first=0xFF336699 center=0xFF336699' "$out/shots1.log" || fail "one output copy: $(cat "$out/shots1.log")"
screens "$out/screens1.log"
grep -qx 'output HEADLESS-1 0,0 1920x1080 native 1920x1080' "$out/screens1.log" || fail "one output: unexpected: $(cat "$out/screens1.log")"
grep -qx 'layout S=1.000 composite 1920x1080' "$out/screens1.log" || fail "one output: unexpected layout"
swaymsg create_output >/dev/null
swaymsg output HEADLESS-2 resolution 2560x1440 scale 2 pos 1920 0 >/dev/null
sleep 0.5
screens "$out/screens2.log"
grep -qx 'output HEADLESS-2 1920,0 1280x720 native 2560x1440' "$out/screens2.log" || fail "second output: unexpected: $(cat "$out/screens2.log")"
shots "$out/shots2.log"
grep -qx 'shot HEADLESS-2 2560x1440 transform=0 logical=1280x720 native=2560x1440 first=0xFF336699 center=0xFF336699' "$out/shots2.log" || fail "2x output copy is not 2560x1440 native: $(cat "$out/shots2.log")"
grep -qx 'layout S=2.000 composite 6400x2160' "$out/screens2.log" || fail "two outputs: unexpected layout: $(cat "$out/screens2.log")"
echo "wl-smoke: OK"
