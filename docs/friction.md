# Friction log

Open hiccups only: a confusing error, a slow or missing command, a repeated
manual step, a missing doc.

1. Fix it in the repo (tool, flag, build step, script, test, doc), in its own
   small commit.
2. If you cannot fix it now, add one line below: date, what happened.
3. The fix commit deletes the line. The commit message keeps the story.
4. A rule that no code can enforce goes to the doc it belongs to
   (docs/testing.md, AGENTS.md), not here.
5. A hiccup that happens twice needs tooling or a test, not a longer doc.

## Open

- A 16-bit PNG (ImageMagick `gradient:` default) opens as a blank scene with no toast, in the montage CLI path (seen with `felt A.png B.png C.png`; 8-bit PNG24 works). Find out why and show an error or convert.
- 2026-12-03: Tab (evdev 15) cannot be sent end to end by wtype: CA-10 is checked by `--delay 2` and a unit test (wl_capture.zig); fix = a virtual keyboard in tools/wl-pointer.
- 2026-12-03: `zig build smoke-wl` runs the four Wayland smokes in a row (about a minute): no way to run one of them (needs a `-Dsmoke=NAME` filter or one step per script).
