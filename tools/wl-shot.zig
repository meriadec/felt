//! Test tool: copy every output with ext-image-copy-capture and print, per output,
//! `shot NAME WxH transform=N logical=WxH native=WxH first=0xAARRGGBB center=0xAARRGGBB`. Never installed.
const std = @import("std");
const wl = @import("wl");

const c = wl.c;

fn fail(msg: []const u8) u8 {
    std.debug.print("wl-shot: {s}\n", .{msg});
    return 1;
}

/// `--find RRGGBB`: also print the bounding box of that colour, `bbox=x0,y0,x1,y1` (inclusive).
fn bbox(shot: wl.copy.Shot, rgb: u32) ?[4]u32 {
    var r: [4]u32 = .{ shot.w, shot.h, 0, 0 };
    var found = false;
    for (0..shot.h) |y| for (0..shot.w) |x| {
        if (shot.pixels[y * shot.w + x] != (0xFF000000 | rgb)) continue;
        found = true;
        r = .{ @min(r[0], @as(u32, @intCast(x))), @min(r[1], @as(u32, @intCast(y))), @max(r[2], @as(u32, @intCast(x))), @max(r[3], @as(u32, @intCast(y))) };
    };
    return if (found) r else null;
}

pub fn main(init: std.process.Init) !u8 {
    const gpa = std.heap.c_allocator;
    var find: ?u32 = null;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const argv = try init.minimal.args.toSlice(arena.allocator());
    if (argv.len >= 2 and std.mem.eql(u8, argv[1], "--find")) {
        if (argv.len < 3) return fail("--find needs RRGGBB");
        find = std.fmt.parseInt(u32, argv[2], 16) catch return fail("--find: not a hex colour");
    }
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
        std.debug.print("shot {s} {d}x{d} transform={d} logical={d}x{d} native={d}x{d} first=0x{X:0>8} center=0x{X:0>8}\n", .{
            it.name, shot.w, shot.h, shot.transform, it.geom.w, it.geom.h, it.geom.pw, it.geom.ph, shot.pixels[0], shot.pixels[(shot.h / 2) * shot.w + shot.w / 2],
        });
        if (find) |rgb| {
            if (bbox(shot, rgb)) |b| std.debug.print("bbox {s} {d},{d},{d},{d}\n", .{ it.name, b[0], b[1], b[2], b[3] }) else std.debug.print("bbox {s} none\n", .{it.name});
        }
    }
    return 0;
}
