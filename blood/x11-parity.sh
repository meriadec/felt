#!/usr/bin/env bash
# Window against headless on a real display (needs DISPLAY, xdotool, ImageMagick): open the fixture in
# the window, press `a`, draw two arrows with the mouse, undo the second (Ctrl+Z), save (Ctrl+S), then
# replay the same events as a headless script of the window's size and compare the two exports pixel
# for pixel. Usage: blood/x11-parity.sh [BIN]   (BIN defaults to blood/felt-blood). Grabs the pointer for ~3 s.
set -euo pipefail
cd "$(dirname "$0")/.."
bin=${1:-blood/felt-blood}
out=test-out/x11-parity
mkdir -p "$out"
rm -rf "$out"/*.png "$out"/*.txt "$out/xdg"
for tool in xdotool compare identify; do
  command -v "$tool" >/dev/null || { echo "x11-parity: $tool not found" >&2; exit 2; }
done
[ -n "${DISPLAY:-}" ] || { echo "x11-parity: DISPLAY is not set (try DISPLAY=:0)" >&2; exit 2; }

cp tests/fixtures/screenshot.png "$out/input.png"
XDG_CONFIG_HOME="$PWD/$out/xdg" "$bin" -o "$out/window-export.png" "$out/input.png" 2>"$out/log.txt" &
pid=$!
trap 'kill $pid 2>/dev/null || true' EXIT
wid=
for _ in $(seq 50); do
  wid=$(xdotool search --class '^felt$' 2>/dev/null | head -1) && [ -n "$wid" ] && break
  sleep 0.1
done
[ -n "$wid" ] || { echo "x11-parity: no felt window after 5 s" >&2; cat "$out/log.txt" >&2; exit 1; }
sleep 0.4
eval "$(xdotool getwindowgeometry --shell "$wid")"
cx=$((WIDTH / 2)); cy=$((HEIGHT / 2))
ax0=$((cx - 250)); ay0=$((cy + 150)); ax1=$((cx + 150)); ay1=$((cy - 100))
bx0=$((cx - 300)); by0=$((cy - 200)); bx1=$((cx - 100)); by1=$((cy - 50))

xdotool windowfocus --sync "$wid"
xdotool key a
for pair in "$ax0 $ay0 $ax1 $ay1" "$bx0 $by0 $bx1 $by1"; do
  read -r x0 y0 x1 y1 <<<"$pair"
  xdotool mousemove --sync $((X + x0)) $((Y + y0)) mousedown 1
  for i in 1 2 3 4 5; do xdotool mousemove $((X + x0 + (x1 - x0) * i / 5)) $((Y + y0 + (y1 - y0) * i / 5)); sleep 0.02; done
  xdotool mouseup 1
done
xdotool key ctrl+z
sleep 0.2
xdotool key ctrl+s
for _ in $(seq 50); do [ -s "$out/window-export.png" ] && break; sleep 0.1; done
sleep 0.2
xdotool key Escape
for _ in $(seq 30); do kill -0 $pid 2>/dev/null || break; sleep 0.1; done
if kill -0 $pid 2>/dev/null; then echo "x11-parity: felt did not quit on Esc" >&2; exit 1; fi
trap - EXIT
[ -s "$out/window-export.png" ] || { echo "x11-parity: Ctrl+S wrote nothing" >&2; exit 1; }

cat >"$out/replay.txt" <<SCRIPT
size $WIDTH $HEIGHT
key a
drag $ax0 $ay0 $ax1 $ay1
drag $bx0 $by0 $bx1 $by1
key ctrl+z
SCRIPT
"$bin" --headless --script "$out/replay.txt" --export-out "$out/headless-export.png" "$out/input.png" 2>"$out/headless.log"
# The pixels of both exports must be equal, and the arrow must be there (the plain image differs).
diff=$(compare -metric AE "$out/window-export.png" "$out/headless-export.png" null: 2>&1 | cut -d' ' -f1 || true)
plain=$(compare -metric AE "$out/input.png" "$out/window-export.png" null: 2>&1 | cut -d' ' -f1 || true)
echo "window ${WIDTH}x${HEIGHT}; differing pixels window vs headless: $diff; window vs plain image: $plain"
[ "$diff" = 0 ] || { echo "x11-parity: FAIL, the window export differs from the headless export" >&2; exit 1; }
[ "$plain" != 0 ] || { echo "x11-parity: FAIL, no annotation in the export" >&2; exit 1; }
echo "x11-parity: OK"
