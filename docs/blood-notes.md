# Blood notes

Felt is written in Blood (https://github.com/anomalyco/blood, 0.0.19, pre-alpha), one package `felt` in `blood/`
(entry `felt.main`). The program was ported from Zig; the Zig tree is gone (last commit with it: e5222c5, in git history).
Comments that say "Zig" or name a `.zig` file refer to that tree. The dev loop is in AGENTS.md.

## Setup

```sh
blood/setup.sh                      # installs the Blood pinned in blood/package.blood (`toolchain`) into ~/.blood
sudo apt install clang lld libx11-dev libxext-dev   # lld: GNU ld fails with a TLS mismatch; clang 16 or newer
export PATH=$HOME/.blood/bin:$PATH  # `mise run <task>` does this for its tasks
blood/check.sh                      # copies vendor/ into blood/, typechecks, runs all tests
```

`blood/.blood/` (build store), `stb/`, `libdeflate/`, `fonts/` (copies of `vendor/`: a package reads only its own
regular files; `blood/sync-vendor.sh` refreshes them) and `felt` (the binary) are git-ignored: never `git add -A`.
Docs of the language: `blood guide language|ownership|effects|testing|ffi|perf|std`, `blood map --sig 'std.*'` for signatures.
Blood has no formatter, so there is no format check. `blood lint` prints warnings (test style, dead code) that are not enforced.

## Run the Blood felt

```sh
blood/build.sh                    # blood/felt: blood build felt.main --release --opt 3 --lto thin (cold 6.5 s, 2.3 MB)
blood/build.sh /tmp/felt          # another output path
blood/local.sh                    # build and install ~/.local/bin/felt, the desktop file and the icons
blood/felt shot.png               # felt --help lists the modes and options
blood/felt --smoke shot.png       # with DISPLAY: first frame, then exit
blood/felt --bench [--size 3840x2160] [image]   # timings (docs/perf.md has the budgets)
DISPLAY=:0 blood/smoke-x11.sh     # real window (xdotool): smoke, capture picker, and window against headless parity
```

Beware: `felt` without an image starts the capture picker, which grabs the pointer and the keyboard of the display.
The entry is `felt.main` (`blood/main.blood`: command line, mode dispatch, exit codes 0, 1, 2).
The X11 loop is `blood/backend/x11_window.blood`, the picker `blood/backend/x11_capture.blood`, the event
translation `blood/backend/x11_input.blood`.

How the window differs from the Zig one:
- Blood cannot view the shared memory segment as a slice, so the compositor renders into its own `Canvas`
  (`app.comp.frame`) and `Surface.blit_from` copies only the damaged rectangles into the segment before `XShmPutImage`.
- The image decodes on a `fork` while the window comes up; the file browser worker is a `fork` too (`felt.core.loader`),
  both inside `scope`. The wake pipe, the poll on the X socket and the event draining are as in Zig.
- A big canvas asks for transparent huge pages (`Canvas.init_big`, `madvise` through `FontSys.advise_huge_px`).

## Goldens

`tests/golden/hashes.txt` is the acceptance test of the rendering (bit exact, written by `blood/update-goldens.sh`):

```sh
cd blood
blood test golden_scripts_tests.blood     # one test per tests/scripts/*.txt: frame + export SHA-256, damage-tracked frame == full repaint
blood test golden_tests.blood             # the other golden tests (export mapping, crop, grow, pan, damage, toast) + script list check
blood test 'golden script arrow'          # one script
```

A mismatch prints `golden <name>: pixels changed (expected .., got ..)` on stderr and writes
`test-out/golden/<name>.actual.png` (or `<name>.damage.{incremental,full}.png`). Tests run in `blood/`, so paths in
tests are `../tests/..` (`golden_one("../", name)`; the `root` argument is the prefix of the repo-relative paths of
a script). `blood/update-goldens.sh` runs the golden tests with `FELT_UPDATE_GOLDENS=1`: `golden.check` writes one
`test-out/golden/fresh/<name>.txt` per image instead of comparing, and the script sorts them into the manifest.
After adding or removing a script, `blood/gen-golden-tests.sh` (run by `update-goldens.sh`) rewrites `golden_scripts_tests.blood`;
a test checks that it lists every script and that the manifest has its lines. `docs/keymap.md` is checked too
(`core/keymap_md_tests.blood`; `blood/docs.sh` rewrites it).

## Layout

One package `felt` in `blood/`. One concept per file. `blood/core/foo.blood` has `namespace felt.core` (or `felt.core.foo` when it has
many names), and its tests are in `blood/core/foo_tests.blood`. Other files refer to it by path
(`felt.core.Color`), there are no imports. The package entry is `felt.main`. Keep the doc comment of a file
(`///` lines right above the `namespace` line) and the doc comments of public items. Floating point and integer
math is bit exact against the old Zig output: do not "improve" an algorithm without running the goldens.


## Idioms (from Zig)

The first column is the Zig form the code was ported from: useful when you read an old comment or an old commit.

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
- Many tests carry values that were dumped from the Zig code (hashes of buffers, `f32` as `.to_bits()` hex): see `core/text_tests.blood`. They stay as regression values.
- A namespace does not see its parent: write `felt.core.Font` inside `namespace felt.core.text`. A test cannot share a
  name with a function of its namespace.
- Stateful `loop (i: u64 = 0, ..) { .. continue(..) }` mixes with plain `let` variables mutated in the body.
