#!/usr/bin/env bash
# Post-commit hook with the dev image absent (CA-4), in a throwaway repo and
# with a fake `docker` that reports no image and logs its calls: the commit
# succeeds, the hook log says `mise run dev-image`, and nothing was built or run.
# Needs no Docker and never touches the real cache or ~/.local.
set -euo pipefail
src=$(cd "$(dirname "$0")/.." && pwd -P)
tmp=$(mktemp -d)
trap 'find "$tmp" -delete' EXIT

mkdir -p "$tmp/repo/scripts" "$tmp/repo/tools/dev" "$tmp/repo/.githooks" "$tmp/cache" "$tmp/home"
cp "$src"/scripts/dev-docker.sh "$src"/scripts/install-local.sh "$tmp/repo/scripts/"
cp "$src"/tools/dev/Dockerfile "$src"/tools/dev/zig.sha256 "$tmp/repo/tools/dev/"
cp "$src"/mise.toml "$tmp/repo/"
cp "$src"/.githooks/post-commit "$tmp/repo/.githooks/"
cat >"$tmp/docker" <<EOF
#!/bin/sh
echo "\$@" >>"$tmp/docker.calls"
[ "\$1 \$2" = "image inspect" ] && exit 1
exit 0
EOF
chmod +x "$tmp/docker"

cd "$tmp/repo"
git init -q
git config user.email smoke@example.com
git config user.name smoke
git config core.hooksPath .githooks
git config felt.build docker
git add -A
HOME="$tmp/home" XDG_CACHE_HOME="$tmp/cache" FELT_DOCKER="$tmp/docker" git commit -q -m "chore: hook smoke"

for _ in $(seq 50); do grep -qs 'mise run dev-image' .zig-cache/post-commit.log && break; sleep 0.1; done
grep -qs 'mise run dev-image' .zig-cache/post-commit.log || { echo "hook-smoke: no 'mise run dev-image' in the hook log:" >&2; cat .zig-cache/post-commit.log >&2 || true; exit 1; }
if grep -qE '^(build|run|pull)' "$tmp/docker.calls"; then echo "hook-smoke: the hook ran docker beyond image inspect:" >&2; cat "$tmp/docker.calls" >&2; exit 1; fi
[ ! -e "$tmp/home/.local" ] || { echo "hook-smoke: the hook wrote under \$HOME/.local" >&2; exit 1; }
echo "hook-smoke: OK"
