#!/usr/bin/env bash
# i3 smoke test (needs xdotool, ImageMagick 7, i3; run through `zig build smoke-i3`).
# Starts i3 (tools/dev/i3-minimal.conf) itself on a BARE display, such as the
# container's Xvfb: never run it on a session that already has a window manager.
# Checks the Print hand-off under a real window manager:
#   1. `felt --capture` while the editor is visible: a standalone picker
#      (only an armed editor is served); Esc: exit status 1, editor untouched;
#   2. Print, Print in the editor: it hides, then runs the picker and adds a
#      300x200 capture to its session;
#   3. Print (armed), then `felt --capture`: exits 0 at once, the editor runs
#      the picker and adds a 200x100 capture;
#   4. Ctrl+S: the saved montage holds the three images side by side.
set -euo pipefail
bin=${1:-zig-out/bin/felt}
out=test-out/x11-i3-smoke
mkdir -p "$out"
rm -f "$out"/*.png "$out"/*.log
rm -rf "$out/xdg"

for tool in xdotool magick i3 i3-msg; do
  command -v "$tool" >/dev/null || { echo "i3-smoke: $tool not found" >&2; exit 2; }
done
[ -n "${DISPLAY:-}" ] || { echo "i3-smoke: DISPLAY is not set" >&2; exit 2; }

pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true' EXIT
fail() { echo "i3-smoke: $1" >&2; tail -n 20 "$out"/*.log >&2 || true; exit 1; }

# Poll for 5 s until the command succeeds.
wait_for() { # description command...
  local what=$1; shift
  for _ in $(seq 50); do "$@" >/dev/null 2>&1 && return 0; sleep 0.1; done
  fail "timeout: $what"
}
editor_visible() { [ -n "$(xdotool search --onlyvisible --class '^felt$' 2>/dev/null)" ]; }
editor_hidden() { ! editor_visible; }
picker_open() { [ -n "$(xdotool search --class '^felt-capture$' 2>/dev/null)" ]; }
armed_times() { [ "$(grep -c 'editor hidden' "$out/editor.log" || true)" -eq "$1" ]; }
size_of() { magick identify -format '%wx%h' "$1"; }

drag() { # x0 y0 x1 y1
  xdotool mousemove --sync "$1" "$2" mousedown 1
  for i in 1 2 3 4; do
    xdotool mousemove $(($1 + ($3 - $1) * i / 4)) $(($2 + ($4 - $2) * i / 4))
    sleep 0.03
  done
  xdotool mouseup 1
}

i3 -c tools/dev/i3-minimal.conf 2>"$out/i3.log" &
pids+=($!)
wait_for "i3 up" i3-msg -t get_version

cp tests/fixtures/screenshot.png "$out/input.png"
export XDG_CONFIG_HOME="$PWD/$out/xdg"
"$bin" -o "$out/saved.png" "$out/input.png" 2>"$out/editor.log" &
editor=$!
pids+=($editor)
wait_for "editor window" editor_visible
sleep 0.4

# 1. Editor visible, not armed: `felt --capture` is a picker of its own.
"$bin" --capture -o "$out/solo.png" 2>"$out/solo.log" &
solo=$!
wait_for "standalone picker" picker_open
sleep 0.3
xdotool key Escape
status=0
wait $solo || status=$?
[ "$status" -eq 1 ] || fail "Esc in the standalone picker gave exit status $status, expected 1"
editor_visible || fail "the editor went away during the standalone picker"
[ ! -e "$out/solo.png" ] || fail "a cancelled standalone picker wrote a file"

# 2. Print, Print: hide, then pick, then the capture joins the session.
xdotool key Print
wait_for "editor hidden by the first Print" armed_times 1
wait_for "editor window gone" editor_hidden
xdotool key Print
wait_for "picker from the second Print" picker_open
sleep 0.3
drag 500 400 800 600
wait_for "editor back after the capture" editor_visible
sleep 0.4

# 3. Print arms the editor, `felt --capture` makes it run the picker.
xdotool key Print
wait_for "editor armed again" armed_times 2
wait_for "editor window gone" editor_hidden
status=0
timeout 5 "$bin" --capture 2>"$out/client.log" || status=$?
[ "$status" -eq 0 ] || fail "felt --capture next to an armed editor gave exit status $status, expected 0"
wait_for "picker from the armed editor" picker_open
sleep 0.3
drag 500 400 700 500
wait_for "editor back after the capture" editor_visible
sleep 0.4

# 4. Save, quit, check the montage: 96 px padding, 64 px between images,
# images share the top edge.
w=$(xdotool search --onlyvisible --class '^felt$' | head -1)
xdotool windowfocus --sync "$w"
xdotool key ctrl+s
for _ in $(seq 50); do [ -s "$out/saved.png" ] && break; sleep 0.1; done
sleep 0.2
xdotool key Escape
for _ in $(seq 30); do kill -0 "$editor" 2>/dev/null || break; sleep 0.1; done
if kill -0 "$editor" 2>/dev/null; then fail "the editor did not quit on Esc after save"; fi
[ -f "$out/saved.png" ] || fail "Ctrl+S wrote nothing"
want=$((96 + 1200 + 64 + 300 + 64 + 200 + 96))x$((96 + 750 + 96))
[ "$(size_of "$out/saved.png")" = "$want" ] || fail "saved $(size_of "$out/saved.png"), expected $want (the screenshot and two captures)"
# Neither capture shows the editor: the screen under i3 is one flat colour.
for spot in 1510+196 1824+146; do
  colors=$(magick "$out/saved.png" -crop "40x40+${spot%+*}+${spot#*+}" +repage -unique-colors txt:- | tail -n +2 | wc -l)
  [ "$colors" -eq 1 ] || fail "capture at ${spot/+/,} has $colors colours, expected the flat screen (the editor was in the picture)"
done
echo "i3-smoke: OK ($out/saved.png)"
