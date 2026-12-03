//! Clipboard: hand a PNG to `wl-copy --type image/png` in a Wayland session
//! (`WAYLAND_DISPLAY` set), else to `xclip -selection clipboard -t image/png`.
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

/// Wayland session: a non-empty `WAYLAND_DISPLAY`.
pub fn toolFor(wayland_display: ?[]const u8) Tool {
    const d = wayland_display orelse return .xclip;
    return if (d.len == 0) .xclip else .wl_copy;
}

pub fn currentTool() Tool {
    return toolFor(core.sys.getenv("WAYLAND_DISPLAY"));
}

pub fn copyPng(gpa: std.mem.Allocator, png: []const u8) !void {
    _ = gpa;
    const tool = currentTool();
    const prog = tool.name();
    const io = core.sys.io();
    var child = std.process.spawn(io, .{
        .argv = tool.argv(),
        .stdin = .pipe,
        .stdout = .ignore,
        .stderr = .inherit,
    }) catch |err| {
        std.debug.print("felt: clipboard: couldn't start {s}: {s}\n", .{ prog, @errorName(err) });
        return err;
    };
    child.stdin.?.writeStreamingAll(io, png) catch |err| {
        std.debug.print("felt: clipboard: writing PNG to {s} failed: {s}\n", .{ prog, @errorName(err) });
        child.kill(io);
        return err;
    };
    child.stdin.?.close(io);
    child.stdin = null;
    const term = child.wait(io) catch |err| {
        std.debug.print("felt: clipboard: waiting for {s} failed: {s}\n", .{ prog, @errorName(err) });
        return err;
    };
    if (term != .exited or term.exited != 0) {
        if (term == .exited) {
            std.debug.print("felt: clipboard: {s} exited with status {d}\n", .{ prog, term.exited });
        } else {
            std.debug.print("felt: clipboard: {s} terminated ({s})\n", .{ prog, @tagName(term) });
        }
        return error.ClipboardToolFailed;
    }
}

test "a non-empty WAYLAND_DISPLAY picks wl-copy, anything else xclip" {
    try std.testing.expectEqual(Tool.wl_copy, toolFor("wayland-1"));
    try std.testing.expectEqual(Tool.xclip, toolFor(""));
    try std.testing.expectEqual(Tool.xclip, toolFor(null));
}

test "wl-copy gets the PNG type, the missing-tool toast names the program" {
    try std.testing.expectEqualStrings("wl-copy", Tool.wl_copy.argv()[0]);
    try std.testing.expectEqualStrings("image/png", Tool.wl_copy.argv()[2]);
    try std.testing.expect(std.mem.startsWith(u8, Tool.wl_copy.missingHint(), "wl-copy not found"));
    try std.testing.expect(std.mem.startsWith(u8, Tool.xclip.missingHint(), "xclip not found"));
}
