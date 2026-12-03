//! Lock of the standalone Wayland pickers: one `felt --capture` at a time per
//! compositor, so a second Print never stacks a second overlay. A file in
//! `$XDG_RUNTIME_DIR` (never /tmp: it is the user's own 0700 directory) taken
//! with `flock`, close-on-exec so a detached `wl-copy` never keeps it.
const std = @import("std");
const core = @import("core");
const c = @import("posix_c");

pub const Env = struct {
    runtime_dir: ?[]const u8,
    wayland_display: ?[]const u8,
};

pub const Why = enum {
    no_runtime_dir,
    bad_runtime_dir,
    bad_display_name,
    open_failed,
    lock_failed,
};

pub const Lock = struct {
    fd: c_int,

    /// Let go: the next picker may start.
    pub fn release(self: Lock) void {
        _ = c.close(self.fd);
    }
};

pub const Outcome = union(enum) {
    held: Lock,
    /// Another picker holds it: exit 0 quietly.
    busy,
    /// No lock is possible (see `why`): the picker runs anyway, with a warning.
    unavailable: Why,
};

pub fn whyText(why: Why) []const u8 {
    return switch (why) {
        .no_runtime_dir => "XDG_RUNTIME_DIR is not set",
        .bad_runtime_dir => "XDG_RUNTIME_DIR is not a directory you own with mode 0700",
        .bad_display_name => "WAYLAND_DISPLAY has no usable name",
        .open_failed => "cannot open the lock file",
        .lock_failed => "cannot lock the lock file",
    };
}

/// `<runtime_dir>/felt-<basename of display>.lock`; null for an empty basename, `.` or `..`.
pub fn lockPath(buf: []u8, runtime_dir: []const u8, display: []const u8) ?[:0]const u8 {
    const base = std.fs.path.basename(display);
    if (base.len == 0 or std.mem.eql(u8, base, ".") or std.mem.eql(u8, base, "..")) return null;
    return std.fmt.bufPrintSentinel(buf, "{s}/felt-{s}.lock", .{ runtime_dir, base }, 0) catch null;
}

/// The runtime directory is the caller's own and private.
pub fn runtimeDirOk(uid: u32, st_uid: u32, st_mode: u32) bool {
    return st_uid == uid and st_mode & c.S_IFMT == c.S_IFDIR and st_mode & 0o777 == 0o700;
}

pub fn acquire(env: Env) Outcome {
    return acquireAs(env, c.getuid());
}

/// `acquire` for the user `uid` (the one the runtime directory must belong to).
fn acquireAs(env: Env, uid: u32) Outcome {
    const dir = env.runtime_dir orelse return .{ .unavailable = .no_runtime_dir };
    if (dir.len == 0) return .{ .unavailable = .no_runtime_dir };
    var dir_z: [std.fs.max_path_bytes]u8 = undefined;
    const dirp = std.fmt.bufPrintSentinel(&dir_z, "{s}", .{dir}, 0) catch return .{ .unavailable = .bad_runtime_dir };
    var st: c.struct_stat = undefined;
    if (c.stat(dirp.ptr, &st) != 0 or !runtimeDirOk(uid, st.st_uid, st.st_mode)) return .{ .unavailable = .bad_runtime_dir };

    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = lockPath(&buf, dir, env.wayland_display orelse "") orelse return .{ .unavailable = .bad_display_name };
    const fd = c.open(path.ptr, c.O_RDWR | c.O_CREAT | c.O_NOFOLLOW | c.O_CLOEXEC, @as(c_uint, 0o600));
    if (fd < 0) return .{ .unavailable = .open_failed };
    if (c.flock(fd, c.LOCK_EX | c.LOCK_NB) != 0) {
        const busy = std.c._errno().* == @backingInt(std.c.E.AGAIN);
        _ = c.close(fd);
        return if (busy) .busy else .{ .unavailable = .lock_failed };
    }
    return .{ .held = .{ .fd = fd } };
}

const t = std.testing;

/// A fresh 0700 directory under $TMPDIR (else /tmp), as a runtime dir stand-in.
fn tempRuntimeDir(buf: *[std.fs.max_path_bytes]u8) []const u8 {
    const base = std.mem.trimEnd(u8, core.sys.getenv("TMPDIR") orelse "/tmp", "/");
    const p = std.fmt.bufPrintSentinel(buf, "{s}/felt-lock-test-XXXXXX", .{base}, 0) catch unreachable;
    const made = c.mkdtemp(p.ptr); // created 0700, ours
    std.debug.assert(made != null);
    return p;
}

/// How many entries the directory holds.
fn entries(dir: []const u8) !usize {
    var d = try core.sys.cwd().openDir(core.sys.io(), dir, .{ .iterate = true });
    defer d.close(core.sys.io());
    var n: usize = 0;
    var it = d.iterate();
    while (try it.next(core.sys.io())) |_| n += 1;
    return n;
}

fn cleanup(dir: []const u8, display: []const u8) void {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    if (lockPath(&buf, dir, display)) |p| _ = c.unlink(p.ptr);
    var dz: [std.fs.max_path_bytes]u8 = undefined;
    _ = c.rmdir((std.fmt.bufPrintSentinel(&dz, "{s}", .{dir}, 0) catch unreachable).ptr);
}

test "the lock path is in the runtime dir and named after the display" {
    var b: [std.fs.max_path_bytes]u8 = undefined;
    try t.expectEqualStrings("/run/user/1000/felt-wayland-1.lock", lockPath(&b, "/run/user/1000", "wayland-1").?);
    try t.expectEqualStrings("/run/user/1000/felt-wayland-1.lock", lockPath(&b, "/run/user/1000", "/run/user/1000/wayland-1").?);
}

test "a long runtime dir fits the path buffer" {
    var b: [std.fs.max_path_bytes]u8 = undefined;
    var long: [3000]u8 = undefined;
    @memset(&long, 'd');
    long[0] = '/';
    try t.expectEqual(long.len + "/felt-wayland-1.lock".len, lockPath(&b, &long, "wayland-1").?.len);
}

test "an empty, dot or dot-dot display name gives no lock" {
    var b: [std.fs.max_path_bytes]u8 = undefined;
    for ([_][]const u8{ "", ".", "..", "x/..", "/" }) |d| try t.expect(lockPath(&b, "/run/user/1000", d) == null);
}

test "no runtime dir: unavailable, and nothing is created under /tmp" {
    const name = "felt-test-nodir-display";
    try t.expectEqual(Outcome{ .unavailable = .no_runtime_dir }, acquire(.{ .runtime_dir = null, .wayland_display = name }));
    try t.expectEqual(Outcome{ .unavailable = .no_runtime_dir }, acquire(.{ .runtime_dir = "", .wayland_display = name }));
    try t.expect(c.access("/tmp/felt-" ++ name ++ ".lock", c.F_OK) != 0);
    try t.expect(c.access("felt-" ++ name ++ ".lock", c.F_OK) != 0); // not in the cwd either
}

test "a runtime dir of another owner or not 0700 is refused" {
    try t.expect(runtimeDirOk(1000, 1000, c.S_IFDIR | 0o700));
    try t.expect(!runtimeDirOk(1000, 0, c.S_IFDIR | 0o700)); // another owner
    try t.expect(!runtimeDirOk(1000, 1000, c.S_IFDIR | 0o755)); // group and others can enter
    try t.expect(!runtimeDirOk(1000, 1000, c.S_IFREG | 0o700)); // not a directory
    // And through acquire: a real directory with mode 0755.
    var b: [std.fs.max_path_bytes]u8 = undefined;
    const dir = tempRuntimeDir(&b);
    defer cleanup(dir, "x");
    _ = c.chmod(@ptrCast(dir.ptr), 0o755);
    try t.expectEqual(Outcome{ .unavailable = .bad_runtime_dir }, acquire(.{ .runtime_dir = dir, .wayland_display = "wayland-1" }));
    _ = c.chmod(@ptrCast(dir.ptr), 0o700);
    try t.expectEqual(@as(usize, 0), try entries(dir)); // refused before any file was made
}

test "acquire compares the directory's owner with the caller's uid" {
    var b: [std.fs.max_path_bytes]u8 = undefined;
    const dir = tempRuntimeDir(&b); // ours, 0700
    defer cleanup(dir, "wayland-uid");
    const env: Env = .{ .runtime_dir = dir, .wayland_display = "wayland-uid" };
    try t.expectEqual(Outcome{ .unavailable = .bad_runtime_dir }, acquireAs(env, c.getuid() +% 1)); // as if someone else
    try t.expectEqual(@as(usize, 0), try entries(dir));
    const held = acquireAs(env, c.getuid());
    try t.expect(held == .held);
    held.held.release();
}

test "bad display names are refused through acquire" {
    var b: [std.fs.max_path_bytes]u8 = undefined;
    const dir = tempRuntimeDir(&b);
    defer cleanup(dir, "x");
    for ([_][]const u8{ "", ".", ".." }) |d| try t.expectEqual(Outcome{ .unavailable = .bad_display_name }, acquire(.{ .runtime_dir = dir, .wayland_display = d }));
    try t.expectEqual(Outcome{ .unavailable = .bad_display_name }, acquire(.{ .runtime_dir = dir, .wayland_display = null }));
    try t.expectEqual(@as(usize, 0), try entries(dir)); // and no file was made for any of them
}

test "the lock file is 0600, close-on-exec, exclusive, and free again once released" {
    var b: [std.fs.max_path_bytes]u8 = undefined;
    const dir = tempRuntimeDir(&b);
    const display = "wayland-test";
    defer cleanup(dir, display);
    const env: Env = .{ .runtime_dir = dir, .wayland_display = display };
    const first = acquire(env);
    try t.expect(first == .held);
    var st: c.struct_stat = undefined;
    try t.expectEqual(@as(c_int, 0), c.fstat(first.held.fd, &st));
    try t.expectEqual(@as(u32, 0o600), st.st_mode & 0o777);
    try t.expect(c.fcntl(first.held.fd, c.F_GETFD) & c.FD_CLOEXEC != 0);
    try t.expectEqual(Outcome.busy, acquire(env));
    first.held.release();
    const again = acquire(env);
    try t.expect(again == .held);
    again.held.release();
}

test "a symlink in place of the lock file is not followed" {
    var b: [std.fs.max_path_bytes]u8 = undefined;
    const dir = tempRuntimeDir(&b);
    const display = "wayland-link";
    var lp: [std.fs.max_path_bytes]u8 = undefined;
    const path = lockPath(&lp, dir, display).?;
    // The target is a file of ours, in the same directory: opening it would succeed, so only
    // O_NOFOLLOW makes the open fail (a link to /etc/hostname fails for a non-root user anyway).
    var tp: [std.fs.max_path_bytes]u8 = undefined;
    const target = try std.fmt.bufPrintSentinel(&tp, "{s}/target", .{dir}, 0);
    const tfd = c.open(target.ptr, c.O_RDWR | c.O_CREAT, @as(c_uint, 0o600));
    try t.expect(tfd >= 0);
    _ = c.close(tfd);
    defer _ = c.unlink(target.ptr);
    defer cleanup(dir, display);
    try t.expectEqual(@as(c_int, 0), c.symlink(target.ptr, path.ptr));
    try t.expectEqual(Outcome{ .unavailable = .open_failed }, acquire(.{ .runtime_dir = dir, .wayland_display = display }));
    var st: c.struct_stat = undefined;
    try t.expectEqual(@as(c_int, 0), c.stat(target.ptr, &st));
    try t.expectEqual(@as(c_long, 0), @as(c_long, @intCast(st.st_size))); // nothing was written through the link
}
