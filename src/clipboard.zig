//! Clipboard: hand a PNG to `wl-copy --type image/png` in a Wayland session
//! (decided once by main from backend/session.zig), else to
//! `xclip -selection clipboard -t image/png`.
//! Both fork and keep serving the clipboard after felt exits; subprocess
//! diagnostics are sent to stderr.
const std = @import("std");
const core = @import("core");

pub const Tool = enum {
    xclip,
    wl_copy,

    pub fn argv(self: Tool) []const []const u8 {
        return switch (self) {
            .xclip => &.{ "xclip", "-selection", "clipboard", "-t", "image/png", "-i" },
            .wl_copy => &.{ "wl-copy", "--type", "image/png" },
        };
    }

    pub fn name(self: Tool) []const u8 {
        return self.argv()[0];
    }

    /// Toast text when the program is not installed.
    pub fn missingHint(self: Tool) []const u8 {
        return switch (self) {
            .xclip => "xclip not found. Install xclip.",
            .wl_copy => "wl-copy not found. Install wl-clipboard.",
        };
    }
};

/// Tests that make the tool fail on purpose silence the diagnostics (zig build shows any stderr
/// of a test run as a failed command).
pub var quiet = false;

/// Tests: start this program instead of the tool's (changing PATH in a test is not reliable,
/// the spawn may read the environment as it was at startup).
pub var program_override: ?[]const u8 = null;

fn say(comptime fmt: []const u8, args: anytype) void {
    if (!quiet) std.debug.print(fmt, args);
}

/// Set once at startup (main.zig): the session is Wayland.
var wayland_session = false;

pub fn useWayland(yes: bool) void {
    wayland_session = yes;
}

pub fn currentTool() Tool {
    return if (wayland_session) .wl_copy else .xclip;
}

pub fn copyPng(gpa: std.mem.Allocator, png: []const u8) !void {
    _ = gpa;
    const tool = currentTool();
    const prog = tool.name();
    const io = core.sys.io();
    var argv_buf: [8][]const u8 = undefined;
    const argv = tool.argv();
    @memcpy(argv_buf[0..argv.len], argv);
    if (program_override) |p| argv_buf[0] = p;
    var child = std.process.spawn(io, .{
        .argv = argv_buf[0..argv.len],
        .stdin = .pipe,
        .stdout = .ignore,
        .stderr = .inherit,
    }) catch |err| {
        say("felt: clipboard: couldn't start {s}: {s}\n", .{ prog, @errorName(err) });
        return err;
    };
    child.stdin.?.writeStreamingAll(io, png) catch |err| {
        say("felt: clipboard: writing PNG to {s} failed: {s}\n", .{ prog, @errorName(err) });
        child.kill(io);
        return err;
    };
    child.stdin.?.close(io);
    child.stdin = null;
    const term = child.wait(io) catch |err| {
        say("felt: clipboard: waiting for {s} failed: {s}\n", .{ prog, @errorName(err) });
        return err;
    };
    if (term != .exited or term.exited != 0) {
        if (term == .exited) {
            say("felt: clipboard: {s} exited with status {d}\n", .{ prog, term.exited });
        } else {
            say("felt: clipboard: {s} terminated ({s})\n", .{ prog, @tagName(term) });
        }
        return error.ClipboardToolFailed;
    }
}

test "a Wayland session picks wl-copy, anything else xclip" {
    defer useWayland(false);
    try std.testing.expectEqual(Tool.xclip, currentTool());
    useWayland(true);
    try std.testing.expectEqual(Tool.wl_copy, currentTool());
}

test "wl-copy gets the PNG type, the missing-tool toast names the program" {
    try std.testing.expectEqualStrings("wl-copy", Tool.wl_copy.argv()[0]);
    try std.testing.expectEqualStrings("image/png", Tool.wl_copy.argv()[2]);
    try std.testing.expect(std.mem.startsWith(u8, Tool.wl_copy.missingHint(), "wl-copy not found"));
    try std.testing.expect(std.mem.startsWith(u8, Tool.xclip.missingHint(), "xclip not found"));
}
