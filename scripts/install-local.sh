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

# Copy to a temporary name beside the target, then rename: a running felt
# keeps its old inode and nobody sees a half-written file.
install_file() { # src dst mode
  mkdir -p "$(dirname "$2")"
  local tmp
  tmp=$(mktemp "$2.XXXXXX")
  cp "$1" "$tmp"
  chmod "$3" "$tmp"
  mv -f "$tmp" "$2"
}

case $mode in
  docker)
    stage=$(scripts/dev-docker.sh stage)
    mkdir -p "$stage"
    exec 9>"$(dirname "$stage")/install.lock" # concurrent installs (hooks) queue up
    flock 9
    scripts/dev-docker.sh local
    [ -x "$stage/bin/felt" ] || { echo "install-local: no $stage/bin/felt after the build" >&2; exit 1; }
    # Only what build.zig installs: never a blind copy of the staging tree.
    install_file "$stage/bin/felt" "$prefix/bin/felt" 755
    install_file "$stage/share/applications/felt.desktop" "$prefix/share/applications/felt.desktop" 644
    for icon in "$stage"/share/icons/hicolor/*/apps/felt.svg "$stage"/share/icons/hicolor/*/apps/felt.png; do
      install_file "$icon" "$prefix/${icon#"$stage"/}" 644
    done
    ;;
  "") mise exec -- zig build -Doptimize=ReleaseFast --prefix "$prefix" install ;;
  *) echo "install-local: felt.build / FELT_BUILD is '$mode': expected 'docker' or nothing" >&2; exit 2 ;;
esac
echo "installed $(git rev-parse --short HEAD)$(git diff --quiet HEAD || echo '+dirty') -> $prefix/bin/felt"
