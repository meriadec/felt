//! A Wayland compositor that advertises only the globals named on the command line
//! (`wl-mock SOCKET [GLOBAL...]`), for the smokes that need a compositor lacking some of them
//! (scripts/wl-missing-smoke.sh). Prints `ready` on stderr when it listens; serves clients one at a
//! time until it is killed. Never installed.
const std = @import("std");
const wl = @import("wl");

pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 2) {
        std.debug.print("usage: wl-mock SOCKET [GLOBAL...]\n", .{});
        return 2;
    }
    const globals = try init.arena.allocator().alloc([]const u8, args.len - 2);
    for (args[2..], globals) |a, *g| g.* = a;
    try wl.mock.serveSocket(args[1], globals);
    return 0;
}
