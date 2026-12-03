#!/usr/bin/env bash
# CA-35 in the container: `zig build -Dwayland=false check` passes with no Wayland step, with
# wayland-scanner out of the PATH, and the felt it builds has no libwayland in it.
#   1. the build graph (`--summary all` lists every step) has no Wayland step;
#   2. the check passes without wayland-scanner (a PATH of links to everything but it);
#   3. the binary: readelf -d has no libwayland-client, and neither readelf -s nor the strings
#      hold a libwayland function or a protocol `*_interface`.
set -euo pipefail
fail() { echo "nowl-check: $1" >&2; exit 1; }

farm=$(mktemp -d)
bin=$(mktemp -d)
trap 'find "$farm" "$bin" "$PWD/zig-out/nowl" "$PWD/zig-out/wl" -delete 2>/dev/null || true' EXIT
for d in /usr/local/bin /usr/bin /bin; do
  for f in "$d"/*; do
    n=${f##*/}
    [ "$n" = wayland-scanner ] || [ -e "$farm/$n" ] || ln -s "$f" "$farm/$n"
  done
done
PATH=$farm
if command -v wayland-scanner >/dev/null; then fail "wayland-scanner is still on the PATH"; fi

log=$bin/summary.txt
if ! zig build -Dwayland=false check --summary all >"$log" 2>&1; then
  cut -c1-200 "$log" | tail -40
  fail "zig build -Dwayland=false check failed"
fi
tail -n 3 "$log" | cut -c1-200

# 1. Every step line of the summary, nested ones included: `+- name`, `|  +- name`, `   +- name`.
step_lines() { grep -E '^[| ]*\+- ' || true; }
wayland_lines() { grep -Ei 'wayland|wl-protocols|wl-pointer|wl-watch|wl-shot|wl-mock|wl-missing|wl_c|translate-c.*wl|protocol' || true; }
# The filters themselves, on a sample: a nested Wayland step must be seen (the first version
# missed `|  +- compile exe wl-pointer`).
sample='+- run test
   +- compile test Debug native cached
|  +- compile exe wl-pointer Debug native
      +- translate-c cached'
[ "$(step_lines <<<"$sample" | wayland_lines | wc -l)" = 1 ] || fail "self-test: the filters miss a nested Wayland step"
[ "$(step_lines <<<"$sample" | wc -l)" = 4 ] || fail "self-test: the step filter misses nested steps"
steps=$(step_lines <"$log")
[ -n "$steps" ] || fail "the summary lists no step: the assertion would be vacuous"
# Nested steps exist in this build (the test run's compile steps): else the filter reads the wrong thing.
grep -qE '^[| ]+\+- .*compile test' <<<"$steps" || fail "the summary shows no nested compile step: the step filter reads the wrong lines"
grep -qE 'run test' <<<"$steps" || fail "the summary shows no test run"
if wl=$(wayland_lines <<<"$steps") && [ -n "$wl" ]; then
  fail "a Wayland step is in the build graph:
$wl"
fi

# 3. The binary of this configuration.
# Installed under zig-out, not /tmp: the container mounts /tmp noexec (dev-docker.sh), and a later step may run these.
out=$PWD/zig-out/nowl
zig build -Dwayland=false --prefix "$out" install 2>&1 | cut -c1-200
felt=$out/bin/felt
[ -x "$felt" ] || fail "no felt was built"
needed=$(readelf -d "$felt" | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p')
grep -q 'libX11' <<<"$needed" || fail "readelf -d shows no libX11: the check reads the wrong thing ($needed)"
if grep -qi wayland <<<"$needed"; then fail "felt is linked to a Wayland library: $needed"; fi
syms=$(readelf -sW "$felt" | awk '{print $8}' | sed 's/@.*//')
if bad=$(grep -E '^(wl_|xdg_|zwlr_|ext_|wp_|zxdg_|zwp_)|_interface$' <<<"$syms" | grep -v '^$'); then
  fail "a libwayland symbol or a protocol interface is in felt:
$bad"
fi
# Control: the same reading of the default binary does find libwayland, so the checks above are
# not vacuous.
zig build --prefix "$PWD/zig-out/wl" install 2>&1 | cut -c1-200
wl_felt=$PWD/zig-out/wl/bin/felt
wl_needed=$(readelf -d "$wl_felt" | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p')
wl_syms=$(readelf -sW "$wl_felt" | awk '{print $8}' | sed 's/@.*//')
grep -q 'libwayland-client' <<<"$wl_needed" || fail "control: the default felt does not list libwayland-client ($wl_needed)"
grep -q '^wl_display_connect$' <<<"$wl_syms" || fail "control: the default felt has no wl_display_connect"
grep -q '_interface$' <<<"$wl_syms" || fail "control: the default felt has no protocol interface"
echo "nowl-check: OK (graph without Wayland, no wayland-scanner, felt needs: $(tr '\n' ' ' <<<"$needed"))"
