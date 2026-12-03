//! Desktop notification through `notify-send`, for errors nobody would see: a
//! `felt --capture` started by a compositor binding has no terminal. Best
//! effort and fire-and-forget: without `notify-send`, or without a daemon, nothing
//! happens beyond the stderr line the caller printed.
const std = @import("std");
const core = @import("core");

/// The command line: `--` keeps a summary that starts with a dash from being an option.
pub fn argv(summary: []const u8, body: []const u8) [6][]const u8 {
    return .{ "notify-send", "--app-name=felt", "--urgency=critical", "--", summary, body };
}

pub fn send(summary: []const u8, body: []const u8) void {
    _ = std.process.spawn(core.sys.io(), .{
        .argv = &argv(summary, body),
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .ignore,
    }) catch return;
}

test "the summary cannot be taken for an option" {
    const a = argv("-x", "body");
    try std.testing.expectEqualStrings("notify-send", a[0]);
    try std.testing.expectEqualStrings("--", a[3]);
    try std.testing.expectEqualStrings("-x", a[4]);
    try std.testing.expectEqualStrings("body", a[5]);
}
