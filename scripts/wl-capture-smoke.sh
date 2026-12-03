#!/usr/bin/env bash
# Wayland capture picker on a headless sway (run through `zig build smoke-wl`, inside
# tools/dev/sway-headless.sh). The real picker, driven by tools/wl-pointer's REAL drags:
#   one output: drag 400x300 -> the editor opens on exactly that (CA-8), a click on the
#   background takes the output (CA-18), Esc and right click cancel (CA-9), a second
#   picker exits quietly (CA-24), the lock is not inherited by wl-copy (CA-26);
#   two outputs (1x and 2x, different backgrounds): a drag inside each keeps its native
#   resolution, a drag over both, either way, is cut at scale 2 with no gap (CA-11, CA-12).
# Keys: wtype numbers the keys it uses from 1, so its first key is evdev 1 = Esc, by
# chance; Tab (15) cannot be sent this way (see docs/testing.md).
set -euo pipefail
bin=${1:?usage: wl-capture-smoke.sh FELT WL-POINTER WL-SHOT}
pointer=${2:?}
shot=${3:?}
out=test-out/wl-capture-smoke
mkdir -p "$out"
find "$out" -mindepth 1 -delete

for tool in swaymsg wtype xdotool wl-paste magick; do
  command -v "$tool" >/dev/null || { echo "wl-capture-smoke: $tool not found" >&2; exit 2; }
done

pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true' EXIT
fail() { echo "wl-capture-smoke: $1" >&2; tail -n 15 "$out"/*.log >&2 || true; exit 1; }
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

# Start `felt --capture` (log: $out/NAME.log) and wait for its first picker frame.
picker=0
start_picker() { # name [felt args]
  local name=$1; shift
  XDG_CONFIG_HOME="$PWD/$out/xdg" "$bin" --capture --timing -o "$out/$name.png" "$@" 2>"$out/$name.log" &
  picker=$!
  pids+=($picker)
  wait_for "$name: the first picker frame" has "$out/$name.log" 'first picker frame'
  sleep 0.3 # the seat's keyboard focus follows the mapped overlay
}
status=0
wait_exit() { # pid: its exit status in $status
  wait_for "pid $1 exits" gone "$1"
  status=0
  wait "$1" || status=$?
}
# A capture of the pointer commands (an `--extent` for a layout wider than one output),
# the editor opens on it, Ctrl+S saves it, Esc quits it.
extent=1920x1080
shoot() { # name pointer-command...
  local name=$1; shift
  start_picker "$name"
  "$pointer" --extent "$extent" "$@"
  wait_for "$name: the editor has the focus" editor_focused
  xdotool key ctrl+s
  wait_for "$name: Ctrl+S wrote the file" test -s "$out/$name.png"
  sleep 0.2
  xdotool key Escape
  wait_exit "$picker"
  [ "$status" = 0 ] || fail "$name: the editor exited with $status"
}
pixel() { magick "$out/$1.png" -format "%[hex:p{$2,$3}]" info: | cut -c1-6 | tr A-F a-f; }
size() { magick identify -format '%wx%h' "$out/$1.png"; }
colors() { magick "$out/$1.png" -format '%k' info:; }

# The outputs other than HEADLESS-1 (the headless backend numbers them on).
extra_outputs() { swaymsg -t get_outputs | grep -o '"name": "HEADLESS-[0-9]*"' | grep -v 'HEADLESS-1"' | cut -d'"' -f4; }
# Start from one 1920x1080 output (earlier smokes may have added one).
for o in $(extra_outputs); do swaymsg output "$o" unplug >/dev/null; done
swaymsg output HEADLESS-1 pos 0 0 >/dev/null
BLUE=336699
RED=993333

# CA-8: a real drag of 400x300, released: the editor shows exactly that, in the background colour.
shoot one drag 400 300 800 600
[ "$(size one)" = 400x300 ] || fail "one output: a 400x300 drag gave $(size one)"
[ "$(colors one)" = 1 ] && [ "$(pixel one 5 5)" = $BLUE ] || fail "one output: the image is not the background colour"

# CA-18 (background): a click takes the whole output.
shoot click1 move 700 500 sleep 100 press release
[ "$(size click1)" = 1920x1080 ] || fail "a click gave $(size click1), not the output"

# CA-9: Esc, then a right click, cancel: exit 1, no editor.
start_picker esc
for _ in $(seq 20); do wtype -k Escape; sleep 0.2; gone "$picker" && break; done
wait_exit "$picker"
[ "$status" = 1 ] || fail "Esc: exit status $status, expected 1"
no_editor || fail "Esc: an editor opened"
start_picker rclick
"$pointer" move 500 500 sleep 100 press 273 release 273
wait_exit "$picker"
[ "$status" = 1 ] || fail "right click: exit status $status, expected 1"
no_editor || fail "right click: an editor opened"

# CA-24: a second picker while one runs exits 0 at once and stacks no overlay.
start_picker first
first=$picker
# The lock is held by this picker, and its fd is close-on-exec (a detached wl-copy never keeps it).
lock_fd=$(find /proc/"$first"/fd -lname '*/felt-*.lock' -print -quit)
[ -n "$lock_fd" ] || fail "the picker holds no lock file"
flags=$(awk '/^flags:/ {print $2}' /proc/"$first"/fdinfo/"$(basename "$lock_fd")")
[ $((8#$flags & 8#2000000)) -ne 0 ] || fail "the lock fd is not close-on-exec (flags $flags)"
status=0
timeout 5 "$bin" --capture --timing -o "$out/second.png" 2>"$out/second.log" || status=$?
[ "$status" = 0 ] || fail "a second picker exited $status, expected 0"
has "$out/second.log" 'first picker frame' && fail "a second picker showed an overlay"
kill -0 "$first" 2>/dev/null || fail "the first picker was disturbed"
"$pointer" move 500 500 sleep 100 press 273 release 273
wait_exit "$first"

# CA-26: Ctrl+C, quit, then a new picker opens. What this proves end to end: the next picker is
# not refused while wl-copy still serves the clipboard. It does not prove that wl-copy holds no lock:
# the lock is let go as soon as the editor shows (before Ctrl+C), so a leaked fd would not show here.
# The close-on-exec proof is the fdinfo check above plus the capture_lock unit test.
# (wl-smoke.sh left its own wl-copy serving: empty the clipboard so that only this Ctrl+C counts.)
wl-copy --clear
wait_for "the clipboard is empty" bash -c "! wl-paste --list-types 2>/dev/null | grep -qx image/png"
! pgrep -x wl-copy >/dev/null || fail "a wl-copy still serves the clipboard after --clear"
start_picker copy
"$pointer" drag 100 100 300 250
wait_for "copy: the editor has the focus" editor_focused
xdotool key ctrl+c
wait_for "Ctrl+C: image/png on the clipboard" bash -c "wl-paste --list-types | grep -qx image/png"
# CA-29: what the clipboard holds is the export, not just a type.
wl-paste --type image/png >"$out/clip.png"
[ "$(magick identify -format '%wx%h' "$out/clip.png")" = 200x150 ] || fail "the clipboard image is $(magick identify -format '%wx%h' "$out/clip.png"), expected 200x150"
[ "$(magick "$out/clip.png" -format '%[hex:p{5,5}]' info: | cut -c1-6 | tr A-F a-f)" = $BLUE ] || fail "the clipboard image is not the picked screen"
xdotool key Escape
wait_exit "$picker"
pgrep -x wl-copy >/dev/null || fail "no wl-copy serves the clipboard after felt exited"
start_picker after_copy
"$pointer" move 500 500 sleep 100 press 273 release 273
wait_exit "$picker"
[ "$status" = 1 ] || fail "after a copy: exit status $status"
wl-paste --list-types | grep -qx image/png || fail "the clipboard was lost"

# CA-10: with a delay, the image is the screen after the delay and without the overlay: the
# background changes while the delay runs, and the capture has the new colour, not the dimmed
# old one. (--delay stands in for Tab, which wtype cannot send.)
start_picker delay --delay 2
"$pointer" drag 400 300 800 600
t0=$(date +%s%N)
sleep 0.5
swaymsg output HEADLESS-1 bg '#cc9933' solid_color >/dev/null
wait_for "delay: the editor has the focus" editor_focused
waited=$(( ($(date +%s%N) - t0) / 1000000 ))
[ "$waited" -ge 1700 ] || fail "the capture came ${waited} ms after the release, expected the 2 s delay"
xdotool key ctrl+s
wait_for "delay: Ctrl+S wrote the file" test -s "$out/delay.png"
sleep 0.2
xdotool key Escape
wait_exit "$picker"
swaymsg output HEADLESS-1 bg "#$BLUE" solid_color >/dev/null
[ "$(size delay)" = 400x300 ] && [ "$(colors delay)" = 1 ] && [ "$(pixel delay 5 5)" = cc9933 ] || fail "delay: the capture is $(size delay) $(pixel delay 5 5), expected 400x300 cc9933 (the live screen)"

# Two outputs: 1x at 0,0 (blue) and 2x at 1920,0 (red): 3200x1080 logical, S = 2.
swaymsg create_output >/dev/null
second=$(extra_outputs)
[ -n "$second" ] || fail "create_output made no output"
swaymsg output "$second" resolution 2560x1440 scale 2 pos 1920 0 >/dev/null
swaymsg output HEADLESS-1 pos 0 0 >/dev/null
swaymsg output "$second" bg "#$RED" solid_color >/dev/null
sleep 0.5
extent=3200x1080

# What the compositor shows while the picker is up: each output darker than its background,
# and still its own (the slice of each overlay lands on its own output, at any scale).
start_picker dim
"$shot" 2>"$out/dim.shots" || fail "wl-shot failed: $(cat "$out/dim.shots")"
dimmer() { # hex AARRGGBB, background RRGGBB: every channel lower or equal, not all equal
  local p=$((16#${1:2})) b=$((16#$2)) lower=0 i
  for i in 16 8 0; do
    local pc=$(( (p >> i) & 255 )) bc=$(( (b >> i) & 255 ))
    [ "$pc" -le "$bc" ] || return 1
    [ "$pc" -lt "$bc" ] && lower=1
  done
  [ "$lower" = 1 ]
}
while read -r _ name dims _ _ _ f c; do
  case $name in HEADLESS-1) bg=$BLUE; want=1920x1080 ;; *) bg=$RED; want=2560x1440 ;; esac
  [ "$dims" = "$want" ] || fail "overlay screen $name: $dims, expected $want"
  dimmer "${f#first=0x}" "$bg" && dimmer "${c#center=0x}" "$bg" || fail "$name is not dimmed: $f $c"
done <"$out/dim.shots"
[ "$(wc -l <"$out/dim.shots")" = 2 ] || fail "expected two outputs in: $(cat "$out/dim.shots")"
"$pointer" --extent "$extent" move 500 500 sleep 100 press 273 release 273
wait_exit "$picker"

# CA-11: inside the 1x output, native; inside the 2x output, native (twice the logical size).
shoot in1 drag 400 300 800 600
[ "$(size in1)" = 400x300 ] && [ "$(colors in1)" = 1 ] && [ "$(pixel in1 5 5)" = $BLUE ] || fail "in the 1x output: $(size in1)"
shoot in2 drag 2100 100 2500 400
[ "$(size in2)" = 800x600 ] && [ "$(colors in2)" = 1 ] && [ "$(pixel in2 5 5)" = $RED ] || fail "in the 2x output: $(size in2), expected 800x600 native"

# CA-11 and CA-12: pressed on one output, released on the other; the edge at logical x = 1920
# is at column 240 of the image (S = 2): blue before it, red from it, no gap (two colours only).
for dir in "1800 200 2200 500" "2200 500 1800 200"; do
  name=over_${dir// /_}
  shoot "$name" drag $dir
  [ "$(size "$name")" = 800x600 ] || fail "drag $dir: $(size "$name"), expected 800x600 (scale 2)"
  [ "$(pixel "$name" 239 10)" = $BLUE ] && [ "$(pixel "$name" 240 10)" = $RED ] || fail "drag $dir: the edge is not at column 240"
  [ "$(colors "$name")" = 2 ] || fail "drag $dir: $(colors "$name") colours, a gap or an overlap"
done

# CA-18 (background) with two outputs: a click takes the output under it, at its native size.
shoot click2 move 2400 300 sleep 100 press release
[ "$(size click2)" = 2560x1440 ] && [ "$(pixel click2 9 9)" = $RED ] || fail "a click on the 2x output gave $(size click2)"

# The editor is an X client. A fake notify-send records what would be shown.
mkdir -p "$out/bin" "$out/home"
cat >"$out/bin/notify-send" <<'FAKE'
#!/bin/sh
printf '%s\n' "$*" >>"$(dirname "$0")/../notify.log"
FAKE
chmod +x "$out/bin/notify-send"
export PATH="$PWD/$out/bin:$PATH"
notified() { grep -q "$1" "$out/notify.log" 2>/dev/null; }

# CA-16: an X server that answers the probe but cannot host the editor (16-bit depth): the
# selection is not lost, it is written to $HOME/<unix time>.png and the path is shown.
command -v Xvfb >/dev/null || { echo "wl-capture-smoke: Xvfb not found" >&2; exit 2; }
Xvfb :77 -screen 0 800x600x16 -nolisten tcp 2>"$out/xvfb.log" &
pids+=($!)
wait_for "the 16-bit Xvfb" test -S /tmp/.X11-unix/X77
DISPLAY=:77 HOME="$PWD/$out/home" XDG_CONFIG_HOME="$PWD/$out/xdg" "$bin" --capture --timing 2>"$out/fallback.log" &
picker=$!
pids+=($picker)
wait_for "fallback: the first picker frame" has "$out/fallback.log" 'first picker frame'
sleep 0.3
"$pointer" --extent "$extent" drag 400 300 800 600
wait_exit "$picker"
[ "$status" = 1 ] || fail "no editor: exit status $status, expected 1"
# Exactly $HOME/<unix time>.png, the time being now.
saved=$(find "$out/home" -maxdepth 1 -regextype posix-extended -regex '.*/[0-9]+\.png' -print -quit)
[ -n "$saved" ] || fail "the capture was not saved under HOME as <unix time>.png (found: $(ls "$out/home"))"
stamp=$(basename "$saved" .png)
now=$(date +%s)
[ "$stamp" -ge $((now - 30)) ] && [ "$stamp" -le "$now" ] || fail "the saved name $stamp is not a recent unix time (now $now)"
[ "$(find "$out/home" -type f | wc -l)" = 1 ] || fail "more than one file under HOME"
[ "$(magick identify -format '%wx%h' "$saved")" = 400x300 ] || fail "the saved capture is not 400x300"
has "$out/fallback.log" "capture is saved to .*$(basename "$saved")" || fail "the path was not reported on stderr"
wait_for "a notification with the path" notified "capture saved.*$(basename "$saved")"

# CA-15: no X display for the editor (the probe fails): the error comes before the picker,
# no overlay, exit 1, a notification.
status=0
DISPLAY=:98 timeout 10 "$bin" --capture --timing -o "$out/nox.png" 2>"$out/nox.log" || status=$?
[ "$status" = 1 ] || fail "without an X display: exit status $status, expected 1"
has "$out/nox.log" 'first picker frame' && fail "without an X display: the picker was shown"
has "$out/nox.log" 'XWayland' || fail "without an X display: the error does not name XWayland: $(cat "$out/nox.log")"
wait_for "a notification for the missing X display" notified 'capture failed.*XWayland'
# A rotated or flipped output (CA-11 spirit, review B4): the copy is put back upright. A red
# floating window sits at a known place of the logical screen; for each of the 8 transforms the
# compositor's copy must show it exactly there, on a screen of the logical size.
for o in $(extra_outputs); do swaymsg output "$o" unplug >/dev/null; done
swaymsg output HEADLESS-1 pos 0 0 >/dev/null
swaymsg 'for_window [app_id="^p[0-9]$"] floating enable' >/dev/null
foot --app-id=p1 -o colors.background=ff0000 sleep 1000 2>"$out/p1.log" &
pids+=($!)
wait_for "the red window" bash -c "swaymsg -t get_tree | grep -q '\"app_id\": \"p1\"'"
sleep 0.5
swaymsg '[app_id="p1"] resize set 400 200, move absolute position 60 40' >/dev/null
for t in normal 90 180 270 flipped flipped-90 flipped-180 flipped-270; do
  swaymsg output HEADLESS-1 transform $t >/dev/null
  sleep 0.8
  read -r wx wy ww wh <<<"$(swaymsg -t get_tree | awk '/"rect": \{/ {r=1;n=0;next} r && /"(x|y|width|height)":/ {split($0,p,":"); gsub(/[^0-9-]/,"",p[2]); v[n++]=p[2]; if(n==4){rect=v[0]" "v[1]" "v[2]" "v[3]; r=0}} /"app_id": "p1"/ {print rect; exit}')"
  case $t in *90 | *270) lw=1080 lh=1920 ;; *) lw=1920 lh=1080 ;; esac
  got=$("$shot" --find ff0000 2>&1 | grep -E '^(shot|bbox) HEADLESS-1' | sed -E 's/^shot HEADLESS-1 ([0-9x]+) .*/\1/; s/^bbox HEADLESS-1 //' | paste -sd' ')
  want="${lw}x${lh} $wx,$wy,$((wx + ww - 1)),$((wy + wh - 1))"
  [ "$got" = "$want" ] || fail "transform $t: the copy shows '$got', expected '$want'"
done
# End to end on a 90 degree output: the picker's click on the window gives that window, upright.
swaymsg output HEADLESS-1 transform 90 >/dev/null
sleep 0.8
read -r wx wy ww wh <<<"$(swaymsg -t get_tree | awk '/"rect": \{/ {r=1;n=0;next} r && /"(x|y|width|height)":/ {split($0,p,":"); gsub(/[^0-9-]/,"",p[2]); v[n++]=p[2]; if(n==4){rect=v[0]" "v[1]" "v[2]" "v[3]; r=0}} /"app_id": "p1"/ {print rect; exit}')"
extent=1080x1920
shoot rotated move $((wx + ww / 2)) $((wy + wh / 2)) sleep 100 press release
[ "$(size rotated)" = "${ww}x${wh}" ] || fail "rotated output: a click on the window gave $(size rotated), expected ${ww}x${wh}"
# (foot's cursor block is at the top left: look at the far corner)
[ "$(pixel rotated $((ww - 5)) $((wh - 5)))" = ff0000 ] || fail "rotated output: the window is not red"
shoot rotated_bg move 1000 1800 sleep 100 press release
[ "$(size rotated_bg)" = 1080x1920 ] || fail "rotated output: a click on the background gave $(size rotated_bg)"
swaymsg output HEADLESS-1 transform normal >/dev/null
swaymsg '[app_id="p1"] kill' >/dev/null || true
extent=1920x1080
echo "wl-capture-smoke: OK"
