//! Build graph. Run `zig build --help` for the steps and options.
const std = @import("std");

/// Protocols vendored in vendor/wayland-protocols (xml/, generated C and headers).
const wl_protocols = [_][]const u8{
    "xdg-shell",
    "xdg-output-unstable-v1",
    "viewporter",
    "tablet-v2",
    "cursor-shape-v1",
    "ext-image-capture-source-v1",
    "ext-image-copy-capture-v1",
    "ext-foreign-toplevel-list-v1",
    "wlr-layer-shell-unstable-v1",
};

/// Only the test pilots speak these: they are not compiled into the installed felt.
const wl_test_protocols = [_][]const u8{"wlr-virtual-pointer-unstable-v1"};

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const update_goldens = b.option(bool, "update-goldens", "With `test`: rewrite tests/golden/hashes.txt from the current output") orelse false;
    const script = b.option([]const u8, "script", "With `shot`: script name in tests/scripts (default: all)");
    const shot_size = b.option([]const u8, "size", "With `shot`: screen size WxH, e.g. 3840x2160 (default: the script's); files get a .WxH suffix");
    const shot_tag = b.option([]const u8, "tag", "With `shot`: files get a .TAG suffix (a new path for each look: image readers may cache a path)");
    const wayland = b.option(bool, "wayland", "Wayland support (default true). False: libwayland-client is not linked, no Wayland step is built, felt --capture under a Wayland compositor says so") orelse true;

    const exe = addExe(b, target, optimize, wayland);
    b.installArtifact(exe);

    // Desktop integration: `zig build --prefix ~/.local install` puts the
    // launcher and the icon where XDG menus and docks look for them.
    b.installFile("assets/felt.desktop", "share/applications/felt.desktop");
    b.installFile("assets/felt-icon.svg", "share/icons/hicolor/scalable/apps/felt.svg");
    for ([_][]const u8{ "16", "32", "48", "64", "128", "256", "512" }) |size| {
        b.installFile(
            b.fmt("assets/icons/felt-{s}.png", .{size}),
            b.fmt("share/icons/hicolor/{s}x{s}/apps/felt.png", .{ size, size }),
        );
    }

    // local: install this tree as the user's felt (ReleaseFast, ~/.local).
    const local = b.addSystemCommand(&.{"scripts/install-local.sh"});
    local.setCwd(b.path("."));
    local.has_side_effects = true;
    b.step("local", "Install this tree to ~/.local (ReleaseFast): the felt on PATH matches the code").dependOn(&local.step);

    // run: zig build run -- <args>
    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    b.step("run", "Run felt (pass args after --)").dependOn(&run.step);

    // test: unit tests of the core and of the app, plus golden replays.
    const test_step = b.step("test", "Run unit tests and golden replays (-Dupdate-goldens=true to accept new output)");
    var test_mods: std.ArrayList(*std.Build.Module) = .empty;
    test_mods.append(b.allocator, coreModule(b, target, optimize)) catch @panic("OOM");
    if (wayland) test_mods.append(b.allocator, wlModule(b, target, optimize, false)) catch @panic("OOM");
    test_mods.append(b.allocator, exe.root_module) catch @panic("OOM");
    for (test_mods.items) |mod| {
        const t = b.addTest(.{ .root_module = mod });
        const t_run = b.addRunArtifact(t);
        t_run.setCwd(b.path("."));
        t_run.has_side_effects = true; // tests read tests/ and docs/ from disk
        if (update_goldens) t_run.setEnvironmentVariable("FELT_UPDATE_GOLDENS", "1");
        test_step.dependOn(&t_run.step);
    }

    // shot: render scripts headless to test-out/shots/ for a quick look.
    const shot_step = b.step("shot", "Render tests/scripts/*.txt (or -Dscript=<name>) to test-out/shots/<name>.{frame,export}.png");
    var names: std.ArrayList([]const u8) = .empty;
    if (script) |s| {
        names.append(b.allocator, std.fs.path.stem(s)) catch @panic("OOM");
    } else {
        const io = b.graph.io;
        b.dependOnDirectoryMetadata(b.path("tests/scripts"));
        var dir = std.Io.Dir.cwd().openDir(io, "tests/scripts", .{ .iterate = true }) catch @panic("cannot open tests/scripts");
        defer dir.close(io);
        var it = dir.iterate();
        while (it.next(io) catch null) |e| {
            if (std.mem.endsWith(u8, e.name, ".txt")) names.append(b.allocator, b.dupe(e.name[0 .. e.name.len - 4])) catch @panic("OOM");
        }
    }
    const mkdir = b.addSystemCommand(&.{ "mkdir", "-p", "test-out/shots" });
    mkdir.setCwd(b.path("."));
    for (names.items) |name| {
        const r = b.addRunArtifact(exe);
        r.setCwd(b.path("."));
        var stem = if (shot_size) |sz| b.fmt("{s}.{s}", .{ name, sz }) else name;
        if (shot_tag) |t| stem = b.fmt("{s}.{s}", .{ stem, t });
        r.addArgs(&.{
            "--headless",
            "--script",
            b.fmt("tests/scripts/{s}.txt", .{name}),
            "--frame-out",
            b.fmt("test-out/shots/{s}.frame.png", .{stem}),
            "--export-out",
            b.fmt("test-out/shots/{s}.export.png", .{stem}),
        });
        if (shot_size) |sz| r.addArgs(&.{ "--size", sz });
        r.addArg("tests/fixtures/screenshot.png");
        r.step.dependOn(&mkdir.step);
        shot_step.dependOn(&r.step);
    }

    // bench: always ReleaseFast, whatever -Doptimize says.
    const bench_exe = addExe(b, target, .ReleaseFast, wayland);
    const bench_run = b.addRunArtifact(bench_exe);
    bench_run.setCwd(b.path("."));
    bench_run.addArg("--bench");
    bench_run.addPassthruArgs();
    b.step("bench", "Measure startup and frame times, ReleaseFast (args after --: [--size WxH] [image])").dependOn(&bench_run.step);

    // smoke-x11: drive the real window on $DISPLAY with xdotool.
    const smoke = b.addSystemCommand(&.{"scripts/x11-smoke.sh"});
    smoke.setCwd(b.path("."));
    smoke.addArtifactArg(exe);
    smoke.has_side_effects = true;
    b.step("smoke-x11", "Open the window on $DISPLAY, draw with xdotool, save, quit, check (needs xdotool, ImageMagick 7)").dependOn(&smoke.step);

    // smoke-capture: drive `felt --capture` on $DISPLAY with xdotool.
    const smoke_cap = b.addSystemCommand(&.{"scripts/x11-capture-smoke.sh"});
    smoke_cap.setCwd(b.path("."));
    smoke_cap.addArtifactArg(exe);
    smoke_cap.has_side_effects = true;
    b.step("smoke-capture", "Run felt --capture on $DISPLAY with xdotool: drag, Esc, delay (needs xdotool, ImageMagick 7)").dependOn(&smoke_cap.step);

    // smoke-i3: the Print hand-off under i3, on a bare display.
    const smoke_i3 = b.addSystemCommand(&.{"scripts/x11-i3-smoke.sh"});
    smoke_i3.setCwd(b.path("."));
    smoke_i3.addArtifactArg(exe);
    smoke_i3.has_side_effects = true;
    b.step("smoke-i3", "Start i3 on a BARE $DISPLAY (the container's Xvfb), run the Print hand-off checks (needs xdotool, ImageMagick 7, i3)").dependOn(&smoke_i3.step);

    const x_state = addXTool(b, "x-state", "tools/x-state.zig", target, optimize);
    // A build without Wayland has no test pilot (they all link the Wayland base) and no Wayland smoke.
    var wl_tools: [4]*std.Build.Step.Compile = undefined;
    if (wayland) {
        // Test tools for the Wayland smokes (tools/): compiled by `check` too.
        const wl_pointer = addTool(b, "wl-pointer", "tools/wl-pointer.zig", target, optimize);
        const wl_watch = addTool(b, "wl-watch", "tools/wl-watch.zig", target, optimize);
        const wl_shot = addTool(b, "wl-shot", "tools/wl-shot.zig", target, optimize);
        const wl_mock = addTool(b, "wl-mock", "tools/wl-mock.zig", target, optimize);
        wl_tools = .{ wl_pointer, wl_watch, wl_shot, wl_mock };

        // smoke-wl-missing: a compositor that lacks the picker's protocols: --capture refuses, by name. No display needed.
        const smoke_missing = b.addSystemCommand(&.{"scripts/wl-missing-smoke.sh"});
        smoke_missing.setCwd(b.path("."));
        smoke_missing.addArtifactArg(exe);
        smoke_missing.addArtifactArg(wl_mock);
        smoke_missing.has_side_effects = true;
        b.step("smoke-wl-missing", "Against a mock compositor that offers only wl_shm: felt --capture exits 1, names the missing globals and notifies (CA-6)").dependOn(&smoke_missing.step);

        // smoke-wl: the headless sway harness (tools/dev/sway-headless.sh starts the compositor).
        const smoke_wl = b.addSystemCommand(&.{"scripts/wl-smoke.sh"});
        smoke_wl.setCwd(b.path("."));
        smoke_wl.addArtifactArg(exe);
        smoke_wl.addArtifactArg(wl_pointer);
        smoke_wl.addArtifactArg(wl_watch);
        smoke_wl.addArtifactArg(wl_shot);
        smoke_wl.has_side_effects = true;
        // Then the picker, on the same sway: the first script leaves a second output behind that the second resets.
        const smoke_wl_capture = b.addSystemCommand(&.{"scripts/wl-capture-smoke.sh"});
        smoke_wl_capture.setCwd(b.path("."));
        smoke_wl_capture.addArtifactArg(exe);
        smoke_wl_capture.addArtifactArg(wl_pointer);
        smoke_wl_capture.addArtifactArg(wl_shot);
        smoke_wl_capture.has_side_effects = true;
        smoke_wl_capture.step.dependOn(&smoke_wl.step);
        const smoke_wl_handoff = b.addSystemCommand(&.{"scripts/wl-handoff-smoke.sh"});
        smoke_wl_handoff.setCwd(b.path("."));
        smoke_wl_handoff.addArtifactArg(exe);
        smoke_wl_handoff.addArtifactArg(wl_pointer);
        smoke_wl_handoff.addArtifactArg(x_state);
        smoke_wl_handoff.has_side_effects = true;
        smoke_wl_handoff.step.dependOn(&smoke_wl_capture.step);
        const smoke_wl_window = b.addSystemCommand(&.{"scripts/wl-window-smoke.sh"});
        smoke_wl_window.setCwd(b.path("."));
        smoke_wl_window.addArtifactArg(exe);
        smoke_wl_window.addArtifactArg(wl_pointer);
        smoke_wl_window.addArtifactArg(wl_shot);
        smoke_wl_window.has_side_effects = true;
        smoke_wl_window.step.dependOn(&smoke_wl_handoff.step);
        b.step("smoke-wl", "Drive a virtual pointer, wtype, the editor, the Wayland picker and its window list on a headless sway (run inside tools/dev/sway-headless.sh; needs sway, wtype, xdotool, wl-clipboard, foot)").dependOn(&smoke_wl_window.step);
    } else {
        // smoke-wl-off: this build under a headless sway: --capture says why it cannot pick, felt IMG works.
        const smoke_off = b.addSystemCommand(&.{"scripts/wl-off-smoke.sh"});
        smoke_off.setCwd(b.path("."));
        smoke_off.addArtifactArg(exe);
        smoke_off.has_side_effects = true;
        b.step("smoke-wl-off", "With -Dwayland=false: on a headless sway, felt --capture refuses with the dedicated message and a notification, felt IMG opens (run inside tools/dev/sway-headless.sh)").dependOn(&smoke_off.step);
    }

    // docs: regenerate docs/keymap.md from src/core/keymap.zig.
    const km = b.addRunArtifact(exe);
    km.addArg("--keymap-md");
    const docs = b.addUpdateSourceFiles();
    docs.addCopyFileToSource(km.captureStdOut(.{}), "docs/keymap.md");
    b.step("docs", "Regenerate docs/keymap.md from the key map source").dependOn(&docs.step);

    // The protocol code is vendored and generated only for a build with Wayland.
    var wl_verify: ?*std.Build.Step = null;
    if (wayland) {
        // wl-protocols: regenerate the vendored C and headers from vendor/wayland-protocols/xml.
        const wl_gen = b.addUpdateSourceFiles();
        for (wl_protocols ++ wl_test_protocols) |name| {
            for ([_][2][]const u8{ .{ "client-header", "-client-protocol.h" }, .{ "public-code", "-protocol.c" } }) |kind| {
                const scan = b.addSystemCommand(&.{ "wayland-scanner", kind[0] });
                scan.addFileArg(b.path(b.fmt("vendor/wayland-protocols/xml/{s}.xml", .{name})));
                const out = scan.addOutputFileArg(b.fmt("{s}{s}", .{ name, kind[1] }));
                wl_gen.addCopyFileToSource(out, b.fmt("vendor/wayland-protocols/{s}{s}", .{ name, kind[1] }));
            }
        }
        b.step("wl-protocols", "Regenerate vendor/wayland-protocols/*.{c,h} with wayland-scanner (needs libwayland-bin)").dependOn(&wl_gen.step);
        // wl-protocols-check: the committed C and headers are what the scanner makes of the XML.
        const verify = b.step("wl-protocols-check", "Fail if vendor/wayland-protocols/*.{c,h} differ from wayland-scanner's output");
        for (wl_protocols ++ wl_test_protocols) |name| {
            for ([_][2][]const u8{ .{ "client-header", "-client-protocol.h" }, .{ "public-code", "-protocol.c" } }) |kind| {
                const scan = b.addSystemCommand(&.{ "wayland-scanner", kind[0] });
                scan.addFileArg(b.path(b.fmt("vendor/wayland-protocols/xml/{s}.xml", .{name})));
                const out = scan.addOutputFileArg(b.fmt("{s}{s}", .{ name, kind[1] }));
                const cmp = b.addSystemCommand(&.{"cmp"});
                cmp.addFileArg(out);
                cmp.addFileArg(b.path(b.fmt("vendor/wayland-protocols/{s}{s}", .{ name, kind[1] })));
                verify.dependOn(&cmp.step);
            }
        }
        wl_verify = verify;
    }

    // fmt / fmt-check
    const fmt_paths: []const std.Build.LazyPath = &.{ b.path("build.zig"), b.path("src"), b.path("tools") };
    b.step("fmt", "Format all Zig sources").dependOn(&b.addFmt(.{ .paths = fmt_paths }).step);
    const fmt_check = b.addFmt(.{ .paths = fmt_paths, .check = true });
    b.step("fmt-check", "Fail if a Zig source is not formatted").dependOn(&fmt_check.step);

    // check: everything a commit needs.
    const check = b.step("check", "fmt-check + test: run before every commit");
    check.dependOn(&fmt_check.step);
    if (wl_verify) |v| check.dependOn(v);
    check.dependOn(test_step);
    if (wayland) for (wl_tools) |tool| check.dependOn(&tool.step);
    check.dependOn(&x_state.step);
}

/// The pure core: document, tools, editor, software renderer. No backend imports
/// are possible: a module cannot import files outside its root directory.
fn coreModule(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    const core = b.createModule(.{
        .root_source_file = b.path("src/core/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    core.addIncludePath(b.path("vendor/stb"));
    // stb is always optimized: a Debug PNG decode is 10x slower and slows every test.
    core.addCSourceFile(.{ .file = b.path("vendor/stb/stb_impl.c"), .flags = &.{ "-O2", "-fno-sanitize=undefined" } });
    core.addIncludePath(b.path("vendor/libdeflate"));
    core.addCSourceFiles(.{
        .root = b.path("vendor/libdeflate/lib"),
        .files = &.{ "deflate_decompress.c", "deflate_compress.c", "zlib_decompress.c", "zlib_compress.c", "adler32.c", "crc32.c", "utils.c", "x86/cpu_features.c" },
        .flags = &.{ "-O2", "-fno-sanitize=undefined" },
    });
    const tc = b.addTranslateC(.{ .root_source_file = b.path("src/core/c.h"), .target = target, .optimize = optimize });
    tc.addIncludePath(b.path("vendor/stb"));
    tc.addIncludePath(b.path("vendor/libdeflate"));
    core.addImport("c_api", tc.createModule());
    core.addAnonymousImport("font_ttf", .{ .root_source_file = b.path("vendor/fonts/DejaVuSans-Bold.ttf") });
    return core;
}

/// Wayland client base (src/backend/wl.zig): libwayland-client and the vendored protocol C.
/// A module of its own so that the executable and the test tools share it; `test_protocols`
/// adds what only the test pilots speak (the installed felt is built without).
fn wlModule(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, test_protocols: bool) *std.Build.Module {
    const m = b.createModule(.{
        .root_source_file = b.path("src/backend/wl.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    const tc = b.addTranslateC(.{ .root_source_file = b.path("src/backend/wl.h"), .target = target, .optimize = optimize });
    tc.addIncludePath(b.path("vendor/wayland-protocols"));
    if (test_protocols) tc.defineCMacro("FELT_WL_TEST_PROTOCOLS", "1");
    m.addImport("wl_c", tc.createModule());
    m.addIncludePath(b.path("vendor/wayland-protocols"));
    const protocols = if (test_protocols) &(wl_protocols ++ wl_test_protocols) else &wl_protocols;
    for (protocols) |name| m.addCSourceFile(.{ .file = b.path(b.fmt("vendor/wayland-protocols/{s}-protocol.c", .{name})), .flags = &.{ "-O2", "-fno-sanitize=undefined" } });
    m.linkSystemLibrary("wayland-client", .{});
    return m;
}

/// A test tool that talks to an X server (tools/x-state.zig).
fn addXTool(b: *std.Build, name: []const u8, src: []const u8, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step.Compile {
    const mod = b.createModule(.{ .root_source_file = b.path(src), .target = target, .optimize = optimize, .link_libc = true });
    const xtc = b.addTranslateC(.{ .root_source_file = b.path("src/backend/xlib.h"), .target = target, .optimize = optimize });
    mod.addImport("xlib_c", xtc.createModule());
    mod.linkSystemLibrary("X11", .{});
    return b.addExecutable(.{ .name = name, .root_module = mod });
}

/// A test tool (tools/*.zig): built by `check` and the smokes, never installed.
fn addTool(b: *std.Build, name: []const u8, src: []const u8, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step.Compile {
    const mod = b.createModule(.{ .root_source_file = b.path(src), .target = target, .optimize = optimize, .link_libc = true });
    mod.addImport("wl", wlModule(b, target, optimize, true));
    return b.addExecutable(.{ .name = name, .root_module = mod });
}

fn addExe(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, wayland: bool) *std.Build.Step.Compile {
    const mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    mod.addImport("core", coreModule(b, target, optimize));
    const xtc = b.addTranslateC(.{ .root_source_file = b.path("src/backend/xlib.h"), .target = target, .optimize = optimize });
    mod.addImport("xlib_c", xtc.createModule());
    mod.linkSystemLibrary("X11", .{});
    mod.linkSystemLibrary("Xext", .{});
    const options = b.addOptions();
    options.addOption(bool, "wayland", wayland);
    mod.addOptions("build_options", options);
    if (wayland) mod.addImport("wl", wlModule(b, target, optimize, false));
    // The plain POSIX calls of the lock and the sway socket: no Wayland header needed for them.
    const ptc = b.addTranslateC(.{ .root_source_file = b.path("src/backend/posix.h"), .target = target, .optimize = optimize });
    mod.addImport("posix_c", ptc.createModule());
    return b.addExecutable(.{ .name = "felt", .root_module = mod });
}
