# Felt

Full-screen screenshot annotation tool for X11 (replaces ksnip in i3). Written in Blood
(https://github.com/anomalyco/blood, pinned 0.0.19), one package in `blood/`.
A pure core (document, tools, editor state machine, software renderer) with
two thin backends: X11 window and headless script replay.

## Dev loop

Fresh clone: `blood/setup.sh` (installs the pinned Blood into `~/.blood`; needs `clang` and `lld` from
apt, `libx11-dev`, `libxext-dev`), `git config core.hooksPath .githooks`, then
`export PATH=$HOME/.blood/bin:$PATH` (or run the commands through `mise run <task>`, which sets it).
The scripts copy `vendor/` into `blood/` themselves (`blood/sync-vendor.sh`).

```sh
blood/check.sh                        # typecheck + all tests + golden replays: before every commit (`mise run check`)
blood/shot.sh arrow                   # render tests/scripts/arrow.txt to test-out/shots/*.png, then read the PNGs
blood/update-goldens.sh               # accept new rendering (look at the shots first); rewrites tests/golden/hashes.txt
blood/local.sh                        # reinstall ~/.local/bin/felt (and the desktop file, icons) from this tree
blood/bench.sh                        # release timings; compare with docs/perf.md
DISPLAY=:0 blood/smoke-x11.sh         # real window and capture picker, driven by xdotool
blood/docs.sh                         # regenerate docs/keymap.md
```

`cd blood && blood test [FILE] [-k TEXT]` runs some tests; `blood check` only typechecks. `blood guide
language|testing|std|ffi` and `blood map --sig <pattern>` teach the language and the library. docs/blood-notes.md
has the idioms and the FFI rules of this code base.

## Rules

- The user tests the installed `felt`. After every change to the code, run
  `blood/local.sh` (the post-commit hook in .githooks does it for commits,
  in the background; log in test-out/post-commit.log). Tell the user when the
  binary is stale.
- Self-improvement: every hiccup (confusing error, slow or missing command,
  repeated manual step, missing doc) is a harness bug. Fix it in the repo
  (tool, flag, script, doc) in its own small commit. If you
  cannot fix it now, add one line to docs/friction.md (open items only; the
  fix commit deletes the line). A Blood hiccup (error text, missing feature) goes to docs/blood-friction.md.
- Commits: conventional (`feat:`, `fix:`, `perf:`, `refactor:`, `test:`,
  `docs:`, `build:`, `chore:`), one concern each, green (`blood/check.sh`). Chain `blood/check.sh && git commit`: never commit on a red check.
  Never `git add -A`: `blood/.blood/`, `blood/stb/`, `blood/libdeflate/`, `blood/fonts/` and `blood/felt` are git-ignored build state.
- One concept per file, with a `///` doc comment right above the `namespace` line that states its role.
- Do not edit docs/keymap.md: `blood/docs.sh` writes it from blood/core/keymap.blood.
- Same pixels: a change that is not meant to alter the rendering must leave `tests/golden/hashes.txt` untouched.
- Blood has no formatter: keep the style of the file you edit.

## Read before you act

- docs/architecture.md: before you change blood/core or a backend, or add a tool.
- docs/testing.md: before you add or change a script, a golden or a test.
- docs/perf.md: before you change the renderer, the compositor, image IO or the X11 loop.
- docs/blood-notes.md and docs/blood-friction.md: before you write Blood you have not written before.
- docs/friction.md: open hiccups; read it before you finish a task.
