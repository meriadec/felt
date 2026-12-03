//! Copy an output with ext-image-copy-capture-v1: one frame into a shm buffer,
//! converted to opaque 0xFFRRGGBB pixels. The compositor announces the buffer
//! size and the shm formats; felt picks the stride. Every number from the
//! compositor is checked before it sizes a buffer or indexes a slice.
const std = @import("std");
const wl = @import("wl.zig");

const c = wl.c;

pub const Error = error{
    /// Width or height zero or too large, or the buffer would not fit in memory.
    BadSize,
    /// The compositor offers no shm format felt can read.
    NoShmFormat,
    /// The pixel data is shorter than width x height x stride says.
    ShortBuffer,
    CaptureFailed,
    SessionStopped,
    MissingGlobal,
    ShmFailed,
};

/// Largest side and largest buffer felt accepts (16384 x 16384 x 4 = 1 GiB).
pub const max_side: u32 = 16384;
pub const max_bytes: u64 = 1 << 30;

pub const BufferLayout = struct { stride: u32, size: usize };

/// The shm layout for a `w` x `h` copy, 4 bytes per pixel.
pub fn bufferLayout(w: u32, h: u32) Error!BufferLayout {
    if (w == 0 or h == 0 or w > max_side or h > max_side) return error.BadSize;
    const stride = @as(u64, w) * 4;
    const size = stride * h;
    if (size > max_bytes) return error.BadSize;
    return .{ .stride = @intCast(stride), .size = @intCast(size) };
}

/// A wl_buffer (`stride`, `h`) must lie inside the pool.
pub fn checkPool(w: u32, h: u32, stride: u32, pool_size: usize) Error!void {
    if (@as(u64, stride) < @as(u64, w) * 4) return error.BadSize;
    if (@as(u64, stride) * h > pool_size) return error.BadSize;
}

pub const Format = enum {
    xrgb8888,
    argb8888,
    xbgr8888,
    abgr8888,

    fn code(self: Format) u32 {
        return switch (self) {
            .xrgb8888 => c.WL_SHM_FORMAT_XRGB8888,
            .argb8888 => c.WL_SHM_FORMAT_ARGB8888,
            .xbgr8888 => c.WL_SHM_FORMAT_XBGR8888,
            .abgr8888 => c.WL_SHM_FORMAT_ABGR8888,
        };
    }

    fn swapsRB(self: Format) bool {
        return self == .xbgr8888 or self == .abgr8888;
    }
};

/// The first readable format in felt's order of preference.
pub fn pickFormat(offered: []const u32) ?Format {
    inline for (.{ Format.xrgb8888, Format.argb8888, Format.xbgr8888, Format.abgr8888 }) |f| {
        for (offered) |o| if (o == f.code()) return f;
    }
    return null;
}

/// Little-endian 32-bit words of `src` (rows `stride` bytes apart) to opaque
/// 0xFFRRGGBB in `dst`. Nothing is read past `src` or written past `dst`.
pub fn convert(dst: []u32, src: []const u8, w: u32, h: u32, stride: u32, fmt: Format) Error!void {
    if (@as(u64, stride) < @as(u64, w) * 4) return error.BadSize;
    if (@as(u64, stride) * h > src.len or @as(u64, w) * h > dst.len) return error.ShortBuffer;
    for (0..h) |y| {
        const row = src[y * stride ..][0 .. @as(usize, w) * 4];
        for (0..w) |x| {
            var p = std.mem.readInt(u32, row[x * 4 ..][0..4], .little);
            if (fmt.swapsRB()) p = (p & 0xFF00FF00) | ((p & 0xFF) << 16) | ((p >> 16) & 0xFF);
            dst[y * w + x] = p | 0xFF000000;
        }
    }
}

pub const Shot = struct {
    w: u32,
    h: u32,
    /// Opaque 0xFFRRGGBB, `w` x `h`, owned.
    pixels: []u32,

    pub fn deinit(self: Shot, gpa: std.mem.Allocator) void {
        gpa.free(self.pixels);
    }
};

/// The bound globals a copy needs.
pub const Copier = struct {
    source_mgr: *c.ext_output_image_capture_source_manager_v1,
    copy_mgr: *c.ext_image_copy_capture_manager_v1,
    shm: *c.wl_shm,
    conn: *wl.Connection,

    pub fn init(conn: *wl.Connection) !Copier {
        const sm = conn.find("ext_output_image_capture_source_manager_v1") orelse return error.MissingGlobal;
        const cm = conn.find("ext_image_copy_capture_manager_v1") orelse return error.MissingGlobal;
        const sh = conn.find("wl_shm") orelse return error.MissingGlobal;
        return .{
            .source_mgr = try conn.bind(c.ext_output_image_capture_source_manager_v1, &c.ext_output_image_capture_source_manager_v1_interface, sm, 1),
            .copy_mgr = try conn.bind(c.ext_image_copy_capture_manager_v1, &c.ext_image_copy_capture_manager_v1_interface, cm, 1),
            .shm = try conn.bind(c.wl_shm, &c.wl_shm_interface, sh, 1),
            .conn = conn,
        };
    }

    pub fn deinit(self: Copier) void {
        c.ext_output_image_capture_source_manager_v1_destroy(self.source_mgr);
        c.ext_image_copy_capture_manager_v1_destroy(self.copy_mgr);
        c.wl_shm_destroy(self.shm);
    }

    /// Copy the output as it is now (the cursor is not painted).
    pub fn copyOutput(self: Copier, gpa: std.mem.Allocator, output: *c.wl_output) !Shot {
        const display = self.conn.display;
        const source = c.ext_output_image_capture_source_manager_v1_create_source(self.source_mgr, output) orelse return error.CaptureFailed;
        defer c.ext_image_capture_source_v1_destroy(source);
        const session = c.ext_image_copy_capture_manager_v1_create_session(self.copy_mgr, source, 0) orelse return error.CaptureFailed;
        defer c.ext_image_copy_capture_session_v1_destroy(session);

        var cons: Constraints = .{};
        _ = c.ext_image_copy_capture_session_v1_add_listener(session, &session_listener, &cons);
        while (!cons.done and !cons.stopped) if (c.wl_display_dispatch(display) < 0) return error.CaptureFailed;
        if (cons.stopped) return error.SessionStopped;

        const layout = try bufferLayout(cons.w, cons.h);
        const fmt = pickFormat(cons.formats[0..cons.n_formats]) orelse return error.NoShmFormat;
        try checkPool(cons.w, cons.h, layout.stride, layout.size);

        const fd = c.memfd_create("felt-copy", c.MFD_CLOEXEC);
        if (fd < 0) return error.ShmFailed;
        defer _ = c.close(fd);
        if (c.ftruncate(fd, @intCast(layout.size)) != 0) return error.ShmFailed;
        const mem = c.mmap(null, layout.size, c.PROT_READ | c.PROT_WRITE, c.MAP_SHARED, fd, 0);
        if (mem == c.MAP_FAILED) return error.ShmFailed;
        defer _ = c.munmap(mem, layout.size);
        const bytes: [*]const u8 = @ptrCast(mem.?);

        const pool = c.wl_shm_create_pool(self.shm, fd, @intCast(layout.size)) orelse return error.ShmFailed;
        defer c.wl_shm_pool_destroy(pool);
        const buffer = c.wl_shm_pool_create_buffer(pool, 0, @intCast(cons.w), @intCast(cons.h), @intCast(layout.stride), fmt.code()) orelse return error.ShmFailed;
        defer c.wl_buffer_destroy(buffer);

        const frame = c.ext_image_copy_capture_session_v1_create_frame(session) orelse return error.CaptureFailed;
        defer c.ext_image_copy_capture_frame_v1_destroy(frame);
        var res: Result = .{};
        _ = c.ext_image_copy_capture_frame_v1_add_listener(frame, &frame_listener, &res);
        c.ext_image_copy_capture_frame_v1_attach_buffer(frame, buffer);
        c.ext_image_copy_capture_frame_v1_damage_buffer(frame, 0, 0, @intCast(cons.w), @intCast(cons.h));
        c.ext_image_copy_capture_frame_v1_capture(frame);
        while (!res.ready and !res.failed) if (c.wl_display_dispatch(display) < 0) return error.CaptureFailed;
        if (res.failed) return error.CaptureFailed;

        const pixels = try gpa.alloc(u32, @as(usize, cons.w) * cons.h);
        errdefer gpa.free(pixels);
        try convert(pixels, bytes[0..layout.size], cons.w, cons.h, layout.stride, fmt);
        return .{ .w = cons.w, .h = cons.h, .pixels = pixels };
    }
};

const Constraints = struct {
    w: u32 = 0,
    h: u32 = 0,
    formats: [16]u32 = undefined,
    n_formats: usize = 0,
    done: bool = false,
    stopped: bool = false,
};

const Result = struct { ready: bool = false, failed: bool = false };

fn cons_of(data: ?*anyopaque) *Constraints {
    return @ptrCast(@alignCast(data.?));
}

fn onBufferSize(data: ?*anyopaque, _: ?*c.ext_image_copy_capture_session_v1, w: u32, h: u32) callconv(.c) void {
    const s = cons_of(data);
    s.w = w;
    s.h = h;
}
fn onShmFormat(data: ?*anyopaque, _: ?*c.ext_image_copy_capture_session_v1, format: u32) callconv(.c) void {
    const s = cons_of(data);
    if (s.n_formats < s.formats.len) {
        s.formats[s.n_formats] = format;
        s.n_formats += 1;
    }
}
fn onDmabufDevice(_: ?*anyopaque, _: ?*c.ext_image_copy_capture_session_v1, _: [*c]c.wl_array) callconv(.c) void {}
fn onDmabufFormat(_: ?*anyopaque, _: ?*c.ext_image_copy_capture_session_v1, _: u32, _: [*c]c.wl_array) callconv(.c) void {}
fn onSessionDone(data: ?*anyopaque, _: ?*c.ext_image_copy_capture_session_v1) callconv(.c) void {
    cons_of(data).done = true;
}
fn onStopped(data: ?*anyopaque, _: ?*c.ext_image_copy_capture_session_v1) callconv(.c) void {
    cons_of(data).stopped = true;
}

const session_listener: c.ext_image_copy_capture_session_v1_listener = .{
    .buffer_size = onBufferSize,
    .shm_format = onShmFormat,
    .dmabuf_device = onDmabufDevice,
    .dmabuf_format = onDmabufFormat,
    .done = onSessionDone,
    .stopped = onStopped,
};

fn onTransform(_: ?*anyopaque, _: ?*c.ext_image_copy_capture_frame_v1, _: u32) callconv(.c) void {}
fn onDamage(_: ?*anyopaque, _: ?*c.ext_image_copy_capture_frame_v1, _: i32, _: i32, _: i32, _: i32) callconv(.c) void {}
fn onPresentation(_: ?*anyopaque, _: ?*c.ext_image_copy_capture_frame_v1, _: u32, _: u32, _: u32) callconv(.c) void {}
fn onReady(data: ?*anyopaque, _: ?*c.ext_image_copy_capture_frame_v1) callconv(.c) void {
    @as(*Result, @ptrCast(@alignCast(data.?))).ready = true;
}
fn onFailed(data: ?*anyopaque, _: ?*c.ext_image_copy_capture_frame_v1, _: u32) callconv(.c) void {
    @as(*Result, @ptrCast(@alignCast(data.?))).failed = true;
}

const frame_listener: c.ext_image_copy_capture_frame_v1_listener = .{
    .transform = onTransform,
    .damage = onDamage,
    .presentation_time = onPresentation,
    .ready = onReady,
    .failed = onFailed,
};

const t = std.testing;

test "a width or height the compositor announces that is zero or absurd is refused" {
    try t.expectError(error.BadSize, bufferLayout(0, 1080));
    try t.expectError(error.BadSize, bufferLayout(1920, 0));
    try t.expectError(error.BadSize, bufferLayout(max_side + 1, 10));
    try t.expectError(error.BadSize, bufferLayout(0xFFFF_FFFF, 0xFFFF_FFFF));
    const l = try bufferLayout(1920, 1080);
    try t.expectEqual(@as(u32, 7680), l.stride);
    try t.expectEqual(@as(usize, 7680 * 1080), l.size);
}

test "a buffer that does not fit its pool is refused" {
    try checkPool(100, 10, 400, 4000);
    try t.expectError(error.BadSize, checkPool(100, 10, 399, 4000)); // stride < width x 4
    try t.expectError(error.BadSize, checkPool(100, 10, 400, 3999)); // rows past the pool
    try t.expectError(error.BadSize, checkPool(0x7FFF_FFFF, 0x7FFF_FFFF, 0xFFFF_FFFF, std.math.maxInt(usize))); // no overflow
}

test "convert never reads past a short buffer" {
    var dst: [4]u32 = undefined;
    const src: [15]u8 = @splat(0); // 4 px need 16 bytes
    try t.expectError(error.ShortBuffer, convert(&dst, &src, 2, 2, 8, .xrgb8888));
    try t.expectError(error.BadSize, convert(&dst, &(src ++ [_]u8{0}), 2, 2, 7, .xrgb8888)); // stride < w x 4
    var small: [3]u32 = undefined;
    try t.expectError(error.ShortBuffer, convert(&small, &(src ++ [_]u8{0}), 2, 2, 8, .xrgb8888));
}

test "XRGB and ARGB become opaque, XBGR and ABGR swap red and blue" {
    // One pixel, bytes B G R X as in memory for XRGB: 0x00RRGGBB little-endian.
    const xrgb = [_]u8{ 0x33, 0x66, 0x99, 0x00 };
    var out: [1]u32 = undefined;
    try convert(&out, &xrgb, 1, 1, 4, .xrgb8888);
    try t.expectEqual(@as(u32, 0xFF996633), out[0]);
    try convert(&out, &[_]u8{ 0x33, 0x66, 0x99, 0x40 }, 1, 1, 4, .argb8888);
    try t.expectEqual(@as(u32, 0xFF996633), out[0]);
    // XBGR: word 0x00BBGGRR, bytes R G B X.
    try convert(&out, &[_]u8{ 0x99, 0x66, 0x33, 0x00 }, 1, 1, 4, .xbgr8888);
    try t.expectEqual(@as(u32, 0xFF996633), out[0]);
    try convert(&out, &[_]u8{ 0x99, 0x66, 0x33, 0x7F }, 1, 1, 4, .abgr8888);
    try t.expectEqual(@as(u32, 0xFF996633), out[0]);
}

test "rows are read at their stride" {
    // 2x2, stride 12 (4 bytes of padding per row).
    const src = [_]u8{
        1, 0, 0, 0, 2, 0, 0, 0, 9, 9, 9, 9,
        3, 0, 0, 0, 4, 0, 0, 0, 9, 9, 9, 9,
    };
    var out: [4]u32 = undefined;
    try convert(&out, &src, 2, 2, 12, .xrgb8888);
    try t.expectEqualSlices(u32, &.{ 0xFF000001, 0xFF000002, 0xFF000003, 0xFF000004 }, &out);
}

test "the preferred format wins, an unreadable list gives none" {
    try t.expectEqual(@as(?Format, .xrgb8888), pickFormat(&.{ c.WL_SHM_FORMAT_ARGB8888, c.WL_SHM_FORMAT_XRGB8888 }));
    try t.expectEqual(@as(?Format, .xbgr8888), pickFormat(&.{ c.WL_SHM_FORMAT_XBGR8888, c.WL_SHM_FORMAT_ABGR8888 }));
    try t.expectEqual(@as(?Format, null), pickFormat(&.{ 0x30334742, 0x20203843 }));
    try t.expectEqual(@as(?Format, null), pickFormat(&.{}));
}
