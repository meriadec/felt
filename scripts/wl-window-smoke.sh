#!/usr/bin/env bash
# The picker's window list from sway's tree, on a headless sway (run through `zig build smoke-wl`).
# Real foot clients; the picker is driven by tools/wl-pointer:
#   two tiled windows (gaps leave the background visible): a click on one captures that
#   window, at its size; a click on the background captures the whole output (CA-18);
#   a floating window over another is chosen first, whichever is on top on the screen
#   (the stack order of the tree is checked against the compositor's own copy, CA-19);
#   a window that is not visible (other workspace) is not offered.
# A `swaymsg -t get_tree` per scenario is kept in test-out/wl-window-smoke/trees: the
# fixtures of src/backend/sway_tree.zig (tests/fixtures/sway) are copies of them.
set -euo pipefail
bin=${1:?usage: wl-window-smoke.sh FELT WL-POINTER WL-SHOT}
pointer=${2:?}
shot=${3:?}
out=test-out/wl-window-smoke
mkdir -p "$out"
find "$out" -mindepth 1 -delete
fixtures=$out/trees
mkdir -p "$fixtures"

for tool in swaymsg xdotool magick foot; do
  command -v "$tool" >/dev/null || { echo "wl-window-smoke: $tool not found" >&2; exit 2; }
done

pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true' EXIT
fail() { echo "wl-window-smoke: $1" >&2; tail -n 15 "$out"/*.log >&2 || true; exit 1; }
wait_for() { # description command...
  local what=$1; shift
  for _ in $(seq 80); do "$@" >/dev/null 2>&1 && return 0; sleep 0.1; done
  fail "timeout: $what"
}
has() { grep -q "$2" "$1"; }
gone() { ! kill -0 "$1" 2>/dev/null; }
status=0
wait_exit() { wait_for "pid $1 exits" gone "$1"; status=0; wait "$1" || status=$?; }
size() { magick identify -format '%wx%h' "$1"; }
dump() { swaymsg -t get_tree >"$fixtures/$1.json"; }
# "X Y W H" of the view whose app id is $1 (a node's "rect" precedes its "app_id" in the tree).
rect_of() {
  swaymsg -t get_tree | awk -v id="$1" '
    /"rect": \{/ { r = 1; n = 0; next }
    r && /"(x|y|width|height)":/ { split($0, p, ":"); gsub(/[^0-9-]/, "", p[2]); v[n++] = p[2]; if (n == 4) { rect = v[0] " " v[1] " " v[2] " " v[3]; r = 0 } }
    $0 ~ "\"app_id\": \"" id "\"" { print rect; exit }'
}
views_up() { [ "$(swaymsg -t get_tree | grep -c '"app_id": "[a-z][0-9]"')" -ge "$1" ]; }
editor_focused() { swaymsg -t get_tree | awk '/"focused": true/ {f=1} f && /"class":/ {print; exit}' | grep -q felt; }

term() { # app_id colour: a foot window with its own background colour
  foot --app-id="$1" -o "colors.background=$2" sleep 1000 2>"$out/$1.log" &
  pids+=($!)
}
close_all() {
  swaymsg '[app_id="^[a-z][0-9]$"] kill' >/dev/null 2>&1 || true
  for _ in $(seq 30); do [ "$(swaymsg -t get_tree | grep -c '"app_id": "[a-z][0-9]"')" = 0 ] && break; sleep 0.1; done
}
# A picker, then the pointer commands; the editor saves its image and quits.
shoot() { # name pointer-command...
  local name=$1; shift
  XDG_CONFIG_HOME="$PWD/$out/xdg" "$bin" --capture --timing -o "$out/$name.png" 2>"$out/$name.log" &
  local p=$!
  pids+=($p)
  wait_for "$name: the first picker frame" has "$out/$name.log" 'first picker frame'
  sleep 0.3
  "$pointer" "$@"
  wait_for "$name: the editor has the focus" editor_focused
  xdotool key ctrl+s
  wait_for "$name: Ctrl+S wrote the file" test -s "$out/$name.png"
  sleep 0.2
  xdotool key Escape
  wait_exit "$p"
}
pixel() { magick "$1" -format "%[hex:p{$2,$3}]" info: | cut -c1-6 | tr A-F a-f; }
click() { echo "move $1 $2 sleep 100 press release"; }
center_colour() { "$shot" 2>&1 | awk '/^shot HEADLESS-1/ {sub(/.*center=0x/, ""); print tolower(substr($0, 3, 6))}'; }

for o in $(swaymsg -t get_outputs | grep -o '"name": "HEADLESS-[0-9]*"' | grep -v 'HEADLESS-1"' | cut -d'"' -f4); do swaymsg output "$o" unplug >/dev/null; done
swaymsg output HEADLESS-1 pos 0 0 >/dev/null
gaps() { # a workspace made later has none: set them on the ones that exist
  swaymsg gaps outer all set 60 >/dev/null
  swaymsg gaps inner all set 30 >/dev/null
}
swaymsg workspace 1 >/dev/null
gaps
dump empty

# Two tiled windows side by side; the gaps leave the background around and between them.
term t1 ff0000
term t2 00ff00
wait_for "two foot windows" views_up 2
sleep 1
dump tiling_two
read -r x y w h <<<"$(rect_of t1)"
[ -n "${w:-}" ] || fail "no rect for t1"
# CA-18: a click on a window gives that window; one on the background gives the output.
shoot window $(click $((x + w / 2)) $((y + h / 2)))
[ "$(size "$out/window.png")" = "${w}x${h}" ] || fail "a click on a window gave $(size "$out/window.png"), expected ${w}x${h}"
# The right size could be any window of that size: it is the red one (foot's cursor is at the top left).
[ "$(pixel "$out/window.png" $((w - 5)) $((h - 5)))" = ff0000 ] || fail "a click on the red window gave an image that is not red"
shoot background $(click 40 40)
[ "$(size "$out/background.png")" = 1920x1080 ] || fail "a click on the background gave $(size "$out/background.png"), expected the output"
# The gap between the two windows is background too.
shoot gap $(click 960 540)
[ "$(size "$out/gap.png")" = 1920x1080 ] || fail "a click between the windows gave $(size "$out/gap.png"), expected the output"

# CA-19 (stack order): a floating window over another. Whichever is on top on the screen is
# the one a click at the shared point gives; the tree is dumped for both orders.
close_all
swaymsg 'for_window [app_id="^f[0-9]$"] floating enable' >/dev/null
term f1 0000ff
term f2 ffff00
wait_for "two floating windows" bash -c "swaymsg -t get_tree | grep -c '\"app_id\": \"f[0-9]\"' | grep -qx 2"
swaymsg '[app_id="f1"] resize set 600 400, move absolute position 660 340' >/dev/null
swaymsg '[app_id="f2"] resize set 500 300, move absolute position 710 390' >/dev/null
sleep 1
for top in f2 f1; do
  other=$([ "$top" = f2 ] && echo f1 || echo f2)
  swaymsg "[app_id=\"$top\"] focus" >/dev/null
  sleep 0.7
  want=$([ "$top" = f2 ] && echo ffff00 || echo 0000ff)
  got=$(center_colour)
  [ "$got" = "$want" ] || fail "$top should be on top (centre $want), the screen shows $got"
  dump "floating_${top}_top"
  read -r _ _ w h <<<"$(rect_of "$top")"
  [ "$w" != "$(rect_of "$other" | cut -d' ' -f3)" ] || fail "the two floating windows have the same width"
  shoot "over_$top" $(click 960 540)
  [ "$(size "$out/over_$top.png")" = "${w}x${h}" ] || fail "$top on top: a click on the overlap gave $(size "$out/over_$top.png"), expected ${w}x${h}"
  [ "$(pixel "$out/over_$top.png" $((w - 5)) $((h - 5)))" = "$want" ] || fail "$top on top: the image is not the $want window"
done

# A window of another workspace is not visible: the gap between the tiles stays the output.
close_all
swaymsg workspace 2 >/dev/null
term t5 00ffff
wait_for "a window on workspace 2" views_up 1
sleep 0.7
swaymsg workspace 1 >/dev/null
gaps
term t1 ff0000
term t2 00ff00
wait_for "two windows on workspace 1" bash -c "swaymsg -t get_tree | grep -c '\"app_id\": \"t[0-9]\"' | grep -qx 3"
sleep 1
dump other_workspace
shoot hidden $(click 960 540)
[ "$(size "$out/hidden.png")" = 1920x1080 ] || fail "a hidden window of workspace 2 was offered: $(size "$out/hidden.png")"

{
  # Trees for the unit tests: a hidden tab, the scratchpad (hidden, then shown), a fullscreen
  # view, and two outputs.
  # A floating container holding two views: both float.
  close_all
  swaymsg workspace 4 >/dev/null
  term u1 00ffff
  wait_for "a window" views_up 1
  sleep 0.7
  swaymsg splitv >/dev/null
  term u2 ff00ff
  wait_for "two windows" views_up 2
  sleep 0.7
  swaymsg focus parent >/dev/null
  swaymsg floating enable >/dev/null
  sleep 0.7
  dump floating_container
  close_all
  swaymsg workspace 3 >/dev/null
  term t6 ff00ff
  term t7 ffff00
  wait_for "two windows on workspace 3" views_up 2
  sleep 0.7
  swaymsg layout tabbed >/dev/null
  sleep 0.5
  dump tabbed
  close_all
  swaymsg workspace 1 >/dev/null
  term t8 ff8000
  wait_for "a window" views_up 1
  sleep 0.7
  swaymsg '[app_id="t8"] move scratchpad' >/dev/null
  sleep 0.5
  dump scratchpad_hidden
  swaymsg scratchpad show >/dev/null
  sleep 0.5
  dump scratchpad_shown
  # The floating t8 stays; a tiled t9 joins it, then goes fullscreen.
  term t9 8000ff
  wait_for "a window" views_up 2
  sleep 0.7
  dump floating_and_tiled
  swaymsg '[app_id="t9"] fullscreen enable' >/dev/null
  sleep 0.5
  dump fullscreen
  swaymsg '[app_id="t9"] fullscreen disable' >/dev/null
  swaymsg create_output >/dev/null
  second=$(swaymsg -t get_outputs | grep -o '"name": "HEADLESS-[0-9]*"' | grep -v 'HEADLESS-1"' | cut -d'"' -f4)
  swaymsg output "$second" resolution 2560x1440 scale 2 pos 1920 0 >/dev/null
  swaymsg output HEADLESS-1 pos 0 0 >/dev/null
  sleep 0.5
  swaymsg "[app_id=\"t9\"] move to output $second" >/dev/null
  sleep 0.7
  dump two_outputs
  swaymsg output "$second" unplug >/dev/null
}
close_all
echo "wl-window-smoke: OK"
