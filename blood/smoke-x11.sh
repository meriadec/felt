#!/usr/bin/env bash
# Drive the real window and the capture picker on $DISPLAY with xdotool: build, then run
# scripts/x11-smoke.sh (draw, save, quit, check the PNG), scripts/x11-capture-smoke.sh (drag, Esc, delay)
# and scripts/x11-parity.sh (the window export equals a headless replay of the same events).
#   DISPLAY=:0 blood/smoke-x11.sh [smoke|capture|parity]      (default: all three; needs xdotool, ImageMagick)
# They grab the pointer and the keyboard for about 15 s in all. Output: test-out/x11-*/.
set -euo pipefail
cd "$(dirname "$0")/.."
blood/build.sh >/dev/null
which=${1:-all}
case $which in all|smoke) scripts/x11-smoke.sh blood/felt ;; esac
case $which in all|capture) scripts/x11-capture-smoke.sh blood/felt ;; esac
case $which in all|parity) scripts/x11-parity.sh blood/felt ;; esac
