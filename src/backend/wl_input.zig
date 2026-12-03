//! Wayland seat input for the picker: pointer and keyboard follow the seat's
//! capabilities as they come and go (a headless seat starts with none), and
//! reach the sink as `Event`s. Keys are evdev codes, never keymap-dependent;
//! the keymap fd the compositor sends is always closed, never read.
const std = @import("std");
const wl = @import("wl.zig");

const c = wl.c;

pub const key_esc = 1;
pub const key_tab = 15;
pub const key_enter = 28;

pub const Key = enum { escape, tab, enter, other };

/// The picker's keys by evdev code (<linux/input-event-codes.h>).
pub fn keyOf(code: u32) Key {
    return switch (code) {
        key_esc => .escape,
        key_tab => .tab,
        key_enter => .enter,
        else => .other,
    };
}

/// Pointer positions are surface-local logical px, fractional, and may lie
/// outside the surface during an implicit grab (a drag that left it).
pub const Event = union(enum) {
    /// `serial` is the one a cursor shape request needs.
    enter: struct { surface: ?*c.wl_surface, serial: u32, x: f64, y: f64 },
    leave,
    motion: struct { x: f64, y: f64 },
    button: struct { code: u32, pressed: bool, x: f64, y: f64 },
    key: struct { code: u32, pressed: bool },
    keyboard_enter,
    /// The compositor sent a keymap and the fd was closed.
    keymap_closed,
};

pub const Sink = struct {
    ctx: ?*anyopaque,
    on_event: *const fn (ctx: ?*anyopaque, ev: Event) void,
};

/// What to do with the seat's devices when its capabilities change.
pub const CapsAction = struct {
    get_pointer: bool,
    drop_pointer: bool,
    get_keyboard: bool,
    drop_keyboard: bool,
};

pub fn capsAction(have_pointer: bool, have_keyboard: bool, caps: u32) CapsAction {
    const p = caps & c.WL_SEAT_CAPABILITY_POINTER != 0;
    const k = caps & c.WL_SEAT_CAPABILITY_KEYBOARD != 0;
    return .{ .get_pointer = p and !have_pointer, .drop_pointer = !p and have_pointer, .get_keyboard = k and !have_keyboard, .drop_keyboard = !k and have_keyboard };
}

pub const Input = struct {
    gpa: std.mem.Allocator,
    seat: *c.wl_seat,
    sink: Sink,
    pointer: ?*c.wl_pointer = null,
    keyboard: ?*c.wl_keyboard = null,
    x: f64 = 0,
    y: f64 = 0,
    keymaps_closed: u32 = 0,

    pub fn create(gpa: std.mem.Allocator, conn: *const wl.Connection, sink: Sink) !*Input {
        const g = conn.find("wl_seat") orelse return error.MissingGlobal;
        // Version 5 is the first with wl_seat/pointer/keyboard release.
        if (g.version < 5) return error.SeatTooOld;
        const self = try gpa.create(Input);
        errdefer gpa.destroy(self);
        self.* = .{ .gpa = gpa, .seat = try conn.bind(c.wl_seat, &c.wl_seat_interface, g, 5), .sink = sink };
        _ = c.wl_seat_add_listener(self.seat, &seat_listener, self);
        return self;
    }

    pub fn destroy(self: *Input) void {
        self.dropPointer();
        self.dropKeyboard();
        c.wl_seat_release(self.seat);
        self.gpa.destroy(self);
    }

    fn dropPointer(self: *Input) void {
        if (self.pointer) |p| c.wl_pointer_release(p);
        self.pointer = null;
    }

    fn dropKeyboard(self: *Input) void {
        if (self.keyboard) |k| c.wl_keyboard_release(k);
        self.keyboard = null;
    }

    fn emit(self: *Input, ev: Event) void {
        self.sink.on_event(self.sink.ctx, ev);
    }
};

fn self_of(data: ?*anyopaque) *Input {
    return @ptrCast(@alignCast(data.?));
}

fn px(f: c.wl_fixed_t) f64 {
    return @as(f64, @floatFromInt(f)) / 256.0;
}

fn onCaps(data: ?*anyopaque, _: ?*c.wl_seat, caps: u32) callconv(.c) void {
    const self = self_of(data);
    const a = capsAction(self.pointer != null, self.keyboard != null, caps);
    if (a.drop_pointer) self.dropPointer();
    if (a.drop_keyboard) self.dropKeyboard();
    if (a.get_pointer) {
        self.pointer = c.wl_seat_get_pointer(self.seat);
        if (self.pointer) |p| _ = c.wl_pointer_add_listener(p, &pointer_listener, self);
    }
    if (a.get_keyboard) {
        self.keyboard = c.wl_seat_get_keyboard(self.seat);
        if (self.keyboard) |k| _ = c.wl_keyboard_add_listener(k, &keyboard_listener, self);
    }
}

fn onName(_: ?*anyopaque, _: ?*c.wl_seat, _: [*c]const u8) callconv(.c) void {}

const seat_listener: c.wl_seat_listener = .{ .capabilities = onCaps, .name = onName };

fn onEnter(data: ?*anyopaque, _: ?*c.wl_pointer, serial: u32, surface: ?*c.wl_surface, x: c.wl_fixed_t, y: c.wl_fixed_t) callconv(.c) void {
    const self = self_of(data);
    self.x = px(x);
    self.y = px(y);
    self.emit(.{ .enter = .{ .surface = surface, .serial = serial, .x = self.x, .y = self.y } });
}

fn onLeave(data: ?*anyopaque, _: ?*c.wl_pointer, _: u32, _: ?*c.wl_surface) callconv(.c) void {
    self_of(data).emit(.leave);
}

fn onMotion(data: ?*anyopaque, _: ?*c.wl_pointer, _: u32, x: c.wl_fixed_t, y: c.wl_fixed_t) callconv(.c) void {
    const self = self_of(data);
    self.x = px(x);
    self.y = px(y);
    self.emit(.{ .motion = .{ .x = self.x, .y = self.y } });
}

fn onButton(data: ?*anyopaque, _: ?*c.wl_pointer, _: u32, _: u32, button: u32, state: u32) callconv(.c) void {
    const self = self_of(data);
    self.emit(.{ .button = .{ .code = button, .pressed = state == c.WL_POINTER_BUTTON_STATE_PRESSED, .x = self.x, .y = self.y } });
}

fn onAxis(_: ?*anyopaque, _: ?*c.wl_pointer, _: u32, _: u32, _: c.wl_fixed_t) callconv(.c) void {}
fn onFrame(_: ?*anyopaque, _: ?*c.wl_pointer) callconv(.c) void {}
fn onAxisSource(_: ?*anyopaque, _: ?*c.wl_pointer, _: u32) callconv(.c) void {}
fn onAxisStop(_: ?*anyopaque, _: ?*c.wl_pointer, _: u32, _: u32) callconv(.c) void {}
fn onAxisDiscrete(_: ?*anyopaque, _: ?*c.wl_pointer, _: u32, _: i32) callconv(.c) void {}

const pointer_listener: c.wl_pointer_listener = .{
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

/// Keys are read as evdev codes: the keymap is never parsed, only closed (the
/// compositor hands a new fd on every change; keeping them leaks descriptors).
fn onKeymap(data: ?*anyopaque, _: ?*c.wl_keyboard, _: u32, fd: i32, _: u32) callconv(.c) void {
    _ = c.close(fd);
    const self = self_of(data);
    self.keymaps_closed += 1;
    self.emit(.keymap_closed);
}

fn onKbEnter(data: ?*anyopaque, _: ?*c.wl_keyboard, _: u32, _: ?*c.wl_surface, _: [*c]c.wl_array) callconv(.c) void {
    self_of(data).emit(.keyboard_enter);
}

fn onKbLeave(_: ?*anyopaque, _: ?*c.wl_keyboard, _: u32, _: ?*c.wl_surface) callconv(.c) void {}

fn onKey(data: ?*anyopaque, _: ?*c.wl_keyboard, _: u32, _: u32, key: u32, state: u32) callconv(.c) void {
    self_of(data).emit(.{ .key = .{ .code = key, .pressed = state == c.WL_KEYBOARD_KEY_STATE_PRESSED } });
}

fn onModifiers(_: ?*anyopaque, _: ?*c.wl_keyboard, _: u32, _: u32, _: u32, _: u32, _: u32) callconv(.c) void {}
fn onRepeat(_: ?*anyopaque, _: ?*c.wl_keyboard, _: i32, _: i32) callconv(.c) void {}

const keyboard_listener: c.wl_keyboard_listener = .{
    .keymap = onKeymap,
    .enter = onKbEnter,
    .leave = onKbLeave,
    .key = onKey,
    .modifiers = onModifiers,
    .repeat_info = onRepeat,
};

const t = std.testing;

test "Esc and Tab are recognised by evdev code" {
    try t.expectEqual(Key.escape, keyOf(1));
    try t.expectEqual(Key.tab, keyOf(15));
    try t.expectEqual(Key.enter, keyOf(28));
    try t.expectEqual(Key.other, keyOf(30)); // KEY_A
    try t.expectEqual(Key.other, keyOf(0));
}

const Recorder = struct {
    events: [8]Event = undefined,
    n: usize = 0,
    fn sink(self: *Recorder) Sink {
        return .{ .ctx = self, .on_event = on };
    }
    fn on(ctx: ?*anyopaque, ev: Event) void {
        const self: *Recorder = @ptrCast(@alignCast(ctx.?));
        self.events[self.n] = ev;
        self.n += 1;
    }
};

test "a key reaches the sink as its evdev code, whatever the keymap" {
    var rec: Recorder = .{};
    var inp: Input = .{ .gpa = t.allocator, .seat = undefined, .sink = rec.sink() };
    // Keymap format and size are arbitrary: they never influence the code.
    var fds: [2]c_int = undefined;
    try t.expectEqual(@as(c_int, 0), c.pipe(&fds));
    defer _ = c.close(fds[1]);
    onKeymap(&inp, null, 1, fds[0], 4096);
    onKey(&inp, null, 7, 100, key_esc, c.WL_KEYBOARD_KEY_STATE_PRESSED);
    onKey(&inp, null, 8, 101, key_tab, c.WL_KEYBOARD_KEY_STATE_RELEASED);
    try t.expectEqual(@as(usize, 3), rec.n);
    try t.expectEqual(Key.escape, keyOf(rec.events[1].key.code));
    try t.expect(rec.events[1].key.pressed);
    try t.expectEqual(Key.tab, keyOf(rec.events[2].key.code));
    try t.expect(!rec.events[2].key.pressed);
}

test "every keymap fd received is closed" {
    var rec: Recorder = .{};
    var inp: Input = .{ .gpa = t.allocator, .seat = undefined, .sink = rec.sink() };
    var fds: [2]c_int = undefined;
    try t.expectEqual(@as(c_int, 0), c.pipe(&fds));
    defer _ = c.close(fds[1]);
    const fd = fds[0];
    try t.expect(c.fcntl(fd, c.F_GETFD) >= 0);
    onKeymap(&inp, null, 1, fd, 10);
    try t.expectEqual(@as(c_int, -1), c.fcntl(fd, c.F_GETFD)); // EBADF: closed
    // Two more, as on a layout change: all closed, all counted.
    for (0..2) |_| {
        var more: [2]c_int = undefined;
        try t.expectEqual(@as(c_int, 0), c.pipe(&more));
        defer _ = c.close(more[1]);
        onKeymap(&inp, null, 1, more[0], 10);
        try t.expectEqual(@as(c_int, -1), c.fcntl(more[0], c.F_GETFD));
    }
    try t.expectEqual(@as(u32, 3), inp.keymaps_closed);
    try t.expectEqual(@as(Event, .keymap_closed), rec.events[0]);
}

test "pointer positions are exact, with the surface and serial of an enter" {
    var rec: Recorder = .{};
    var inp: Input = .{ .gpa = t.allocator, .seat = undefined, .sink = rec.sink() };
    onEnter(&inp, null, 77, null, -3 * 256, 5 * 256 + 64);
    try t.expectEqual(@as(u32, 77), rec.events[0].enter.serial);
    try t.expectEqual(@as(f64, -3), rec.events[0].enter.x); // outside, as during a grab
    try t.expectEqual(@as(f64, 5.25), rec.events[0].enter.y);
    onMotion(&inp, null, 0, 400 * 256 + 128, 300 * 256);
    try t.expectEqual(@as(f64, 400.5), rec.events[1].motion.x);
    onButton(&inp, null, 0, 0, 272, c.WL_POINTER_BUTTON_STATE_PRESSED);
    try t.expect(rec.events[2].button.pressed);
    try t.expectEqual(@as(u32, 272), rec.events[2].button.code);
    try t.expectEqual(@as(f64, 300), rec.events[2].button.y); // where the pointer was
}

test "the seat's devices follow its capabilities, including losing them" {
    const P = c.WL_SEAT_CAPABILITY_POINTER;
    const K = c.WL_SEAT_CAPABILITY_KEYBOARD;
    // A headless seat starts empty: nothing to get, nothing to drop.
    try t.expectEqual(CapsAction{ .get_pointer = false, .drop_pointer = false, .get_keyboard = false, .drop_keyboard = false }, capsAction(false, false, 0));
    // Devices appear.
    try t.expectEqual(CapsAction{ .get_pointer = true, .drop_pointer = false, .get_keyboard = true, .drop_keyboard = false }, capsAction(false, false, P | K));
    // Already held: no second one.
    try t.expectEqual(CapsAction{ .get_pointer = false, .drop_pointer = false, .get_keyboard = false, .drop_keyboard = false }, capsAction(true, true, P | K));
    // The keyboard is unplugged: released, the pointer kept.
    try t.expectEqual(CapsAction{ .get_pointer = false, .drop_pointer = false, .get_keyboard = false, .drop_keyboard = true }, capsAction(true, true, P));
    // Plugged back in: a fresh one.
    try t.expectEqual(CapsAction{ .get_pointer = false, .drop_pointer = false, .get_keyboard = true, .drop_keyboard = false }, capsAction(true, false, P | K));
    // Everything lost.
    try t.expectEqual(CapsAction{ .get_pointer = false, .drop_pointer = true, .get_keyboard = false, .drop_keyboard = true }, capsAction(true, true, 0));
}
