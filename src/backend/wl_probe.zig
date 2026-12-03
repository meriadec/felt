//! The Wayland probe with libwayland: connect to the compositor and list what it offers.
//! Only compiled in a build with Wayland (`session.zig` leaves it out of `-Dwayland=false`).
const std = @import("std");
const wl = @import("wl");

/// Did a compositor answer; `have[i]` says whether it advertises `names[i]`.
pub fn connect(gpa: std.mem.Allocator, names: []const []const u8, have: []bool) bool {
    const conn = wl.Connection.connect(gpa, null) catch return false;
    defer conn.deinit();
    for (names, have) |name, *h| h.* = conn.find(name) != null;
    return true;
}
