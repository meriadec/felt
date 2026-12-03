//! Hand-off between a running editor and a later `felt --capture` call. The
//! editor publishes its window and its state in the root property
//! `_FELT_EDITOR`; the client reads it and either sends the editor the
//! client message `_FELT_CAPTURE` and exits, or runs a picker of its own.
//!
//! States: `visible` (shown), `armed` (hidden, waiting for the capture that
//! will pick), `busy` (running the picker, or hiding for it). An X11 session
//! serves only an armed editor and the editor publishes nothing else there
//! (the behaviour before Wayland support); a Wayland session also serves a
//! visible one (the first request hides it, the next picks), and `busy` tells
//! a client to leave the picker alone.
const std = @import("std");
const xlib = @import("xlib.zig");

const c = xlib.c;
const xa_cardinal = 6;

pub const State = enum(u32) { visible = 1, armed = 2, busy = 3 };

pub const Published = struct { win: c.Window, state: State };

/// What a `felt --capture` client does.
pub const Action = enum {
    /// A request was (or is to be) sent to the editor: exit 0.
    send,
    /// The editor is running a picker: exit 0, change nothing.
    busy,
    /// No editor to serve: pick on our own.
    picker,
};

/// The state to publish for `state`: null clears the property (an X11 session
/// only ever shows `armed`).
pub fn published(wayland: bool, state: State) ?State {
    return if (wayland or state == .armed) state else null;
}

/// What a client does about the editor `p` (a live one, or null).
pub fn action(wayland: bool, p: ?Published) Action {
    const e = p orelse return .picker;
    return switch (e.state) {
        .armed => .send,
        .visible => if (wayland) .send else .picker,
        .busy => if (wayland) .busy else .picker,
    };
}

/// A published editor counts only while its window exists.
fn live(p: ?Published, window_exists: bool) ?Published {
    return if (window_exists) p else null;
}

fn decode(values: []const c_ulong) ?Published {
    if (values.len != 2) return null;
    const state = std.enums.fromInt(State, values[1]) orelse return null;
    return .{ .win = values[0], .state = state };
}

fn encode(win: c.Window, state: State) [2]c_ulong {
    return .{ win, @backingInt(state) };
}

var last_error: c_int = 0;

fn recordError(_: ?*c.Display, event: [*c]c.XErrorEvent) callconv(.c) c_int {
    if (event != null) last_error = event.*.error_code;
    return 0;
}

fn prop(dpy: *c.Display) c.Atom {
    return c.XInternAtom(dpy, "_FELT_EDITOR", c.False);
}

/// The published editor, if its window still exists; a stale property (the
/// editor died) is removed.
pub fn read(dpy: *c.Display, root: c.Window) ?Published {
    var actual: c.Atom = 0;
    var fmt: c_int = 0;
    var n: c_ulong = 0;
    var after: c_ulong = 0;
    var data: [*c]u8 = null;
    if (c.XGetWindowProperty(dpy, root, prop(dpy), 0, 2, c.False, xa_cardinal, &actual, &fmt, &n, &after, &data) != c.Success) return null;
    defer if (data != null) {
        _ = c.XFree(data);
    };
    if (data == null or fmt != 32) return null;
    const values: [*]const c_ulong = @ptrCast(@alignCast(data));
    const p = decode(values[0..n]) orelse return null;

    _ = c.XSync(dpy, c.False);
    const previous = c.XSetErrorHandler(recordError);
    defer _ = c.XSetErrorHandler(previous);
    last_error = 0;
    var attrs: c.XWindowAttributes = undefined;
    _ = c.XGetWindowAttributes(dpy, p.win, &attrs);
    _ = c.XSync(dpy, c.False);
    const found = live(p, last_error == 0);
    if (found == null) {
        _ = c.XDeleteProperty(dpy, root, prop(dpy));
        _ = c.XFlush(dpy);
    }
    return found;
}

/// The editor's side: publishes its state, clears it on exit.
pub const Publisher = struct {
    dpy: *c.Display,
    root: c.Window,
    win: c.Window,
    wayland: bool,
    /// False for an editor that found another one alive: it publishes nothing
    /// and must not clear the other's property.
    enabled: bool = true,

    pub fn set(self: Publisher, state: State) void {
        if (!self.enabled) return;
        if (published(self.wayland, state)) |s| {
            const v = encode(self.win, s);
            _ = c.XChangeProperty(self.dpy, self.root, prop(self.dpy), xa_cardinal, 32, c.PropModeReplace, @ptrCast(&v), 2);
            _ = c.XFlush(self.dpy);
        } else self.clear();
    }

    pub fn clear(self: Publisher) void {
        if (!self.enabled) return;
        _ = c.XDeleteProperty(self.dpy, self.root, prop(self.dpy));
        _ = c.XFlush(self.dpy);
    }
};

/// True if `ev` is the capture request sent by `handOff`.
pub fn isRequest(dpy: *c.Display, ev: *const c.XClientMessageEvent) bool {
    return ev.message_type == c.XInternAtom(dpy, "_FELT_CAPTURE", c.False);
}

/// The client's side: look for an editor to serve and send it the request.
/// `.picker` also when no X display answers (the caller decides what that means).
pub fn handOff(wayland: bool) Action {
    const dpy = c.XOpenDisplay(null) orelse return .picker;
    defer _ = c.XCloseDisplay(dpy);
    const root = c.XRootWindow(dpy, c.XDefaultScreen(dpy));
    const p = read(dpy, root);
    const act = action(wayland, p);
    if (act != .send) return act;

    _ = c.XSync(dpy, c.False);
    const previous = c.XSetErrorHandler(recordError);
    defer _ = c.XSetErrorHandler(previous);
    last_error = 0;
    var event = std.mem.zeroes(c.XEvent);
    event.xclient.type = c.ClientMessage;
    event.xclient.send_event = c.True;
    event.xclient.display = dpy;
    event.xclient.window = p.?.win;
    event.xclient.message_type = c.XInternAtom(dpy, "_FELT_CAPTURE", c.False);
    event.xclient.format = 32;
    _ = c.XSendEvent(dpy, p.?.win, c.False, c.NoEventMask, &event);
    _ = c.XSync(dpy, c.False);
    return if (last_error == 0) .send else .picker;
}

test "an X11 session publishes only armed, a Wayland one every state" {
    try std.testing.expectEqual(@as(?State, .armed), published(false, .armed));
    try std.testing.expectEqual(@as(?State, null), published(false, .visible));
    try std.testing.expectEqual(@as(?State, null), published(false, .busy));
    for ([_]State{ .visible, .armed, .busy }) |s| try std.testing.expectEqual(@as(?State, s), published(true, s));
}

test "a client serves what the session serves" {
    const w: c.Window = 7;
    // X11: only an armed editor.
    try std.testing.expectEqual(Action.send, action(false, .{ .win = w, .state = .armed }));
    try std.testing.expectEqual(Action.picker, action(false, .{ .win = w, .state = .visible }));
    try std.testing.expectEqual(Action.picker, action(false, null));
    // Wayland: visible and armed are served, busy is left alone, none picks.
    try std.testing.expectEqual(Action.send, action(true, .{ .win = w, .state = .visible }));
    try std.testing.expectEqual(Action.send, action(true, .{ .win = w, .state = .armed }));
    try std.testing.expectEqual(Action.busy, action(true, .{ .win = w, .state = .busy }));
    try std.testing.expectEqual(Action.picker, action(true, null));
}

test "the property of a dead window is no editor, and is replaced by the next one" {
    const p: Published = .{ .win = 7, .state = .armed };
    try std.testing.expectEqual(@as(?Published, p), live(p, true));
    try std.testing.expectEqual(@as(?Published, null), live(p, false));
    try std.testing.expectEqual(Action.picker, action(true, live(p, false)));
}

test "the published value round-trips, and nonsense is no editor" {
    const v = encode(42, .busy);
    const p = decode(&v).?;
    try std.testing.expectEqual(@as(c.Window, 42), p.win);
    try std.testing.expectEqual(State.busy, p.state);
    try std.testing.expectEqual(@as(?Published, null), decode(&.{ 42, 9 })); // unknown state
    try std.testing.expectEqual(@as(?Published, null), decode(&.{42})); // the old one-word property
    try std.testing.expectEqual(@as(?Published, null), decode(&.{}));
}
