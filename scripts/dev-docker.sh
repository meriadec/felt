#!/usr/bin/env bash
# Run felt's dev commands in the hardened dev container (tools/dev/Dockerfile),
# so the host needs no -dev packages. Usage: scripts/dev-docker.sh <command>
#   image   build the image (the only command with network)
#   check   fmt-check + tests + goldens (`zig build check`)
#   bench   `zig build bench`
#   smoke-x11, smoke-capture   the X11 smokes under Xvfb 1920x1080, no window manager
#   smoke-i3   the Print hand-off under i3 (tools/dev/i3-minimal.conf) on that Xvfb
#   smoke-wl   the Wayland harness on a headless sway (tools/dev/sway-headless.sh): virtual pointer, wtype, editor, clipboard
#   local   ReleaseFast `zig build install` into the staging prefix (scripts/install-local.sh copies from it)
#   wl-protocols   regenerate vendor/wayland-protocols/*.{c,h} from the XML there (that directory RW)
#   docs   `zig build docs`: regenerate docs/keymap.md (docs/ RW: zig writes a temp file beside it)
#   stage   print the staging prefix
#   audit   start a container and verify its docker inspect (CA-3)
# Containers: no capabilities, no-new-privileges, no network, read-only root,
# no Docker socket. Mounts: the worktree and its .git read-only (the host runs
# what they hold: .git, hooks, scripts), the zig cache, the staging prefix, and
# written only .zig-cache and zig-out (own directories under the cache, never
# the host's), test-out and tests/fixtures/{browser,motor} (data only: the goldens
# set the mtimes of their files). Never builds the image implicitly (absent: exit 2).
# Whoever approves a run of this script must have read it: review any change
# to it, tools/dev/* and scripts/install-local.sh first (docs/testing.md).
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd -P)
docker=${FELT_DOCKER:-docker}
cache=$(readlink -m "${XDG_CACHE_HOME:-$HOME/.cache}/felt-dev")

zig_version=$(sed -n 's/^zig *= *"\(.*\)"/\1/p' "$root/mise.toml")
read -r zig_sha zig_file <"$root/tools/dev/zig.sha256"
[ -n "$zig_version" ] && [ "$zig_file" = "zig-x86_64-linux-$zig_version.tar.xz" ] || {
  echo "dev-docker: tools/dev/zig.sha256 does not match zig $zig_version in mise.toml: put the x86_64-linux shasum of https://ziglang.org/download/index.json there" >&2
  exit 1
}
tag=$({ cat "$root/tools/dev/Dockerfile"; echo "$zig_version $zig_sha"; } | sha256sum | cut -c1-12)
image=felt-dev:$tag

gitdir=$(git -C "$root" rev-parse --path-format=absolute --git-common-dir)
work=$cache/work/$(printf %s "$root" | sha256sum | cut -c1-12) # this worktree's own build state

# Options shared by every container. The audit below checks them through docker inspect.
base_args() {
  mkdir -p "$cache/zig" "$cache/stage" "$work/zig-cache" "$work/zig-out"
  # Mount points inside the read-only worktree, made here by the user so that Docker never
  # creates them as root; a link in their place is refused.
  local d
  for d in .zig-cache zig-out test-out; do
    [ ! -L "$root/$d" ] || { echo "dev-docker: $root/$d is a link: remove it" >&2; exit 1; }
    mkdir -p "$root/$d"
  done
  args=(
    --rm --init --user "$(id -u):$(id -g)"
    --cap-drop ALL --security-opt no-new-privileges --network none
    --read-only --tmpfs /tmp:rw,nosuid,nodev,size=1g --pids-limit 2048
    --mount "type=bind,src=$root,dst=$root,readonly"
    --mount "type=bind,src=$gitdir,dst=$gitdir,readonly"
    --mount "type=bind,src=$work/zig-cache,dst=$root/.zig-cache"
    --mount "type=bind,src=$work/zig-out,dst=$root/zig-out"
    --mount "type=bind,src=$root/test-out,dst=$root/test-out"
    --mount "type=bind,src=$root/tests/fixtures/browser,dst=$root/tests/fixtures/browser"
    --mount "type=bind,src=$root/tests/fixtures/motor,dst=$root/tests/fixtures/motor"
    --mount "type=bind,src=$cache/zig,dst=/cache/zig"
    --mount "type=bind,src=$cache/stage,dst=/stage"
    --workdir "$root"
    -e HOME=/tmp -e TMPDIR=/tmp -e ZIG_GLOBAL_CACHE_DIR=/cache/zig
  )
}

need_image() {
  "$docker" image inspect "$image" >/dev/null 2>&1 || {
    echo "dev-docker: image $image absent: run \`mise run dev-image\`" >&2
    exit 2
  }
}

# Extra writable mounts of one command (a generator writing a tracked file), never in the audit.
extra=()
run() {
  need_image
  base_args
  exec "$docker" run "${args[@]}" "${extra[@]}" "$image" "$@"
}

audit() {
  need_image
  base_args
  local out want
  name=felt-dev-audit-$$ # global: the EXIT trap runs after the function returned
  trap '"$docker" rm -f "$name" >/dev/null 2>&1 || true' EXIT
  "$docker" run -d "${args[@]}" --name "$name" "$image" sleep 60 >/dev/null
  fail() { echo "dev-docker audit: $1" >&2; exit 1; }
  expect() { # label template wanted
    out=$("$docker" inspect --format "$2" "$name")
    [ "$out" = "$3" ] || fail "$1: got '$out', wanted '$3'"
  }
  expect "capabilities dropped" '{{.HostConfig.CapDrop}}' '[ALL]'
  expect "capabilities added" '{{len .HostConfig.CapAdd}}' '0'
  expect "security options" '{{.HostConfig.SecurityOpt}}' '[no-new-privileges]'
  expect "network" '{{.HostConfig.NetworkMode}}' 'none'
  expect "privileged" '{{.HostConfig.Privileged}}' 'false'
  expect "read-only root" '{{.HostConfig.ReadonlyRootfs}}' 'true'
  expect "devices" '{{len .HostConfig.Devices}}' '0'
  expect "user" '{{.Config.User}}' "$(id -u):$(id -g)"
  want=$(printf '%s\n' \
    "bind|$root|$root|false" \
    "bind|$gitdir|$gitdir|false" \
    "bind|$work/zig-cache|$root/.zig-cache|true" \
    "bind|$work/zig-out|$root/zig-out|true" \
    "bind|$root/test-out|$root/test-out|true" \
    "bind|$root/tests/fixtures/browser|$root/tests/fixtures/browser|true" \
    "bind|$root/tests/fixtures/motor|$root/tests/fixtures/motor|true" \
    "bind|$cache/zig|/cache/zig|true" \
    "bind|$cache/stage|/stage|true" | LC_ALL=C sort)
  out=$("$docker" inspect --format '{{range .Mounts}}{{.Type}}|{{.Source}}|{{.Destination}}|{{.RW}}{{"\n"}}{{end}}' "$name" | LC_ALL=C sort | sed '/^$/d')
  [ "$out" = "$want" ] || fail "mounts: got
$out
wanted
$want"
  case $out in *docker.sock*) fail "the Docker socket is mounted" ;; esac
  # What the host runs or trusts cannot be written from inside (the worktree and its .git are
  # read-only); the three build directories can.
  for f in .git .githooks/post-commit scripts/install-local.sh scripts/dev-docker.sh mise.toml build.zig tools/dev/Dockerfile new-file; do
    if "$docker" exec "$name" sh -c ': >>"$1"' sh "$root/$f" 2>/dev/null; then fail "$f is writable from the container"; fi
  done
  if "$docker" exec "$name" sh -c ': >>"$1"' sh "$gitdir/config" 2>/dev/null; then fail "the git directory is writable from the container"; fi
  for d in .zig-cache zig-out test-out; do
    "$docker" exec "$name" sh -c 'touch "$1" && rm "$1"' sh "$root/$d/.audit" 2>/dev/null || fail "$d is not writable from the container"
  done
  echo "dev-docker audit: OK ($image)"
}

case ${1:-} in
  image)
    "$docker" build --build-arg "ZIG_VERSION=$zig_version" --build-arg "ZIG_SHA256=$zig_sha" -t "$image" "$root/tools/dev"
    echo "dev-docker: built $image"
    ;;
  check) run bash -o pipefail -c 'zig build check 2>&1 | cut -c1-200' ;;
  bench) run zig build bench ;;
  smoke-x11) run tools/dev/xvfb.sh zig build smoke-x11 ;;
  smoke-capture) run tools/dev/xvfb.sh zig build smoke-capture ;;
  smoke-i3) run tools/dev/xvfb.sh zig build smoke-i3 ;;
  smoke-wl) run tools/dev/sway-headless.sh zig build smoke-wl ;;
  local) run bash -c 'find /stage -mindepth 1 -delete && zig build -Doptimize=ReleaseFast --prefix /stage install' ;;
  wl-protocols)
    extra=(--mount "type=bind,src=$root/vendor/wayland-protocols,dst=$root/vendor/wayland-protocols")
    run zig build wl-protocols
    ;;
  docs)
    extra=(--mount "type=bind,src=$root/docs,dst=$root/docs")
    run zig build docs
    ;;
  stage) echo "$cache/stage" ;;
  audit) audit ;;
  *)
    echo "usage: scripts/dev-docker.sh image|check|bench|smoke-x11|smoke-capture|smoke-i3|smoke-wl|local|stage|wl-protocols|docs|audit" >&2
    exit 2
    ;;
esac
