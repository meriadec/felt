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

pub fn probe(gpa: std.mem.Allocator) Probe {
    var p: Probe = .{};
    const display = core.sys.getenv("WAYLAND_DISPLAY") orelse return p;
    if (display.len == 0) return p;
    p.display_set = true;
    // libwayland prints to stderr when a relative name has no XDG_RUNTIME_DIR.
    if (!std.fs.path.isAbsolute(display) and !core.sys.hasEnv("XDG_RUNTIME_DIR")) return p;
    const conn = wl.Connection.connect(gpa, null) catch return p;
    defer conn.deinit();
    p.connected = true;
    for (required, 0..) |name, i| p.have[i] = conn.find(name) != null;
    return p;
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
