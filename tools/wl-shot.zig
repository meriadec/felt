//! Test tool: copy every output with ext-image-copy-capture and print, per output,
//! `shot NAME WxH first=0xAARRGGBB center=0xAARRGGBB`. Never installed.
const std = @import("std");
const wl = @import("wl");

const c = wl.c;

fn fail(msg: []const u8) u8 {
    std.debug.print("wl-shot: {s}\n", .{msg});
    return 1;
}

pub fn main() !u8 {
    const gpa = std.heap.c_allocator;
    const conn = wl.Connection.connect(gpa, null) catch return fail("no Wayland compositor on $WAYLAND_DISPLAY");
    defer conn.deinit();
    var outs = try wl.outputs.collect(gpa, conn);
    defer outs.deinit();
    const copier = wl.copy.Copier.init(conn) catch return fail("the compositor lacks ext-image-copy-capture");
    defer copier.deinit();
    for (outs.items) |it| {
        const shot = copier.copyOutput(gpa, it.output) catch |err| {
            std.debug.print("wl-shot: copy of {s} failed: {s}\n", .{ it.name, @errorName(err) });
            return 1;
        };
        defer shot.deinit(gpa);
        std.debug.print("shot {s} {d}x{d} first=0x{X:0>8} center=0x{X:0>8}\n", .{
            it.name, shot.w, shot.h, shot.pixels[0], shot.pixels[(shot.h / 2) * shot.w + shot.w / 2],
        });
    }
    return 0;
}
