# Testing

`zig build test` runs, in this order of speed:

1. Core unit tests (`test` blocks in `src/core/*.zig`).
2. App tests: CLI, script parser, export mapping, keymap doc freshness.
3. Golden replays (`src/golden.zig`): every `tests/scripts/*.txt` is replayed on
   `tests/fixtures/screenshot.png` (1200x750), or on the script's `image`.
   For each script it hashes the pixels of the final UI frame and of the
   export (SHA-256) and compares them with `tests/golden/hashes.txt`, and
   checks that the damage-tracked frame equals a full repaint. No golden PNG
   is stored: a PNG cannot be delta-compressed, so every re-render would add a
   full copy to the git history.

Tests run with the repo root as working directory and always re-run (they read
files from disk).

## See the UI

```sh
zig build shot -Dscript=callout   # or no -Dscript for all scripts
mise run shot-docker -- callout   # in the container: the PNGs are under W/test-out (path printed)
```

writes `test-out/shots/<name>.frame.png` (what the screen shows, chrome
included) and `<name>.export.png` (what Ctrl+S writes). Read the PNG. To
look again after a change, add `-Dtag=v2` (files get a `.v2` suffix): an
image reader may cache a path and show the old picture. The
chrome scales with the screen height, so check it at real sizes too:

```sh
zig build shot -Dscript=help -Dsize=3840x2160   # test-out/shots/help.3840x2160.frame.png
```

`-Dsize` replays the same screen coordinates, so shapes land elsewhere on a
bigger screen: use it to check the chrome, not the shapes.

To check anti-aliasing, zoom a crop. Write it under test-out/ with a new name
each time (an image viewer may cache a reused path), and `+repage`:

```sh
convert test-out/shots/arrow.export.png -crop 140x120+740+380 +repage -filter point -resize 400% test-out/zoom-arrow-1.png
```

To look at a UI font (the file is not in the repo), set `FELT_UI_FONT=/path/font.otf` and
`FELT_UI_FONT_SIZE=10` for a `--headless` run or `zig build shot`: only `main.zig` reads them. Goldens and
`zig build check` use the embedded font: unset them (the golden tests never read them).

Ad hoc, without a script file:

```sh
zig build run -- --headless --size 1920x1080 --script my.txt --frame-out /tmp/f.png --export-out /tmp/e.png image.png
```

## Video

`--frames-dir DIR` writes every rendered frame as `DIR/NNNNN.png`.
`scripts/make-demo.sh` replays `tests/scripts/demo.txt` that way and encodes
`site/demo.{webm,mp4}` and `site/poster.jpg` with ffmpeg. Run it after a
change that alters the demo, and commit the files.

## Golden failures

The comparison is exact: one changed pixel changes the hash. A mismatch prints
the two hashes and writes `test-out/golden/<name>.<frame|export>.actual.png`.
A damage bug writes `<name>.damage.{incremental,full}.png`.
There is no stored "expected" picture. To see the old rendering, check out the
old commit and run `zig build shot -Dscript=<name>` there. If the new rendering
is intended, look at the shots, then:

```sh
zig build test -Dupdate-goldens=true   # rewrites tests/golden/hashes.txt
mise run goldens-docker                # the same in the container
```
(In the container `test-out/` is `W/test-out`, see Security below: the `.actual.png` files are there.)

The diff of `hashes.txt` lists the images that changed: review it against the
change you made. To prove that a refactor keeps every pixel, run
`zig build test`: it must pass with no update.

Note: when a test fails, the Zig test runner may name another test in the
"while executing test" line. The `error:` line above it names the real one.

## Script format

One command per line, screen coordinates, `#` starts a comment.

| Command | Effect |
|---|---|
| `image PATH` | Replay on this image (repo-relative), e.g. `tests/fixtures/strip.png` (480x57); wins over the CLI image |
| `size W H` | Screen size (CLI `--size` wins; default 1280x720) |
| `key CHORD...` | Key presses: `a`, `5`, `]`, `?`, `ctrl+z`, `ctrl+shift+z`, `enter`, `shift+enter`, `esc`, `backspace`, `f1`, `space` |
| `keyup CHORD...` | Key released: `key space` holds the hand until `keyup space` |
| `type TEXT` | Types the rest of the line literally; `\n` is Shift+Enter |
| `click X Y [button]` | Press and release (`left`, `middle`, `right`; middle drag pans) |
| `dblclick X Y` | Two clicks; the second one is a double click (the move tool edits a text or callout) |
| `down X Y [button]`, `up X Y [button]` | Press, release |
| `move X Y` | Pointer motion |
| `move ui NAME...` | Pointer onto a chrome item, no click (hover); NAME as for `ui` |
| `drag X0 Y0 X1 Y1 [steps]` | Press, `steps` moves (default 8), release |
| `wheel up\|down [n] [at X Y] [ctrl]` | Wheel steps at a point (size; with `ctrl`: zoom about the point) |
| `ui tool NAME` (NAME as in the key map; `move` also names "move/select"), `ui color N`, `ui size`, `ui help`, `ui undo`, `ui redo`, `ui canvas-bg [light\|dark]`, `ui padding PX`, `ui arrow-style [straight\|stairs]`, `ui text-style [plain\|boxed]` | Click a dock or top bar item at its place for the screen size (scripts survive layout changes). `padding PX` clicks the slider notch of the step nearest to PX (a no-op if that step is set). `canvas-bg` with no name clicks the top bar switch (a toggle); with a name it clicks only if the canvas is not that one yet. `arrow-style` (alias `pointer-style`) with no name clicks the style not in use; with a name it clicks only if the style is not that one yet; the switch shows only with the callout tool, over its slot (`ui tool arrow` is the callout tool: the arrow tool was merged into it). `text-style` works like `arrow-style` for the text tool's switch |
| `resize W H` | Window resize |
| `capture` | Replay on the capture picker (src/core/picker.zig), not the editor: the image is the frozen screen and the screen has its size (`size` is ignored). The frame is the last picker frame; the export is the crop if the script confirmed a selection (a drag released, or a click on a window). `ui` is an error. The delay never waits: the crop is of the frozen picture |
| `window X Y W H` | A top-level window for the picker, topmost first (the first one that holds the pointer wins) |
| `place PATH X Y` | Place another image (repo-relative PNG) with its top-left corner at the scene point (X, Y) in image px; the first image is at (0, 0). One undo step |
| `addimage PATH SIDE` | Place another image on a magnet side (`left`, `top`, `right`, `bottom`) of the image placed last: 64 px away, left and right share the top edge of that image, top and bottom its left edge (src/core/magnet.zig). One undo step. The first one (2 images) sets the canvas padding to 64 px unless a key or `ui padding` chose it. See tests/scripts/montage.txt (small tiles: tests/fixtures/tile_{a,b,c}.png) |
| `dropzone W H X Y` | Montage drop overlay for a dragged image of W x H px with the pointer at the screen point (X, Y): the free magnet slots around the placed images are dashed, the nearest to the pointer is highlighted (src/core/dropzone.zig). `dropzone off` clears it. Slots lie outside the images: with a canvas that fills the screen they are off-screen, so use small images (tests/scripts/montage_dropzone*.txt) |
| `click X Y` on an image, `key delete` | With the move tool and 2+ images, a click on an image (no annotation under it) selects it: accent frame (tests/scripts/montage_select.txt); `key delete` or `key backspace` removes it with its annotations as one undo step, the view unchanged (montage_delete.txt). Esc clears the selection |
| `drag X0 Y0 X1 Y1` on an image | With the move tool and 2+ images, a drag that starts on an image (no annotation under it) drags the image to the nearest free slot (tests/scripts/montage_drag.txt); a script that ends mid-drag shows the ghost and the slots (montage_drag_mid.txt). The view never changes during the drag, after the drop or after the cancel (Esc, montage_drag_cancel.txt); montage_drag_zoomed.txt zooms by hand first. The press and the drop points are screen points of the current view |
| `touch PATH SECONDS` | Set the modification time of a file or folder (repo-relative) to SECONDS since the epoch. The file browser sorts by it, and git does not keep times: a script sets them (tests/scripts/browser_open.txt). Touch the files in a folder before the folder itself |
| `browser home DIR` | The folder the file browser starts in (repo-relative; replaces `$HOME`), before the first open. Dates show in UTC |
| `ui browser` / `move ui browser` | Click or hover the folder button (top left): opens or closes the browser panel (same as `key o`) |
| `browser cd NAME` | Move onto the row named NAME (`..` for the parent row) and click it: enters a folder. The row is scrolled into view first; an unknown name fails the replay |
| `browser up` | Click the up button of the header |
| `browser scroll N` | N wheel steps over the list (positive: down, negative: up) |
| `browser drag NAME X Y [hold]` | Press on the row NAME, move to (X, Y) in 8 steps, release. With `hold` the button stays down (the frame shows the ghost and the slots; `key esc` cancels, `up X Y` releases). The headless browser has no thread: thumbnails are ready right after each event. Fixture folder: tests/fixtures/browser/ (images and folders, a hidden file and a text file that must not show) |
| `glide X0 Y0 X1 Y1 [steps]` | Like `drag`, but the moves are eased (slow, fast, slow): for videos |
| `wait N` | Repeat the current frame N times in a `--frames-dir` run (a pause in a video, 60 frames = 1 s); no effect in a shot or a test |
| `delay SECONDS` | The picker's initial delay (`--delay`); `key tab` toggles it |

The replay renders after each event that asks for a redraw, like the X11
loop. A raw left press (`click`, `down`, `drag`) on the dock, its style
switch or the top bar fails the replay: click chrome with `ui`, so a
layout change never turns a drawing press into a button click. A script that ends mid-drag or mid-typing shows the preview in the frame.

Arrows in scripts: there is no arrow tool. With the callout tool a `drag` starts the text (an arrow while it is empty): follow it with `key enter` to commit the arrow, or with `type TEXT` for a callout. The next press commits too, but a key such as a color changes the shape in progress first. The style has no key: use `ui pointer-style stairs` (tests/scripts/stairs.txt, callout_arrow.txt). A press or a drag in progress shows no box and no caret, only the arrow preview: `down` alone and `down` + `move` end the script mid-drag (callout_press_only.txt, callout_press.txt).

File browser scripts (tests/scripts/browser_*.txt): `browser_open` (the list: mixed by date, thumbnails, no hidden or text file), `browser_nav` and `browser_trips` (enter a folder, up, scroll), `browser_drag_mid` (ghost + slots), `browser_drop` and `browser_drop_undo` (one undo step), `browser_drag_cancel` (Esc, release over the panel). Unit tests: `dirlist.zig` (filter, sort, dates, paths; a real temp folder), `thumbs.zig` (fit, LRU cache), `loader.zig` (sync and threaded, wake pipe, dropped jobs), `browsergeo.zig` (geometry, hit test, scroll clamp), `browser.zig` (listing, enter, up, errors, worker thread), `editor.zig` (keys, wheel, the drag state machine, cancel) and `browser_draw.zig` (ellipsis).

## Add a golden script

1. Write `tests/scripts/<name>.txt` with `size 900 500` (keeps PNGs small).
2. `zig build shot -Dscript=<name>` and look at the frame.
3. `zig build test -Dupdate-goldens=true`, then `zig build check`.
4. Commit the script and the `tests/golden/hashes.txt` change together.

## Habits

- Probe frame pixels at the left or right edge: the dock and the top bar sit
  at the bottom and top center and cover small screens.
- After any chrome change, run `zig build shot` and read the PNG: no test
  catches a wrong glyph.
- Write zoom crops under `test-out/` with a new name and `+repage`: an image
  reader caches a reused path.

## Container

`scripts/dev-docker.sh` runs the dev commands in an image built from
`tools/dev/Dockerfile` (ubuntu 26.04 pinned by digest, the -dev packages, Xvfb,
xdotool, ImageMagick 7, i3, sway, and zig checked against `tools/dev/zig.sha256`),
so the host needs no `-dev` package. mise tasks:

| Task | Does |
|---|---|
| `dev-image` | Builds the image, tagged by a hash of the Dockerfile and the zig pin. The only command with network. Rebuild after a change to `tools/dev/Dockerfile`, or to the zig version in `mise.toml` (then put the new `x86_64-linux` shasum of https://ziglang.org/download/index.json in `tools/dev/zig.sha256`) |
| `check-docker` | `audit` and `audit local` (the options below, through `docker inspect`), then `zig build check` without any graphic server, in both configurations: default, then `-Dwayland=false` with `tools/dev/nowl-check.sh` (no Wayland step in the `--summary all` graph, `wayland-scanner` out of the `PATH`, `readelf` finds no libwayland in the binary and a control on the default one) |
| `shot-docker -- NAME` | `zig build shot -Dscript=NAME`; the PNGs are under `W/test-out/shots` (the path is printed; `W` is described in Security) |
| `goldens-docker` | `zig build test -Dupdate-goldens=true`, with `tests/golden/` writable for that command only |
| `smoke-docker` | `smoke-x11` and `smoke-capture` on `Xvfb :99` (1920x1080, no window manager), `smoke-i3` (same Xvfb plus `i3 -c tools/dev/i3-minimal.conf`), `smoke-wl` (headless sway, below), `smoke-nowl` (the three X11 smokes with a `-Dwayland=false` binary), `smoke-wl-off` (that build under a headless sway, which needs XWayland like the other Wayland smokes: `--capture` refuses with the dedicated message and a notification, `felt IMG` opens, an unreachable `WAYLAND_DISPLAY` gives the X11 picker), `zig build bench`, then `launcher-smoke.sh` (the launcher's and the installer's refusals, no Docker), `hook-smoke.sh` (the hook, its log outside the worktree) and `install-smoke.sh` |
| `bench-docker` | `zig build bench` |
| `docs-docker` | `zig build docs` (regenerates `docs/keymap.md`), with `docs/` writable for that command only |
| `wl-protocols-docker` | Regenerates the vendored protocol C and headers, with `vendor/wayland-protocols` writable (its `xml/` read-only) for that command only. `check` already fails when they differ from the scanner's output |
| `local-docker` | Builds ReleaseFast into a staging prefix, then installs only `bin/felt`, the `.desktop` and the icons into `~/.local` (copy, then atomic rename) |

The image is never built implicitly: an absent image exits 2 with
`mise run dev-image`, and the post-commit hook writes that line to
`${XDG_CACHE_HOME:-~/.cache}/felt-dev/post-commit.log` (outside the worktree) and exits 0.
The launcher has no generic "run this command" entry: a new need (a spike, a
smoke) is a versioned script or a subcommand, so a run is always reviewable.

The install mode is explicit: `git config felt.build docker` (or
`FELT_BUILD=docker`); without it `scripts/install-local.sh` builds on the host.
The binary built in the image runs on this host because both are ubuntu 26.04
(same glibc); `install-smoke.sh` runs `ldd` and `--help` on the host.

### Security

**Threat model.** The container cannot write *directly* a file that the host
executes, follows or shares with another worktree. It does **not** defend against
a build that is malicious on purpose: code that runs in the build can poison the
binary that `local-docker` installs into `~/.local/bin`. The defence is yours:
read the diff before you install. A user who can run Docker is root on the host,
so the other half of the model is: read what runs on the host before you approve a
run.

- **Read before you approve.** `scripts/dev-docker.sh`, `tools/dev/*`, `mise.toml`
  (its `run` lines execute on the host), `.githooks/*`, `scripts/install-local.sh`,
  the smokes launched on the host (`launcher-smoke.sh`, `hook-smoke.sh`,
  `install-smoke.sh`) and `build.zig`. After a change to one of them, the user reads
  the diff first (an agent says so and waits).
- **Every container**: `--cap-drop ALL`, `--security-opt no-new-privileges`,
  `--network none`, read-only root with a `noexec` tmpfs `/tmp`, no `--privileged`, no device,
  no Docker socket, a pids limit, the caller's uid. runc 1.1.12 or newer (earlier
  versions had escapes through mounts and `/proc`); `audit` fails
  below that (the version is the engine's own, from `docker version`, else the
  `runc` on the `PATH`; with neither it only warns).
- **Mounts, and nothing else of the host.** `W` is
  `${XDG_CACHE_HOME:-~/.cache}/felt-dev/work/<hash of the worktree path>/`, one per worktree.
  - *Read-only*: the worktree (so its `.git` file: a `core.fsmonitor` rewritten there
    would become a command on the next `git status`), the git directory, the hooks, the
    scripts. The git directory is taken from `git rev-parse --git-common-dir`, which
    reads the worktree's `.git` file; the launcher cross-checks that
    `<git dir>/worktrees/<name>/gitdir` names `<worktree>/.git`. The limit: an actor
    who can rewrite that file already writes on the host.
  - *tmpfs*: `tests/fixtures/browser` and `tests/fixtures/motor`, at their own path,
    filled at start from the same files mounted read-only at `/fixtures-src` (`cp -a`,
    mtimes kept: the goldens `touch` them). The paths the goldens see, and
    `tests/golden/hashes.txt`, do not change.
  - *Written, only under `W`*: the Zig global cache (`zig-global`), `.zig-cache`,
    `zig-out` and `test-out` (mounted over the worktree's own empty directories).
    The PNGs of `shot-docker` and of the smokes are in `W/test-out`: the launcher
    prints the path. `W/stage` is mounted for `local` only.
  - *Written once*, for the one command that generates it, the narrowest directory
    that works: `docs/` (`docs-docker`; Zig writes a temp file beside
    `docs/keymap.md`, so the file alone cannot be mounted), `tests/golden/`
    (`goldens-docker`), `vendor/wayland-protocols/` with its `xml/` mounted read-only
    over it (`wl-protocols-docker`). After the command, whatever its exit status
    (kept), the launcher checks that directory: no link, special file or nested
    `.git`; no directory without a tracked file; and `git status` with no excludes file
    (`core.excludesFile=/dev/null`) and `--ignored=matching` lists only the expected
    names. So a file under a `.gitignore`, the global excludes or a new `.gitignore` /
    `.gitattributes` fails too (the directories are build inputs). Otherwise it fails and
    says so.
- **Canonical sources.** Before `docker run`, each mount source is `realpath`ed: a
  source that differs from its expected path (a link, a linked component, a path out
  of `W` or of the worktree) makes the launcher stop with a non-zero code, before
  anything starts. Cause: Docker follows a link in a source, and a link to `$HOME`
  would mount `$HOME` writable. If your cache path goes through a link, set
  `XDG_CACHE_HOME` to the real one (a link there stays refused, on purpose). A path with
  a comma, a colon or a newline is refused too: `--mount` and `--tmpfs` would read it as
  another option.
- **Locks.** `local` holds a lock on `W/stage.lock` (one build at a time into a
  staging prefix); the installer holds `~/.cache/felt-dev/install.lock` from the build to
  the last copy, shared by every worktree (one install at a time into `~/.local`).
- **The installer** (`local-docker`, the post-commit hook) copies nothing if the
  staging prefix holds a link (`find -type l`); each source (`bin/felt`, the `.desktop`
  file, the icons: names fixed in the script) must resolve under the staging prefix and be
  a regular file. These are the only files written by the container that the host runs
  afterwards.
- The post-commit hook logs to `felt-dev/post-commit.log` (never through a link at
  that path). It fires after every commit git makes in the worktree, including `commit
  --amend` and the commits of a rebase (reword, edit, squash): each one starts an
  install of what is then checked out, in the background.
- Docker is the only engine tested; `FELT_DOCKER=podman` is untested (rootless podman
  maps uids differently, so the uid checks of `audit` may not hold). Network only while building the image (apt, the zig archive).

**What `audit` proves.** `scripts/dev-docker.sh audit [COMMAND]` (`check-docker` runs
it; `docs`, `goldens`, `wl-protocols` and `local` run it for their own list before
their command) starts a container with that command's real arguments and fails if:
`docker inspect` shows options or resolved mounts that differ from the expected list
(tmpfs options and owner included); a write succeeds from inside into `.git`, the git
directory, `.githooks/`, `scripts/`, `mise.toml`, `build.zig`, `tools/dev/`, `src/`,
the tracked fixtures, the source of the tmpfs fixtures, or a tracked directory the
command may not write; an expected writable mount is not writable; the tmpfs is not
a tmpfs, not yours, or its content or mtimes differ from the source; or the launcher
does not refuse a mount source replaced by a link (it runs against a fake `$HOME`
and a fake `docker` and must not reach `docker run`). `launcher-smoke.sh` covers,
without Docker, the checks run after the commands that write once, the git directory
cross-check and the installer's refusals.

**What `audit` does not prove.** That the container of another run receives the same
arguments (same code, distinct container); the absence of a race between `realpath`
and `docker run`; what the build puts in the binary.

**Assumed limits** (outside the model): a malicious build can poison this worktree's
Zig cache, and so the installed binary (the cache is not emptied at each `local`);
the `realpath` to `docker run` race (it takes an actor who already writes on the
host); the container that actually runs is not inspected (no `docker create`,
`inspect`, `start`); generation is not done in `W` followed by a `git apply`; the host
scripts have no fingerprint; the apt packages are not pinned, so the image is not
reproducible to the bit.

### In an agent's sandbox

`zig build` needs `ZIG_GLOBAL_CACHE_DIR` and `ZIG_LOCAL_CACHE_DIR` pointing at
writable directories, a worktree outside the sandbox's write list is read-only (no
git commit, no chmod), and Docker only runs outside the sandbox: an agent has to
ask for authorization for each `mise run *-docker`. Nothing to fix in the repo.

### Limits

Xvfb has no real screen, GPU, compositor or second monitor: a real session
stays manual (docs/perf.md timings, the Print binding, i3 and sway on hardware).
The smokes drive the real window with xdotool on the container's own Xvfb: they
never touch your session and never need `DISPLAY`.

What the `-Dwayland=false` smoke (`smoke-wl-off`) proves end to end is the refusal of
`--capture`, `felt IMG` opening and saving, and the X11 picker with an unreachable
`WAYLAND_DISPLAY`. Ctrl+C through xclip, the Print `XGrabKey` and the + button in a session
`.unsupported` are covered by unit tests only (`session.zig`, `x11.zig`'s `refuseHide`), not
driven on a real window; likewise the toast of the startup message "Another felt editor serves
Print." (x11.zig, where the Print grab fails) is not asserted.

## Wayland harness

`smoke-wl` runs `scripts/wl-smoke.sh`, then the picker, hand-off and window
scripts below, on a headless sway
(`tools/dev/sway-headless.sh`: `WLR_BACKENDS=headless`, pixman, one 1920x1080
output at scale 1 with a flat `swaybg` colour, XWayland on demand). What to
know before you write a Wayland test:

- **The seat starts empty** (no capability): a pointer or keyboard exists only
  while a virtual device does, and a client must follow `wl_seat.capabilities`.
- **Pointer: `tools/wl-pointer`** (virtual pointer, absolute positions, press,
  release, drag; `wlrctl` has no drag). **Spectator: `tools/wl-watch`** (a
  layer-shell overlay that prints what it receives on stderr). Both are built by
  `check` and the smokes, never installed. A real drag is seen by the spectator
  to the pixel.
- **Keyboard: `wtype` works headless but its keycodes are its own**: it builds
  a keymap and numbers the keys it uses in order (the first is 1, the second 2).
  It proves delivery, not evdev codes (Tab is 15). An evdev-exact keyboard needs
  a virtual keyboard driver with a standard keymap.
- **`xdotool` reaches XWayland clients only** (the editor), never Wayland ones,
  and only once the editor has the focus: check it in `swaymsg -t get_tree`
  (the focused node is class `felt`) before the first key; an early key is lost.
- **`XDG_RUNTIME_DIR` must be short**: a socket path is limited to 108 bytes
  (`sway-headless.sh` makes `/tmp/fw.XXXXXX`).
- **The picker (`scripts/wl-capture-smoke.sh`, after `wl-smoke.sh` in `smoke-wl`)**
  is driven by real drags: one output, then a 1x and a 2x output with different
  backgrounds (drags inside each, over both either way, clicks). `wtype`'s first
  key is evdev 1 = Esc by chance, so Esc works; Tab (15) cannot be sent, so
  Tab is covered by unit tests and by hand (a manual check of the user's), and `--delay 2` stands in for it
  (the background is changed while the delay runs). The overlays are checked through
  `tools/wl-shot` (the compositor's own copy of each output, dimmed). The
  headless backend numbers new outputs on (HEADLESS-3 after an unplug): ask
  sway for the name.
- **A rotated or flipped output** is part of the picker script: for each of the 8
  transforms, `tools/wl-shot --find ff0000` must find a red floating window at its
  logical place in the copy, on a screen of the logical size; then a click on a
  90 degree output. Beware `wl-shot`'s line format: other scripts read its fields
  by position.
- **The Print hand-off (`scripts/wl-handoff-smoke.sh`)** reads the editor's published
  state with `tools/x-state` (the container has no `xprop`) and samples it every 20 ms:
  the sequence must be visible, armed, busy, visible. A stale property is made with
  `kill -9`; the Print grab (CA-28) is checked on a second bare X server, with an X11
  editor holding Print and an X11 one as control.
- **The window list (`scripts/wl-window-smoke.sh`)** runs real `foot` windows
  (one `--app-id` and background colour each) under sway: a click on a tiled
  window gives its size, one on the gap or the background gives the output, the
  floating window that is on top on screen is the one a click chooses (checked
  for both stacking orders, against the compositor's own copy), a window of
  another workspace is not offered. Each scenario's `swaymsg -t get_tree` is
  kept in `test-out/wl-window-smoke/trees/`; `tests/fixtures/sway/*.json` are
  copies of those, read by the unit tests of `sway_tree.zig` (tabs, scratchpad,
  fullscreen, two outputs at scale 2 included). A tree that sway changes is
  refreshed by copying the new dump over the fixture and reading the diff.
  Which window is highlighted under the pointer is not asserted: look at it by
  hand (manual list in the PR).
- Ctrl+C in a Wayland session leaves `image/png` on the clipboard (`wl-paste
  --list-types`), served by `wl-copy` after felt exits.

## X11

`DISPLAY=:0 zig build smoke-x11` opens the real window on your session, draws
with xdotool, saves, quits, and checks the saved PNG. It writes
`test-out/x11-smoke/window.png`. It grabs the pointer for about 3 s. The
container version (`mise run smoke-docker`) needs no session.
