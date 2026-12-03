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
  printf '.zig-cache/\nzig-out/\ntest-out/\ntests/fixtures/browser/\ntests/fixtures/motor/\n' >"$1/.gitignore"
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
refused "docs: a nested git directory appeared" "nested git directory" "$L" verify docs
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

# Names that git hides are names too (the directories are build inputs): a global excludes file,
# an in-tree .gitignore, a directory the repository's .gitignore ignores.
echo "verify, ignored names:"
git -C "$tmp/r" checkout -q -- vendor/wayland-protocols/xml/a.xml 2>/dev/null || true
wipe "$tmp/r/vendor/wayland-protocols/script.sh" "$tmp/r/vendor/wayland-protocols/b-client-protocol.h"
git -C "$tmp/r" checkout -q -- docs tests/golden
printf '*.tmp\n' >"$tmp/global-excludes"
printf '[core]\n\texcludesFile = %s\n' "$tmp/global-excludes" >"$tmp/gitconfig"
export GIT_CONFIG_GLOBAL=$tmp/gitconfig
echo y >"$tmp/r/docs/planted.tmp"
refused "docs: a file the global excludes hide" "changed more than expected" "$L" verify docs
unlink "$tmp/r/docs/planted.tmp"
mkdir "$tmp/r/docs/.zig-cache"
echo y >"$tmp/r/docs/.zig-cache/x"
refused "docs: a file under a directory the repository ignores" "hold no tracked file" "$L" verify docs
wipe "$tmp/r/docs/.zig-cache"
mkdir "$tmp/r/docs/empty"
refused "docs: an empty directory" "hold no tracked file" "$L" verify docs
wipe "$tmp/r/docs/empty"
printf '*\n' >"$tmp/r/docs/.gitignore"
echo y >"$tmp/r/docs/hidden"
refused "docs: a new .gitignore hides a file" "changed more than expected" "$L" verify docs
wipe "$tmp/r/docs/.gitignore" "$tmp/r/docs/hidden"
echo '* -diff' >"$tmp/r/docs/.gitattributes"
refused "docs: a new .gitattributes" "changed more than expected" "$L" verify docs
unlink "$tmp/r/docs/.gitattributes"
mkfifo "$tmp/r/docs/fifo"
refused "docs: a special file" "special file" "$L" verify docs
unlink "$tmp/r/docs/fifo"
echo y >"$tmp/r/tests/golden/x.tmp"
refused "goldens: a file the global excludes hide" "changed more than expected" "$L" verify goldens
unlink "$tmp/r/tests/golden/x.tmp"
echo y >"$tmp/r/vendor/wayland-protocols/y.tmp"
refused "protocols: a file the global excludes hide" "changed more than expected" "$L" verify wl-protocols
unlink "$tmp/r/vendor/wayland-protocols/y.tmp"
unset GIT_CONFIG_GLOBAL
accepted "clean again" "$L" verify docs

# The same check after the real command, whatever its exit status: a stub for Docker that plants
# a file (PLANT) and exits with RC. The audit of the arguments is for the real Docker only.
echo "after the command:"
stub=$tmp/stub-docker
cat >"$stub" <<'STUB'
#!/bin/sh
case $1 in
  image) exit 0 ;;
  run) [ -z "${STUBLOG:-}" ] || echo run >>"$STUBLOG"; [ -z "${PLANT:-}" ] || { mkdir -p "$(dirname "$PLANT")"; echo x >"$PLANT"; }; exit "${RC:-0}" ;;
esac
exit 0
STUB
chmod +x "$stub"
after() { # RC PLANT command...: the launcher's exit status
  local rc=$1 plant=$2 st=0
  shift 2
  RC=$rc PLANT=$plant FELT_DEV_STUB=1 FELT_DOCKER=$stub "$@" >"$tmp/out" 2>&1 || st=$?
  return "$st"
}
st=0; after 0 "" "$L" docs || st=$?
[ "$st" = 0 ] && ok "a clean command succeeds" || bad "a clean command exited $st: $(cat "$tmp/out")"
st=0; after 3 "" "$L" docs || st=$?
[ "$st" = 3 ] && ok "a clean failing command keeps its status" || bad "status 3 became $st: $(cat "$tmp/out")"
export GIT_CONFIG_GLOBAL=$tmp/gitconfig
for rc in 0 3; do
  st=0; after "$rc" "$tmp/r/docs/planted.tmp" "$L" docs || st=$?
  if [ "$st" = 1 ] && grep -q 'changed more than expected' "$tmp/out"; then ok "an ignored file planted by a command that exits $rc is refused"; else bad "ignored file, command status $rc: launcher $st: $(cat "$tmp/out")"; fi
  unlink "$tmp/r/docs/planted.tmp" 2>/dev/null || true
done
st=0; after 3 "$tmp/r/tests/golden/.zig-cache/z" "$L" goldens || st=$?
if [ "$st" = 1 ] && grep -q 'hold no tracked file' "$tmp/out"; then ok "a failing goldens command that planted under an ignored directory is refused"; else bad "goldens: launcher $st: $(cat "$tmp/out")"; fi
wipe "$tmp/r/tests/golden/.zig-cache"
unset GIT_CONFIG_GLOBAL
st=0; FELT_DEV_STUB=1 "$L" docs >"$tmp/out" 2>&1 || st=$?
if [ "$st" != 0 ] && grep -q 'needs FELT_DOCKER' "$tmp/out"; then ok "the stub mode needs a stub"; else bad "FELT_DEV_STUB without FELT_DOCKER: $st $(cat "$tmp/out")"; fi

# A mount source that is a link (the directory of the worktree itself, not only under W): refused
# before docker run, whichever command; wl-protocols also for its read-only xml/.
echo "sources that are links:"
linked() { # label relpath command: that directory becomes a link to the home directory
  local label=$1 rel=$2 cmd=$3
  mkdir -p "$tmp/r/$rel"
  mv "$tmp/r/$rel" "$tmp/r/$rel.real"
  ln -s "$tmp/home" "$tmp/r/$rel"
  : >"$tmp/stub.log"
  refused "$label" "resolves to" env STUBLOG="$tmp/stub.log" FELT_DEV_STUB=1 FELT_DOCKER="$stub" "$L" "$cmd"
  [ ! -s "$tmp/stub.log" ] || bad "$label: docker run was called"
  unlink "$tmp/r/$rel"
  mv "$tmp/r/$rel.real" "$tmp/r/$rel"
}
for rel in .zig-cache zig-out test-out tests/fixtures/browser tests/fixtures/motor; do linked "$rel is a link" "$rel" bench; done
linked "docs/ is a link" docs docs
linked "tests/golden/ is a link" tests/golden goldens
linked "vendor/wayland-protocols/ is a link" vendor/wayland-protocols wl-protocols
linked "vendor/wayland-protocols/xml/ is a link" vendor/wayland-protocols/xml wl-protocols
accepted "no link: wl-protocols reaches docker run" env STUBLOG="$tmp/stub.log" FELT_DEV_STUB=1 FELT_DOCKER="$stub" "$L" wl-protocols
grep -q run "$tmp/stub.log" || bad "wl-protocols without a link did not reach docker run"

# `local`: one build at a time into the staging prefix (a held lock makes the second wait).
work=$("$L" workdir)
mkdir -p "$work/stage"
flock "$work/stage.lock" sleep 3 &
holder=$!
sleep 0.3
st=0
FELT_DEV_STUB=1 FELT_DOCKER=$stub timeout 1 "$L" local >"$tmp/out" 2>&1 || st=$?
[ "$st" = 124 ] && ok "a second local build waits for the staging lock" || bad "a second local build did not wait (status $st)"
wait "$holder" || true
st=0
FELT_DEV_STUB=1 FELT_DOCKER=$stub "$L" local >"$tmp/out" 2>&1 || st=$?
[ "$st" = 0 ] && ok "local builds when the lock is free" || bad "local: status $st: $(cat "$tmp/out")"

# Mount paths with a comma, a colon or a newline are refused before anything starts.
echo "mount paths:"
mkdir -p "$tmp/odd,dir" "$tmp/odd:dir"
for odd in "$tmp/odd,dir" "$tmp/odd:dir"; do
  refused "worktree path $odd" "mount path may hold no" env HOME="$tmp/home" FELT_DOCKER="$stub" sh -c 'cp -r "$1" "$2/r"; cd "$2/r" && ./scripts/dev-docker.sh workdir' sh "$tmp/r" "$odd"
  refused "cache path $odd" "mount path may hold no" env HOME="$tmp/home" XDG_CACHE_HOME="$odd" "$L" workdir
done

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

# A main checkout whose git directory is redirected by the environment, and a worktree whose
# commondir names another repository.
git init -q "$tmp/elsewhere"
GIT_DIR=$tmp/elsewhere/.git refused "main checkout: GIT_DIR redirected" "is not" "$L" gitdir
GIT_COMMON_DIR=$tmp/elsewhere/.git refused "main checkout: GIT_COMMON_DIR redirected" "is not" "$L" gitdir
git init -q "$tmp/r2"
printf '%s\n' "$tmp/r2/.git" >"$tmp/r/.git/worktrees/wt/commondir"
refused "the worktree's commondir names another repository" "not under the common git directory" "$W" gitdir
printf '../..\n' >"$tmp/r/.git/worktrees/wt/commondir"
accepted "commondir restored" "$W" gitdir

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
lock=$HOME/.cache/felt-dev/install.lock
[ -e "$lock" ] && ok "the install lock is shared: it lives in the cache directory" || bad "no install lock at $lock"
# Another install holding that lock keeps this one waiting (it times out here instead of copying).
wipe "$tmp/prefix"
flock "$lock" sleep 3 &
holder=$!
sleep 0.3
st=0
FELT_BUILD=docker FELT_PREFIX=$tmp/prefix timeout 1 "$tmp/i/scripts/install-local.sh" >"$tmp/out" 2>&1 || st=$?
if [ "$st" = 124 ] && [ ! -e "$tmp/prefix/bin/felt" ]; then ok "a second install waits for the lock"; else bad "a second install did not wait (status $st)"; fi
wait "$holder" || true
# Only the named files: files nobody listed are not copied, whatever they are called.
inst "unlisted files in the staging prefix" ok 'echo x >"$stage/bin/evil"; echo x >"$stage/share/applications/other.desktop"; mkdir -p "$stage/lib"; echo x >"$stage/lib/libx.so"; echo x >"$stage/share/icons/hicolor/16x16/apps/other.png"'
n=$(find "$tmp/prefix" -type f | wc -l)
if [ "$n" = 10 ] && [ ! -e "$tmp/prefix/bin/evil" ] && [ ! -e "$tmp/prefix/lib" ] && [ ! -e "$tmp/prefix/share/applications/other.desktop" ]; then ok "only the 10 named files are installed"; else bad "the prefix holds $n files: $(find "$tmp/prefix" -type f | tr '\n' ' ')"; fi
inst "a link anywhere in the staging prefix" refuse 'ln -s /etc/hostname "$stage/share/stray"'
inst "bin/felt is a link to a file outside" refuse 'unlink "$stage/bin/felt"; ln -s /bin/true "$stage/bin/felt"'
inst "an icon is a link" refuse 'unlink "$stage/share/icons/hicolor/16x16/apps/felt.png"; ln -s /etc/hostname "$stage/share/icons/hicolor/16x16/apps/felt.png"'
inst "a directory of the staging prefix is a link" refuse 'mkdir "$tmp/elsewhere-d"; echo d >"$tmp/elsewhere-d/felt.desktop"; wipe "$stage/share/applications"; ln -s "$tmp/elsewhere-d" "$stage/share/applications"'
inst "the staging prefix itself is a link" refuse 'mv "$stage" "$tmp/real-stage"; ln -s "$tmp/real-stage" "$stage"'

[ "$fails" = 0 ] || { echo "launcher-smoke: $fails check(s) failed" >&2; exit 1; }
echo "launcher-smoke: OK"
