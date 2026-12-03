//! Test spectator for the headless sway: a full-output layer-shell overlay that
//! takes the pointer and the keyboard and prints, on stderr, what it receives
//! (`output NAME X,Y WxH native WxH` and `layout S=.. composite WxH` for the screens, `ready`, `enter X Y`, `motion X Y`, `button BTN press|release X Y`,
//! `key CODE press|release`, `keymap closed`), one per line. It is the "client
//! that sees" the virtual pointer and wtype; it runs until it is killed.
//! Never installed.
const std = @import("std");
const wl = @import("wl");

const c = wl.c;

const State = struct {
    compositor: *c.wl_compositor,
    shm: *c.wl_shm,
    surface: *c.wl_surface,
    configured: bool = false,
};

var st: State = undefined;
var last: [2]i32 = .{ 0, 0 };

fn log(comptime fmt: []const u8, args: anytype) void {
    std.debug.print(fmt ++ "\n", args);
}

fn onEvent(_: ?*anyopaque, ev: wl.input.Event) void {
    switch (ev) {
        .enter => |p| {
            last = p;
            log("enter {d} {d}", .{ p[0], p[1] });
        },
        .leave => log("leave", .{}),
        .motion => |p| {
            last = p;
            log("motion {d} {d}", .{ p[0], p[1] });
        },
        .button => |b| log("button {d} {s} {d} {d}", .{ b.code, if (b.pressed) "press" else "release", last[0], last[1] }),
        .key => |k| log("key {d} {s}", .{ k.code, if (k.pressed) "press" else "release" }),
        .keyboard_enter => log("keyboard enter", .{}),
        .keymap_closed => log("keymap closed", .{}),
    }
}

// Layer surface: fill the configured size with a flat colour and map.
fn onConfigure(_: ?*anyopaque, ls: ?*c.zwlr_layer_surface_v1, serial: u32, w: u32, h: u32) callconv(.c) void {
    c.zwlr_layer_surface_v1_ack_configure(ls, serial);
    const stride: i32 = @intCast(w * 4);
    const size: usize = @as(usize, w) * h * 4;
    const map = wl.shm.Mapping.create("felt-watch", size) catch {
        log("memfd failed", .{});
        return;
    };
    defer map.deinit();
    const pixels: [*]u32 = @ptrCast(@alignCast(map.mem));
    @memset(pixels[0 .. size / 4], 0xFF303030);
    const pool = c.wl_shm_create_pool(st.shm, map.fd, @intCast(size));
    const buf = c.wl_shm_pool_create_buffer(pool, 0, @intCast(w), @intCast(h), stride, c.WL_SHM_FORMAT_ARGB8888);
    c.wl_shm_pool_destroy(pool);
    c.wl_surface_attach(st.surface, buf, 0, 0);
    c.wl_surface_damage_buffer(st.surface, 0, 0, @intCast(w), @intCast(h));
    c.wl_surface_commit(st.surface);
    st.configured = true;
}
fn onClosed(_: ?*anyopaque, _: ?*c.zwlr_layer_surface_v1) callconv(.c) void {
    log("closed", .{});
    std.process.exit(1);
}

var layer_listener: c.zwlr_layer_surface_v1_listener = .{ .configure = onConfigure, .closed = onClosed };

fn fail(msg: []const u8) u8 {
    std.debug.print("wl-watch: {s}\n", .{msg});
    return 1;
}

pub fn main() !u8 {
    const conn = wl.Connection.connect(std.heap.c_allocator, null) catch return fail("no Wayland compositor on $WAYLAND_DISPLAY");
    defer conn.deinit();
    const comp_g = conn.find("wl_compositor") orelse return fail("no wl_compositor");
    const shm_g = conn.find("wl_shm") orelse return fail("no wl_shm");
    const shell_g = conn.find("zwlr_layer_shell_v1") orelse return fail("no zwlr_layer_shell_v1");
    const shell = try conn.bind(c.zwlr_layer_shell_v1, &c.zwlr_layer_shell_v1_interface, shell_g, 1);
    st = .{
        .compositor = try conn.bind(c.wl_compositor, &c.wl_compositor_interface, comp_g, 4),
        .shm = try conn.bind(c.wl_shm, &c.wl_shm_interface, shm_g, 1),
        .surface = undefined,
    };
    const input = wl.input.Input.create(std.heap.c_allocator, conn, .{ .ctx = null, .on_event = onEvent }) catch return fail("no usable wl_seat");
    defer input.destroy();
    st.surface = c.wl_compositor_create_surface(st.compositor) orelse return fail("no surface");
    const ls = c.zwlr_layer_shell_v1_get_layer_surface(shell, st.surface, null, c.ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY, "felt-watch") orelse return fail("no layer surface");
    _ = c.zwlr_layer_surface_v1_add_listener(ls, &layer_listener, null);
    c.zwlr_layer_surface_v1_set_anchor(ls, c.ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP | c.ZWLR_LAYER_SURFACE_V1_ANCHOR_BOTTOM | c.ZWLR_LAYER_SURFACE_V1_ANCHOR_LEFT | c.ZWLR_LAYER_SURFACE_V1_ANCHOR_RIGHT);
    c.zwlr_layer_surface_v1_set_exclusive_zone(ls, -1);
    c.zwlr_layer_surface_v1_set_keyboard_interactivity(ls, c.ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_EXCLUSIVE);
    c.wl_surface_commit(st.surface);
    while (!st.configured) if (c.wl_display_dispatch(conn.display) < 0) return fail("lost the compositor");
    _ = c.wl_display_roundtrip(conn.display);
    var outs = try wl.outputs.collect(std.heap.c_allocator, conn);
    defer outs.deinit();
    var geoms: [16]wl.outputs.Geom = undefined;
    const layout = wl.outputs.Layout.init(outs.geoms(&geoms));
    for (outs.items) |it| log("output {s} {d},{d} {d}x{d} native {d}x{d}", .{ it.name, it.geom.x, it.geom.y, it.geom.w, it.geom.h, it.geom.pw, it.geom.ph });
    log("layout S={d:.3} composite {d}x{d}", .{ layout.s, layout.size()[0], layout.size()[1] });
    log("ready", .{});
    while (c.wl_display_dispatch(conn.display) >= 0) {}
    return 0;
}
