#!/usr/bin/env bash
# CA-6 on the real binary: a Wayland compositor that lacks the picker's protocols. A mock
# compositor (tools/wl-mock.zig) offers only wl_shm; `felt --capture`, with no X display at all,
# exits 1, names the three missing globals on stderr and sends a notification (a fake notify-send
# records it); no picker, no file. A control against a mock that offers all four does not refuse.
set -euo pipefail
bin=${1:?usage: wl-missing-smoke.sh FELT WL-MOCK}
mock=${2:?usage: wl-missing-smoke.sh FELT WL-MOCK}
out=test-out/wl-missing-smoke
mkdir -p "$out"
find "$out" -mindepth 1 -delete
mkdir -p "$out/bin" "$out/run"
chmod 700 "$out/run"

pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true' EXIT
fail() { echo "wl-missing-smoke: $1" >&2; exit 1; }

cat >"$out/bin/notify-send" <<'FAKE'
#!/bin/sh
printf '%s\n' "$*" >>"$(dirname "$0")/../notify.log"
FAKE
chmod +x "$out/bin/notify-send"
export PATH="$PWD/$out/bin:$PATH"
export XDG_RUNTIME_DIR="$PWD/$out/run" XDG_CONFIG_HOME="$PWD/$out/xdg"
unset DISPLAY

serve() { # name globals...
  local name=$1
  shift
  "$mock" "$XDG_RUNTIME_DIR/$name" "$@" 2>"$out/$name.log" &
  pids+=($!)
  for _ in $(seq 50); do grep -q ready "$out/$name.log" 2>/dev/null && return 0; sleep 0.1; done
  fail "the mock compositor $name did not start: $(cat "$out/$name.log")"
}

serve wl-short wl_shm
status=0
WAYLAND_DISPLAY=wl-short timeout 10 "$bin" --capture -o "$out/refused.png" 2>"$out/refused.log" || status=$?
[ "$status" = 1 ] || fail "felt --capture exited $status, expected 1: $(cat "$out/refused.log")"
for g in zwlr_layer_shell_v1 ext_image_copy_capture_manager_v1 ext_output_image_capture_source_manager_v1; do
  grep -q "$g" "$out/refused.log" || fail "stderr does not name $g: $(cat "$out/refused.log")"
done
grep -q 'wl_shm' "$out/refused.log" && fail "stderr names wl_shm, which the mock offers: $(cat "$out/refused.log")"
# notify-send is not waited for by felt: the fake may write after felt has exited.
notified() { grep -q 'capture failed' "$out/notify.log" 2>/dev/null && grep -q 'zwlr_layer_shell_v1' "$out/notify.log"; }
for _ in $(seq 80); do notified && break; sleep 0.1; done
notified || fail "no notification naming the missing globals: $(cat "$out/notify.log" 2>/dev/null)"
[ ! -e "$out/refused.png" ] || fail "a capture was written"

# Control: with the four globals the compositor is accepted, so there is no refusal for a missing
# protocol (the run then fails on something else here: the mock shows no screen, and there is no X).
: >"$out/notify.log"
serve wl-full wl_shm zwlr_layer_shell_v1 ext_image_copy_capture_manager_v1 ext_output_image_capture_source_manager_v1
status=0
WAYLAND_DISPLAY=wl-full timeout 10 "$bin" --capture -o "$out/full.png" 2>"$out/full.log" || status=$?
[ "$status" != 124 ] || fail "the control hung: $(cat "$out/full.log")"
grep -q 'lacks' "$out/full.log" && fail "the control was refused for a missing protocol: $(cat "$out/full.log")"
echo "wl-missing-smoke: OK"
