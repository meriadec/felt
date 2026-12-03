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

/// A published editor counts only while its window exists and is a felt window: after a
/// SIGKILL the id may have been recycled for another client's window.
fn live(p: ?Published, window_exists: bool, class_is_felt: bool) ?Published {
    return if (window_exists and class_is_felt) p else null;
}

fn isFeltClass(dpy: *c.Display, win: c.Window) bool {
    var hint: c.XClassHint = .{ .res_name = null, .res_class = null };
    if (c.XGetClassHint(dpy, win, &hint) == 0) return false;
    defer {
        if (hint.res_name != null) _ = c.XFree(hint.res_name);
        if (hint.res_class != null) _ = c.XFree(hint.res_class);
    }
    return hint.res_class != null and std.mem.eql(u8, std.mem.span(hint.res_class), "felt");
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
    const exists = last_error == 0;
    const is_felt = exists and isFeltClass(dpy, p.win);
    _ = c.XSync(dpy, c.False);
    const found = live(p, exists and last_error == 0, is_felt);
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
        switch (update(self.enabled, self.wayland, self.win, state)) {
            .none => {},
            .write => |v| {
                _ = c.XChangeProperty(self.dpy, self.root, prop(self.dpy), xa_cardinal, 32, c.PropModeReplace, @ptrCast(&v), 2);
                _ = c.XFlush(self.dpy);
            },
            .clear => self.clear(),
        }
    }

    pub fn clear(self: Publisher) void {
        if (!self.enabled) return;
        _ = c.XDeleteProperty(self.dpy, self.root, prop(self.dpy));
        _ = c.XFlush(self.dpy);
    }
};

/// What a publisher does for a state: nothing (it serves nothing), write the value, or
/// remove the property.
const Update = union(enum) { none, write: [2]c_ulong, clear };

fn update(enabled: bool, wayland: bool, win: c.Window, state: State) Update {
    if (!enabled) return .none;
    const s = published(wayland, state) orelse return .clear;
    return .{ .write = encode(win, s) };
}

/// The editor's side of one capture, in the order that matters. `ops` has `publish(State)`,
/// `hide()`, `pick()` (adds the result or a toast), `show()` and `purge()`.
/// `busy` goes out before the hide (it sleeps 200 ms): a client that comes then leaves us alone.
/// The requests that reached the queue anyway (sent before `busy` was seen) are dropped last,
/// or they would hide the editor again right after the picker.
pub fn runCapture(ops: anytype) void {
    ops.publish(.busy);
    ops.hide();
    ops.pick();
    ops.show();
    ops.publish(.visible);
    ops.purge();
}

fn isRequestMessage(atom: c.Atom, ev: *const c.XEvent) bool {
    return ev.type == c.ClientMessage and ev.xclient.message_type == atom;
}

fn requestPredicate(_: ?*c.Display, ev: [*c]c.XEvent, arg: c.XPointer) callconv(.c) c_int {
    const atom: *const c.Atom = @ptrCast(@alignCast(arg));
    return @intFromBool(isRequestMessage(atom.*, ev));
}

/// Drop the capture requests already queued on this connection.
pub fn discardRequests(dpy: *c.Display) void {
    _ = c.XSync(dpy, c.False); // what the server already holds for us reaches the queue
    var atom = c.XInternAtom(dpy, "_FELT_CAPTURE", c.False);
    var ev: c.XEvent = undefined;
    while (c.XCheckIfEvent(dpy, &ev, requestPredicate, @ptrCast(&atom)) != 0) {}
}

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
    try std.testing.expectEqual(@as(?Published, p), live(p, true, true));
    try std.testing.expectEqual(@as(?Published, null), live(p, false, false));
    try std.testing.expectEqual(Action.picker, action(true, live(p, false, false)));
}

test "a recycled window id (another client's window) is no editor" {
    const p: Published = .{ .win = 7, .state = .visible };
    try std.testing.expectEqual(@as(?Published, null), live(p, true, false));
    try std.testing.expectEqual(Action.picker, action(true, live(p, true, false)));
}

test "a publisher writes, clears or does nothing" {
    const w: c.Window = 9;
    // An editor that found another one alive touches nothing, so it cannot clear the other's state.
    try std.testing.expectEqual(Update.none, update(false, true, w, .visible));
    try std.testing.expectEqual(Update.none, update(false, false, w, .armed));
    // X11: only armed is written; anything else removes the property.
    try std.testing.expectEqual(Update{ .write = .{ w, 2 } }, update(true, false, w, .armed));
    try std.testing.expectEqual(Update.clear, update(true, false, w, .visible));
    try std.testing.expectEqual(Update.clear, update(true, false, w, .busy));
    // Wayland: every state, with the window and the numbers other tools read (1 2 3).
    try std.testing.expectEqual(Update{ .write = .{ w, 1 } }, update(true, true, w, .visible));
    try std.testing.expectEqual(Update{ .write = .{ w, 2 } }, update(true, true, w, .armed));
    try std.testing.expectEqual(Update{ .write = .{ w, 3 } }, update(true, true, w, .busy));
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

test "a capture publishes busy before it hides, and drops stale requests after it is visible again" {
    const Rec = struct {
        log: [8][]const u8 = undefined,
        n: usize = 0,
        fn add(self: *@This(), what: []const u8) void {
            self.log[self.n] = what;
            self.n += 1;
        }
        fn publish(self: *@This(), st: State) void {
            self.add(switch (st) {
                .busy => "busy",
                .visible => "visible",
                .armed => "armed",
            });
        }
        fn hide(self: *@This()) void {
            self.add("hide");
        }
        fn pick(self: *@This()) void {
            self.add("pick");
        }
        fn show(self: *@This()) void {
            self.add("show");
        }
        fn purge(self: *@This()) void {
            self.add("purge");
        }
    };
    var r: Rec = .{};
    runCapture(&r);
    const want = [_][]const u8{ "busy", "hide", "pick", "show", "visible", "purge" };
    try std.testing.expectEqual(want.len, r.n);
    for (want, r.log[0..r.n]) |w, got| try std.testing.expectEqualStrings(w, got);
}

test "only the capture request is dropped from the queue" {
    var ev = std.mem.zeroes(c.XEvent);
    ev.type = c.ClientMessage;
    ev.xclient.message_type = 77;
    try std.testing.expect(isRequestMessage(77, &ev));
    try std.testing.expect(!isRequestMessage(78, &ev)); // another message (WM_DELETE_WINDOW...)
    ev.type = c.KeyPress;
    try std.testing.expect(!isRequestMessage(77, &ev));
}
