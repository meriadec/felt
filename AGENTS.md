# Felt

Full-screen screenshot annotation tool for X11 and Wayland/sway (replaces ksnip in i3). Zig 0.17.1.
A pure core (document, tools, editor state machine, software renderer) with
thin backends: the X11 editor window (XWayland under Wayland), the capture
pickers (X11 and native Wayland) and headless script replay.

## Dev loop

On this machine the build, the checks and the install run in a dev container
(no `-dev` package on the host; docs/testing.md#container). Once:
`mise run dev-image` (builds the image: the only command with network),
`git config felt.build docker`, `git config core.hooksPath .githooks`.

```sh
mise run check-docker                 # container audit + fmt-check + unit tests + golden replays: before every commit
mise run smoke-docker                 # X11 smokes on their own Xvfb, i3 smoke, Wayland smokes on a headless sway, the same X11 smokes with -Dwayland=false, bench, launcher, hook and install checks: after a behavior change
mise run shot-docker -- arrow         # render tests/scripts/arrow.txt; the PNGs land under ~/.cache/felt-dev/work/<hash>/test-out/shots (path printed)
mise run goldens-docker               # accept new rendering (look at the shots first): rewrites tests/golden/hashes.txt
mise run bench-docker                 # ReleaseFast timings; compare with docs/perf.md
mise run local-docker                 # reinstall ~/.local/bin/felt from this tree
```

With the packages on the host (`libx11-dev`, `libxext-dev`, `libwayland-dev` to build;
`libwayland-bin` for `check`, whose `wl-protocols-check` needs `wayland-scanner` 1.24.0
exactly, as in the dev image; none of it with `-Dwayland=false`, which `check-docker` also runs),
the same steps run directly; `zig build --help` lists them. Run zig as
`mise exec -- zig build <step>` (fresh clone: `mise trust` first).

```sh
zig build check                       # fmt-check + unit tests + golden replays (`mise run check`: short compile errors)
zig build shot -Dscript=arrow         # render tests/scripts/arrow.txt to test-out/shots/*.png, then read the PNGs
zig build test -Dupdate-goldens=true  # accept new rendering (look at the shots first)
zig build local                       # reinstall ~/.local/bin/felt from this tree
zig build bench                       # ReleaseFast timings
DISPLAY=:0 zig build smoke-x11        # real window on your session, driven by xdotool
```

## Rules

- The user tests the installed `felt`. After every change to the code, run
  `mise run local-docker` (`zig build local` with the host packages; the
  post-commit hook in .githooks does it for commits). Tell the user when the
  binary is stale.
- Docker runs only outside an agent sandbox: ask for that authorization for the
  `mise run *-docker` commands. Without it, say so and tell the user the binary
  is stale and the check was not run.
- Before running anything that goes through `scripts/dev-docker.sh`, read it
  again if you or anyone changed it, `tools/dev/*` or `scripts/install-local.sh`:
  approving a run approves their content (docs/testing.md#container).
- Self-improvement: every hiccup (confusing error, slow or missing command,
  repeated manual step, missing doc) is a harness bug. Fix it in the repo
  (tool, flag, build step, script, doc) in its own small commit. If you
  cannot fix it now, add one line to docs/friction.md (open items only; the
  fix commit deletes the line).
- Commits: conventional (`feat:`, `fix:`, `perf:`, `refactor:`, `test:`,
  `docs:`, `build:`, `chore:`), one concern each, green (`mise run check-docker`, or `zig build check` with the host packages). Chain `check && git commit`: never commit on a red check.
- One concept per file, with a `//!` doc comment that states its role.
- Do not edit docs/keymap.md: `zig build docs` writes it from src/core/keymap.zig.

## Read before you act

- docs/architecture.md: before you change src/core or a backend, or add a tool.
- docs/testing.md: before you add or change a script, a golden or a test.
- docs/perf.md: before you change the renderer, the compositor, image IO or the X11 loop.
- docs/friction.md: open hiccups; read it before you finish a task.
