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
- In an agent's Bash sandbox, `zig build` needs `ZIG_GLOBAL_CACHE_DIR` and `ZIG_LOCAL_CACHE_DIR` pointing at writable directories, a worktree outside the sandbox's write list is read-only (no git commit, no chmod), and Docker only runs outside it: the agent has to ask for authorization for each `mise run *-docker`. Nothing to fix in the repo; revisit if the sandbox list gains the worktree path. (2026-12)
