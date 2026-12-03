#!/usr/bin/env bash
# Print hand-off in a Wayland session, on a headless sway (run through `zig build smoke-wl`).
# The editor (an XWayland client) publishes its state in the root property _FELT_EDITOR
# (window, 1 visible / 2 armed / 3 busy); `felt --capture` is the Print binding's client.
#   a capture from a standalone picker, then felt --capture x2: the first hides the editor,
#     the second picks and the capture joins the session (CA-21), the states go 1 2 3 1 (CA-20);
#   felt --capture x2 within 200 ms: the copy does not hold the editor (CA-27);
#   felt --capture during the editor's picker, and one launched right after the request that
#     starts it: exit 0, nothing disturbed, the editor is not hidden again afterwards (CA-23);
#   felt IMG serves Print the same way; a second editor says so and publishes nothing (CA-22);
#   a dead editor's property is replaced (CA-20); a Wayland editor takes no Print grab (CA-28).
set -euo pipefail
bin=${1:?usage: wl-handoff-smoke.sh FELT WL-POINTER X-STATE}
pointer=${2:?}
xstate=${3:?}
out=test-out/wl-handoff-smoke
mkdir -p "$out"
find "$out" -mindepth 1 -delete

for tool in swaymsg xdotool magick Xvfb; do
  command -v "$tool" >/dev/null || { echo "wl-handoff-smoke: $tool not found" >&2; exit 2; }
done

pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true' EXIT
fail() { echo "wl-handoff-smoke: $1" >&2; tail -n 15 "$out"/*.log >&2 || true; exit 1; }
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
no_editor() { ! swaymsg -t get_tree | grep -q '"class": "felt"'; }
gone() { ! kill -0 "$1" 2>/dev/null; }
# The published "WINDOW, STATE" (empty: none), read by tools/x-state.
# A failing x-state (no X server) is a marker, never an empty answer: no_state must not pass on it.
published() { "$xstate" 2>&1 || echo "x-state failed"; }
state() { published | sed 's/.*, //'; }
winid() { published | sed 's/,.*//'; }
state_is() { [ "$(state)" = "$1" ]; }
no_state() { [ -z "$(published)" ]; }
status=0
wait_exit() { wait_for "pid $1 exits" gone "$1"; status=0; wait "$1" || status=$?; }
client() { # name: felt --capture, its status in $status, 5 s at most
  status=0
  timeout 5 "$bin" --capture --timing 2>"$out/$name.log" || status=$?
}
pixel() { magick "$1" -format "%[hex:p{$2,$3}]" info: | cut -c1-6 | tr A-F a-f; }
size() { magick identify -format '%wx%h' "$1"; }

for o in $(swaymsg -t get_outputs | grep -o '"name": "HEADLESS-[0-9]*"' | grep -v 'HEADLESS-1"' | cut -d'"' -f4); do swaymsg output "$o" unplug >/dev/null; done
swaymsg output HEADLESS-1 pos 0 0 >/dev/null
BLUE=336699
export XDG_CONFIG_HOME="$PWD/$out/xdg"

# Sample the published state all along: consecutive duplicates collapse to the sequence.
( while :; do printf '%s\n' "$(state)"; sleep 0.02; done >"$out/states.raw" ) &
pids+=($!)
sequence() { grep -v '^$' "$out/states.raw" | uniq | tr '\n' ' '; }

# A capture from a standalone picker starts an editor that serves Print at once (the lock is let go).
"$bin" --capture --timing -o "$out/session.png" 2>"$out/editor.log" &
editor=$!
pids+=($editor)
wait_for "the picker" has "$out/editor.log" 'first picker frame'
sleep 0.3
"$pointer" drag 100 100 700 500
wait_for "the editor has the focus" editor_focused
wait_for "visible is published" state_is 1
win1=$(winid)

# CA-21: felt --capture (Print) twice. The first hides the editor and arms it.
name=print1; client
[ "$status" = 0 ] || fail "the first felt --capture exited $status, expected 0"
wait_for "the editor is hidden" no_editor
wait_for "armed is published" state_is 2
has "$out/editor.log" 'editor hidden' || fail "the editor did not say it was hidden"
# The second picks: busy at once, then the picker. A third client started right behind it
# (the hide takes 200 ms) either sees busy and leaves, or its request is queued before busy was
# seen: either way it must not hide the editor again after the picker (CA-20, CA-23).
name=print2; client
[ "$status" = 0 ] || fail "the second felt --capture exited $status, expected 0"
name=quick; client
[ "$status" = 0 ] || fail "a felt --capture right behind the picker's request exited $status, expected 0"
has "$out/quick.log" 'first picker frame' && fail "a client right behind the picker's request opened a picker of its own"
wait_for "busy is published" state_is 3
wait_for "the editor's picker" has "$out/editor.log" 'first picker frame'
# CA-23: a client during the editor's picker leaves it alone.
sleep 0.3
name=during; client
[ "$status" = 0 ] || fail "felt --capture during a picker exited $status, expected 0"
has "$out/during.log" 'first picker frame' && fail "a second overlay appeared during the picker"
state_is 3 || fail "the picker was disturbed (state $(state))"
"$pointer" drag 500 400 800 600
wait_for "the editor is back, focused" editor_focused
wait_for "visible again" state_is 1
[ "$(winid)" = "$win1" ] || fail "the editor window changed"
# Whatever the quick client queued would act now: the editor must stay visible, focused.
sleep 0.6
state_is 1 || fail "the editor is not visible a moment after the picker (state $(state))"
editor_focused || fail "the editor lost the focus after the picker"
seq=$(sequence)
[ "$seq" = "1 2 3 1 " ] || fail "published states: $seq, expected exactly 1 2 3 1"
xdotool key ctrl+s
wait_for "Ctrl+S wrote the montage" test -s "$out/session.png"
# 96 px padding, 64 between images: the 600x400 first capture, then 300x200.
want=$((96 + 600 + 64 + 300 + 96))x$((96 + 400 + 96))
[ "$(size "$out/session.png")" = "$want" ] || fail "montage $(size "$out/session.png"), expected $want"
[ "$(pixel "$out/session.png" $((96 + 600 + 64 + 20)) $((96 + 20)))" = $BLUE ] || fail "the second capture is not the bare screen"
# CA-21: ctrl+z takes back exactly that capture (one undo step), ctrl+shift+z puts it back.
unlink "$out/session.png"
xdotool key ctrl+z
xdotool key ctrl+s
wait_for "Ctrl+S wrote the montage without the capture" test -s "$out/session.png"
want1=$((96 + 600 + 96))x$((96 + 400 + 96))
[ "$(size "$out/session.png")" = "$want1" ] || fail "after ctrl+z the montage is $(size "$out/session.png"), expected $want1"
unlink "$out/session.png"
xdotool key ctrl+shift+z
xdotool key ctrl+s
wait_for "Ctrl+S wrote the montage again" test -s "$out/session.png"
[ "$(size "$out/session.png")" = "$want" ] || fail "after ctrl+shift+z the montage is $(size "$out/session.png"), expected $want"

# CA-27: two requests within 200 ms with the editor visible: the copy does not hold the editor.
unlink "$out/session.png"
( timeout 5 "$bin" --capture 2>"$out/a.log" ) &
a=$!
( timeout 5 "$bin" --capture 2>"$out/b.log" ) &
b=$!
wait "$a" || fail "the first of two quick requests failed"
wait "$b" || fail "the second of two quick requests failed"
wait_for "the picker of the second request" state_is 3
sleep 0.5
"$pointer" drag 300 300 560 480
wait_for "the editor is back" editor_focused
xdotool key ctrl+s
wait_for "Ctrl+S wrote the montage" test -s "$out/session.png"
# The newest capture is the last image, 260x180, at the right: it shows the bare screen.
w=$(size "$out/session.png")
[ "$(pixel "$out/session.png" $((${w%x*} - 96 - 20)) 120)" = $BLUE ] || fail "the quick double request captured the editor"
xdotool key Escape
wait_exit "$editor"
no_state || fail "the editor left its state behind on exit: $(published)"

# CA-22: felt IMG serves Print the same way; a second editor says so, publishes nothing.
cp tests/fixtures/screenshot.png "$out/input.png"
"$bin" -o "$out/one.png" "$out/input.png" 2>"$out/one.log" &
one=$!
pids+=($one)
wait_for "felt IMG has the focus" editor_focused
wait_for "visible is published" state_is 1
win_one=$(winid)
# The "+" button (top left at 1080p) hides a served editor and arms it; felt --capture then picks.
felts() { swaymsg -t get_tree | grep -c '"class": "felt"' || true; }
plus() { xdotool mousemove --sync 160 60 click 1; }
plus
wait_for "+ arms the editor" state_is 2
wait_for "+ hides the editor" no_editor
name=plus; client
[ "$status" = 0 ] || fail "felt --capture after + exited $status"
wait_for "the picker of the armed editor" state_is 3
sleep 0.3
"$pointer" drag 100 100 300 300
wait_for "the editor is back" editor_focused
wait_for "visible again" state_is 1
[ "$(winid)" = "$win_one" ] || fail "the editor window changed"
"$bin" -o "$out/two.png" "$out/input.png" 2>"$out/two.log" &
two=$!
pids+=($two)
wait_for "the second editor says it serves nothing" has "$out/two.log" 'already serves Print'
[ "$(winid)" = "$win_one" ] || fail "the second editor published its window"
# B1: "+" on an editor that serves nothing must not hide it (nothing could bring it back).
sleep 0.5
[ "$(felts)" = 2 ] || fail "expected two editors on screen, found $(felts)"
plus
sleep 1
[ "$(felts)" = 2 ] || fail "+ in the second editor hid a window (now $(felts)); it is served by nobody"
state_is 1 || fail "+ in the second editor changed the published state to $(state)"
kill "$two"
wait "$two" 2>/dev/null || true
sleep 0.3
[ "$(winid)" = "$win_one" ] || fail "the second editor's exit cleared the first one's state"
name=imgprint; client
[ "$status" = 0 ] || fail "felt --capture next to felt IMG exited $status"
wait_for "felt IMG is armed" state_is 2
# CA-22: the second felt --capture picks and the capture joins felt IMG's montage.
name=imgprint2; client
[ "$status" = 0 ] || fail "the second felt --capture next to felt IMG exited $status"
wait_for "felt IMG's picker" state_is 3
sleep 0.3
"$pointer" drag 200 200 500 400
wait_for "felt IMG is back" editor_focused
wait_for "felt IMG is visible again" state_is 1
xdotool key ctrl+s
wait_for "felt IMG wrote its montage" test -s "$out/one.png"
in_w=$(magick identify -format '%w' "$out/input.png")
in_h=$(magick identify -format '%h' "$out/input.png")
# The image, the 200x200 capture made after "+", then this 300x200 one.
want=$((96 + in_w + 64 + 200 + 64 + 300 + 96))x$((96 + (in_h > 200 ? in_h : 200) + 96))
[ "$(size "$out/one.png")" = "$want" ] || fail "felt IMG's montage is $(size "$out/one.png"), expected $want"

# CA-20, dead window: the editor dies without cleaning up; the stale property is replaced.
kill -9 "$one"
wait "$one" 2>/dev/null || true
[ -n "$(published)" ] || fail "no stale property to test (the editor cleaned up after SIGKILL?)"
"$bin" --capture --timing -o "$out/stale.png" 2>"$out/stale.log" &
stale=$!
pids+=($stale)
wait_for "a picker of its own, not a hand-off to a dead window" has "$out/stale.log" 'first picker frame'
"$pointer" move 500 500 sleep 100 press 273 release 273
wait_exit "$stale"
[ "$status" = 1 ] || fail "the picker after a dead editor exited $status, expected 1"
# A new felt IMG after the crash publishes its state again and serves Print. Its window id may
# be the dead one's (XWayland hands a freed client's id range to the next client: seen), so it is
# the hand-off that proves the editor is alive.
"$bin" -o "$out/three.png" "$out/input.png" 2>"$out/three.log" &
three=$!
pids+=($three)
wait_for "a new felt IMG publishes visible" state_is 1
wait_for "the new felt IMG has the focus" editor_focused
name=after_crash; client
[ "$status" = 0 ] || fail "felt --capture next to the new felt IMG exited $status"
wait_for "the new felt IMG is armed by the hand-off" state_is 2
kill "$three"
wait "$three" 2>/dev/null || true

# CA-28: a Wayland-session editor takes no Print grab. On a bare X server where an X11-session
# editor holds it, the Wayland one is silent; an X11 one that comes after complains (control).
Xvfb :78 -screen 0 1920x1080x24 -nolisten tcp 2>"$out/xvfb.log" &
pids+=($!)
wait_for "Xvfb :78" test -S /tmp/.X11-unix/X78
DISPLAY=:78 WAYLAND_DISPLAY= "$bin" -o "$out/x1.png" "$out/input.png" 2>"$out/x11a.log" &
pids+=($!)
sleep 1
has "$out/x11a.log" 'cannot grab' && fail "the first X11 editor could not grab Print: $(cat "$out/x11a.log")"
DISPLAY=:78 "$bin" --timing -o "$out/x2.png" "$out/input.png" 2>"$out/wl.log" &
pids+=($!)
DISPLAY=:78 WAYLAND_DISPLAY= "$bin" -o "$out/x3.png" "$out/input.png" 2>"$out/x11b.log" &
pids+=($!)
wait_for "the control (an X11 editor) reports the held grab" has "$out/x11b.log" 'cannot grab'
# The grab is taken right after the first frame: the Wayland-session editor must be past it.
wait_for "the Wayland-session editor has its first frame" has "$out/wl.log" 'first frame on screen'
sleep 0.5
has "$out/wl.log" 'grab' && fail "a Wayland-session editor tried to grab Print: $(cat "$out/wl.log")"
echo "wl-handoff-smoke: OK"
