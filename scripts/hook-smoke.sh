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

log="$tmp/cache/felt-dev/post-commit.log" # outside the worktree
for _ in $(seq 50); do grep -qs 'mise run dev-image' "$log" && break; sleep 0.1; done
grep -qs 'mise run dev-image' "$log" || { echo "hook-smoke: no 'mise run dev-image' in the hook log:" >&2; cat "$log" >&2 || true; exit 1; }
[ ! -e .zig-cache/post-commit.log ] || { echo "hook-smoke: the hook logged inside the worktree" >&2; exit 1; }
[ -s "$tmp/docker.calls" ] || { echo "hook-smoke: the hook never asked docker for the image" >&2; exit 1; }
# Every call must be `image inspect ...`: `image build`, `container run`, `pull` and the rest are caught.
if grep -qvE '^image inspect ' "$tmp/docker.calls"; then echo "hook-smoke: the hook ran docker beyond image inspect:" >&2; cat "$tmp/docker.calls" >&2; exit 1; fi
# A link planted at the log path is replaced, not followed.
echo precious >"$tmp/target"
ln -sf "$tmp/target" "$log"
echo x >>README
git add -A
HOME="$tmp/home" XDG_CACHE_HOME="$tmp/cache" FELT_DOCKER="$tmp/docker" git commit -q -m "chore: second"
for _ in $(seq 50); do [ ! -L "$log" ] && grep -qs 'mise run dev-image' "$log" && break; sleep 0.1; done
[ "$(cat "$tmp/target")" = precious ] || { echo "hook-smoke: the hook wrote through a link at its log path" >&2; exit 1; }
[ ! -L "$log" ] || { echo "hook-smoke: the link at the log path was kept" >&2; exit 1; }
[ ! -e "$tmp/home/.local" ] || { echo "hook-smoke: the hook wrote under \$HOME/.local" >&2; exit 1; }
echo "hook-smoke: OK"
