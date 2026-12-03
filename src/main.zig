//! Entry point: parses the command line and starts a backend.
const std = @import("std");
const builtin = @import("builtin");
const core = @import("core");
const cli = @import("cli.zig");
const headless = @import("backend/headless.zig");
const x11 = @import("backend/x11.zig");
const capture = @import("backend/capture.zig");
const capture_lock = @import("backend/capture_lock.zig");
const x11_signal = @import("backend/x11_signal.zig");
const session = @import("backend/session.zig");
const clipboard = @import("clipboard.zig");
const notify = @import("notify.zig");
const xlib = @import("backend/xlib.zig");
const bench = @import("bench.zig");
const config = @import("config.zig");
const build_options = @import("build_options");

pub fn main(init: std.process.Init) !u8 {
    core.sys.setIo(init.io);
    var start = try core.sys.Timer.start();
    var dbg: std.heap.DebugAllocator(.{}) = .init;
    defer if (builtin.mode == .debug) {
        _ = dbg.deinit();
    };
    const gpa = if (builtin.mode == .debug) dbg.allocator() else std.heap.c_allocator;

    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const args0 = try init.minimal.args.toSlice(arena.allocator());
    const args = try arena.allocator().alloc([]const u8, args0.len);
    for (args0, args) |s, *d| d.* = s;

    var diag: cli.Diag = .{};
    const opts = cli.parse(args[1..], &diag) catch {
        if (diag.arg) |a| {
            std.debug.print("felt: {s}: {s}\nTry: felt --help\n", .{ diag.msg, a });
        } else {
            std.debug.print("felt: {s}\nTry: felt --help\n", .{diag.msg});
        }
        return 2;
    };

    var default_out: ?[]u8 = null;
    var montage_out: ?[]u8 = null;
    defer if (montage_out) |p| gpa.free(p);
    defer if (default_out) |p| gpa.free(p);
    // Only the window reads and writes the config file (headless: hermetic).
    const config_path = if (opts.mode == .window or opts.mode == .capture) try config.path(gpa, config.Env.ofProcess()) else null;
    defer if (config_path) |p| gpa.free(p);
    // A Wayland compositor decides the clipboard tool; a capture needs its protocols.
    if (opts.mode == .window or opts.mode == .capture) {
        const sess = session.detect(gpa);
        clipboard.useWayland(sess.isWayland());
        session.set(sess);
        if (opts.mode == .capture) {
            var buf: [256]u8 = undefined;
            if (session.captureRefusal(&buf, sess)) |msg| {
                std.debug.print("felt: {s}\n", .{msg});
                notify.send("felt: capture failed", msg); // a binding has no terminal
                return 1;
            }
        }
    }
    switch (opts.mode) {
        .help => try writeStdout(cli.usage),
        .keymap_md => {
            var buf: [16 * 1024]u8 = undefined;
            var w = std.Io.Writer.fixed(&buf);
            try core.keymap.writeMarkdown(&w);
            try writeStdout(w.buffered());
        },
        .headless => headless.run(gpa, .{
            .image_path = opts.image.?,
            .script_path = opts.script,
            .size = opts.size,
            .frame_out = opts.frame_out,
            .export_out = opts.export_out,
            .frames_dir = opts.frames_dir,
            .output_path = opts.output,
            .clipboard_out = opts.clipboard_out,
            .canvas_bg = opts.canvas_bg,
            .ui_font = headlessUiFont(),
        }) catch |err| return fail(err, opts.image.?),
        .capture => {
            // An editor that can be served (armed; under Wayland also visible) takes the capture and
            // adds it to its session; one that is busy picking is left alone. X11 first, then lock.
            switch (x11_signal.handOff(session.current().isWayland())) {
                .send, .busy => return 0,
                .picker => {},
            }
            // Wayland: one standalone picker at a time. Held until the editor of this capture
            // shows (then it serves Print itself); the fd is close-on-exec, so a detached
            // wl-copy never keeps it.
            var lock: ?capture_lock.Lock = null;
            defer if (lock) |l| l.release();
            if (session.current().isWayland()) switch (capture_lock.acquire(.{
                .runtime_dir = core.sys.getenv("XDG_RUNTIME_DIR"),
                .wayland_display = core.sys.getenv("WAYLAND_DISPLAY"),
            })) {
                .held => |l| lock = l,
                .busy => return 0,
                .unavailable => |why| std.debug.print("felt: no capture lock ({s}); a second capture may stack\n", .{capture_lock.whyText(why)}),
            };
            // The editor of the picker that held the lock may have shown between our first look
            // and the lock: look again, or this one would pick for nothing.
            if (lock != null) switch (x11_signal.handOff(true)) {
                .send, .busy => return 0,
                .picker => {},
            };
            // The editor is an X client (XWayland): find out now, before the picker, that it
            // cannot open (a selection would be lost). This also wakes an on-demand XWayland.
            if (session.current().isWayland() and !xlib.displayAvailable()) return failCapture(error.NoXWayland, "(capture)");
            // Pick the region first; null: cancelled (no editor, exit status 1).
            var image = (capture.run(gpa, .{ .delay_ms = opts.delay_ms, .timing = opts.timing, .config_path = config_path }) catch |err| return failCapture(err, "(screen)")) orelse return 1;
            const out = opts.output orelse blk: {
                default_out = try cli.captureOutput(gpa, core.sys.getenv("HOME"), core.sys.timestamp());
                break :blk default_out.?;
            };
            if (opts.output == null) montage_out = try cli.montageOutput(gpa, out);
            var taken = false;
            x11.run(gpa, .{
                .image = image,
                .image_taken = &taken,
                .on_visible = .{ .ctx = &lock, .call = releaseLock },
                .output_path = out,
                .montage_output = montage_out,
                .timing = opts.timing,
                .config_path = config_path,
                .canvas_bg = opts.canvas_bg,
            }, &start) catch |err| {
                if (taken) return failCapture(err, "(capture)");
                // The editor never got the image: keep it. The save already notified, so the
                // cause only goes to stderr then.
                const saved = saveCapture(gpa, &image, out, err);
                image.deinit(gpa);
                return if (saved) fail(err, "(capture)") else failCapture(err, "(capture)");
            };
        },
        .window => x11.run(gpa, .{
            .image_path = opts.image.?,
            .output_path = opts.output orelse blk: {
                default_out = if (opts.n_extra > 0) try cli.montageOutput(gpa, opts.image.?) else try cli.defaultOutput(gpa, opts.image.?);
                break :blk default_out.?;
            },
            .timing = opts.timing,
            .smoke = opts.smoke,
            .extra_paths = opts.extra[0..opts.n_extra],
            .montage_output = if (opts.output == null and opts.n_extra == 0) blk: {
                montage_out = try cli.montageOutput(gpa, opts.image.?);
                break :blk montage_out.?;
            } else null,
            .config_path = config_path,
            .canvas_bg = opts.canvas_bg,
        }, &start) catch |err| return fail(err, opts.image.?),
        .bench => bench.run(gpa, .{
            .image_path = opts.image,
            .size = opts.size orelse .{ 1920, 1080 },
        }) catch |err| return fail(err, opts.image orelse "(synthetic)"),
    }
    return 0;
}

/// Headless only: FELT_UI_FONT (a font file) and FELT_UI_FONT_SIZE, to look
/// at a font in a shot. Never the config file.
fn headlessUiFont() core.settings.Settings {
    var s = core.settings.Settings{};
    const path = core.sys.getenv("FELT_UI_FONT") orelse return s;
    s.ui_font = core.settings.FontPath.of(path);
    if (core.sys.getenv("FELT_UI_FONT_SIZE")) |v| s.ui_font_size = std.fmt.parseInt(u8, v, 10) catch s.ui_font_size;
    return s;
}

fn releaseLock(ctx: ?*anyopaque) void {
    const lock: *?capture_lock.Lock = @ptrCast(@alignCast(ctx.?));
    if (lock.*) |l| l.release();
    lock.* = null;
}

/// The one-line text of an error; null when it was already reported.
fn describe(buf: []u8, err: anyerror, subject: []const u8) ?[]const u8 {
    const fmt = std.fmt.bufPrint;
    return switch (err) {
        error.DecodeFailed => fmt(buf, "cannot decode {s} (PNG, JPEG or BMP expected)", .{subject}) catch "cannot decode the image",
        error.FileNotFound => fmt(buf, "cannot open {s}: file not found", .{subject}) catch "file not found",
        error.IsDir => fmt(buf, "{s} is a directory", .{subject}) catch "is a directory",
        error.WriteReported, error.BadScript => null, // already printed with the path or file:line
        error.NoDisplay => "cannot open X display (DISPLAY not set?). Without a display use --headless.",
        error.NoXWayland => "no X display for the editor: is XWayland enabled in your compositor?",
        error.GrabFailed => "cannot grab the screen, the pointer or the keyboard (another program holds it?)",
        error.UnsupportedVisual => "X visual is not 24/32-bit TrueColor RGB",
        error.NoCompositor => "no Wayland compositor answers on $WAYLAND_DISPLAY",
        error.MissingProtocol => "this Wayland compositor lacks a protocol the capture needs",
        error.MissingViewporter => "this Wayland compositor lacks wp_viewporter, needed for outputs with a scale",
        error.NoOutputs => "the compositor reports no output",
        error.NoSeat => "the compositor has no usable seat",
        error.CopyFailed => "cannot copy the screen from the compositor",
        error.CopySizeMismatch => "the compositor's copy of an output has an unexpected size (see above)",
        error.OutputLost => "the compositor closed the capture overlay (an output went away?)",
        else => @errorName(err),
    };
}

fn fail(err: anyerror, subject: []const u8) u8 {
    var buf: [512]u8 = undefined;
    if (describe(&buf, err, subject)) |msg| std.debug.print("felt: {s}\n", .{msg});
    return 1;
}

/// `fail` for `--capture`; in a Wayland session also a notification, since a
/// compositor binding has no terminal.
fn failCapture(err: anyerror, subject: []const u8) u8 {
    var buf: [512]u8 = undefined;
    if (describe(&buf, err, subject)) |msg| {
        std.debug.print("felt: {s}\n", .{msg});
        if (session.current().onCompositor()) notify.send("felt: capture failed", msg);
    }
    return 1;
}

/// The editor cannot open: keep the capture as a PNG where Ctrl+S would have put it,
/// and say where.
fn saveCapture(gpa: std.mem.Allocator, image: *const core.canvas.Canvas, path: []const u8, cause: anyerror) bool {
    var buf: [1024]u8 = undefined;
    const png = core.png.encode(gpa, image) catch return false;
    defer gpa.free(png);
    const written = if (core.sys.cwd().writeFile(core.sys.io(), .{ .sub_path = path, .data = png })) |_| true else |_| false;
    const msg = if (written)
        std.fmt.bufPrint(&buf, "the editor cannot open ({s}); the capture is saved to {s}", .{ @errorName(cause), path }) catch path
    else
        std.fmt.bufPrint(&buf, "the editor cannot open ({s}) and the capture cannot be saved to {s}", .{ @errorName(cause), path }) catch "the editor cannot open";
    std.debug.print("felt: {s}\n", .{msg});
    if (written and session.current().onCompositor()) notify.send("felt: capture saved", msg);
    return written;
}

fn writeStdout(s: []const u8) !void {
    var buf: [4096]u8 = undefined;
    var w = std.Io.File.stdout().writer(core.sys.io(), &buf);
    try w.interface.writeAll(s);
    try w.interface.flush();
}

extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;
extern "c" fn unsetenv(name: [*:0]const u8) c_int;

// The glue from the compositor's registry to the refusal `--capture` prints (CA-6), against a mock
// compositor: session.detect -> Decision -> captureRefusal. scripts/wl-missing-smoke.sh runs the exit
// code and the notification on the real binary.
test "a compositor that offers only wl_shm: detect names what is missing, and all four: Wayland" {
    if (build_options.wayland) {
        const mock = @import("wl").mock;
        _ = setenv("WAYLAND_DISPLAY", "/nonexistent/felt-mock", 1); // absolute: tried without XDG_RUNTIME_DIR
        defer _ = unsetenv("WAYLAND_DISPLAY");
        var m: mock.Mock = undefined;
        try m.begin(&.{"wl_shm"});
        const d = session.detect(std.testing.allocator);
        m.finish();
        try std.testing.expectEqual(session.Decision{ .missing = 0b0111 }, d);
        var buf: [300]u8 = undefined;
        const msg = session.captureRefusal(&buf, d).?;
        try std.testing.expect(std.mem.indexOf(u8, msg, "zwlr_layer_shell_v1") != null);
        try std.testing.expect(std.mem.indexOf(u8, msg, "ext_image_copy_capture_manager_v1") != null);
        try std.testing.expect(std.mem.indexOf(u8, msg, "ext_output_image_capture_source_manager_v1") != null);
        try std.testing.expect(std.mem.indexOf(u8, msg, "wl_shm") == null);

        try m.begin(&session.required);
        const d2 = session.detect(std.testing.allocator);
        m.finish();
        try std.testing.expectEqual(session.Decision.wayland, d2);
        try std.testing.expect(session.captureRefusal(&buf, d2) == null);
    }
}

test {
    std.testing.refAllDecls(@This());
    _ = @import("backend/script.zig");
    _ = @import("backend/session.zig");
    _ = @import("backend/sock_probe.zig");
    _ = @import("backend/x11.zig");
    _ = @import("backend/capture_lock.zig");
    if (build_options.wayland) {
        _ = @import("backend/wl_capture.zig");
        _ = @import("backend/sway_tree.zig");
        _ = @import("backend/wl_probe.zig");
    }
    _ = @import("notify.zig");
    _ = @import("app.zig");
    _ = @import("config.zig");
    _ = @import("golden.zig");
}
