# Blood friction

One line per hiccup with Blood while porting: what happened, then the workaround. Append only.

- `blood test -k TEXT` filters on test names, not on file or module names (`-k color` finds nothing). Workaround: `blood test core/keymap.blood` runs the tests of one file.
- A `test "name"` is an item of its namespace: a test named like a function (`test "lookup"` with `fn lookup`) is a duplicate definition. Workaround: name tests as sentences (`"lookup of key events"`).
- A sub-namespace (`namespace felt.core.grid`) does not see the names of its parent (`felt.core.Bounds`). Workaround: write the full path (`felt.core.Bounds`).
- `str` never copies: a struct with a `str` field cannot derive `Copy` (`invalid_copy`), and a read parameter cannot be moved into a field. Workaround: derive `Eq` only and `.clone()` the string (`label: label.clone()`).
- `Option.None` / `Option.Some(x)` in a `break` of a `loop` has no type to infer from: `let v: Option<u64> = loop ...` is needed.
- No default values for the fields of an enum variant (Zig `mouse_down: struct { button: Button = .left, clicks: u8 = 1 }`): `Event.MouseDown` needs every field at each construction.
- No Zig-style comptime list building: `keymap.bindings` (built with `++` at comptime) is a function that builds a `Vec<Binding>` on each call (`lookup` calls it per key press). Workaround: none needed at this size.
- Only `std.i64.div_floor` / `rem_floor` exist (no `i32` versions): `@divFloor` on `i32` goes through `.to_i64()`.
- No `@max(a, b, c)`: nest two calls. `std.num.min/max` are for ints, `std.f32.min/max` for floats (a NaN loses, unlike Zig `@min`; no NaN reaches them in Felt).
- `core/color.blood` first had no `palette`, `nord`, `white`, `black`: added with core/keymap (it needs the palette names). A name that exists in two Zig modules (`color.Named`, `input.Named`) needs a rename in the one namespace `felt.core` (`NamedColor`).
- `keymap.writeMarkdown` (docs/keymap.md, `zig build docs`) is not ported: it needs a string builder and the `caps` table; port it when the docs step moves to Blood. The Zig test "markdown mentions every tool" is left out with it.
- `settings.write` returns `std.bytes.Bytes` (no `std.Io.Writer`), `settings.parse` takes `[u8]` (a config file is not always UTF-8; a Blood `str` must be).
One line per hiccup with Blood while porting, and the workaround. Append only.

- `///` doc at the top of a file must sit directly on an item or the `namespace` line (a blank line after it is an error). Workaround: put the module doc right above `namespace`.
- A test named like a function of the same namespace is a `duplicate_definition` (`test "render"` vs `fn render`). Workaround: give tests longer names.
- A namespace does not see its parent: `felt.core.text` must write `felt.core.Font`. Workaround: write full paths (no imports exist).
- `c_flags` refuses `-fno-sanitize=undefined` (only language, macro, warning, optimisation flags). Workaround: drop it (only `-O2` is passed).
- `#embed` of a file needs a path relative to the C source (`-I` dirs are not searched). Workaround: `#embed "fonts/DejaVuSans-Bold.ttf"` in `blood/font_shim.c`, with `sync-vendor.sh` copying `vendor/fonts` to `blood/fonts`. Blood itself has no `include_bytes`.
- No destructors: a C handle (stb font, libdeflate compressor) cannot be freed on drop, and a `linear` struct forces every caller to consume it. Workaround: plain struct with an explicit `deinit`/`free_*`; forgetting leaks.
- An extern function that returns a plain `MutPtr` traps (`assertion_failed`) when C returns NULL. Workaround: declare the result `Option<std.ffi.MutPtr<u8>>`; NULL becomes `None`.
- Every function that calls an `extern service` must carry `needs { Service }` up to the root (`provide`). A helper cannot hide it. Consequence: all code that measures text needs `felt.core.FontSys`.
- A view into a `Map` cannot be returned from a function (`view_escapes`, even with `from { f }`), a view into a `Vec` can. Workaround: `Vec<Glyph>` plus a `Map<u64, u64>` index (font glyph cache).
- A view returned by a `mut` call (`font.glyph(..)`) keeps the owner locked: even a read like `fnv(g.bitmap)` in an `assert` extends the borrow. Workaround: copy what you need into locals first, or use `g.bitmap.view_of()`.
- No `.unwrap()`-and-trap on `Option` (`unwrap_or_trap` does not exist); `let .Some(x) = o else { assert false; return }` needs a value to return in a typed function. Workaround: `?? default` where the default is unreachable, or `fails`.
- `str` has no `+`: use `"${a}${b}"`. `std.path.parent` fails `NotFound` (Zig `dirname` returns null for "a" and "/"): `dirlist.parent` is hand-written to match Zig's `ComponentIterator` rules.
- `std.sys.Fs.list` drops names that are not UTF-8 and sorts by name; `Fs.stat` is `lstat` (use `stat_follow_os(std.path.OsPath.from_str(p))` to follow links). `DirEntry.kind` has no "unknown": `dirlist.list` treats every non-File kind as "ask stat".
- `Fs.set_times` takes nanoseconds as `FileTime.At { value: Timestamp { ns } }`; test layers other than `Host` answer ENOSYS.
# Blood friction log

One line per friction met while porting Felt to Blood (append only), with the workaround.

- x11: ignoring an `i32` returned by an extern fn is a `type_mismatch` (no statement-level discard). Workaround: declare the extern fn without `-> i32` when the result is unused (the C ABI return is ignored).
- x11: `std.slice.new` needs `std.mem.Arena`, so an 8 byte scratch buffer needs a local `provide { std.mem.Arena }`. `Vec.filled(n, 0u32)` has no such need.
- x11: Xlib error handlers and `dlopen` function pointers cannot be written in Blood (`CFn` has no call). Workaround: small C shim `blood/x11/x11_shim.c` (error trap, libXcursor lazy load, memcpy).
- x11: `std.Unsafe` can be provided by a test but not by `main` (`service_wiring`: "cannot provide `std.Unsafe` ... without holding needs { std.Unsafe }"), and it cannot sit in a `bundle`. So production code cannot call `MutPtr.read_at`, `from_raw` or `byte_add`. Workaround: foreign memory is an address (`u64`) that only C shim functions dereference (`felt_x11_peek32`, `felt_x11_image_data`, ...); the whole X11 layer is Unsafe-free.
- x11: only the package `entry` `main` can `provide` extern services; a `main` in another file is a helper (`service_wiring: this call needs ...`), and `blood run felt.x11.main` says "expected exactly one build entry". Workaround: no demo `main`; `felt.x11.summary()` is a plain function checked by a test.
- x11: a NULL pointer crosses the FFI boundary only as `Option<std.ffi.MutPtr<T>>`: a plain `MutPtr` that is NULL traps (`assertion_failed`) as an argument, as a return value (`XOpenDisplay`, `malloc`, `XGetImage`) and in a `mut` out slot. Workaround: `Option<MutPtr<u8>>` for nullable params and returns (`let .Some(p) = f() else { .. }`), `mut u64` for out pointers.
- x11: the result of an extern call cannot be dropped at statement level (`type_mismatch` unless the fn returns `()`). Workaround: declare the extern fn without `-> i32` when the C result is unused (the ABI ignores it).
- x11: no slice view of foreign memory (XImage data, SHM segment) (`rt_slice_from_parts` is internal). Workaround: `Surface.blit_from` memcpy rows from a Blood `[u32]` canvas into the segment through a shim; `Surface.read_into` the other way. A renderer that wants to draw straight into the SHM segment, as the Zig tree does, has no way yet.
- x11: `blood test` runs tests in parallel on one X server: a full-screen overlay test or a global root property (`_FELT_ARMED`) disturbs other tests. Workaround: one test per global resource, pixel checks retry, each pixel test has its own screen spot. No `serial` attribute found.
- x11: `Command` has no `.arg` method (`std.sys.arg(mut cmd, a)`); `let x = if a is .Some(i) && i.f` needs the payload bound as `.Some(i)`, `.Some { f }` is `unknown_field`.
- x11: two statements on one line need `;` (`{ d.close() return }` is a `syntax_error`).
- A slice has no `.slice(a, b)` method: write `xs[a..b]`. A `mut [T]` result of a call cannot be passed with `mut` directly (`invalid_place`): bind it with `let row = cv.row_mut(..)`, then `std.slice.fill(mut row, x)`.
- A `view_of()` slice held in a local blocks a later `mut` call on the same owner (`live_view`): take the view inside the smallest scope (a helper taking `[u32]`).
- Overflow traps in a hot loop: a plain `for p in row` sum into `u64` ran 2x slower than Zig; a `@overflow(wrap)` helper with `std.simd.u32x8` accumulators (operators `+ >> &` work on vectors) matched it (canvas `channel_sums`).
- No uninitialized `Vec<u32>` of a given length: `Vec.filled(n, 0)` zero-fills (Zig `Canvas.init` left it undefined and used mmap + MADV_HUGEPAGE for big canvases).
- `blood test` / `blood bench` timings are very noisy while other agents build (load average 10): compare Blood and Zig in the same minute, take the min.
- A `mut` argument that is not the receiver needs `mut` at the call too (`nearest_into(mut dst, ..)`), the error says "this argument is `view`".
- `std.slice.fill`/`copy_within` and row slicing: take the `[u32]` slices (`xs[a..b]`) once per row outside the inner loop; per-iteration `Vec` indexing (`v[i]` on a struct field) kept the loops scalar and 2x slower than Zig (resample horizontal pass).
- `std.f32.exp` is not bit-equal to Zig's `@exp` (compiler-rt `expf`, same as glibc's in 20 M random inputs): 1 ulp apart for some arguments, enough to change the 64001-point cdf hash of `shadow`. Workaround: `felt.core.shadow.exp32`, a port of compiler-rt `exp_f32`. Blood does not contract `a * b + c` into an FMA (shadow hashes match the Zig bits).
- `if c { 2 } else { 0 } - 1` parses the `- 1` into the else block: write `if neg { -1 } else { 1 }` or parenthesize.
- `f32.min`/`max`/`clamp` of Blood (NaN checks, bit tricks for +-0, `clamp` keeps a NaN) are not Zig's `@min`/`@max`/`std.math.clamp` (a NaN gives the bound) and `f32.min`/`max` keep LLVM from vectorizing some loops (a triangle `dist` over 4K: 112 ms against 12 ms). Workaround: `felt.core.sdf.clamp` is written as compares (`if x < lo { lo } else if x <= hi { x } else { hi }`, same values as Zig, NaN to `hi`). `Vec2.min/max` (geom) still use the NaN-safe versions and did not hurt the kernels measured.
- A generic trait method (`impl Shape for Triangle`) that is also called from another instantiation (`Union<Capsule, Triangle>`) is not inlined into the per-pixel loop: 4x slower, no vector code, and it depends on which benches are in the build (`blood bench -k x` and the full run differ). Workaround: `@inline(always)` on the `fn` in the `impl` (it is refused on a `trait` declaration: `not_built_yet: construct: malformed`).
- `self` is a keyword (`r#self` to name it): use another name for the receiver (`a`).
- `std.bytes.Bytes` has no `Eq`: a struct that owns text and derives `Eq` uses `Vec<u8>`.
- A float literal as a method receiver (`2.0.sqrt()`) is `untyped_literal`: write `2.0f64.sqrt()`. Zig folds `@sqrt(2.0)` at comptime with extended precision, then rounds once: do the f64 math and `.to_f32()` to get the same bits.
- A generic fn that stores its arguments in a struct (`fn unite<A, B>(a: A, b: B) -> Union<A, B>`) is `moved_read_param` unless the bounds say `std.Copy` (`<A: Shape + std.Copy, ..>`).
- A function returning a field of a matched read parameter (`.Callout(x) => x`) is `view_escapes` for a non-Copy payload: `x.clone()`.
- Blood has no `*Canvas` in a struct (a `mut` borrow cannot be stored): the Zig `Pen` that carries `cv` becomes a `Copy` struct without the canvas, and each method takes `mut cv` (icons).
- `bench` peak RSS shows 1.44 GiB for a 100x100 canvas bench (harness or Blood heap, not the code under test); the median time is fine.
- No type aliases (`type Head = felt.core.sdf.Subtract<..>` is `unsupported_type`: `type` needs a `where` rule). Workaround: write the generic type in full wherever it is used (`draw.ArrowShape`).
- `region` is a keyword (also in a parameter name). Workaround: another name (`area` in `route`).
- `Vec.pop`/`remove`/`insert`/`replace` `fails { NotFound }`, so a function that has no failure to report needs `try_pop`/`try_remove` with `let .Some(x) = .. else { return }` or `catch`. `document.blood` has a `put_at` helper for `insert`.
- A `bench_*` function cannot have `needs { Service }` (`blood bench` finds no benchmark) and cannot `provide` a service (`service_wiring`): code that measures text (`draw`, `extent`, `exporter.render`) cannot be benched with `blood bench`. Workaround: a throwaway test with `provide { felt.core.FontSys, std.sys.Host }`, `felt.core.sys.Timer` and `std.sys.Stdio.eprintln` run with `blood test FILE --release --show-output` (`dbg` and `assert` print no value there).
- `provide { .. }` inside a plain helper fn is refused (`service_wiring`): only a test or `main` provides. Helpers take `needs { felt.core.FontSys }` and the test wraps the call.
- A callable `mut` slice argument needs `mut` at the call and an owned `let` of the slice (`items.view_of_mut()` is a `view`): a function that rewrites a list takes `mut items: Vec<T>` instead of `mut [T]`.
- `for st in [a, b]` over an array literal of enum values and `for _ in 0..n` work; an integer range needs matching types (`for y in 0i32..300i32` when `y` is used as an `i32`).
- png: no `u8x4`/`@Vector(3, u8)`, and no bit cast between SIMD types (a `u32x4` of pixels cannot be seen as `u8x16`). Workaround: a 16-byte scratch `Vec<u8>`, `u32x4.store(v, mut sc, 0)` then `u8x16.load_slice(sc, 0)`, and the same the other way (`u32x4.load(sc, 16)` then `.lane(i)`). LLVM turns the pair into register moves in most of the loop.
- png: a per-byte `raw[i]` access in a pixel loop costs a bounds check each (a Paeth step with 4 word loads and 4 stores had 16 of them): `std.bytes.load_u32_le` / `store_u32_le_slice` do one word access with one check, and a `bpp` that is a literal at an `@inline(always)` call site folds all the `if bpp == 4` tests.
- png: `@overflow(wrap)` on an `@inline(always)` callee applies in the callee (the caller keeps its own mode): `u8` adds in `sub_row` wrap without the attribute on `unfilter4`.
- png: `Vec.zeroed_u8(n)` and `Vec.filled(n, 0u32)` are calloc (a 4K canvas allocates in 30 us); the first touch costs the page faults (8000 4 KB pages per 33 MB, about 2 ms) where Zig's `bigAlloc` uses `MADV_HUGEPAGE`. Workaround: a `madvise` C shim on the untouched buffer (`Deflate.advise_huge`, `@ptr mut buf: [u8]`).
- loader: no detached thread, no condition variable. The worker is a `fork` in a `scope`, so the loader owner runs inside `with(..) { l => .. }`. A closure body that is run inside the scope cannot use `assert` (`std.test.Asserts` is not `Shareable`: `service_wiring`): tests that call `with` return their observations from the body and assert outside, or open the scope by hand.
- loader: a `linear struct` holding channels cannot be captured by `fork` (`worker_violation`, "must be Shareable"), a plain `struct` of the same fields can; a C service reached by the worker must be declared `shareable extern service` (also `Deflate`, `StbSys`).
- loader: `Mutex.with { mut q => q.results.push(r) }` cannot move `r` into the closure (`moved_read_param`). Channels move values: `Channel.send(move r)` / `try_recv()`.
- loader: `Channel.recv()` and `try_recv()` need the item type written when the error arm gives `Option.None` (`let got: Option<Job> = try { Option.Some(ch.recv()?) } catch { std.sync.ChannelClosed { .. } => Option.None }`).
- `Option.Some(x)` of a `view` from a `mut` call (`Cache.get` returns `Option<view Slot>`): the owner stays locked while the view lives; tests read through a helper that returns a plain value (`state_of`).
- Blood has no 64x64 to 128 bit multiply (`u64.to_u128` is missing, no `mul_hi`): `wyhash.mix` multiplies 32-bit halves.

- png: a `blood bench` function cannot `provide` an `extern service` (`service_wiring`: only roots `main` and tests provide), so the codec has no bench; timings come from a `blood test --release` timer (`std.perf.now_ns()`, results shown through a failing `assert "${ms}" == ""`).

- Patterns on an enum variant with several named fields need the names (`.MouseDown { x, y, button, clicks }`, `.MouseMove { p: pt }`): `.MouseDown(x, y, ..)` is `unknown_field: no 0 field`; building one also needs the names (`MouseUp(x, y, b)` is `unsupported_type`), a one-field variant builds positionally.
- `assert false return` on one line is a `syntax_error` (needs `;`): `else { assert false; return }`.
- No empty array literal (`[x; 0]` is refused) and no const empty slice: tests make a `Vec` local and pass `v.view_of()` (a helper returning it is `view_escapes`).
- A function value cannot be stored (`let R = felt.core.Rect.from_size` is `unsupported closure`): write a small `fn`.
- No `&mut` into an `Option<Font>` field (`ctx.ui`) for a `mut` call: take it out with `ctx.ui.take()`, use it, put it back.
- Zig's `{d:.1}` of an `f32` formats the shortest round-trip decimal and rounds it half up, so `2550 / 1000` gives `2.6` where exact rounding gives `2.5`: the Blood `delay_label` uses integer tenths (exact only below 1e6 ms, where the shortest decimal is the ms value).
- `std.log.warn` has no Blood twin that needs no service: `std.sys.Stdio.eprintln` needs `std.sys.Stdio` (in `provide { std.sys.Host }`), so `UiFont.init` carries `needs { FontSys, std.sys.Fs, std.sys.Stdio }`.
- A font path that is not UTF-8 cannot become a `str`: `Fs.read_regular_bounded` takes `str`, `Fs.read_os` has no size limit. `ui_font` treats such a path as a file that does not load.
- editor: a `Loader` (channels, `fork`ed worker) cannot be stored in a struct next to the code that uses it (the worker borrows it for the whole `scope`): `Browser` and `Editor` take `l: Loader` as a read parameter instead of owning it (Zig: `browser.loader: ?*Loader`).
- editor: a struct literal in an `if` condition is a `syntax_error` (`if k.key == Key.Char { c: 32 }`); statements on one line need `;`; `region` is a keyword (`area`).
- editor: a `linear` `Loader` in a test: an early `?` return before `l.finish()` is `linear_not_consumed` at the `?`. Workaround: no `?` after the loader is opened (the test kit `T` finishes it in `T.end`).
- editor: `.clone()` of a `view str` (result of `dirlist.parent`) is still `view str` (`type_mismatch` with `let x: str`): use `"${v}"`.
- editor: a `Vec` element of a non-`Copy` enum cannot be read into a `let` (`moved`): `.clone()` it, or pass `v[i]` straight to a read parameter; `match v[i] { .Callout(c) => c.clone() }` to return a payload.
- browser: the listing error of the loader is the system text (`"/x: No such file or directory"`), Zig showed `@errorName` (`FileNotFound`): `browser.error_name` maps the usual three.
- `std.text.from_utf8_slice(v) ?? "x"` works on a fallible result (no `try` block needed).

- chrome: a state that points at the browser (`browser: ?*const Browser`) is not possible: `State` holds `browser_open` and `browser_sig`, and `layout`/`draw` take the `Browser` as a read parameter next to it.
- chrome: Zig's `max_panels = 8` is smaller than the 10 panels a layout can hold (dock, switch, top bar, pad bar, two buttons, browser, ghost, help, toast): the Zig code indexes past the array (safety trap in Debug, UB in ReleaseFast). Blood `Layout` holds `Vec`s. Zig source not touched.
- A throwaway Zig dump of `p.* = 0xff000000 | @as(u32, x) & 0xffffff` stored values with no alpha byte (Zig 0.17 evaluated it as `(0xff000000 | x) & 0xffffff`): parenthesize mixed `&`/`|` in dump programs and check the first values against the Blood side before trusting a hash.
- `str` has no `.bytes()`: `let b: [u8] = s` and index it. A helper that is not a test cannot report a failed `assert` text (`assertion_failed` trap only): return the strings and `assert` in the test body, or push the differences into a `mut bad: str`.
- A `blood test FILE` that never reaches a function does not type-check it (a dot call on a missing method compiled fine until a test called the function): write the test with the first draft of a module.
- compositor: the Zig `render(ctx, doc, ed)` takes a font context next to the editor; in Blood the editor owns both (`ed.doc`, `ed.ctx`), so `render(mut c, mut ed)` passes `mut ed.ctx` and `ed.doc` to the same call (a borrow of two fields of one `mut` struct in one call works; two helpers that each take `mut c` and a field of `c` do not: write the helper over `c` and use `c.scene` inside).
- compositor: Blood cannot hold a slice view of foreign memory, so the compositor owns `frame` (the backend copies the damaged rectangles). `Option<Canvas>` fields are plain `Canvas` (0x0 until used): a `mut` borrow into an `Option` payload is not possible, `take`/put back costs a move per use.
- compositor: `Canvas.pixels == other.pixels` (Vec<u32> `Eq`) is a fast frame compare in tests; `felt.core.sha256.pixels` of a 900x500 frame takes a few ms at `-O0`.
- compositor: a `madvise(MADV_HUGEPAGE)` on a freshly `Canvas.init`ed 4K buffer did not speed up the first frame (10.0 ms against 10.8 ms with the hint, noise); not kept.
- bench: the Zig `zig build bench` stops with `BenchNoStairsStyle` before its stairs case (the pointer style key is gone since "feat: drop the key shortcut for the pointer style"); the Blood numbers were compared after setting the style in a throwaway patch. Zig tree not touched.
- app: `copy` is a reserved word (`reserved_copy`: `fn App.copy`): `App.copy_image`.
- app: a clause order of `fn f() fails { E } needs { S }` is a `syntax_error`: `needs` comes first, then `fails`.
- app: `provide { std.sys.Host, std.sys.SystemProcess }` is `ambiguous_provider`: `Host` already holds the process service.
- app: a helper that must call a function with `?` while a linear `Loader` is open cannot: `headless.replay` runs the steps in `run_steps` (which only borrows the loader), catches every `ReplayError` into an `Option`, calls `l.finish()`, then fails with it.
- app: there is no setenv in a test without the `Env.Test` layer: the Zig test that set XDG_CONFIG_HOME and HOME for a headless run checks `app_config` and the replay instead (a headless run reads no environment).
- cli: `std.num.parse_f32` exists (it rounds once, like Zig's `parseFloat(f32)`); `std.num.parse_f64` then `.to_f32()` would round twice.
- script: a multi-line `"..."` literal holds newlines as they are and `$` needs `$$`; a `\\n` in a Blood string is the two characters backslash and n.
- golden: `blood test` runs from the package folder (`blood/`), so repo-relative paths need the `../` prefix (`root`); there is no chdir.
- golden: a Zig golden test runs the scripts on threads; Blood has one `test` per script (generated by `blood/gen-golden-tests.sh`), so `blood test` runs them in parallel and names the failing one.
- golden: no `std.Random.DefaultPrng` twin: the noise image of the "changed in place" test is a 64 bit LCG (any noise shows a stale pixelate block).
- picker_draw: `for i in 0..n { dst[i] = dim(src[i]) }` over two row slices (`frozen.row`, `frame.row_mut`) runs the 4K dim in about 1 ms with no explicit SIMD: no need for `u32x8` there.
- picker_draw: a capture replay needs only seven commands, so its test kit is a 50 line parser of its own (`picker_draw_replay.blood`) next to the editor one (`compositor_replay.blood`); both read `tests/scripts/*.txt` and `tests/golden/hashes.txt` from `../` (tests run with `blood/` as the working directory).
- main: `std.os.args()` has no argv[0] (the Zig `args[1..]` is the whole list); `main` can return `u8` (the exit status), and only the package entry `main` can `provide`, so `felt.main` is `namespace felt` + `pub fn main`.
- main: `fork` bodies must not fail: a loader thread returns a `Loaded` struct with its error inside, joined with `Task.join_ok` (a `Result` return would need the error type in the scope).
- main: no way to hint huge pages without a service: `Canvas.init_big` needs `FontSys` (a C call of any kind is a service), so the canvas allocations of the compositor and the picker use `FontSys.advise_huge_px`.
- main: a `Loader` (linear) and its `scope` need the event loop inside the scope and no `?` between `Loader.open` and `l.finish()`: the loop returns an `Option<RunError>` that `run` fails with after `finish`.
- main: `let f = felt.backend.timing_fmt.ms1` (a function value) is refused: call the function by its path.
- bench: `blood bench` cannot hold the whole program's cases (they need `FontSys`, files, a loader): `--bench` is a normal run mode of the binary with `std.sys.Clock` timers.
