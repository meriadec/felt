#!/usr/bin/env bash
# The launcher's and the installer's own checks (CA-3, CA-5), with no Docker: throwaway git
# repositories and a stub launcher. What must be refused is refused, and the happy path still works.
#   verify    after a command that writes into the tree: only the expected names, no link, no .git;
#   gitdir    a linked worktree's git directory must point back at it;
#   installer nothing is copied from a staging prefix that holds a link or whose sources resolve elsewhere.
set -euo pipefail
src=$(cd "$(dirname "$0")/.." && pwd -P)
tmp=$(realpath "$(mktemp -d)")
trap 'find "$tmp" -delete' EXIT
fails=0
ok() { echo "  ok: $1"; }
bad() { echo "launcher-smoke: $1" >&2; fails=$((fails + 1)); }
# refused LABEL PATTERN COMMAND...: a non-zero exit AND PATTERN in what it says (not a usage error).
refused() {
  local l=$1 pat=$2
  shift 2
  if "$@" >"$tmp/out" 2>&1; then bad "$l: accepted"; elif grep -q -- "$pat" "$tmp/out"; then ok "$l"; else bad "$l: refused for another reason: $(cat "$tmp/out")"; fi
}
accepted() { local l=$1; shift; if "$@" >"$tmp/out" 2>&1; then ok "$l"; else bad "$l: refused: $(cat "$tmp/out")"; fi; }
wipe() { find "$@" -delete 2>/dev/null || true; }

# A repository with the launcher in it, as the container's user sees it.
repo() { # dir
  mkdir -p "$1/scripts" "$1/tools/dev" "$1/docs" "$1/tests/golden" "$1/vendor/wayland-protocols/xml"
  cp "$src/scripts/dev-docker.sh" "$src/scripts/install-local.sh" "$1/scripts/"
  cp "$src/tools/dev/Dockerfile" "$src/tools/dev/zig.sha256" "$1/tools/dev/"
  cp "$src/mise.toml" "$1/"
  echo keys >"$1/docs/keymap.md"
  echo h >"$1/tests/golden/hashes.txt"
  echo x >"$1/vendor/wayland-protocols/a-protocol.c"
  echo x >"$1/vendor/wayland-protocols/xml/a.xml"
  git -C "$1" init -q
  git -C "$1" -c user.email=a@b -c user.name=n add -A
  git -C "$1" -c user.email=a@b -c user.name=n commit -q -m init
}
export HOME=$tmp/home XDG_CACHE_HOME=
mkdir -p "$HOME"
repo "$tmp/r"
L=$tmp/r/scripts/dev-docker.sh

echo "verify:"
accepted "nothing changed" "$L" verify docs
echo more >>"$tmp/r/docs/keymap.md"
accepted "keymap.md rewritten" "$L" verify docs
echo y >"$tmp/r/docs/other.md"
refused "docs: another file appeared" "changed more than expected" "$L" verify docs
unlink "$tmp/r/docs/other.md"
ln -s "$HOME" "$tmp/r/docs/link"
refused "docs: a link appeared" "left a link" "$L" verify docs
unlink "$tmp/r/docs/link"
mkdir "$tmp/r/docs/sub"
git init -q "$tmp/r/docs/sub"
refused "docs: a nested git directory appeared" "left a link or a nested" "$L" verify docs
wipe "$tmp/r/docs/sub"
accepted "docs clean again" "$L" verify docs
echo z >"$tmp/r/tests/golden/extra.txt"
refused "goldens: another file appeared" "changed more than expected" "$L" verify goldens
unlink "$tmp/r/tests/golden/extra.txt"
echo h2 >"$tmp/r/tests/golden/hashes.txt"
accepted "goldens: hashes.txt rewritten" "$L" verify goldens
echo y >"$tmp/r/vendor/wayland-protocols/b-client-protocol.h"
accepted "protocols: a new generated header" "$L" verify wl-protocols
echo y >>"$tmp/r/vendor/wayland-protocols/xml/a.xml"
refused "protocols: the XML source changed" "changed more than expected" "$L" verify wl-protocols
git -C "$tmp/r" checkout -q -- vendor/wayland-protocols/xml/a.xml
echo y >"$tmp/r/vendor/wayland-protocols/script.sh"
refused "protocols: a file that is no generated code" "changed more than expected" "$L" verify wl-protocols

echo "gitdir:"
accepted "a main checkout" "$L" gitdir
git -C "$tmp/r" worktree add -q -b wt "$tmp/wt"
mkdir -p "$tmp/wt/scripts" "$tmp/wt/tools/dev"
cp "$src/scripts/dev-docker.sh" "$tmp/wt/scripts/"
cp "$src/tools/dev/Dockerfile" "$src/tools/dev/zig.sha256" "$tmp/wt/tools/dev/"
cp "$src/mise.toml" "$tmp/wt/"
W=$tmp/wt/scripts/dev-docker.sh
accepted "a linked worktree" "$W" gitdir
[ "$("$W" gitdir)" = "$tmp/r/.git" ] || bad "the git directory of the worktree is $("$W" gitdir)"
echo "$tmp/elsewhere/.git" >"$tmp/r/.git/worktrees/wt/gitdir"
refused "the worktree's gitdir file points elsewhere" "does not point back" "$W" gitdir
echo "$tmp/wt/.git" >"$tmp/r/.git/worktrees/wt/gitdir"
accepted "restored" "$W" gitdir
cp -r "$tmp/r/.git/worktrees/wt" "$tmp/r/.git/worktrees/other"
echo "$tmp/elsewhere/.git" >"$tmp/r/.git/worktrees/other/gitdir"
printf 'gitdir: %s\n' "$tmp/r/.git/worktrees/other" >"$tmp/wt/.git"
refused "the .git file names another worktree directory" "does not point back" "$W" gitdir
printf 'gitdir: %s\n' "$tmp/r/.git/worktrees/wt" >"$tmp/wt/.git"

echo "installer:"
inst() { # label expect(ok|refuse) setup-command (run with $stage set)
  local label=$1 expect=$2 stage=$tmp/stage prefix=$tmp/prefix n
  wipe "$stage" "$prefix" "$tmp/real-stage" "$tmp/elsewhere-d" "$tmp/i"
  mkdir -p "$tmp/i/scripts" "$stage/bin" "$stage/share/applications" "$stage/share/icons/hicolor/scalable/apps"
  cp "$src/scripts/install-local.sh" "$tmp/i/scripts/"
  # A launcher that only knows the two commands the installer uses.
  printf '#!/bin/sh\ncase $1 in stage) echo "%s";; local) ;; esac\n' "$stage" >"$tmp/i/scripts/dev-docker.sh"
  chmod +x "$tmp/i/scripts/dev-docker.sh"
  git -C "$tmp/i" init -q
  echo bin >"$stage/bin/felt"
  chmod +x "$stage/bin/felt"
  echo d >"$stage/share/applications/felt.desktop"
  echo s >"$stage/share/icons/hicolor/scalable/apps/felt.svg"
  for n in 16 32 48 64 128 256 512; do
    mkdir -p "$stage/share/icons/hicolor/${n}x${n}/apps"
    echo p >"$stage/share/icons/hicolor/${n}x${n}/apps/felt.png"
  done
  eval "$3"
  if FELT_BUILD=docker FELT_PREFIX=$prefix "$tmp/i/scripts/install-local.sh" >"$tmp/out" 2>&1; then
    if [ "$expect" = ok ] && [ -x "$prefix/bin/felt" ]; then ok "$label"; else bad "$label: installed"; fi
  else
    if [ "$expect" = refuse ] && [ ! -e "$prefix/bin/felt" ] && grep -q 'install-local:' "$tmp/out"; then ok "$label"; else bad "$label: failed for another reason: $(cat "$tmp/out")"; fi
  fi
}
inst "a regular staging prefix" ok ':'
inst "a link anywhere in the staging prefix" refuse 'ln -s /etc/hostname "$stage/share/stray"'
inst "bin/felt is a link to a file outside" refuse 'unlink "$stage/bin/felt"; ln -s /bin/true "$stage/bin/felt"'
inst "an icon is a link" refuse 'unlink "$stage/share/icons/hicolor/16x16/apps/felt.png"; ln -s /etc/hostname "$stage/share/icons/hicolor/16x16/apps/felt.png"'
inst "a directory of the staging prefix is a link" refuse 'mkdir "$tmp/elsewhere-d"; echo d >"$tmp/elsewhere-d/felt.desktop"; wipe "$stage/share/applications"; ln -s "$tmp/elsewhere-d" "$stage/share/applications"'
inst "the staging prefix itself is a link" refuse 'mv "$stage" "$tmp/real-stage"; ln -s "$tmp/real-stage" "$stage"'

[ "$fails" = 0 ] || { echo "launcher-smoke: $fails check(s) failed" >&2; exit 1; }
echo "launcher-smoke: OK"
