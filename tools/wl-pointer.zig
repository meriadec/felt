//! Test pilot for the headless sway: a virtual pointer (zwlr_virtual_pointer_v1)
//! with absolute positions, presses and releases, since wlrctl has no drag.
//! Never installed. Usage:
//!   wl-pointer [--extent WxH] CMD...
//! CMD: `move X Y` | `press [BTN]` | `release [BTN]` | `drag X0 Y0 X1 Y1 [STEPS]` | `sleep MS`
//! X and Y are layout pixels, `--extent` the layout size (default 1920x1080: one
//! headless output at scale 1). BTN: 272 (left, default), 273 (right).
const std = @import("std");
const wl = @import("wl");

const c = wl.c;

const Pilot = struct {
    display: *c.wl_display,
    ptr: *c.zwlr_virtual_pointer_v1,
    ext_w: u32,
    ext_h: u32,

    fn now() u32 {
        var ts: c.timespec = undefined;
        _ = c.clock_gettime(c.CLOCK_MONOTONIC, &ts);
        return @intCast(@mod(ts.tv_sec * 1000 + @divTrunc(ts.tv_nsec, 1_000_000), 1 << 31));
    }

    /// Send the batch and wait until the compositor took it.
    fn flush(self: Pilot) void {
        c.zwlr_virtual_pointer_v1_frame(self.ptr);
        _ = c.wl_display_roundtrip(self.display);
    }

    fn move(self: Pilot, x: u32, y: u32) void {
        c.zwlr_virtual_pointer_v1_motion_absolute(self.ptr, now(), x, y, self.ext_w, self.ext_h);
        self.flush();
    }

    fn button(self: Pilot, btn: u32, pressed: bool) void {
        const state: u32 = if (pressed) c.WL_POINTER_BUTTON_STATE_PRESSED else c.WL_POINTER_BUTTON_STATE_RELEASED;
        c.zwlr_virtual_pointer_v1_button(self.ptr, now(), btn, state);
        self.flush();
    }

    fn pause(ms: u32) void {
        _ = c.usleep(ms * 1000);
    }
};

fn fail(msg: []const u8) u8 {
    std.debug.print("wl-pointer: {s}\n", .{msg});
    return 1;
}

fn num(arg: ?[]const u8) !u32 {
    return std.fmt.parseInt(u32, arg orelse return error.MissingArgument, 10);
}

pub fn main(init: std.process.Init) !u8 {
    var arena: std.heap.ArenaAllocator = .init(std.heap.c_allocator);
    defer arena.deinit();
    const raw = try init.minimal.args.toSlice(arena.allocator());
    var args: std.ArrayList([]const u8) = .empty;
    for (raw[1..]) |a| try args.append(arena.allocator(), a);

    var ext_w: u32 = 1920;
    var ext_h: u32 = 1080;
    var i: usize = 0;
    if (args.items.len >= 2 and std.mem.eql(u8, args.items[0], "--extent")) {
        const x = std.mem.indexOfScalar(u8, args.items[1], 'x') orelse return fail("--extent WxH");
        ext_w = std.fmt.parseInt(u32, args.items[1][0..x], 10) catch return fail("--extent WxH");
        ext_h = std.fmt.parseInt(u32, args.items[1][x + 1 ..], 10) catch return fail("--extent WxH");
        i = 2;
    }
    if (i >= args.items.len) return fail("no command (move, press, release, drag, sleep)");

    const conn = wl.Connection.connect(std.heap.c_allocator, null) catch return fail("no Wayland compositor on $WAYLAND_DISPLAY");
    defer conn.deinit();
    const mgr_g = conn.find("zwlr_virtual_pointer_manager_v1") orelse return fail("the compositor has no zwlr_virtual_pointer_manager_v1");
    const seat_g = conn.find("wl_seat") orelse return fail("the compositor has no wl_seat");
    const mgr = try conn.bind(c.zwlr_virtual_pointer_manager_v1, &c.zwlr_virtual_pointer_manager_v1_interface, mgr_g, 1);
    const seat = try conn.bind(c.wl_seat, &c.wl_seat_interface, seat_g, 1);
    const ptr = c.zwlr_virtual_pointer_manager_v1_create_virtual_pointer(mgr, seat) orelse return fail("cannot create the virtual pointer");
    _ = c.wl_display_roundtrip(conn.display);
    const p: Pilot = .{ .display = conn.display, .ptr = ptr, .ext_w = ext_w, .ext_h = ext_h };

    const a = args.items;
    while (i < a.len) {
        const cmd = a[i];
        i += 1;
        if (std.mem.eql(u8, cmd, "move")) {
            p.move(try num(if (i < a.len) a[i] else null), try num(if (i + 1 < a.len) a[i + 1] else null));
            i += 2;
        } else if (std.mem.eql(u8, cmd, "press") or std.mem.eql(u8, cmd, "release")) {
            var btn: u32 = 272;
            if (i < a.len) if (std.fmt.parseInt(u32, a[i], 10)) |b| {
                btn = b;
                i += 1;
            } else |_| {};
            p.button(btn, std.mem.eql(u8, cmd, "press"));
        } else if (std.mem.eql(u8, cmd, "sleep")) {
            Pilot.pause(try num(if (i < a.len) a[i] else null));
            i += 1;
        } else if (std.mem.eql(u8, cmd, "drag")) {
            if (i + 4 > a.len) return fail("drag X0 Y0 X1 Y1 [STEPS]");
            const x0 = try num(a[i]);
            const y0 = try num(a[i + 1]);
            const x1 = try num(a[i + 2]);
            const y1 = try num(a[i + 3]);
            i += 4;
            var steps: u32 = 8;
            if (i < a.len) if (std.fmt.parseInt(u32, a[i], 10)) |n| {
                steps = n;
                i += 1;
            } else |_| {};
            p.move(x0, y0);
            Pilot.pause(30);
            p.button(272, true);
            for (1..steps + 1) |k| {
                const f: i64 = @intCast(k);
                const n: i64 = steps;
                const x: i64 = @as(i64, x0) + @divTrunc((@as(i64, x1) - x0) * f, n);
                const y: i64 = @as(i64, y0) + @divTrunc((@as(i64, y1) - y0) * f, n);
                Pilot.pause(20);
                p.move(@intCast(x), @intCast(y));
            }
            Pilot.pause(30);
            p.button(272, false);
        } else return fail("unknown command (move, press, release, drag, sleep)");
    }
    c.zwlr_virtual_pointer_v1_destroy(ptr);
    _ = c.wl_display_roundtrip(conn.display);
    return 0;
}
