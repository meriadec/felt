//! Test tool: print the editor's published state (`_FELT_EDITOR` on the root window)
//! as `WINDOW, STATE`, or nothing when there is none. Reads the raw property: a stale
//! one (dead window) shows too. Never installed.
const std = @import("std");
const c = @import("xlib_c");

pub fn main() u8 {
    const dpy = c.XOpenDisplay(null) orelse return 2;
    defer _ = c.XCloseDisplay(dpy);
    const root = c.XRootWindow(dpy, c.XDefaultScreen(dpy));
    var actual: c.Atom = 0;
    var fmt: c_int = 0;
    var n: c_ulong = 0;
    var after: c_ulong = 0;
    var data: [*c]u8 = null;
    const atom = c.XInternAtom(dpy, "_FELT_EDITOR", c.False);
    if (c.XGetWindowProperty(dpy, root, atom, 0, 2, c.False, 6, &actual, &fmt, &n, &after, &data) != c.Success) return 2;
    defer if (data != null) {
        _ = c.XFree(data);
    };
    if (data == null or fmt != 32 or n != 2) return 0;
    const v: [*]const c_ulong = @ptrCast(@alignCast(data));
    std.debug.print("{d}, {d}\n", .{ v[0], v[1] });
    return 0;
}
