# Port to Blood

Goal: rewrite Felt in Blood (https://github.com/anomalyco/blood, 0.0.19, pre-alpha), file by file.
The Zig tree in `src/` stays the reference and keeps shipping until the Blood tree passes
the same golden hashes (`tests/golden/hashes.txt`). `blood/` holds the new tree.

## Setup

```sh
sudo apt install clang lld          # lld: GNU ld fails with a TLS mismatch
export PATH=$HOME/.blood/bin:$PATH
cd blood && ./sync-vendor.sh        # copies ../vendor/stb in: a package reads only its own regular files
blood test                          # native; add --engine vm for the VM
blood bench                         # public bench_* functions
```

`.blood/` (build store), `stb/`, `libdeflate/`, `fonts/` (copies) and `felt-blood` (the binary) are git-ignored: never `git add -A` blindly.
Docs of the language: `blood guide language|ownership|effects|testing|ffi|perf|std`,
`blood map --sig 'std.*'` for signatures.

## Run the Blood felt

```sh
blood/build.sh                    # blood/felt-blood: blood build felt.main --release --opt 3 --lto thin (cold 6.5 s, 2.3 MB)
blood/build.sh /tmp/felt-blood    # another output path
blood/install-local.sh            # ~/.local/bin/felt-blood; never touches ~/.local/bin/felt (the Zig binary)
blood/felt-blood shot.png         # the same modes and options as the Zig felt (felt --help)
blood/felt-blood --smoke shot.png # with DISPLAY: first frame, then exit
blood/felt-blood --bench [--size 3840x2160] [image]   # timings (see docs/perf.md for the budgets)
blood/x11-parity.sh [BIN]         # real window (xdotool): draw, undo, Ctrl+S; the export must equal a headless replay of the same events
scripts/x11-smoke.sh blood/felt-blood          # the Zig smoke scripts take the binary as an argument
scripts/x11-capture-smoke.sh blood/felt-blood
```

Beware: `felt-blood` without an image starts the capture picker, which grabs the pointer and the keyboard of the display.
The entry is `felt.main` (`blood/main.blood`: command line, mode dispatch, exit codes 0, 1, 2 as in `src/main.zig`).
The X11 loop is `blood/backend/x11_window.blood`, the picker `blood/backend/x11_capture.blood`, the event
translation `blood/backend/x11_input.blood`.

How the window differs from the Zig one:
- Blood cannot view the shared memory segment as a slice, so the compositor renders into its own `Canvas`
  (`app.comp.frame`) and `Surface.blit_from` copies only the damaged rectangles into the segment before `XShmPutImage`.
  Measured at 4K: the full first frame copies 33 MB in 1.8 ms; a drag frame copies 1 to 40 us (a rectangle of 50 to 650 thousand pixels, 0 to 3 ms in the worst frame).
- The image decodes on a `fork` while the window comes up; the file browser worker is a `fork` too (`felt.core.loader`),
  both inside `scope`. The wake pipe, the poll on the X socket and the event draining are as in Zig.
- A big canvas asks for transparent huge pages (`Canvas.init_big`, `madvise` through `FontSys.advise_huge_px`): without it
  the 4K first frame needs 26 thousand page faults and renders in 19 ms; with it 11 thousand and 9 ms (Zig: 8.7 thousand, 6 ms).

## Blood goldens

`tests/golden/hashes.txt` (written by the Zig side: `zig build test -Dupdate-goldens=true`) is the acceptance
test of the port. The Blood side only compares:

```sh
export PATH=$HOME/.blood/bin:$PATH
cd blood && ./sync-vendor.sh
blood test golden_scripts_tests.blood     # one test per tests/scripts/*.txt: frame + export SHA-256, damage-tracked frame == full repaint
blood test golden_tests.blood             # the other tests of src/golden.zig (export mapping, crop, grow, pan, damage, toast) + script list check
blood test 'golden script arrow'          # one script
```

A mismatch prints `golden <name>: pixels changed (expected .., got ..)` on stderr and writes
`test-out/golden/<name>.actual.png` (or `<name>.damage.{incremental,full}.png`). Tests run in `blood/`, so paths in
tests are `../tests/..` (`golden_one("../", name)`; the `root` argument is the prefix of the repo-relative paths of
a script). After adding or removing a script run `blood/gen-golden-tests.sh`: a test checks that the generated file
lists every script and the manifest has its line. `docs/keymap.md` is checked too (`core/keymap_md_tests.blood`,
`felt --keymap-md` prints it from the Blood key map).

## Layout

One package `felt` in `blood/`. One concept per file, as in Zig. `src/core/foo.zig` becomes
`blood/core/foo.blood` with `namespace felt.core` (or `felt.core.foo` when it has many names),
and its tests move to `blood/core/foo_tests.blood`. Other files refer to it by path
(`felt.core.Color`), there are no imports. The package entry is `felt.main`.

## Rules of the port

- Same behavior, same pixels, same integer and float math, same order of operations. Golden
  hashes are bit exact: do not "improve" an algorithm while you port it.
- Port every `test` block of the Zig file next to the Blood file. A module is done when its
  tests pass natively (`blood test -k <module>`).
- Keep the `//!` doc comment (as `///` lines right above the `namespace` line) and the
  doc comments of public items.
- Commit per module: `feat(blood): port core/color`. Run `blood test` before.
- A friction (missing Blood feature, odd error) goes as one line in `docs/blood-friction.md`.

## Idioms learned (Zig -> Blood)

| Zig | Blood |
|---|---|
| `@as(u32, x)`, `@intCast` | `x.to_u32()` (no `as`) |
| `@truncate(x)` to u8 | `(x & 255).to_u8()` |
| `u24`, other odd widths | use `u32` and mask |
| `*%` `+%` | `.wrapping_mul` `.wrapping_add`, or `@overflow(wrap)` on the function |
| `a.field = ..` on a param | `mut a: T` before the name (`mut x: T`, never `x: mut T`) |
| `?T`, `orelse` | `Option<T>`, `??` |
| error unions, `try` | `fails { E }`, `?` |
| `std.ArrayList` | `Vec<T>` |
| `for (a, b) |x, y|` | no zip: index loop |
| `while` with state | `loop (i: u64 = 0) { ... continue(i + 1) }` |
| tagged union | `enum` with payloads, `match` |
| `@Vector` | `std.simd` |
| struct defaults `.{ .a = 1 }` | `S { a: 1 }` |
| `@sqrt` `@floor` `@ceil` `@round` `@abs` | `x.sqrt()` `.floor()` `.ceil()` `.round()` `.abs()` (`round` is half away from zero, like Zig) |
| `@min` `@max` on floats / ints | `a.min(b)` on `f32`; `std.num.min(a, b)` on ints |
| `std.math.clamp` | `x.clamp(lo, hi)` on `f32` (needs `lo <= hi`) |
| `@intFromFloat` `@floatFromInt` | `x.to_i32()` `i.to_f32()` |
| `camelCase` names | `snake_case` (`fromSize` -> `from_size`) |
| `pub const zero = ..` inside a struct | `pub const Vec2.ZERO: Vec2 = Vec2 { .. }` (upper case) |
| `[4]Rect` array literal | `[a, b, c, d]`, type `[Rect; 4]`; repeat `[x; 4]` (Copy element), then `a[i] = ..` in a loop (`var d: Dock = undefined` + `for (&d.tools) |*b|` becomes a local array filled by index, then the struct) |
| `expectEqual` | `assert a == b` (needs `@derive(Copy, Eq)`) |
| `std.ascii.toUpper`, `eqlIgnoreCase` | by hand on `u8`/`u32` (`if c >= 97 && c <= 122 { c - 32 }`), `str.byte(i)` |
| `@divFloor` on `i32` | `a.to_i64().div_floor(b).to_i32()` (`div_floor` exists for `i64` only) |
| `union(enum)` with a struct payload | `enum` with a named-field variant: `Key.Char { c: u32 }`, built `Key.Char(97)` |
| an `if` that gives `null` / `Option.None` in one branch | annotate the `let`: `let sp: Option<Bounds> = if c { Option.Some(x) } else { Option.None }` |
| `?T` matched in a condition (`if (d.switch_panel) |sp| if (inside(sp, p))`) | `if d.switch_panel is .Some(sp) && inside(sp, p) { .. }` |
| `anytype` shape in a `Pen` method (`pen.fill(shape, a)`) | generic method `fn Pen.fill<S: Shape + std.Copy>(pen: Pen, mut cv: Canvas, shape: S, alpha: f32)`; a struct cannot hold `*Canvas`, so every draw fn takes `mut cv` and passes it on |
| `[]const u8` that may be non-UTF-8 | `[u8]` (a `str` must be UTF-8); `Vec<u8>` / `std.bytes.Bytes` to own it |
| out-buffer `fn f(out: []T, ..) []T` | return a `Vec<T>` |
| a module with generic names (`step`, `parse`, `write`) | its own namespace `felt.core.grid`, refer by full path |
| `[]const u8` text owned by a union (`Annotation.text`) | `Vec<u8>` (has `Eq`, `.clone()`, `.view_of()`; `Bytes` has no `Eq`); the union is then not `Copy`, so every function that returned a copy sharing the text clones it. `deinit` disappears. A getter returning a slice of its argument: `-> Option<[u8]> from { a }` |
| comptime shape types (`Union(A, B)`, `anytype` shape arguments) | `trait Shape` + `impl Shape for X`; generic structs `Union<A, B>` with `impl<A: Shape + std.Copy, ..> Shape for Union<A, B>`; generic fns `<S: Shape>` (monomorphized like Zig comptime, so `dist` inlines). An enum would add a tag branch per pixel. A generic fn that builds a struct from its arguments needs `+ std.Copy` on the bounds (else `moved_read_param`) |
| `std.math.clamp` / `std.math.sign` on floats | not `x.clamp(..)` / `x.signum()`: Zig's clamp is `@max(lo, @min(x, hi))` (a NaN gives `hi`, Blood's returns the NaN) and Zig's `sign` gives 0 for 0 and NaN (Blood's `signum` gives +-1). Use `felt.core.sdf.clamp` / `sign` (the clamp is also what keeps `dist` vectorized, see `docs/blood-friction.md`). `@inline(always)` on the `fn`s of an `impl Shape` keeps them in the per-pixel loop |
| comptime table / `inline for` | `pub const T: [S; N] = [..]` for plain data; a function building a `Vec` otherwise |
| `@intCast`, `@truncate` of C ints out of a `u64` word | `(w & 0xffffffff).to_i32()`, `(w >> 32).to_i32()`: `to_*` casts wrap |
| `c.Xxx` Xlib calls, `extern "c"` | `extern service X11Win { fn f(..) = "XFoo" }`; drop `-> i32` when the result is unused |
| C struct passed by pointer (`XEvent`, `XWMHints`) | `@repr(C)` struct (or one with a `[u64; N]` of the C words), argument `mut x` |
| C `int *out`, `unsigned long *out` | `mut v: i32`, `mut v: u64` (a `mut` NULL `MutPtr` out traps: use `u64`) |
| `?*T` from or to C | `Option<std.ffi.MutPtr<T>>` (a plain `MutPtr` must not be NULL) |
| raw memory read | not in production (`std.Unsafe` is test only): C shim accessor over a `u64` address |
| `std.process.spawn` + stdin pipe | `std.sys.spawn_stdin(cmd)`, `.write_all`, `.close_exit()`; `provide { std.sys.SystemProcess }` in tests |
| C callback (`XSetErrorHandler`), `dlopen` | small C shim (`blood/x11/x11_shim.c`), Blood calls it as an extern fn |
| `@exp` (f32) | `felt.core.shadow.exp32`, a port of Zig's compiler-rt `expf` (old musl); `std.f32.exp` of Blood differs in the last bit for some inputs. Check any other libm function against a Zig dump (hash of the bits over a grid) before use |
| `@Vector(8, f32)` and `@select` | `std.simd.f32x8` / `u32x8` with operators (`+ - * >> & |` and `>=` give `simd<bool, 8>`), `.to_f32()`, `.to_u32()` (truncates), `std.simd.u32x8.select(m, a, b)` |
| `std.Thread`, condition variable, detached worker thread | no detached threads: the worker is a `fork` inside a `scope` (`blood guide concurrency`), so the owner of the loop sits inside the scope (`felt.core.loader.with`). Queue: `Channel<Job>` (`recv` blocks, `Channel.close` stops the worker), polled results `Channel<Done>` + `try_recv`; counters `Atomic<u64>`. The struct that holds the channels must be a plain `struct`: a `linear struct` cannot be captured by a `fork`, and the struct must be consumed (`finish(move l)`) before the scope of its `let` ends. A C service used in a worker must be `shareable extern service` |
| `std.Io.Mutex` around a `Vec` with `orderedRemove` | `Mutex<T>.with { mut v => .. }` cannot move a captured value in (`moved_read_param`): use a `Channel` for hand-over |
| `?*T` lookup in `std.AutoHashMapUnmanaged` returning a pointer to the value | `Vec<Slot>` + `Map<u64, u64>` index, `get` returns `Option<view Slot>` (`thumbs.Cache`); remove with `swap_remove` and re-point the moved slot |
| `std.hash.Wyhash` | `felt.core.wyhash.hash(seed, bytes)` (one-shot; joined input gives the streaming value) |
| `@Vector(bpp, u8)` of 3 or 4 lanes | no `u8x4` type: a 16-byte `std.simd.u8x16` as four 4-byte pixels (`felt.core.png`: four rows in one vector, a Paeth wavefront); no bit cast between vector types, so a vector of words goes to bytes through a scratch `Vec<u8>` (`u32x4.store(v, mut sc, 0)` then `u8x16.load_slice(sc, 0)`; LLVM keeps the store/load pair cheap) |
| `std.mem.readInt(u32, .., .little)` / `writeInt` | `std.bytes.load_u32_le(bytes, at)`, `std.bytes.store_u32_le_slice(mut bytes, at, v)` (one bounds check, one word access), `store_u16_le_slice`, `load_u24_le`; `_be` variants |
| `@abs(i8)`, saturating or widening byte math | `min(v, 0 - v)` on `u8x16` for `|v as i8|`; `std.simd.u8x16.udot(acc_u32x4, v, ones)` sums bytes into `u32x4`; exact 8-bit Paeth with `max/min/sat_add` (see `paeth16` in `core/png.blood`) |
| `std.mem.alignForward`, mmap + `MADV_HUGEPAGE` (`bigAlloc`) | `Vec.zeroed_u8(n)` / `Vec.filled(n, 0u32)` are lazily zeroed (calloc, no memset); `felt.core.libdeflate.Deflate.advise_huge(mut v.view_of_mut(), len)` (C `madvise`) on a still untouched buffer before the first write gives the 2 MB pages |
| `Event` variants with several named fields | `match ev { .MouseDown { x, y, button, clicks } => .., .MouseMove { p: pt } => .. }` (a positional pattern `.MouseDown(x, ..)` is `unknown_field`); build a multi-field variant with its names `Event.MouseDown { x, y, button, clicks: 1 }`, a one-field variant as `Key.Char(97)` / `Event.MouseMove(Pointer { .. })` |
| `std.fmt.bufPrint(&buf, "{d}", ..)` | a `str` built by interpolation: `"${n}"`, `"${a}x${b}"` (no buffer, no failure) |
| `{d:.1}` of an `f32` | Zig prints the shortest decimal of the float, rounded half up (2550 ms / 1000 gives `2.6`, not the exact 2.5499..): do it on integers (`picker.delay_label`) and check every value against a Zig dump |
| a mutable font out of `Option<Font>` (`ctx.ui`) | `let ui = ctx.ui.take(); match ui { .Some(f) => { render(mut f, ..); ctx.ui = Option.Some(f) } .. }` (`browser_draw.text_mask`) |
| a slice the struct borrows (`windows: []const Rect`) | the struct owns a `Vec` copy (`Picker.init(.., windows: [Rect], ..)` pushes them) |
| an empty slice argument | `[x; 0]` is refused: a local `let nw: Vec<Rect> = Vec.new()` and `nw.view_of()` (a helper returning that view is `view_escapes`) |
| fixed `[T; N]` buffer + count (`Marks.lines`) | `[NO_LINE; 24]` from a const, `m.lines[m.n_lines] = x` on `mut m`, `m.lines[n].faint = true` in place; the struct stays `Copy` |
| a struct field or global that is mutated by callees (`var frame_sink`) | a plain struct passed as `mut fr` (`headless.Frames`) |
| `std.meta.stringToEnum(E, s)` | an `if s == "a" { Option.Some(E.A) } else ..` chain returning `Option<E>` (`cli.canvas_bg_of`) |
| `std.mem.tokenizeScalar(.., ' ')` with `peek` | a `Toks` struct owning a copy of the line and a position, `next`/`peek` return a byte range `Tok { lo, hi }` (`script.blood`) |
| `std.fmt.parseFloat(f32, s)` | `std.num.parse_f32(s)` / `parse_f32_bytes([u8])` (single rounding, like Zig) |
| `std.fmt.parseInt(u32, s, 10)` | a digit loop over the bytes (an optional `+`, overflow checked in `u64`) |
| `std.Thread` pool over the golden scripts | one generated `test` per script: `blood test` runs tests in parallel |
| a function that opens the linear `Loader` and also uses `?` | the steps go in a helper that borrows `l`; the owner catches its errors into an `Option`, calls `l.finish()`, then `fail`s (`headless.replay`) |
| `std.crypto.hash.sha2.Sha256` | `felt.core.sha256.pixels(canvas.pixels.view_of())` (hex string of the little-endian bytes of the words) |

- A state machine that borrows nothing: the Zig `Editor` held `*Document` and `*Font`; the Blood one owns both (`ed.doc`, `ed.ctx`). A parent that needs a service object that a `fork` also uses (the `Loader`) cannot own it (the worker borrows it for the whole scope): its methods take it as a read parameter (`browser.toggle(l)`, `ed.handle(l, ev)`), the root opens it with `felt.core.loader.with(..)`.
- Zig `union(enum)` state with a non-`Copy` payload (a `Mode.moving` with the annotation `before`): keep the `enum` `Copy` and hold the non-`Copy` part in a sibling field (`ed.moving_before`), so `let m = ed.mode` then `match m` frees `ed` for mutation. Changing a payload field (`self.mode.drag.cur = p`) rebuilds the variant: `ed.mode = Mode.Drag(Drag { cur: p, ..d })`.
- A struct literal does not parse inside an `if` condition (`if k.key == Key.Char { c: 32 } && x`): use the tuple form `Key.Char(32)` or bind to a `let` first. Statements on one line need `;`.
- `Option` of a struct unwrapped by `let .Some(p) = ed.pointer else { return .. }`; early `loop (i = n) { .. break Option.Some(..) .. continue(i) }` replaces a Zig `while` that returns from inside.
- `.clone()` of a `view str` is still a view: build the owned copy with `"${s}"`. A read `str` parameter stored in a field needs `.clone()`.
- Test kit: a `T { ed, l }` struct (editor + loader) with `key`, `down`, `drag`, `arrow` helpers (`editor_testkit.blood`); end every test with `t.end()` (the linear `Loader` must be finished on every path, so no `?` between `T.new` and `t.end()`).

Other facts:
- Operators on integers trap on overflow by default (like Zig Debug). Use `@overflow(wrap)` only where Zig wraps.
- Items of a sub-namespace see no name of the parent (`felt.core.Rect` in `felt.core.magnet`): write the full path.
- `blood test core/foo.blood` runs the tests of one file; `-k` filters on test names. A test name is an item: do not name it like a function.
- `str` never copies: a struct with text derives `Eq` only; `.clone()` strings.
- A test body must end in `()`. A call that returns a value mid-test is fine.
- `dbg(x)` moves x; use `dbg(x.clone())`.
- Packages: paths stay inside the package, no symlinks.
- `a & b | c` binds like Rust: `&` before `|`, both before `==`.
- Only the package `entry` `main` and tests are roots that can `provide`; `std.Unsafe` only a test can provide. Library code must not need it (see `blood/x11`: foreign memory is a `u64` address touched by C shim functions).
- A string literal cannot hold a non-ASCII `\x89` escape: PNG signatures and other binary literals are `[u8]` arrays (`[137u8, 80u8, ..]`). `[x; 0]` is refused.
- `dbg(..)` output is not shown by `blood test`: to read a number in a test, `assert "${a} ${b}" == ""` prints it in the failure. `blood test` builds with `-O0`: add `--release` for timings (a 4K decode is 100x slower at `-O0`).
- `blood bench` functions cannot `provide { std.sys.Host }`: benches that read files are tests with `std.perf.now_ns()` instead. `blood profile ENTRY` needs a package entry function and `perf` (`kernel.perf_event_paranoid` 4 here gives no samples): `--fn NAME --asm` still shows the code.
- `try { expr? } catch { SomeEnum.Variant => .. }`: an error enum is caught by naming each variant (`felt.core.png.DecodeError.Corrupt => ..`), a struct error by `IoError { .. }`; `let r = try { f()? }` gives a `Result` (`.err()`, `.is_err()`); with two different failures in the block, annotate `let x: Option<T> = try { .. }`.
- Tests run in parallel. A test of global state (X root properties, the whole screen) is one test in one file, or retries.
- Font context (`felt.core.draw.Ctx`): Zig passes `ctx: Ctx` with a `*Font`. In Blood `Ctx` owns the `Font` (`Ctx.new(font)`, `ctx.pad`, `ctx.ui`).
  A function that only measures text (`bounds`, `cover`, `hit_dist`, `body_bounds`, `label_box`, everything in `extent`/`route`) takes `ctx`; one that
  paints (`annotation`, `exporter.render`) takes `mut ctx` because the glyph cache fills (`text.render(mut ctx.font, ..)`). All carry
  `needs { felt.core.FontSys }`; the root (`main`, a test) wraps `provide { felt.core.FontSys } { .. }`. A helper that is not a root cannot `provide`.
- Blood has no type aliases (`type Head = ..` is `unsupported_type`): write the generic type in full (`felt.core.sdf.Subtract<felt.core.sdf.Triangle, felt.core.sdf.Triangle>`).
- Zig `switch (u) { inline else => |s| f(s) }` over a union of shapes: `match u { .A(s) => f(s), .B(s) => f(s) }` (f is generic over `Shape`).
  A union of shapes that is itself a shape: `enum` with `impl felt.core.sdf.Shape for E` (`match` in `dist`/`bounds`).
- `Vec` growth never fails, so allocator error unions vanish (`try doc.add(gpa, a)` is `doc.add(a)`). `Vec.pop`/`remove`/`insert` `fails { NotFound }`:
  use `try_pop` / `try_remove` with `let .Some(x) = .. else { return }`, and a small `put_at` helper (`insert` + `catch`) where the index is known valid.
  `v[i] = x` and `v[i].f = y` write in place; `std.mem.replace(mut v[i], x)` swaps an element out.
- A struct with all-default fields (`Options{}`) has no `{}` shorthand: a `pub const Options.DEFAULT` (a const may hold `Option.None`).
- Borrowed pointers (`?*const Canvas`) have no Blood equivalent: the owner holds the value (`Placed.canvas: Option<Canvas>`) and others read through it.

## FFI

- `extern service Name { fn f(..) -> R = "c_symbol" }`, wired with `ffi: Ffi { symbols: [...], common: Link { libs, c_sources, include_dirs } }` in `package.blood`; a test or `main` uses `provide { Name } { ... }`.
- `[u8]` passes (pointer, length). `@ptr x: [u8]` passes only the pointer: pass the length yourself as a `u64`.
- `Display *` and other opaque handles: `std.ffi.MutPtr<u8>`. Reading raw memory needs `std.Unsafe`.
- `@repr(C)` structs and arrays work (`XEvent` is `{ kind: i32, pad0: i32, rest: [u64; 23] }`).
- Felt's C code (stb, libdeflate) is reused through `c_sources`; small C shims live in `blood/*.c`.

- Text and C data: `str` coerces to `[u8]` (`let b: [u8] = s`), so byte-level code takes `[u8]` and
  callers pass a `str` or a `Vec<u8>`. Slicing a `str` off a character boundary traps, slicing `[u8]` does not.
- Return a slice of the input as `-> view str` (plain `-> str` would be an owned copy and `moved_read_param`).
- `Vec<u8>` zeroed: `std.Vec.zeroed_u8(n)`; pass it to C as `@ptr mut x: [u8]` with `mut v`. Floats: `x.to_bits()`,
  `.round()` (half away from zero), `.floor()`, `.ceil()`, `.to_u32()` (truncates).
- Services: a function that calls an `extern service` needs `needs { Service }`, so `Font`, `text` and everything
  above carry `needs { felt.core.FontSys }`; the root (`main`, `test`) wires `provide { felt.core.FontSys }`. Real
  IO needs `provide { std.sys.Host }` (Clock, Env, Fs).
- C handles: return `Option<std.ffi.MutPtr<u8>>` (NULL is `None`; a plain `MutPtr` traps on NULL). Keep C data in C memory
  behind a handle and give a `deinit`.
- Embedded data: Blood has no `include_bytes`; a C shim embeds with `#embed "fonts/x.ttf"` (path relative to the C file;
  `sync-vendor.sh` copies `vendor/fonts` into `blood/fonts`). C access: `blood/font_shim.c`, `felt.core.libdeflate.Deflate`.
- Checking against Zig: dump values from the Zig code (temporary `std.debug.print` test, then `git checkout`), paste them
  into the Blood test (hashes of buffers, `f32` as `.to_bits()` hex). See `core/text_tests.blood`.
- A namespace does not see its parent: write `felt.core.Font` inside `namespace felt.core.text`. A test cannot share a
  name with a function of its namespace.
- Stateful `loop (i: u64 = 0, ..) { .. continue(..) }` mixes with plain `let` variables mutated in the body.

## Status

The table below is updated by every port commit.

| Area | Status |
|---|---|
| core/color | done; `WHITE`, `BLACK`, `PALETTE`, `felt.core.nord.N0..N15` added with core/keymap |
| core/geom | done |
| core/style | done |
| core/input | done |
| core/grid | done |
| core/magnet | done (`slots` returns a `Vec<Slot>`, no out buffer) |
| core/view | done |
| core/settings | done (`parse` takes `[u8]`, `write` returns `Bytes`; `FontPath` owns a `Bytes`, so `Settings` is not `Copy`) |
| core/keymap | done (data, `lookup`, `cap_text`/`caps`; `writeMarkdown` not ported, see `docs/blood-friction.md`) |
| core/sys | done: Timer, clock, sleep, env, read_file, atomic_write, update_times, real_path (`felt.core.sys`, `needs { std.sys.Clock/Env/Fs }`); not ported: process-wide `Io`, `lock`, `pipe2`/`write`/`close` (X11 backend) |
| core/dirlist | done (`felt.core.dirlist`; names are owned `str`s, `tilde_path` returns bytes) |
| core/font | done (`felt.core.Font`, stb_truetype through `font_shim.c`, embedded DejaVu Bold, `FontSys` service) |
| core/text | done (`felt.core.text`, takes `[u8]`, needs `FontSys`; no Canvas) |
| libdeflate | done (`felt.core.libdeflate.Deflate`: zlib, crc32, adler32, plus `advise_huge` / `advise_huge_px`, a `madvise(MADV_HUGEPAGE)` hint for big untouched buffers: Blood's `Vec` has no mmap + huge page allocator like Zig's `bigAlloc`) |
| x11/display, window, atom, event, keysym, rect, error, libc | done: Xlib bindings as `extern service`s (`bundle X11`), typed `Event` enum, `blood/x11/*_tests.blood` |
| x11/image, shm, surface, capture, overlay | done: XImage/XShm `Surface` (SHM or malloc), root grab, window list, capture overlay |
| x11/cursor, grab, wm, signal, wake, clipboard, trap | done: cursors (libXcursor via shim), key/pointer grabs, WM activate/hide, `_FELT_ARMED` hand-off, wake pipe + poll, xclip |
| core/canvas | done (`felt.core.Canvas` owns a `Vec<u32>`; `init(w, h)` has no allocator and zero-fills; rows are `[u32]` slices (`row`, `row_mut`); `felt.core.canvas.blend_pixel`/`div255`; `bigAlloc` (mmap + huge pages), `allocBytes`/`freeBytes` not ported) |
| core/resample | done (`felt.core.resample`: `downscale`, `downscale_rect`, `nearest_into`; single-threaded, the Zig `parallelRows` split is not ported; vertical pass accumulates per-channel planes) |
| core/dashed | done (`felt.core.dashed.rect`, `Style`) |
| core/shadow | done (`felt.core.shadow`: `paint`, `unit_for`, `reach_for`, `cdf`, `exp32`; tables are `Vec<f32>` per chunk, the pixel loop is `shade8` (`std.simd` f32x8) + `shade1`; `MAX_REACH` is a literal 76, checked by a test) |
| core/sdf | done, benches in `core/sdf_bench.blood` (`blood bench -k sdf`: capsule 4K 2.1 ms, triangle 11.6 ms, round rect 4.3 ms, capsule+triangle union 25 ms; Zig ReleaseFast v3: 16, 50, 13, 35 ms) (`felt.core.sdf`: trait `Shape`, `Capsule`, `Disc`, `Triangle`, `RoundRect`, `RectStroke`, `Union`, `Subtract`, `Grown`, `Ring`; f32 bit-exact with Zig on a 320x200 grid) |
| core/stairs | done, bench in `core/stairs_bench.blood` (4K `Path.dist` 14.6 ms; Zig 32 ms) (`felt.core.stairs`: `Route`, `Path` implements `sdf.Shape`, `bend_range`, `corner_radius`; bit-exact with Zig) |
| core/annotation | done (`felt.core.annotation`: `Annotation` enum (`Arrow`, `Rect`, `Text`, `Number`, `Callout`, `Pixelate` payload structs), `Part`, `Elbow`; text is a `Vec<u8>`, no `deinit`; `moved`/`shifted`/`with_elbow` clone the text) |
| core/raster | done (`felt.core.raster.fill<S: felt.core.sdf.Shape>`, `Paint.Solid`, `Options`; 4K capsule + soft round rect 19.5 ms, Zig 17.4 ms) |
| core/dock | done (`felt.core.dock`: `Dock.of`, `hit`, `contains`, `Hit` enum, `ARROW_STYLES`, `TEXT_STYLES`, `has_style_switch`, `tool_index`; layout + hit grid hash equal to Zig) |
| core/topbar | done (`felt.core.topbar`: `TopBar`, `Button`, `BUTTONS`; hash equal to Zig) |
| core/padbar | done (`felt.core.padbar`: `PadBar`, `notch_x`, `step_at` take/return `u64`; hash equal to Zig) |
| core/sha256 | done (`felt.core.sha256.pixels(px) -> str`, `bytes(b) -> str`: lower case hex digest, `pixels` hashes the little-endian bytes of the `u32` words like Zig's `Sha256.hash(sliceAsBytes(cv.pixels))`, so a frame can be compared with `tests/golden/hashes.txt`) |
| core/imgsel | done (`felt.core.imgsel`: `LINE`, `width`, `frame`, `paint`; the Zig file had no tests, three added) |
| core/icons | done (`felt.core.icons`: `draw`, `draw_arrow_style`, `draw_text_style`, `draw_undo`, `draw_canvas_bg`, `draw_folder`, `draw_capture`, `draw_up`; all 18 icons at 16, 33.5 and 80 px have the Zig pixel hash; bench `core/icons_bench.blood`: 18 icons at 80 px 0.45 ms median, Zig ReleaseFast best 0.38 ms) |
| core/scene | done (`felt.core.scene`: `Placed`, `Scene`; `canvas` is an `Option<Canvas>` the scene always owns: no `owned` flag, no `release`; `Scene.new()`, `rects` returns a `Vec<Rect>`) |
| core/document | done (`felt.core.document`: `Document`, `Crop`, `Move`, `NO_IMAGE`; plain data, `Document.new()`, no allocator, no `deinit`; annotations own their text, so a `Move` holds a clone of the other side and `edit_texts` is gone; `seed`/`add_image` take `Option<Canvas>` by move, no `owned` flag; `undo`/`redo` return `bool` and cannot fail) |
| core/draw | done (`felt.core.draw`: `annotation`, `bounds`, `cover` (returns a `Vec<Rect>`, `MAX_COVER`), `body_bounds`, `hit_dist`, `outline`, `outline_bounds`, `stairs_plan`, `elbow_range`, `arrow_shape`, `stairs_arrow`, `label_box`, `callout_pointer`; `Ctx` owns the `Font` (see Font context below); `ArrowShape` is an `enum` with `impl Shape`; pixels, bounds, hit distance, outline and cover of 18 annotations equal the Zig values) |
| core/extent | done (`felt.core.extent`: `limit`, `reachable`, `fits`, `grow`, `kept_pad`, `item_clip`, `clip_as`, `shows_as`, `canvas`; `PAD`, `MIN_REACH`, `MAX_REACH`; take `ctx: felt.core.draw.Ctx` and a `Document` read-only; canvas/clips/reach equal a Zig run at pad 0 and 16) |
| core/exporter | done (`felt.core.exporter.render(mut ctx, doc, bg) -> Canvas`; one image, padding + dark, montage and cropped montage equal the Zig export bit for bit) |
| core/route | done (`felt.core.route`: `best`, `settle` (takes `mut items: Vec<Annotation>`, returns a `Vec<Rerouted>`), `Obstacles` (two `Vec`s, same limits), `crosses`, `near_length`, `closeness`, `length_inside`, `near_gap`; `best` returns a clone; `region` is a keyword, so the parameter is `area`; elbows of a nine-annotation scene equal the Zig choices bit for bit) |
| core/png | done (`felt.core.png`: `decode(bytes) -> Canvas`, `encode(canvas) -> Vec<u8>`, `rgba_row`; `DecodeError`, `EncodeError`; needs `Deflate`; encoder output is byte-identical to Zig's, decoder pixels equal; 4K decode RGB 16-18 ms, RGBA 18-20 ms (Zig 19-21 / 20), 4K encode 26-30 ms (Zig 88-92); timings below) |
| core/image_io | done (`felt.core.image_io`: `decode`, `decode_stb`, `load`, `info`, `encode_png`, `encode_png_stb`, `save_png`; `StbSys` extern service + `ImageSys` bundle (with `Deflate`); C shim `blood/image_shim.c`; stb output (RGBA bytes, encoded PNG) is copied out of C memory once; hashes of stb decode and encode match Zig's) |
| core/wyhash | done (`felt.core.wyhash.hash(seed, bytes)`: Zig's `std.hash.Wyhash` one-shot, 128 bit multiply on 32-bit halves; the thumbnail key hashes the joined `dir/name`; Zig reference vectors and hashes of every length class pass) |
| core/thumbs | done (`felt.core.thumbs`: `fit_size`, `make`, `key`, `Cache` (slots in a `Vec<Slot>` + `Map<u64, u64>` index; `get` returns `Option<view Slot>`, `init_cap(n)`), `Thumb`, `State`; thumbnails of the fixture have the same hashes as Zig's) |
| core/loader | done (`felt.core.loader`: `Loader`, `Job`, `Done`, `with(threaded, wake_fd) { l => .. }`, `Loader.open/work/submit/drop_thumbs/take/busy/finish`; the worker is a `fork` in a `scope` (Blood has no detached threads), jobs and results are `Channel`s, `busy` is one `Atomic<u64>`; `shareable extern service`s `Deflate`, `StbSys`, `LoaderSys` so the worker can reach C; sync mode (`threaded` false) runs jobs inside `submit`) |
| core/ruler | done (`felt.core.ruler`: `build`, `Marks` (fixed arrays `[Line; 24]`, `[Label; 8]` plus counts, `Copy`), `Label`, `Line`, `plate_height`, `rects` returns a `Vec<Rect>`; `line_list`/`label_list`/`Label.str` return `Vec`s; measures with the UI font of `Ctx`, so `needs { felt.core.FontSys }`; nine layouts hash equal to Zig) |
| core/picker | done (`felt.core.picker`: `Picker.init/handle/highlight/drag_rect/finished/delay_on`, `Phase`, `Effect`, `delay_label`, `size_label`, `crop`; the picker owns a copy of the window list (Zig borrowed it); the labels take no buffer and return a `str`; `delay_label` does Zig's `{d:.1}` of an f32 with integer math (exact below 1e6 ms); every label below 120 s and 6000 random events hash equal to Zig) |
| core/dropzone | done (`felt.core.dropzone`: `Drop`, `Drop.of`, `slot_list` returns a `Vec<Slot>`, `Overlay` (`new`, `build`, `eql`, `same_slots`, `paint`); no allocator, no `deinit`; the ghost is painted after the slots like the Zig `defer`; overlay rects and painted pixels of four drags equal Zig) |
| core/ui_font | done (`felt.core.ui_font`: `UiFont.init(settings)` (`needs { FontSys, std.sys.Fs, std.sys.Stdio }`; warns on stderr and gives no font on a missing, non-UTF-8 or non-font path), `get` (`Option<view Font>`), `into_font` (to `Ctx.ui`), `deinit`; no byte buffer to keep, the C side copies the file; metrics and a text width at five sizes equal Zig) |
| core/browsergeo | done (`felt.core.browsergeo`: `Geo.of`, `Hit` enum (`Row { i }`), `inside`; `usize` is `u64`; layout hash equal to Zig) |
| core/browser | done (`felt.core.browser`: `Browser`, `Status`, `error_name`; the browser does not own the loader (it lives in `felt.core.loader.with(..) { l => .. }`): methods that list or ask for thumbnails take `l: Loader` and carry `needs { ImageSys, std.sys.Fs }`; `entry_info(row)` gives name/is_dir/mtime copies, `thumb_of(name, is_dir, mtime)` the slot; `err` is the Zig error name for the usual failures; `busy(l)`) |
| core/chrome | done (`felt.core.chrome`, split in `chrome.blood` (`Panel`, `Hover`, `Ghost`, `State`, `State.of`, `panel_sig`), `chrome_layout.blood` (`Op`, `Layout`, `layout(ctx, st, browser, w, h)`), `chrome_help.blood` (help overlay), `chrome_draw.blood` (`draw(mut ctx, mut cv, clip, layout, browser)`); the state cannot point at the browser, so `State` has `browser_open` / `browser_sig` and `layout` / `draw` take the `Browser` (read); `Layout` holds `Vec`s (`rects()`, `panel_kinds()`; the Zig array of 8 panels could overflow with 10); ops, panel rects, panel signatures and pixels of nine states (900x500 to 4K, help overlay, toasts, hovers) equal the Zig run) |
| core/compositor | done (`felt.core.compositor`, split in `compositor.blood` (`Compositor.new/render/invalidate`, `Prof`, `NoImage`), `compositor_scene.blood` (`Scene`, `paint_scene`, `fill_background`), `compositor_damage.blood` (`Damage`, `Fix`), `compositor_overlay.blood` (`Outline`, crop overlay); `render(mut c, mut ed) -> Damage fails { NoImage }` takes the editor only (it owns the document and the font context that paints), and always renders into its own `frame: Canvas`, which the backend copies out (no `setFrameBuffer`, no `owns_frame`); `scaled`, `scene`, `frame` are plain `Canvas` fields (0x0 until used); `Damage.list()` / `.rects[..len]`; tests replay all 67 non-capture scripts with a test kit (`compositor_replay.blood`: a small script interpreter like `headless.zig`, SHA-256 of frame and export against `tests/golden/hashes.txt`, incremental frame equal to a full repaint, and equal after every event for 16 scripts); the 4K `demo` script replays to its golden frame (`FELT_BENCH=1`, release)) |
| core/picker_draw | done (`felt.core.picker_draw`: `Scene.new()`, `Scene.render(mut sc, mut ctx, picker, frozen, mut frame) -> felt.core.compositor.Damage`, `DIM_LEVEL`; the Zig `Base` (a pointer to the frozen screen) is the parameters `frozen`, `hi` of `ink_rect`/`luma`; the Zig file had no tests: the nine `capture_*` golden scripts (frame and crop SHA-256 of `tests/golden/hashes.txt`, incremental frame equal to a full repaint, and equal after every event for five of them) are replayed by `picker_draw_replay.blood`, plus four unit tests) |
| core/browser_draw | done (`felt.core.browser_draw`: `draw(mut ctx, mut cv, clip, b)`, `draw_ghost`, `ghost_rect`, `blit_alpha`, `fit_start`/`fit_end` (return `FitStart`/`FitEnd`); text is drawn in the UI font of `Ctx` (the font is taken out of `ctx.ui` while it renders: `text_mask`); panels in six states (thumbnails ready / failed / pending / none, hover, scroll, root, empty, loading, failed) and ghosts equal the Zig pixels at 720p, 1080p and 4K; `draw` of the full panel 0.30 ms at 720p, 0.88 ms at 4K, Zig ReleaseFast 0.30 / 0.90 ms) |
| core/editor | done (`felt.core.editor`, split in `editor.blood` (state, geometry, moves, view), `editor_text.blood`, `editor_browser.blood`, `editor_input.blood`; `Editor.new(font, doc, w, h)` owns the `Document` (`ed.doc`) and the font context (`ed.ctx`, `ctx.pad` follows `settings.padding`); `handle(mut ed, l: Loader, ev) -> Effect` needs `EditorSys` (FontSys + ImageSys + Fs); `Mode` is `Copy` (`moving_before` / `edit_before` hold the annotations); `take_add` returns `Added { path, x, y }`; `toast()` returns an owned `Option<str>`; no allocation errors, nothing `fails`; the Zig `is_test` press guard is `chrome_guard` (tests on, default off); all 45 Zig tests ported plus 4 (UTF-8 text, edit preview, capture button, a replay hash equal to the Zig run of a 60 event script): `editor*_tests.blood`, kit in `editor_testkit.blood`) |
| cli | done (`felt.cli`, `blood/cli.blood`: `parse(args: [str], mut diag) -> Options fails { CliError }`, `Options` owns copies of the argument texts, `extra` is a `Vec<str>` (max 15), `default_output`, `montage_output`, `capture_output`, `parse_size`, `USAGE` equals the Zig text (length + hash test); `--delay` is parsed with `std.num.parse_f32`) |
| config | done (`felt.config`: `Env`, `path(env) -> Option<str>`, `load(p)`, `save(p, s)` (atomic, makes the folder), `resolve(file, flag)`) |
| clipboard | done (`felt.clipboard.copy_png` wraps `felt.x11.copy_png` and prints the `felt: clipboard: ..` line on stderr) |
| backend/script | done (`felt.backend.script`: `parse(src: [u8], mut err) -> Script fails { ScriptError }`, `Script`, `Step` enum, `UiTarget`, `BrowserCmd`, `At`; the source is bytes like in Zig; all 81 `tests/scripts/*.txt` parse to the same steps as the Zig parser (count, FNV digest of every event, size, delay, windows)) |
| core/picker_draw | done (`felt.core.picker_draw`: `Scene.render(mut ctx, picker, frozen, mut frame) -> Damage`; the Zig file was in nobody's list, ported here for the `capture` goldens; the 9 capture goldens match) |
| app | done (`felt.app`: `App`, `Config`, `Clipboard`, `Placement`, `AppSys` bundle; the editor owns document and font context, the scene owns the image; `handle(mut app, l, ev)`, `pump(l)`, `render`, `add_image_file`, `add_captured_image`, `export_image`, save/copy/settings toasts; test kit `app_testkit.blood`) |
| backend/headless | done (`felt.backend.headless`: `replay`, `replay_capture`, `run`, `load_script`, `app_config`, `Options`, `Frames`, `ReplayError`; split in `headless.blood`, `headless_capture.blood`, `headless_run.blood`; `Options.root` prefixes the repo-relative paths of a script) |
| backend/x11_input | done (`felt.backend.x11_input`: `key_of`, `mods_of`, `Clicks` (double click: 400 ms, 6 px), `button_event`, `motion_event`, `key_event`, rectangle conversions; tests) |
| backend/x11_window | done (`felt.backend.x11_window`: `run(opts, start)`, `Options`, `RunError`; window mode and the capture hand-off (`_FELT_ARMED`, Print key, capture button), fullscreen, WM_DELETE, resize, cursors, wake pipe, clipboard (xclip), Ctrl+S, `--smoke`, `--timing`; checked against the Zig binary on a real display: `blood/x11-parity.sh`, `scripts/x11-smoke.sh`, `scripts/x11-capture-smoke.sh`: window and export pixels equal Zig's) |
| backend/x11_capture | done (`felt.backend.x11_capture.run(opts) -> Option<Canvas>`: root grab, window list, overlay, picker loop, delay; first picker frame 61 ms at 4K, Zig 61 ms) |
| main, bench | done (`blood/main.blood`: modes, exit codes; `felt.bench` / `--bench`: startup, drag arrow / stairs / pixelate, typing, commit, undo, move drag, export, crop, zoom, grow, bg switch, pan, padding, config, capture; not ported: stairs routing cases, stairs callout and stairs move cases, montage and browser cases, the `Prof` split lines) |
| core/keymap_md | done (`felt.core.keymap_md.markdown`, same text as docs/keymap.md; freshness test) |
| golden | done (`felt.golden`: `golden_one(root, name)`, `check`, `fingerprint`, `count_diff`; one generated `blood test` per script in `golden_scripts_tests.blood`, plus the ported tests of `golden.zig` in `golden_tests.blood`) |

## Timings: canvas, resample, shadow, raster (4K, min/median of runs, noisy desktop)

Blood `blood bench -k canvas|resample|shadow|raster` (-O3) against a throwaway Zig `ReleaseFast` program doing the same work.

| Case (3840x2160) | Blood | Zig |
|---|---|---|
| `fill` | 0.75 ms | 1.1-1.3 ms |
| `blit` (full) | 1.5 ms | 1.9-2.2 ms |
| `blend_rect` | 1.3 ms | 10.5-13 ms |
| `blend_mask` (full mask) | 22 ms | 22 ms |
| `pixelate` 16 px blocks | 2.3-4 ms | 2.7 ms |
| `downscale` to 1080p | 19-21 ms (1 thread) | 13.8 ms (1 thread), 5.2 ms (threaded) |
| `shadow.paint` big rect | 1.8 ms | 0.6-2.9 ms |
| `raster.fill` capsule + soft round rect | 19.5 ms | 17.4 ms |

## Timings: exporter (4K image, six annotations, min of 15 runs)

`exporter.render` of a 3840x2160 image with an arrow, a stairs arrow, a rect, a boxed text, a pixelate and a callout (pad 0).
Blood `--release` (throwaway test, a `bench_*` cannot need `FontSys`): 13.2 ms. Zig `ReleaseFast` (throwaway test): 10.4 ms.
The gap is probably the canvas allocation (Zig mmaps an uninitialised canvas, Blood zero-fills 33 MB; not measured apart); the annotation raster is the
same `raster.fill` as above.
## Timings: png, image_io, thumbs (min of 10-30 runs, noisy desktop, Zig `ReleaseFast` throwaway in the same minute)

Inputs: `/tmp/rgba4k.png`, `/tmp/rgb4k.png` (3840x2160, a screenshot scaled up, random rectangles on it, PIL
compression level 3: 914 Up rows, 1244 Paeth rows in 516 runs), the 1200x750 fixture. Blood timings by a `blood test --release`
timer (benches cannot `provide` the C services), decode includes allocation of the canvas and the page faults.

| Case | Blood | Zig |
|---|---|---|
| `png.decode` 4K RGB | 15.5-18 ms | 19.3-21.4 ms |
| `png.decode` 4K RGBA (alpha rectangles) | 18-20.6 ms | 19.7-20.1 ms |
| `png.decode` fixture 1200x750 | 0.85-1.4 ms | 1.9-2.2 ms |
| `png.encode` 4K | 25.5-29 ms | 88-92 ms |
| `png.encode` fixture | 2.6-3 ms | 8.7-9.4 ms |
| `image_io.decode_stb` 4K RGBA / RGB | 34 / 29 ms | 36.6 / 30.5 ms |
| `thumbs.make` fixture to 160x90 | 1.26 ms | 2.8 ms |

Decode phases of the RGBA 4K file (Blood): inflate 3.0 ms, unfilter 9.7 ms (Paeth 9 ms: the wavefront is bound by the
latency of one Paeth step, 4 pixels per step; short Paeth runs of 1-3 rows leave lanes idle, as in Zig), page faults and
convert 2 ms, `up_row` 0.7 ms. The 4K encode is byte-for-byte the Zig file (hash test). Possible later gain: put rows of any
filter type in the same wavefront.

## Timings: compositor at 4K (3840x2160 screen, 2560x1440 synthetic image, release, noisy desktop)

Blood `FELT_BENCH=1 blood test core/compositor_bench_tests.blood --release --show-output` against Zig `zig build bench -- --size 3840x2160`
(ReleaseFast; the Zig bench needs `app.editor.arrow_style = .stairs` at its stairs case to get past `BenchNoStairsStyle`: the `s` key is gone). Same cases, same machine, same minute.

| Case | Blood | Zig |
|---|---|---|
| first frame (cold canvases, min of 7) | 10.0-10.8 ms | 7.3-8.8 ms |
| drag arrow, 300 frames (avg, p95) | 0.73-0.80 ms, 1.6-1.75 ms | 0.63-0.71 ms, 1.4-1.5 ms |
| drag stairs arrow (avg, p95) | 1.33 ms, 3.0 ms | 0.82 ms, 1.8 ms |
| drag pixelate, 100 frames (avg, p95) | 0.81-0.88 ms, 2.0-2.1 ms | 1.03 ms, 2.4 ms |
| type a character (avg, p50) | 0.13 ms, 40 us | 0.09 ms, 33 us |
| commit arrow | 1.85 ms | 1.81 ms |
| undo, full scene rebuild (31 annotations) | 14.2-14.7 ms | 8.7-9.2 ms |
| chrome only, dock + toast at 4K (draw) | 1.75-1.95 ms | 1.63 ms |
| chrome only, help overlay at 4K (draw) | 17.0 ms | 16.6 ms |
| 4K `demo` script, 60 s of events (whole replay, with the PNG loads) | 527 ms | not measured |

Budgets of docs/perf.md: first frame < 60 ms and drag frame p95 < 4 ms hold. The gaps: the stairs preview and the 30-number scene
come from `draw.blood`/`stairs.blood`/`raster.blood` (the compositor adds 11 us for `preview()` and the same frame composition as Zig);
the first frame pays the page faults of three zero-filled 33 MB canvases (Zig: mmap + huge pages; a `madvise` hint on the Blood buffer changed nothing).

## Timings: picker drawing at 4K (3840x2160 frozen screen, release, noisy desktop)

Blood `FELT_BENCH=1 blood test core/picker_draw_bench_tests.blood --release --show-output` against the `benchCapture` of the Zig bench
(ReleaseFast, run alone: the rest of `zig build bench` stops earlier). Same cases, same minute. The numbers of docs/perf.md are older (before the per-pixel ruler ink).

| Case | Blood | Zig |
|---|---|---|
| first picker frame (min of 3 runs) | 6.0 ms (10.7 ms cold) | 6.8 ms |
| drag frame, 100 motion events 20% to 80% (avg, p95) | 2.2-2.3 ms, 4.3-4.7 ms | 2.9-3.1 ms, 5.6-5.7 ms |
| crop of a 2304x1296 rectangle | 1.26-1.31 ms | 1.24-1.31 ms |
## Timings: the program (3840x2160 display, 4K screenshot, `--smoke`, noisy desktop, same minute, ReleaseFast Zig and `--release --opt 3 --lto thin` Blood)

| Case | Blood | Zig |
|---|---|---|
| first frame on screen, 4K image (`--smoke`, 8 runs alternating) | 29-36 ms | 27-37 ms |
| first frame on screen, 1200x750 image | 38-41 ms | 34-39 ms |
| first frame, render / present (4K) | 7.7-9.9 / 7.7-9.8 ms | 5.4-6.8 / 5.7-8.8 ms |
| process wall time of `--smoke`, 4K | 48-59 ms | 45-60 ms |
| window drag, real window, 4K (render + copy + present, per frame) | p50 0.96 ms, 0.2-0.5 ms for the first 20 frames, 3.4 ms at 660 thousand damaged pixels | not measured (no frame log) |
| `--bench` at 4K: startup total (decode + app + first frame) | 15.5 ms | 15.7 ms |
| `--bench` at 4K: drag arrow avg / p95 | 0.70 / 1.58 ms | 0.58 / 1.33 ms |
| `--bench` at 1080p: startup total | 21.0 ms (first frame 14 ms: the 2560x1440 image is downscaled on one thread) | 17.0 ms (5.8 ms threaded) |
| `--capture` first picker frame, 4K, shm | 55-62 ms | 61-68 ms |
| binary | 2.3 MB | 9.95 MB |
| cold build, release | 6.5 s wall (45 s CPU) | 22 s |

The budgets of docs/perf.md hold (first frame < 60 ms, 1080p startup < 25 ms, drag p95 < 4 ms). `zig build bench` still stops at
`BenchNoStairsStyle` (docs/friction.md), so the Zig side of the stairs cases has no number.
