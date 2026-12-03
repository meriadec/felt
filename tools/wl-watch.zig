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
    seat: *c.wl_seat,
    surface: *c.wl_surface,
    pointer: ?*c.wl_pointer = null,
    keyboard: ?*c.wl_keyboard = null,
    configured: bool = false,
    x: i32 = 0,
    y: i32 = 0,
};

var st: State = undefined;

fn log(comptime fmt: []const u8, args: anytype) void {
    std.debug.print(fmt ++ "\n", args);
}

fn px(f: c.wl_fixed_t) i32 {
    return f >> 8;
}

// Pointer
fn onEnter(_: ?*anyopaque, _: ?*c.wl_pointer, _: u32, _: ?*c.wl_surface, x: c.wl_fixed_t, y: c.wl_fixed_t) callconv(.c) void {
    st.x = px(x);
    st.y = px(y);
    log("enter {d} {d}", .{ st.x, st.y });
}
fn onLeave(_: ?*anyopaque, _: ?*c.wl_pointer, _: u32, _: ?*c.wl_surface) callconv(.c) void {
    log("leave", .{});
}
fn onMotion(_: ?*anyopaque, _: ?*c.wl_pointer, _: u32, x: c.wl_fixed_t, y: c.wl_fixed_t) callconv(.c) void {
    st.x = px(x);
    st.y = px(y);
    log("motion {d} {d}", .{ st.x, st.y });
}
fn onButton(_: ?*anyopaque, _: ?*c.wl_pointer, _: u32, _: u32, button: u32, state: u32) callconv(.c) void {
    log("button {d} {s} {d} {d}", .{ button, if (state == c.WL_POINTER_BUTTON_STATE_PRESSED) "press" else "release", st.x, st.y });
}
fn onAxis(_: ?*anyopaque, _: ?*c.wl_pointer, _: u32, _: u32, _: c.wl_fixed_t) callconv(.c) void {}
fn onFrame(_: ?*anyopaque, _: ?*c.wl_pointer) callconv(.c) void {}
fn onAxisSource(_: ?*anyopaque, _: ?*c.wl_pointer, _: u32) callconv(.c) void {}
fn onAxisStop(_: ?*anyopaque, _: ?*c.wl_pointer, _: u32, _: u32) callconv(.c) void {}
fn onAxisDiscrete(_: ?*anyopaque, _: ?*c.wl_pointer, _: u32, _: i32) callconv(.c) void {}

var pointer_listener: c.wl_pointer_listener = .{
    .enter = onEnter,
    .leave = onLeave,
    .motion = onMotion,
    .button = onButton,
    .axis = onAxis,
    .frame = onFrame,
    .axis_source = onAxisSource,
    .axis_stop = onAxisStop,
    .axis_discrete = onAxisDiscrete,
    .axis_value120 = null,
    .axis_relative_direction = null,
};

// Keyboard
fn onKeymap(_: ?*anyopaque, _: ?*c.wl_keyboard, _: u32, fd: i32, _: u32) callconv(.c) void {
    _ = c.close(fd);
    log("keymap closed", .{});
}
fn onKbEnter(_: ?*anyopaque, _: ?*c.wl_keyboard, _: u32, _: ?*c.wl_surface, _: [*c]c.wl_array) callconv(.c) void {
    log("keyboard enter", .{});
}
fn onKbLeave(_: ?*anyopaque, _: ?*c.wl_keyboard, _: u32, _: ?*c.wl_surface) callconv(.c) void {}
fn onKey(_: ?*anyopaque, _: ?*c.wl_keyboard, _: u32, _: u32, key: u32, state: u32) callconv(.c) void {
    log("key {d} {s}", .{ key, if (state == c.WL_KEYBOARD_KEY_STATE_PRESSED) "press" else "release" });
}
fn onModifiers(_: ?*anyopaque, _: ?*c.wl_keyboard, _: u32, _: u32, _: u32, _: u32, _: u32) callconv(.c) void {}
fn onRepeat(_: ?*anyopaque, _: ?*c.wl_keyboard, _: i32, _: i32) callconv(.c) void {}

var keyboard_listener: c.wl_keyboard_listener = .{
    .keymap = onKeymap,
    .enter = onKbEnter,
    .leave = onKbLeave,
    .key = onKey,
    .modifiers = onModifiers,
    .repeat_info = onRepeat,
};

// Seat: the capabilities come and go (a headless seat starts empty).
fn onCaps(_: ?*anyopaque, seat: ?*c.wl_seat, caps: u32) callconv(.c) void {
    if (caps & c.WL_SEAT_CAPABILITY_POINTER != 0 and st.pointer == null) {
        st.pointer = c.wl_seat_get_pointer(seat);
        _ = c.wl_pointer_add_listener(st.pointer, &pointer_listener, null);
    }
    if (caps & c.WL_SEAT_CAPABILITY_KEYBOARD != 0 and st.keyboard == null) {
        st.keyboard = c.wl_seat_get_keyboard(seat);
        _ = c.wl_keyboard_add_listener(st.keyboard, &keyboard_listener, null);
    }
}
fn onName(_: ?*anyopaque, _: ?*c.wl_seat, _: [*c]const u8) callconv(.c) void {}

var seat_listener: c.wl_seat_listener = .{ .capabilities = onCaps, .name = onName };

// Layer surface: fill the configured size with a flat colour and map.
fn onConfigure(_: ?*anyopaque, ls: ?*c.zwlr_layer_surface_v1, serial: u32, w: u32, h: u32) callconv(.c) void {
    c.zwlr_layer_surface_v1_ack_configure(ls, serial);
    const stride: i32 = @intCast(w * 4);
    const size: usize = @as(usize, w) * h * 4;
    const fd = c.memfd_create("felt-watch", c.MFD_CLOEXEC);
    if (fd < 0 or c.ftruncate(fd, @intCast(size)) != 0) {
        log("memfd failed", .{});
        return;
    }
    const mem = c.mmap(null, size, c.PROT_READ | c.PROT_WRITE, c.MAP_SHARED, fd, 0);
    if (mem == c.MAP_FAILED) {
        log("mmap failed", .{});
        return;
    }
    const pixels: [*]u32 = @ptrCast(@alignCast(mem.?));
    @memset(pixels[0 .. size / 4], 0xFF303030);
    const pool = c.wl_shm_create_pool(st.shm, fd, @intCast(size));
    const buf = c.wl_shm_pool_create_buffer(pool, 0, @intCast(w), @intCast(h), stride, c.WL_SHM_FORMAT_ARGB8888);
    c.wl_shm_pool_destroy(pool);
    _ = c.munmap(mem, size);
    _ = c.close(fd);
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
    const seat_g = conn.find("wl_seat") orelse return fail("no wl_seat");
    const shell_g = conn.find("zwlr_layer_shell_v1") orelse return fail("no zwlr_layer_shell_v1");
    const shell = try conn.bind(c.zwlr_layer_shell_v1, &c.zwlr_layer_shell_v1_interface, shell_g, 1);
    st = .{
        .compositor = try conn.bind(c.wl_compositor, &c.wl_compositor_interface, comp_g, 4),
        .shm = try conn.bind(c.wl_shm, &c.wl_shm_interface, shm_g, 1),
        .seat = try conn.bind(c.wl_seat, &c.wl_seat_interface, seat_g, 5),
        .surface = undefined,
    };
    _ = c.wl_seat_add_listener(st.seat, &seat_listener, null);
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
