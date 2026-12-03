#!/usr/bin/env bash
# Install through the container into a throwaway prefix (never ~/.local) and
# check (CA-5): the binary, the .desktop and the icons are there, nothing else
# is added, a file already in the prefix is untouched, and on this host the
# binary has no missing library and runs `--help`.
set -euo pipefail
cd "$(dirname "$0")/.."
prefix=$(mktemp -d)
trap 'find "$prefix" -delete' EXIT

mkdir -p "$prefix/bin"
echo keep >"$prefix/bin/other"
FELT_BUILD=docker FELT_PREFIX="$prefix" scripts/install-local.sh

want=$(
  printf '%s\n' bin/felt bin/other share/applications/felt.desktop share/icons/hicolor/scalable/apps/felt.svg
  for n in 16 32 48 64 128 256 512; do echo "share/icons/hicolor/${n}x${n}/apps/felt.png"; done
)
got=$(cd "$prefix" && find . -type f | sed 's|^\./||')
[ "$(sort <<<"$want")" = "$(sort <<<"$got")" ] || { echo "install-smoke: files under the prefix differ" >&2; diff <(sort <<<"$want") <(sort <<<"$got")  >&2 || true; exit 1; }
[ "$(cat "$prefix/bin/other")" = keep ] || { echo "install-smoke: an existing file changed" >&2; exit 1; }
[ -x "$prefix/bin/felt" ] || { echo "install-smoke: bin/felt is not executable" >&2; exit 1; }
if ldd "$prefix/bin/felt" | grep -q 'not found'; then echo "install-smoke: missing libraries on this host:" >&2; ldd "$prefix/bin/felt" >&2; exit 1; fi
"$prefix/bin/felt" --help >/dev/null || { echo "install-smoke: felt --help failed on this host" >&2; exit 1; }
echo "install-smoke: OK"
