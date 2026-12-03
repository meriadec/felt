//! Which session felt runs in: Wayland (a compositor answers on
//! `$WAYLAND_DISPLAY` and offers what the picker needs), X11 (anything else:
//! the current behaviour, also for a stale `WAYLAND_DISPLAY` inherited by an X
//! session), or a Wayland compositor that lacks a required global (an error).
//! `classify` is pure over the probed state; `probe` reads the environment
//! and connects.
const std = @import("std");
const core = @import("core");
const wl = @import("wl");

/// Globals the Wayland picker needs: layer-shell overlays, screen copies, shm buffers.
pub const required = [_][]const u8{
    "zwlr_layer_shell_v1",
    "ext_image_copy_capture_manager_v1",
    "ext_output_image_capture_source_manager_v1",
    "wl_shm",
};

pub const Probe = struct {
    /// `WAYLAND_DISPLAY` is set and not empty.
    display_set: bool = false,
    /// A compositor answered.
    connected: bool = false,
    /// `have[i]`: `required[i]` is advertised.
    have: [required.len]bool = @splat(false),
};

pub const Decision = union(enum) {
    x11,
    wayland,
    /// Connected, but these globals are missing (bit i = `required[i]`).
    missing: u8,

    /// The picker, the clipboard and the Print hand-off are Wayland's only when the compositor
    /// offers what the picker needs; a compositor without it leaves the editor as under X11.
    pub fn isWayland(self: Decision) bool {
        return self == .wayland;
    }

    /// A compositor answered, supported or not: errors have no terminal to go to.
    pub fn onCompositor(self: Decision) bool {
        return self != .x11;
    }
};

pub fn classify(p: Probe) Decision {
    if (!p.display_set or !p.connected) return .x11;
    var missing: u8 = 0;
    for (p.have, 0..) |h, i| if (!h) {
        missing |= @as(u8, 1) << @intCast(i);
    };
    return if (missing == 0) .wayland else .{ .missing = missing };
}

/// The error text for `Decision.missing`.
pub fn missingMessage(buf: []u8, missing: u8) []const u8 {
    var w = std.Io.Writer.fixed(buf);
    w.writeAll("this Wayland compositor lacks") catch return "this Wayland compositor lacks a required protocol";
    for (required, 0..) |name, i| {
        if (missing & (@as(u8, 1) << @intCast(i)) != 0) w.print(" {s}", .{name}) catch break;
    }
    return w.buffered();
}

/// What the probe reads from the environment.
pub const Env = struct {
    /// `WAYLAND_DISPLAY`.
    display: ?[]const u8 = null,
    /// `XDG_RUNTIME_DIR` is set (a relative display name is looked up in it).
    runtime_dir_set: bool = false,

    pub fn ofProcess() Env {
        return .{ .display = core.sys.getenv("WAYLAND_DISPLAY"), .runtime_dir_set = core.sys.hasEnv("XDG_RUNTIME_DIR") };
    }
};

/// The part of the probe that needs no connection: what the environment says, and whether
/// there is anything worth connecting to.
fn envProbe(env: Env) struct { probe: Probe, try_connect: bool } {
    var p: Probe = .{};
    const display = env.display orelse return .{ .probe = p, .try_connect = false };
    if (display.len == 0) return .{ .probe = p, .try_connect = false };
    p.display_set = true;
    // libwayland prints to stderr when a relative name has no XDG_RUNTIME_DIR.
    const reachable = std.fs.path.isAbsolute(display) or env.runtime_dir_set;
    return .{ .probe = p, .try_connect = reachable };
}

pub fn probe(gpa: std.mem.Allocator) Probe {
    const e = envProbe(Env.ofProcess());
    var p = e.probe;
    if (!e.try_connect) return p;
    const conn = wl.Connection.connect(gpa, null) catch return p;
    defer conn.deinit();
    p.connected = true;
    for (required, 0..) |name, i| p.have[i] = conn.find(name) != null;
    return p;
}

/// `--capture` has nothing to pick with on a compositor that lacks the protocols: the
/// message that says so, else null.
pub fn captureRefusal(buf: []u8, d: Decision) ?[]const u8 {
    return switch (d) {
        .missing => |m| missingMessage(buf, m),
        else => null,
    };
}

/// Why an editor must not hide to wait for a capture (nothing could bring it back): it does not
/// serve the capture hand-off (another editor does), or the compositor cannot pick.
pub const HideRefusal = union(enum) { not_served, unavailable: u8 };

pub fn hideRefusal(serves: bool, d: Decision) ?HideRefusal {
    if (!serves) return .not_served;
    return switch (d) {
        .missing => |m| .{ .unavailable = m },
        else => null,
    };
}

pub fn detect(gpa: std.mem.Allocator) Decision {
    return classify(probe(gpa));
}

var chosen: Decision = .x11;

/// The decision of this run, for the code that picks a backend later (the editor's capture button).
pub fn set(d: Decision) void {
    chosen = d;
}

pub fn current() Decision {
    return chosen;
}

const all_present: [required.len]bool = @splat(true);

test "no or empty WAYLAND_DISPLAY: X11" {
    try std.testing.expectEqual(Decision.x11, classify(.{}));
    try std.testing.expectEqual(Decision.x11, classify(.{ .display_set = false, .connected = true, .have = all_present }));
}

test "a WAYLAND_DISPLAY nobody answers on: X11" {
    try std.testing.expectEqual(Decision.x11, classify(.{ .display_set = true, .connected = false }));
}

test "connected with every required global: Wayland" {
    try std.testing.expectEqual(Decision.wayland, classify(.{ .display_set = true, .connected = true, .have = all_present }));
}

test "a compositor without the protocols: the editor behaves as under X11" {
    const d: Decision = .{ .missing = 1 };
    try std.testing.expect(!d.isWayland()); // wl-copy, no Print grab dropped, Wayland picker: no
    try std.testing.expect(d.onCompositor()); // but errors still go to a notification
    const x: Decision = .x11;
    const w: Decision = .wayland;
    try std.testing.expect(!x.onCompositor());
    try std.testing.expect(w.isWayland());
}

test "a missing layer-shell or copy-capture is named, not a silent fallback" {
    var have = all_present;
    have[0] = false;
    have[2] = false;
    const d = classify(.{ .display_set = true, .connected = true, .have = have });
    try std.testing.expectEqual(Decision{ .missing = 0b101 }, d);
    var buf: [200]u8 = undefined;
    const msg = missingMessage(&buf, d.missing);
    try std.testing.expect(std.mem.indexOf(u8, msg, "zwlr_layer_shell_v1") != null);
    try std.testing.expect(std.mem.indexOf(u8, msg, "ext_output_image_capture_source_manager_v1") != null);
    try std.testing.expect(std.mem.indexOf(u8, msg, "wl_shm") == null);
}

extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;
extern "c" fn unsetenv(name: [*:0]const u8) c_int;

test "the environment: no, empty or unusable WAYLAND_DISPLAY means no connection is tried" {
    try std.testing.expect(!envProbe(.{}).try_connect);
    try std.testing.expect(!envProbe(.{ .display = "" }).try_connect);
    try std.testing.expect(!envProbe(.{ .display = "" }).probe.display_set);
    // A relative name without XDG_RUNTIME_DIR: set, but never looked up.
    const rel = envProbe(.{ .display = "wayland-1" });
    try std.testing.expect(rel.probe.display_set and !rel.try_connect);
    try std.testing.expect(envProbe(.{ .display = "wayland-1", .runtime_dir_set = true }).try_connect);
    try std.testing.expect(envProbe(.{ .display = "/run/user/1/wayland-1" }).try_connect);
}

test "a display nobody listens on is X11, whatever the variable says" {
    const old = core.sys.getenv("WAYLAND_DISPLAY");
    const saved: ?[:0]u8 = if (old) |o| try std.testing.allocator.dupeSentinel(u8, o, 0) else null;
    defer if (saved) |sv| std.testing.allocator.free(sv);
    defer if (saved) |sv| {
        _ = setenv("WAYLAND_DISPLAY", sv, 1);
    } else {
        _ = unsetenv("WAYLAND_DISPLAY");
    };
    _ = setenv("WAYLAND_DISPLAY", "/nonexistent/felt-test-socket", 1);
    const p = probe(std.testing.allocator);
    try std.testing.expect(p.display_set and !p.connected);
    try std.testing.expectEqual(Decision.x11, classify(p));
}

test "--capture on a compositor without the protocols is refused with the names" {
    var buf: [200]u8 = undefined;
    const d: Decision = .{ .missing = 0b1 };
    try std.testing.expect(std.mem.indexOf(u8, captureRefusal(&buf, d).?, "zwlr_layer_shell_v1") != null);
    const x: Decision = .x11;
    const w: Decision = .wayland;
    try std.testing.expectEqual(@as(?[]const u8, null), captureRefusal(&buf, x));
    try std.testing.expectEqual(@as(?[]const u8, null), captureRefusal(&buf, w));
}

test "an editor hides for a capture only if it serves the hand-off and the compositor can pick" {
    try std.testing.expectEqual(@as(?HideRefusal, null), hideRefusal(true, .x11));
    try std.testing.expectEqual(@as(?HideRefusal, null), hideRefusal(true, .wayland));
    try std.testing.expectEqual(@as(?HideRefusal, .not_served), hideRefusal(false, .wayland));
    try std.testing.expectEqual(@as(?HideRefusal, .not_served), hideRefusal(false, .{ .missing = 1 }));
    try std.testing.expectEqual(@as(?HideRefusal, .{ .unavailable = 3 }), hideRefusal(true, .{ .missing = 3 }));
}
