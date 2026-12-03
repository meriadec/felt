//! Is a Wayland compositor listening? A plain `connect()` to its socket
//! (`$WAYLAND_DISPLAY`, relative to `$XDG_RUNTIME_DIR` unless absolute), with no libwayland: what a
//! build without Wayland (`-Dwayland=false`) uses to tell a Wayland session from an X11 one.
const std = @import("std");
const c = @import("posix_c");

/// The socket path of a display name: absolute names are taken as they are, relative ones
/// are looked up in the runtime directory. Null: nothing to try.
pub fn socketPath(buf: []u8, runtime_dir: ?[]const u8, display: ?[]const u8) ?[:0]const u8 {
    const d = display orelse return null;
    if (d.len == 0) return null;
    if (std.fs.path.isAbsolute(d)) return std.fmt.bufPrintSentinel(buf, "{s}", .{d}, 0) catch null;
    const dir = runtime_dir orelse return null;
    if (dir.len == 0) return null;
    return std.fmt.bufPrintSentinel(buf, "{s}/{s}", .{ dir, d }, 0) catch null;
}

/// True if a socket at `path` accepts a connection.
pub fn reachable(path: [:0]const u8) bool {
    var addr = std.mem.zeroes(c.struct_sockaddr_un);
    if (path.len >= addr.sun_path.len) return false;
    addr.sun_family = c.AF_UNIX;
    for (path, 0..) |ch, i| addr.sun_path[i] = @intCast(ch);
    const fd = c.socket(c.AF_UNIX, c.SOCK_STREAM | c.SOCK_CLOEXEC | c.SOCK_NONBLOCK, 0);
    if (fd < 0) return false;
    defer _ = c.close(fd);
    if (c.connect(fd, .{ .__sockaddr__ = @ptrCast(&addr) }, @sizeOf(c.struct_sockaddr_un)) == 0) return true;
    // A full backlog answers EAGAIN: something listens.
    return std.c._errno().* == @backingInt(std.c.E.AGAIN);
}

/// A compositor socket answers for `display` (null or empty: no).
pub fn answers(runtime_dir: ?[]const u8, display: ?[]const u8) bool {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = socketPath(&buf, runtime_dir, display) orelse return false;
    return reachable(path);
}

const t = std.testing;

// Helpers of the tests here and in session.zig.
pub fn closeForTest(fd: c_int) c_int {
    return c.close(fd);
}

pub fn removeForTest(dir: [:0]const u8, sock: [:0]const u8) void {
    _ = c.unlink(sock.ptr);
    _ = c.rmdir(dir.ptr);
}

pub fn tempDir(buf: *[std.fs.max_path_bytes]u8) ![:0]const u8 {
    const base = std.c.getenv("TMPDIR") orelse "/tmp";
    const tmpl = try std.fmt.bufPrintSentinel(buf, "{s}/felt-sock-XXXXXX", .{std.mem.span(base)}, 0);
    const made = c.mkdtemp(tmpl.ptr);
    try t.expect(made != null);
    return tmpl;
}

pub fn listenAt(path: [:0]const u8, backlog: c_int) !c_int {
    var addr = std.mem.zeroes(c.struct_sockaddr_un);
    // A socket path is at most ~107 bytes: a long $TMPDIR skips the test instead of overflowing.
    if (path.len >= addr.sun_path.len) return error.SkipZigTest;
    addr.sun_family = c.AF_UNIX;
    for (path, 0..) |ch, i| addr.sun_path[i] = @intCast(ch);
    const fd = c.socket(c.AF_UNIX, c.SOCK_STREAM | c.SOCK_CLOEXEC, 0);
    if (fd < 0) return error.SkipZigTest; // sockets forbidden here (a seccomp profile)
    try t.expectEqual(@as(c_int, 0), c.bind(fd, .{ .__sockaddr__ = @ptrCast(&addr) }, @sizeOf(c.struct_sockaddr_un)));
    try t.expectEqual(@as(c_int, 0), c.listen(fd, backlog));
    return fd;
}

test "the display name decides the socket path" {
    var b: [128]u8 = undefined;
    try t.expectEqualStrings("/run/u/wayland-1", socketPath(&b, "/run/u", "wayland-1").?);
    try t.expectEqualStrings("/x/y/sock", socketPath(&b, "/run/u", "/x/y/sock").?);
    try t.expectEqualStrings("/x/y/sock", socketPath(&b, null, "/x/y/sock").?); // absolute: no directory needed
    try t.expect(socketPath(&b, null, "wayland-1") == null);
    try t.expect(socketPath(&b, "", "wayland-1") == null);
    try t.expect(socketPath(&b, "/run/u", null) == null);
    try t.expect(socketPath(&b, "/run/u", "") == null);
}

test "a listening socket is reachable, by relative or absolute name; nothing else is" {
    var db: [std.fs.max_path_bytes]u8 = undefined;
    const dir = try tempDir(&db);
    var pb: [std.fs.max_path_bytes]u8 = undefined;
    const sock = try std.fmt.bufPrintSentinel(&pb, "{s}/wayland-test", .{dir}, 0);
    const fd = try listenAt(sock, 4);
    try t.expect(answers(dir, "wayland-test"));
    try t.expect(answers(null, sock));
    try t.expect(!answers(dir, "wayland-absent")); // nobody there
    try t.expect(!answers(null, "wayland-test")); // relative, no runtime dir
    try t.expect(!answers(dir, ""));
    try t.expect(!answers(dir, null));
    _ = closeForTest(fd);
    // A socket file nobody listens on any more refuses the connection.
    try t.expect(!answers(dir, "wayland-test"));
    removeForTest(dir, sock);
}

test "a compositor whose backlog is full still answers (EAGAIN is not a refusal)" {
    var db: [std.fs.max_path_bytes]u8 = undefined;
    const dir = try tempDir(&db);
    var pb: [std.fs.max_path_bytes]u8 = undefined;
    const sock = try std.fmt.bufPrintSentinel(&pb, "{s}/wayland-busy", .{dir}, 0);
    const fd = try listenAt(sock, 0);
    // Connect, and never accept, until the kernel says the queue is full.
    var held: [16]c_int = undefined;
    var n: usize = 0;
    var full = false;
    var addr = std.mem.zeroes(c.struct_sockaddr_un);
    addr.sun_family = c.AF_UNIX;
    for (sock, 0..) |ch, i| addr.sun_path[i] = @intCast(ch);
    while (n < held.len and !full) {
        const cfd = c.socket(c.AF_UNIX, c.SOCK_STREAM | c.SOCK_CLOEXEC | c.SOCK_NONBLOCK, 0);
        try t.expect(cfd >= 0);
        held[n] = cfd;
        n += 1;
        if (c.connect(cfd, .{ .__sockaddr__ = @ptrCast(&addr) }, @sizeOf(c.struct_sockaddr_un)) != 0) {
            try t.expectEqual(@backingInt(std.c.E.AGAIN), std.c._errno().*);
            full = true;
        }
    }
    try t.expect(full); // the premise: connect() itself reports EAGAIN now
    try t.expect(answers(dir, "wayland-busy"));
    for (held[0..n]) |h| _ = closeForTest(h);
    _ = closeForTest(fd);
    removeForTest(dir, sock);
}

test "a name too long for a socket address is not reachable" {
    var long: [200]u8 = undefined;
    @memset(&long, 'a');
    long[0] = '/';
    try t.expect(!answers(null, &long));
}
