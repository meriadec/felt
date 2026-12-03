//! The Wayland probe with libwayland: connect to the compositor and list what it offers.
//! Only compiled in a build with Wayland (`session.zig` leaves it out of `-Dwayland=false`).
const std = @import("std");
const wl = @import("wl");
const session = @import("session.zig");

/// `p` (from the environment) completed by a connection: did a compositor answer, and which
/// of the required globals does it advertise.
pub fn connect(gpa: std.mem.Allocator, p0: session.Probe) session.Probe {
    var p = p0;
    const conn = wl.Connection.connect(gpa, null) catch return p;
    defer conn.deinit();
    p.connected = true;
    for (session.required, 0..) |name, i| p.have[i] = conn.find(name) != null;
    return p;
}
