//! Shared memory for Wayland surfaces: a memfd mapping (close-on-exec), and a
//! swapchain of `wl_buffer`s in one pool for an overlay. A buffer the compositor
//! still holds is `busy`; each buffer remembers the damage it missed while it
//! was not the one painted, so a reused buffer is brought up to date by painting
//! only that region.
const std = @import("std");
const wl = @import("wl.zig");
const copy = @import("wl_copy.zig");

const c = wl.c;

pub const Mapping = struct {
    fd: c_int,
    mem: [*]u8,
    size: usize,

    /// An anonymous file of `size` bytes mapped read-write (`MFD_CLOEXEC`).
    pub fn create(name: [*:0]const u8, size: usize) error{ShmFailed}!Mapping {
        const fd = c.memfd_create(name, c.MFD_CLOEXEC);
        if (fd < 0) return error.ShmFailed;
        errdefer _ = c.close(fd);
        if (c.ftruncate(fd, @intCast(size)) != 0) return error.ShmFailed;
        const mem = c.mmap(null, size, c.PROT_READ | c.PROT_WRITE, c.MAP_SHARED, fd, 0);
        if (mem == c.MAP_FAILED) return error.ShmFailed;
        return .{ .fd = fd, .mem = @ptrCast(mem.?), .size = size };
    }

    pub fn deinit(self: Mapping) void {
        _ = c.munmap(self.mem, self.size);
        _ = c.close(self.fd);
    }
};

/// The bounding box of changed pixels, half-open; empty until `add`.
pub const Damage = struct {
    x0: i32 = 0,
    y0: i32 = 0,
    x1: i32 = 0,
    y1: i32 = 0,

    pub fn isEmpty(self: Damage) bool {
        return self.x1 <= self.x0 or self.y1 <= self.y0;
    }

    pub fn add(self: *Damage, x: i32, y: i32, w: u32, h: u32) void {
        if (w == 0 or h == 0) return;
        const r: Damage = .{ .x0 = x, .y0 = y, .x1 = x + @as(i32, @intCast(w)), .y1 = y + @as(i32, @intCast(h)) };
        if (self.isEmpty()) {
            self.* = r;
            return;
        }
        self.x0 = @min(self.x0, r.x0);
        self.y0 = @min(self.y0, r.y0);
        self.x1 = @max(self.x1, r.x1);
        self.y1 = @max(self.y1, r.y1);
    }
};

/// Bookkeeping of one buffer, apart from Wayland so it can be tested.
pub const Slot = struct {
    busy: bool = false,
    /// What changed since this buffer was last painted.
    missed: Damage = .{},
};

/// A buffer the compositor has released, if any.
pub fn pickFree(slots: []const Slot) ?usize {
    for (slots, 0..) |s, i| if (!s.busy) return i;
    return null;
}

/// A change to the picture: every buffer misses it until it is painted.
pub fn addDamage(slots: []Slot, x: i32, y: i32, w: u32, h: u32) void {
    for (slots) |*s| s.missed.add(x, y, w, h);
}

/// Painting `slot` now: the region it must be brought up to date in; its debt is paid.
pub fn takeDamage(slot: *Slot) Damage {
    const d = slot.missed;
    slot.missed = .{};
    return d;
}

pub const max_buffers = 3;

/// Size of a pool of `n` buffers of `size` bytes: wl_shm sizes and offsets are int32.
pub fn poolBytes(size: usize, n: usize) copy.Error!usize {
    const total = std.math.mul(usize, size, n) catch return error.BadSize;
    if (total > std.math.maxInt(i32)) return error.BadSize;
    return total;
}

/// `n` buffers of `w` x `h` ARGB/XRGB pixels in one pool.
pub const Swapchain = struct {
    gpa: std.mem.Allocator,
    map: Mapping,
    pool: *c.wl_shm_pool,
    w: u32,
    h: u32,
    stride: u32,
    n: usize,
    buffers: [max_buffers]*c.wl_buffer = undefined,
    slots: [max_buffers]Slot = @splat(.{}),

    pub fn create(gpa: std.mem.Allocator, shm: *c.wl_shm, w: u32, h: u32, n: usize) !*Swapchain {
        std.debug.assert(n >= 1 and n <= max_buffers);
        const lay = try copy.bufferLayout(w, h);
        const total = try poolBytes(lay.size, n);
        const self = try gpa.create(Swapchain);
        errdefer gpa.destroy(self);
        const map = try Mapping.create("felt-overlay", total);
        errdefer map.deinit();
        const pool = c.wl_shm_create_pool(shm, map.fd, @intCast(total)) orelse return error.ShmFailed;
        errdefer c.wl_shm_pool_destroy(pool);
        self.* = .{ .gpa = gpa, .map = map, .pool = pool, .w = w, .h = h, .stride = lay.stride, .n = n };
        var made: usize = 0;
        errdefer for (self.buffers[0..made]) |b| c.wl_buffer_destroy(b);
        for (0..n) |i| {
            self.buffers[i] = c.wl_shm_pool_create_buffer(pool, @intCast(i * lay.size), @intCast(w), @intCast(h), @intCast(lay.stride), c.WL_SHM_FORMAT_XRGB8888) orelse return error.ShmFailed;
            made += 1;
            _ = c.wl_buffer_add_listener(self.buffers[i], &buffer_listener, &self.slots[i]);
        }
        return self;
    }

    pub fn destroy(self: *Swapchain) void {
        for (self.buffers[0..self.n]) |b| c.wl_buffer_destroy(b);
        c.wl_shm_pool_destroy(self.pool);
        self.map.deinit();
        self.gpa.destroy(self);
    }

    /// Pixels of buffer `i`.
    pub fn pixels(self: *Swapchain, i: usize) []u32 {
        const per = @as(usize, self.stride) * self.h;
        const p: [*]u32 = @ptrCast(@alignCast(self.map.mem + i * per));
        return p[0 .. @as(usize, self.w) * self.h];
    }

    pub fn nextFree(self: *Swapchain) ?usize {
        return pickFree(self.slots[0..self.n]);
    }

    pub fn damage(self: *Swapchain, x: i32, y: i32, w: u32, h: u32) void {
        addDamage(self.slots[0..self.n], x, y, w, h);
    }

    /// Show buffer `i` on `surface` (the caller painted `takeDamage` into it).
    pub fn present(self: *Swapchain, i: usize, surface: *c.wl_surface, dmg: Damage) void {
        self.slots[i].busy = true;
        c.wl_surface_attach(surface, self.buffers[i], 0, 0);
        if (!dmg.isEmpty()) c.wl_surface_damage_buffer(surface, dmg.x0, dmg.y0, dmg.x1 - dmg.x0, dmg.y1 - dmg.y0);
        c.wl_surface_commit(surface);
    }
};

fn onRelease(data: ?*anyopaque, _: ?*c.wl_buffer) callconv(.c) void {
    const slot: *Slot = @ptrCast(@alignCast(data.?));
    slot.busy = false;
}

const buffer_listener: c.wl_buffer_listener = .{ .release = onRelease };

const t = std.testing;

test "a pool never exceeds what wl_shm can address" {
    const gib: usize = 1 << 30;
    try t.expectEqual(gib, try poolBytes(gib, 1));
    try t.expectError(error.BadSize, poolBytes(gib, 2)); // 2 GiB > int32
    try t.expectError(error.BadSize, poolBytes(gib, 3));
    try t.expectEqual(@as(usize, std.math.maxInt(i32)), try poolBytes(std.math.maxInt(i32), 1));
    try t.expectError(error.BadSize, poolBytes(std.math.maxInt(usize), 2)); // overflow
    // The largest buffer felt accepts, three times over, does not fit.
    const lay = try copy.bufferLayout(copy.max_side, copy.max_side);
    try t.expectError(error.BadSize, poolBytes(lay.size, max_buffers));
}

test "damage is the bounding box of what was added" {
    var d: Damage = .{};
    try t.expect(d.isEmpty());
    d.add(10, 10, 5, 5);
    d.add(30, 4, 2, 2);
    try t.expectEqual(Damage{ .x0 = 10, .y0 = 4, .x1 = 32, .y1 = 15 }, d);
    d.add(0, 0, 0, 9); // empty: no change
    try t.expectEqual(@as(i32, 10), d.x0);
}

test "a reused buffer misses what was painted into the other one" {
    var slots = [2]Slot{ .{}, .{} };
    // Frame 1: everything painted into buffer 0 and shown.
    addDamage(&slots, 0, 0, 100, 100);
    try t.expectEqual(Damage{ .x0 = 0, .y0 = 0, .x1 = 100, .y1 = 100 }, takeDamage(&slots[0]));
    slots[0].busy = true;
    // Frame 2: a small change; buffer 1 is the free one and owes the whole first frame plus it.
    addDamage(&slots, 40, 40, 10, 10);
    try t.expectEqual(@as(?usize, 1), pickFree(&slots));
    try t.expectEqual(Damage{ .x0 = 0, .y0 = 0, .x1 = 100, .y1 = 100 }, takeDamage(&slots[1]));
    slots[1].busy = true;
    // The compositor releases buffer 0: it owes only the small change.
    slots[0].busy = false;
    try t.expectEqual(@as(?usize, 0), pickFree(&slots));
    try t.expectEqual(Damage{ .x0 = 40, .y0 = 40, .x1 = 50, .y1 = 50 }, takeDamage(&slots[0]));
    // Both busy: nothing to paint into.
    slots[0].busy = true;
    try t.expectEqual(@as(?usize, null), pickFree(&slots));
}

test "a mapping is writable, sized, and close-on-exec" {
    const m = try Mapping.create("felt-test", 4096);
    defer m.deinit();
    m.mem[0] = 42;
    m.mem[4095] = 7;
    try t.expectEqual(@as(u8, 42), m.mem[0]);
    try t.expect(c.fcntl(m.fd, c.F_GETFD) & c.FD_CLOEXEC != 0);
}
