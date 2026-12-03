#!/usr/bin/env bash
# Run felt's dev commands in the hardened dev container (tools/dev/Dockerfile),
# so the host needs no -dev packages. Usage: scripts/dev-docker.sh <command>
#   image   build the image (the only command with network)
#   check   fmt-check + tests + goldens, with Wayland then `-Dwayland=false` (tools/dev/check-all.sh)
#   bench   `zig build bench`
#   smoke-x11, smoke-capture   the X11 smokes under Xvfb 1920x1080, no window manager
#   smoke-i3   the Print hand-off under i3 (tools/dev/i3-minimal.conf) on that Xvfb
#   smoke-wl-missing   `--capture` against a mock compositor that lacks the picker's protocols (no display)
#   smoke-wl   the Wayland harness on a headless sway (tools/dev/sway-headless.sh): virtual pointer, wtype, editor, clipboard
#   smoke-nowl, smoke-wl-off   the same X11 smokes with `-Dwayland=false`, then that build under a headless sway
#   local   ReleaseFast `zig build install` into the staging prefix (scripts/install-local.sh copies from it)
#   shot NAME   `zig build shot -Dscript=NAME`: PNGs under <work>/test-out/shots (the path is printed)
#   goldens   `zig build test -Dupdate-goldens=true` (tests/golden/ writable for this command only)
#   docs   `zig build docs` (docs/ writable: zig writes a temp file beside docs/keymap.md)
#   wl-protocols   regenerate vendor/wayland-protocols/*.{c,h} (that directory writable, its xml/ read-only)
#   stage   print the staging prefix; workdir   print this worktree's build state directory
#   gitdir, verify COMMAND   the launcher's own checks, run by scripts/launcher-smoke.sh
#   audit [COMMAND]   start a container with COMMAND's arguments and verify them (CA-3)
#
# Threat model: the container cannot write DIRECTLY a file the host runs, follows or shares with
# another worktree. It does not defend against a build that is malicious on purpose and poisons
# the binary that `local` installs: read the diff before you install (docs/testing.md#security).
#
# Every container: no capabilities, no-new-privileges, no network, read-only root, no Docker
# socket, the caller's uid. With W = <cache>/felt-dev/work/<hash of this worktree>:
#   read-only  the worktree (so its .git file), the git directory, the fixtures' source;
#   tmpfs      tests/fixtures/{browser,motor} at their own path, filled from the source at start;
#   written    only under W: zig cache, .zig-cache, zig-out, test-out (W/stage for `local` only);
#   once       docs/, tests/golden/, vendor/wayland-protocols/ for the one command that
#              generates it, checked afterwards.
# Every source of a mount must be its own canonical path (no link): else nothing is started.
# Never builds the image implicitly (absent: exit 2). Whoever approves a run of this script
# must have read it: review any change to it, tools/dev/* and scripts/install-local.sh first.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd -P)
docker=${FELT_DOCKER:-docker}
cache=${XDG_CACHE_HOME:-$HOME/.cache}/felt-dev
uid=$(id -u)
gid=$(id -g)

refuse() { echo "dev-docker: $1" >&2; exit 1; }

zig_version=$(sed -n 's/^zig *= *"\(.*\)"/\1/p' "$root/mise.toml")
read -r zig_sha zig_file <"$root/tools/dev/zig.sha256"
[ -n "$zig_version" ] && [ "$zig_file" = "zig-x86_64-linux-$zig_version.tar.xz" ] ||
  refuse "tools/dev/zig.sha256 does not match zig $zig_version in mise.toml: put the x86_64-linux shasum of https://ziglang.org/download/index.json there"
tag=$({ cat "$root/tools/dev/Dockerfile"; echo "$zig_version $zig_sha"; } | sha256sum | cut -c1-12)
image=felt-dev:$tag

work=$cache/work/$(printf %s "$root" | sha256sum | cut -c1-12) # this worktree's own state

# `--mount` and `--tmpfs` take comma- and colon-separated fields: a path with either, or a
# newline, could add an option (a writable mount, say). Refused, not escaped.
plain() {
  case $1 in
    *[,:]* | *$'\n'*) refuse "$1: a mount path may hold no comma, colon or newline (it would be read as another option)" ;;
  esac
}
plain "$root"
plain "$cache"

# A mount source must be its own canonical path: a link (or a linked component) would make
# Docker mount what it points to, possibly writable.
canon() {
  local r
  plain "$1"
  r=$(realpath -e -- "$1" 2>/dev/null) || refuse "$1 does not exist"
  [ "$r" = "$1" ] || refuse "$1 resolves to $r (a link or a linked component): refused, nothing was started"
}
mk() { # directories the launcher owns: created if absent, then canonical
  local d
  for d; do
    [ -d "$d" ] || mkdir -p "$d"
    canon "$d"
  done
}

# The git directory comes from the worktree's own `.git` file: that file is read-only for the
# container and a party that rewrites it already writes on the host. Cross-check anyway: the
# git directory must point back at this worktree.
git_dir() {
  local common link
  common=$(git -C "$root" rev-parse --path-format=absolute --git-common-dir)
  if [ -f "$root/.git" ]; then
    link=$(sed -n 's/^gitdir: //p' "$root/.git")
    [ -n "$link" ] && [ -f "$link/gitdir" ] || refuse "$root/.git does not name a worktree directory"
    [ "$(cat "$link/gitdir")" = "$root/.git" ] || refuse "$link/gitdir does not point back at $root/.git: refused"
    [ "$(dirname "$(dirname "$link")")" = "$common" ] || refuse "$link is not under the common git directory $common: refused"
  else
    [ "$common" = "$root/.git" ] || refuse "git directory $common is not $root/.git: refused"
  fi
  canon "$common"
  printf %s "$common"
}

args=()    # options shared by every container
extra=()   # what one command adds
once=()    # {src dst} writable once: directories checked after the command
base_args() {
  gitdir=$(git_dir)
  # Mount points inside the read-only worktree, made here by the user so that Docker never
  # creates them as root.
  mk "$cache" "$cache/work" "$work" "$work/zig-global" "$work/zig-cache" "$work/zig-out" "$work/test-out"
  local d
  for d in .zig-cache zig-out test-out tests/fixtures/browser tests/fixtures/motor; do
    [ -d "$root/$d" ] || mkdir -p "$root/$d"
    canon "$root/$d"
  done
  local tmpfs="rw,nosuid,nodev,noexec,uid=$uid,gid=$gid,mode=0700"
  args=(
    --rm --init --user "$uid:$gid"
    --cap-drop ALL --security-opt no-new-privileges --network none
    --read-only --tmpfs /tmp:rw,nosuid,nodev,noexec,size=1g --pids-limit 2048
    --mount "type=bind,src=$root,dst=$root,readonly"
    --mount "type=bind,src=$gitdir,dst=$gitdir,readonly"
    --mount "type=bind,src=$work/zig-global,dst=/cache/zig"
    --mount "type=bind,src=$work/zig-cache,dst=$root/.zig-cache"
    --mount "type=bind,src=$work/zig-out,dst=$root/zig-out"
    --mount "type=bind,src=$work/test-out,dst=$root/test-out"
    # The goldens set the mtimes of these (a `touch` step): a tmpfs at their own path, filled
    # at start from the same files, read-only, so the paths the goldens see do not change.
    --tmpfs "$root/tests/fixtures/browser:$tmpfs,size=16m"
    --tmpfs "$root/tests/fixtures/motor:$tmpfs,size=32m"
    --mount "type=bind,src=$root/tests/fixtures/browser,dst=/fixtures-src/browser,readonly"
    --mount "type=bind,src=$root/tests/fixtures/motor,dst=/fixtures-src/motor,readonly"
    --workdir "$root"
    -e HOME=/tmp -e TMPDIR=/tmp -e ZIG_GLOBAL_CACHE_DIR=/cache/zig
  )
}

# In the container, before the command: fill the fixtures' tmpfs, keeping the mtimes.
prep='cp -a /fixtures-src/browser/. "$1/tests/fixtures/browser/" && cp -a /fixtures-src/motor/. "$1/tests/fixtures/motor/" && : >/tmp/.ready && shift && exec "$@"'

need_image() {
  "$docker" image inspect "$image" >/dev/null 2>&1 || {
    echo "dev-docker: image $image absent: run \`mise run dev-image\`" >&2
    exit 2
  }
}

# The directory `d` (relative to the worktree) writable for the command: canonical, a real directory.
writable() {
  local d
  for d; do
    [ -d "$root/$d" ] || refuse "$root/$d is not a directory"
    canon "$root/$d"
    extra+=(--mount "type=bind,src=$root/$d,dst=$root/$d")
  done
}

# After a command that writes into a tracked directory: what is there must be what the command
# makes, and nothing else, ignored files included (the directories are build inputs). `dir` and an
# extended regex of the paths `git status` may list as modified or new.
verify_target() {
  local dir=$1 allowed=$2 bad tracked
  # No link, socket or device; no nested repository.
  bad=$(find "$root/$dir" -mindepth 1 \( \( ! -type f ! -type d \) -o -name .git -o -name .gitmodules \) -print)
  [ -z "$bad" ] || refuse "the command left a link, a special file or a nested git directory in $dir: $bad"
  # Directories that hold no tracked file (an empty one is no file, but is a name too).
  tracked=$(git -C "$root" ls-files -- "$dir" | awk '{while (sub(/\/[^\/]*$/, "")) print}' | LC_ALL=C sort -u)
  bad=$(cd "$root" && find "$dir" -mindepth 1 -type d | LC_ALL=C sort | LC_ALL=C comm -23 - <(printf '%s\n' "$tracked") | sed '/^$/d')
  [ -z "$bad" ] || refuse "the command left directories that hold no tracked file in $dir: $bad"
  # No excludes file (global or per user): a name hidden by it would hide a planted file.
  # --ignored=matching lists what the in-tree .gitignore files hide; those files are in `bad` too
  # when they are new or modified, as they match nothing in `allowed`.
  bad=$(git -C "$root" -c core.excludesFile=/dev/null status --porcelain --untracked-files=all --ignored=matching -- "$dir" | grep -Ev "^( M|\?\?) ($allowed)\$" || true)
  [ -z "$bad" ] || refuse "the command changed more than expected in $dir:
$bad"
}

# One command, audited when it has a writable mount of its own (the tree, or `local`'s staging
# prefix). `once_dir` / `once_re`: see verify_target.
once_dir=
once_re=
audit_stage=
run() {
  [ -z "${FELT_DEV_STUB:-}" ] || [ -n "${FELT_DOCKER:-}" ] || refuse "FELT_DEV_STUB needs FELT_DOCKER (a stub)"
  need_image
  base_args
  if [ -n "$once_dir" ] || [ -n "$audit_stage" ]; then # a writable mount of its own
    [ -z "$once_dir" ] || writable "$once_dir"
    [ -z "${once_keep_ro:-}" ] || { canon "$root/$once_keep_ro"; extra+=(--mount "type=bind,src=$root/$once_keep_ro,dst=$root/$once_keep_ro,readonly"); }
    # FELT_DEV_STUB: scripts/launcher-smoke.sh drives this with a stub in place of Docker.
    [ -n "${FELT_DEV_STUB:-}" ] || audit_with "${cmd_name:?}"
  fi
  local rc=0
  # Ctrl-C reaches the container through the docker client; this shell goes on to the check below.
  trap : INT
  "$docker" run "${args[@]}" "${extra[@]}" "$image" sh -c "$prep" sh "$root" "$@" || rc=$?
  trap - INT
  # Whatever the container's status: it may have written before failing.
  [ -z "$once_dir" ] || verify_target "$once_dir" "$once_re"
  [ "${show_out:-0}" = 0 ] || echo "dev-docker: PNGs and logs: $work/test-out" >&2
  exit "$rc"
}

fail() { echo "dev-docker audit: $1" >&2; exit 1; }

# runc runs the container; before 1.1.12 several escapes through mounts and /proc were known.
# The version is the engine's own (`docker version`), else the `runc` on the PATH; with neither
# (a remote daemon, podman) it only warns.
check_runc() {
  local v
  v=$("$docker" version --format '{{range .Server.Components}}{{.Name}}={{.Version}}{{"\n"}}{{end}}' 2>/dev/null | sed -n 's/^runc=\([0-9][0-9.]*\).*/\1/p')
  [ -n "$v" ] || { command -v runc >/dev/null 2>&1 && v=$(runc --version | sed -n 's/^runc version \([0-9][0-9.]*\).*/\1/p'); }
  [ -n "$v" ] || { echo "dev-docker audit: runc version unknown: not checked (needs >= 1.1.12)" >&2; return 0; }
  [ "$(printf '%s\n1.1.12\n' "$v" | sort -V | head -n1)" = 1.1.12 ] || fail "runc $v is older than 1.1.12"
}

# A mount source replaced by a link must be refused by the launcher itself, nothing started.
# The launcher runs against a fake HOME and a fake docker that only logs; it must reach `docker
# run` when nothing is wrong (control) and must not when one source is a link.
audit_links() {
  local t w case_ src home
  t=$(realpath "$(mktemp -d)")
  # shellcheck disable=SC2064
  trap "find '$t' -delete 2>/dev/null || true" RETURN
  printf '#!/bin/sh\necho "$@" >>"%s/calls"\nexit 0\n' "$t" >"$t/docker"
  chmod +x "$t/docker"
  for case_ in none cache work zig-global zig-cache zig-out test-out; do
    home=$t/home-$case_
    mkdir -p "$home/target"
    : >"$t/calls"
    w=$(HOME=$home XDG_CACHE_HOME= FELT_DOCKER=$t/docker "$root/scripts/dev-docker.sh" workdir)
    case $case_ in
      none) ;;
      cache) mkdir -p "$home/.cache" && ln -s "$home/target" "$home/.cache/felt-dev" ;;
      work) mkdir -p "$home/.cache/felt-dev/work" && ln -s "$home/target" "$w" ;;
      *) mkdir -p "$w" && ln -s "$home/target" "$w/$case_" ;;
    esac
    src=0
    HOME=$home XDG_CACHE_HOME= FELT_DOCKER=$t/docker "$root/scripts/dev-docker.sh" bench >"$t/out" 2>&1 || src=$?
    if [ "$case_" = none ]; then
      [ "$src" = 0 ] && grep -q '^run ' "$t/calls" || fail "the launcher did not reach docker run with intact mount sources: $(cat "$t/out")"
    else
      [ "$src" != 0 ] || fail "a link at $case_ was not refused"
      ! grep -q '^run ' "$t/calls" || fail "a link at $case_ was refused too late: docker run was called"
      grep -q 'resolves to\|is a link' "$t/out" || fail "a link at $case_ was refused for another reason: $(cat "$t/out")"
    fi
  done
}

audit_with() { # command name: audit the arguments `run` is about to use (args and extra)
  local name out want c d w rw ro
  check_runc
  name=felt-dev-audit-$$
  # shellcheck disable=SC2064
  trap "\"$docker\" rm -f $name >/dev/null 2>&1 || true" EXIT
  "$docker" run -d "${args[@]}" "${extra[@]}" --name "$name" "$image" sh -c "$prep" sh "$root" sleep 120 >/dev/null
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
  expect "user" '{{.Config.User}}' "$uid:$gid"
  # The mounts, as resolved by Docker, and nothing else (tmpfs ones are in HostConfig.Tmpfs, below).
  want="bind|$root|$root|false
bind|$gitdir|$gitdir|false
bind|$work/zig-global|/cache/zig|true
bind|$work/zig-cache|$root/.zig-cache|true
bind|$work/zig-out|$root/zig-out|true
bind|$work/test-out|$root/test-out|true
bind|$root/tests/fixtures/browser|/fixtures-src/browser|false
bind|$root/tests/fixtures/motor|/fixtures-src/motor|false"
  for c in "${audit_extra_rw[@]}"; do want+=$'\n'"bind|$root/$c|$root/$c|true"; done
  for c in "${audit_extra_ro[@]}"; do want+=$'\n'"bind|$root/$c|$root/$c|false"; done
  [ -z "${audit_stage:-}" ] || want+=$'\n'"bind|$work/stage|/stage|true"
  want=$(LC_ALL=C sort <<<"$want")
  out=$("$docker" inspect --format '{{range .Mounts}}{{.Type}}|{{.Source}}|{{.Destination}}|{{.RW}}{{"\n"}}{{end}}' "$name" | LC_ALL=C sort | sed '/^$/d')
  [ "$out" = "$want" ] || fail "mounts: got
$out
wanted
$want"
  case $out in *docker.sock*) fail "the Docker socket is mounted" ;; esac
  # The fixtures' tmpfs: options, owner, content and mtimes copied; their source stays read-only.
  out=$("$docker" inspect --format '{{range $k, $v := .HostConfig.Tmpfs}}{{$k}}={{$v}}{{"\n"}}{{end}}' "$name" | LC_ALL=C sort | sed '/^$/d')
  want="$root/tests/fixtures/browser=rw,nosuid,nodev,noexec,uid=$uid,gid=$gid,mode=0700,size=16m
$root/tests/fixtures/motor=rw,nosuid,nodev,noexec,uid=$uid,gid=$gid,mode=0700,size=32m
/tmp=rw,nosuid,nodev,noexec,size=1g"
  want=$(LC_ALL=C sort <<<"$want")
  [ "$out" = "$want" ] || fail "tmpfs: got
$out
wanted
$want"
  local i
  for i in $(seq 100); do "$docker" exec "$name" test -e /tmp/.ready 2>/dev/null && break; sleep 0.1; done
  "$docker" exec "$name" test -e /tmp/.ready || fail "the fixtures were not copied at start"
  for c in browser motor; do
    out=$("$docker" exec "$name" stat -f -c %T "$root/tests/fixtures/$c")
    [ "$out" = tmpfs ] || fail "tests/fixtures/$c is $out, not a tmpfs"
    out=$("$docker" exec "$name" stat -c %u:%g "$root/tests/fixtures/$c")
    [ "$out" = "$uid:$gid" ] || fail "tests/fixtures/$c belongs to $out"
    "$docker" exec "$name" sh -c 'touch "$1" && rm "$1"' sh "$root/tests/fixtures/$c/.audit" 2>/dev/null || fail "tests/fixtures/$c is not writable"
    "$docker" exec "$name" sh -c ': >>"$1"' sh "/fixtures-src/$c/.audit" 2>/dev/null && fail "the source of the $c fixtures is writable"
    # Same names, same sizes, same mtimes as the source.
    [ "$("$docker" exec "$name" sh -c 'cd "$1" && find . -mindepth 1 \( -type f -printf "%p %s %T@\n" \) -o \( -type d -printf "%p dir %T@\n" \) | LC_ALL=C sort' sh "/fixtures-src/$c")" = \
      "$("$docker" exec "$name" sh -c 'cd "$1" && find . -mindepth 1 \( -type f -printf "%p %s %T@\n" \) -o \( -type d -printf "%p dir %T@\n" \) | LC_ALL=C sort' sh "$root/tests/fixtures/$c")" ] ||
      fail "the $c fixtures were not copied with their mtimes"
  done
  # What the host runs or trusts cannot be written from inside; the directories listed can.
  # In a main checkout .git is a directory: a write to the directory itself fails whatever the
  # mount, so probe a new name inside it.
  local gitprobe=.git
  [ ! -d "$root/.git" ] || gitprobe=.git/audit
  ro=($gitprobe .githooks/audit scripts/audit mise.toml build.zig tools/dev/audit src/audit tests/fixtures/screenshot.png
    tests/golden/audit docs/audit vendor/wayland-protocols/audit vendor/wayland-protocols/xml/audit new-file)
  for c in "${ro[@]}"; do
    w=0
    for d in "${audit_extra_rw[@]}"; do [[ $c == "$d"/* ]] && w=1; done
    for d in "${audit_extra_ro[@]}"; do [[ $c == "$d"/* ]] && w=0; done
    [ "$w" = 0 ] || continue
    if "$docker" exec "$name" sh -c ': >>"$1"' sh "$root/$c" 2>/dev/null; then fail "$c is writable from the container"; fi
  done
  if "$docker" exec "$name" sh -c ': >>"$1"' sh "$gitdir/config" 2>/dev/null; then fail "the git directory is writable from the container"; fi
  rw=(.zig-cache zig-out test-out)
  for c in "${rw[@]}"; do
    "$docker" exec "$name" sh -c 'touch "$1" && rm "$1"' sh "$root/$c/.audit" 2>/dev/null || fail "$c is not writable from the container"
  done
  for c in "${audit_extra_rw[@]}"; do
    "$docker" exec "$name" sh -c 'touch "$1" && rm "$1"' sh "$root/$c/.audit" 2>/dev/null || fail "$c is not writable from the container"
  done
  if [ -n "${audit_stage:-}" ]; then
    "$docker" exec "$name" sh -c 'touch "$1" && rm "$1"' sh /stage/.audit 2>/dev/null || fail "/stage is not writable from the container"
  fi
  "$docker" exec "$name" sh -c 'touch "$1" && rm "$1"' sh /cache/zig/.audit 2>/dev/null || fail "the zig cache is not writable from the container"
  "$docker" rm -f "$name" >/dev/null
  trap - EXIT
  echo "dev-docker audit ($cmd_name): OK ($image)"
}

audit_extra_rw=()
audit_extra_ro=()
cmd_name=${1:-}

# Commands that write once into the tree: the directory, what `git status` may then show there,
# and (for the protocols) a directory below it that stays read-only.
setup() {
  case $1 in
    docs) once_dir=docs once_re='docs/keymap\.md'; audit_extra_rw=(docs) ;;
    goldens) once_dir=tests/golden once_re='tests/golden/hashes\.txt'; audit_extra_rw=(tests/golden) ;;
    wl-protocols)
      once_dir=vendor/wayland-protocols
      once_re='vendor/wayland-protocols/[a-z0-9-]+-(client-)?protocol\.[ch]'
      once_keep_ro=vendor/wayland-protocols/xml
      audit_extra_rw=(vendor/wayland-protocols)
      audit_extra_ro=(vendor/wayland-protocols/xml)
      ;;
    local) audit_stage=1 ;;
  esac
}
setup "$cmd_name"

case $cmd_name in
  image)
    "$docker" build --build-arg "ZIG_VERSION=$zig_version" --build-arg "ZIG_SHA256=$zig_sha" -t "$image" "$root/tools/dev"
    echo "dev-docker: built $image"
    ;;
  check) run tools/dev/check-all.sh ;;
  bench) run zig build bench ;;
  smoke-x11) show_out=1 run tools/dev/xvfb.sh zig build smoke-x11 ;;
  smoke-capture) show_out=1 run tools/dev/xvfb.sh zig build smoke-capture ;;
  smoke-i3) show_out=1 run tools/dev/xvfb.sh zig build smoke-i3 ;;
  smoke-wl-missing) show_out=1 run zig build smoke-wl-missing ;; # no display: a mock compositor
  smoke-wl) show_out=1 run tools/dev/sway-headless.sh zig build smoke-wl ;;
  # -Dwayland=false: the X11 smokes with that binary, then it under a headless sway.
  smoke-nowl) show_out=1 run tools/dev/xvfb.sh bash -c 'for s in smoke-x11 smoke-capture smoke-i3; do zig build -Dwayland=false "$s" || exit 1; done' ;;
  smoke-wl-off) show_out=1 run tools/dev/sway-headless.sh zig build -Dwayland=false smoke-wl-off ;;
  shot)
    name=${2:-}
    [[ $name =~ ^[a-z0-9_]+$ ]] || refuse "usage: dev-docker.sh shot NAME (a script of tests/scripts, [a-z0-9_]+)"
    show_out=1 run zig build shot "-Dscript=$name"
    ;;
  local)
    mk "$cache" "$cache/work" "$work" "$work/stage"
    # One build at a time into this staging prefix (the lock is outside what a container writes).
    exec 8>"$work/stage.lock"
    flock 8
    extra=(--mount "type=bind,src=$work/stage,dst=/stage")
    run bash -c 'find /stage -mindepth 1 -delete && zig build -Doptimize=ReleaseFast --prefix /stage install'
    ;;
  goldens) run zig build test -Dupdate-goldens=true ;;
  docs) run zig build docs ;;
  wl-protocols) run zig build wl-protocols ;;
  stage) echo "$work/stage" ;;
  workdir) echo "$work" ;;
  gitdir) git_dir; echo ;; # the checks of base_args, for scripts/launcher-smoke.sh
  verify) # the check run after a command that writes into the tree, for scripts/launcher-smoke.sh
    setup "${2:-}"
    [ -n "$once_dir" ] || refuse "verify: unknown command '${2:-}'"
    verify_target "$once_dir" "$once_re"
    ;;
  audit)
    cmd_name=${2:-check}
    audit_extra_rw=()
    audit_extra_ro=()
    audit_stage=
    once_keep_ro=
    setup "$cmd_name"
    need_image
    base_args
    for d in "${audit_extra_rw[@]}" "${audit_extra_ro[@]}"; do canon "$root/$d"; done
    for d in "${audit_extra_rw[@]}"; do extra+=(--mount "type=bind,src=$root/$d,dst=$root/$d"); done
    for d in "${audit_extra_ro[@]}"; do extra+=(--mount "type=bind,src=$root/$d,dst=$root/$d,readonly"); done
    if [ -n "$audit_stage" ]; then mk "$work/stage"; extra+=(--mount "type=bind,src=$work/stage,dst=/stage"); fi
    audit_with "$cmd_name"
    audit_links
    echo "dev-docker audit (launcher refuses links): OK"
    ;;
  *)
    echo "usage: scripts/dev-docker.sh image|check|bench|smoke-x11|smoke-capture|smoke-i3|smoke-wl|smoke-wl-missing|smoke-nowl|smoke-wl-off|shot NAME|local|goldens|docs|wl-protocols|stage|workdir|gitdir|verify COMMAND|audit [COMMAND]" >&2
    exit 2
    ;;
esac
