//! The screen picker of this session: the Wayland one under a Wayland
//! compositor, else the X11 one. `felt --capture` and the editor's capture
//! button both go through it.
const std = @import("std");
const core = @import("core");
const session = @import("session.zig");
const shared = @import("capture_options.zig");
const x11_capture = @import("x11_capture.zig");
const wl_capture = @import("wl_capture.zig");

pub const Options = shared.Options;

/// The chosen part of the screen, or null if the user cancelled.
pub fn run(gpa: std.mem.Allocator, opts: Options) !?core.canvas.Canvas {
    return switch (session.current()) {
        .x11 => x11_capture.run(gpa, opts),
        .wayland => wl_capture.run(gpa, opts),
        .missing => error.MissingProtocol,
    };
}
