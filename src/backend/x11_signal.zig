//! Hand-off between a running editor and a later `felt --capture` call. An
//! editor that hid itself for a capture (plus button or first Print press) is
//! "armed": it publishes its window id in the root property `_FELT_ARMED`.
//! A new `felt --capture` finds it, sends it the client message
//! `_FELT_CAPTURE` and exits, so the armed editor runs the picker and adds
//! the screenshot to its session instead of a second editor starting.
const std = @import("std");
const xlib = @import("xlib.zig");

const c = xlib.c;
const xa_cardinal = 6;

var last_error: c_int = 0;

fn recordError(_: ?*c.Display, event: [*c]c.XErrorEvent) callconv(.c) c_int {
    if (event != null) last_error = event.*.error_code;
    return 0;
}

/// Publish `win` as the armed editor.
pub fn arm(dpy: *c.Display, root: c.Window, win: c.Window) void {
    const prop = c.XInternAtom(dpy, "_FELT_ARMED", c.False);
    const id: c_ulong = win;
    _ = c.XChangeProperty(dpy, root, prop, xa_cardinal, 32, c.PropModeReplace, @ptrCast(&id), 1);
    _ = c.XFlush(dpy);
}

/// The editor is no longer armed.
pub fn disarm(dpy: *c.Display, root: c.Window) void {
    _ = c.XDeleteProperty(dpy, root, c.XInternAtom(dpy, "_FELT_ARMED", c.False));
    _ = c.XFlush(dpy);
}

/// True if `ev` is the capture request sent by `sendToArmed`.
pub fn isRequest(dpy: *c.Display, ev: *const c.XClientMessageEvent) bool {
    return ev.message_type == c.XInternAtom(dpy, "_FELT_CAPTURE", c.False);
}

/// Ask the armed editor, if there is a live one, to capture. True if sent.
/// A stale property (the editor died) is cleaned up and gives false.
pub fn sendToArmed() bool {
    const dpy = c.XOpenDisplay(null) orelse return false;
    defer _ = c.XCloseDisplay(dpy);
    const root = c.XRootWindow(dpy, c.XDefaultScreen(dpy));
    const prop = c.XInternAtom(dpy, "_FELT_ARMED", c.False);
    var actual: c.Atom = 0;
    var fmt: c_int = 0;
    var n: c_ulong = 0;
    var after: c_ulong = 0;
    var data: [*c]u8 = null;
    if (c.XGetWindowProperty(dpy, root, prop, 0, 1, c.False, xa_cardinal, &actual, &fmt, &n, &after, &data) != c.Success) return false;
    defer if (data != null) {
        _ = c.XFree(data);
    };
    if (data == null or n != 1 or fmt != 32) return false;
    const win: c.Window = @as(*const c_ulong, @ptrCast(@alignCast(data))).*;

    _ = c.XSync(dpy, c.False);
    const previous = c.XSetErrorHandler(recordError);
    defer _ = c.XSetErrorHandler(previous);
    last_error = 0;
    var attrs: c.XWindowAttributes = undefined;
    _ = c.XGetWindowAttributes(dpy, win, &attrs);
    _ = c.XSync(dpy, c.False);
    if (last_error != 0) {
        disarm(dpy, root);
        return false;
    }
    var event = std.mem.zeroes(c.XEvent);
    event.xclient.type = c.ClientMessage;
    event.xclient.send_event = c.True;
    event.xclient.display = dpy;
    event.xclient.window = win;
    event.xclient.message_type = c.XInternAtom(dpy, "_FELT_CAPTURE", c.False);
    event.xclient.format = 32;
    _ = c.XSendEvent(dpy, win, c.False, c.NoEventMask, &event);
    _ = c.XSync(dpy, c.False);
    return last_error == 0;
}
