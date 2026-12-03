#!/usr/bin/env bash
# Install the current tree as the user's `felt` (ReleaseFast, prefix ~/.local),
# so the real binary always matches the code. Run it after every change:
# `zig build local`. The post-commit hook (.githooks/post-commit) runs it too.
#
# Build mode, chosen explicitly: `git config felt.build docker` (or
# FELT_BUILD=docker) builds in the dev container (scripts/dev-docker.sh) into a
# staging prefix, then copies only the files listed below into the prefix. The
# default builds on the host (`mise exec -- zig build`: needs the -dev packages).
# Never builds the image (absent: exit 2, "mise run dev-image").
set -euo pipefail
cd "$(dirname "$0")/.."
prefix=${FELT_PREFIX:-$HOME/.local}
mode=${FELT_BUILD:-$(git config --get felt.build || true)}

# The staging prefix is written by the container: before anything is copied it must hold no
# link, and each source must resolve under it, be a regular file and have a name fixed here.
# Copy to a temporary name beside the target, then rename: a running felt keeps its old inode
# and nobody sees a half-written file.
stage_real=
install_file() { # src dst mode
  local real
  [ -f "$1" ] && [ ! -L "$1" ] || { echo "install-local: $1 is not a regular file" >&2; exit 1; }
  if [ -n "$stage_real" ]; then
    real=$(realpath -e -- "$1")
    case $real in "$stage_real"/*) ;; *) echo "install-local: $1 resolves outside the staging prefix ($real)" >&2; exit 1 ;; esac
  fi
  mkdir -p "$(dirname "$2")"
  local tmp
  tmp=$(mktemp "$2.XXXXXX")
  cp --no-dereference "$1" "$tmp"
  # The source could have become a link since the test above: chmod would follow the copied link.
  if [ ! -f "$tmp" ] || [ -L "$tmp" ]; then unlink "$tmp"; echo "install-local: $1 became a link while it was copied" >&2; exit 1; fi
  chmod "$3" "$tmp"
  mv -f "$tmp" "$2"
}

case $mode in
  docker)
    stage=$(scripts/dev-docker.sh stage)
    mkdir -p "$stage"
    # One install at a time into the prefix, whatever the worktree: the lock is shared, and held
    # from the build to the last copy (dev-docker.sh local has its own lock on the staging prefix).
    lockdir=${XDG_CACHE_HOME:-$HOME/.cache}/felt-dev
    mkdir -p "$lockdir"
    exec 9>"$lockdir/install.lock"
    flock 9
    scripts/dev-docker.sh local
    [ "$(realpath -e -- "$stage")" = "$stage" ] || { echo "install-local: $stage is a link or has a linked component" >&2; exit 1; }
    stage_real=$stage
    links=$(find "$stage" -type l -print)
    [ -z "$links" ] || { echo "install-local: the staging prefix holds links, nothing was installed:" >&2; echo "$links" >&2; exit 1; }
    [ -x "$stage/bin/felt" ] || { echo "install-local: no $stage/bin/felt after the build" >&2; exit 1; }
    # Only what build.zig installs, by name: never a glob of the staging tree.
    install_file "$stage/bin/felt" "$prefix/bin/felt" 755
    install_file "$stage/share/applications/felt.desktop" "$prefix/share/applications/felt.desktop" 644
    install_file "$stage/share/icons/hicolor/scalable/apps/felt.svg" "$prefix/share/icons/hicolor/scalable/apps/felt.svg" 644
    for size in 16 32 48 64 128 256 512; do # the sizes of build.zig
      icon=share/icons/hicolor/${size}x${size}/apps/felt.png
      install_file "$stage/$icon" "$prefix/$icon" 644
    done
    ;;
  "") mise exec -- zig build -Doptimize=ReleaseFast --prefix "$prefix" install ;;
  *) echo "install-local: felt.build / FELT_BUILD is '$mode': expected 'docker' or nothing" >&2; exit 2 ;;
esac
echo "installed $(git rev-parse --short HEAD)$(git diff --quiet HEAD || echo '+dirty') -> $prefix/bin/felt"
