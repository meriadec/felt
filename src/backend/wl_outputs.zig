//! Outputs: the compositor's screens (wl_output + xdg-output) and the pure layout
//! math of the picker. The frozen screen is one composite image at the scale `S`
//! of the sharpest output (native px per logical px); each output's copy is
//! blitted into its rectangle of it with nearest neighbour. A selection inside one
//! output is cropped from that output's native copy; one that straddles outputs is
//! cropped from the composite at `S`.
const std = @import("std");
const wl = @import("wl.zig");

const c = wl.c;

/// An integer rectangle (x, y, w, h), in composite px unless said otherwise.
pub const Rect = struct { x: i32, y: i32, w: u32, h: u32 };

/// One output: logical position and size (compositor units), native pixel size.
pub const Geom = struct {
    x: i32,
    y: i32,
    w: u32,
    h: u32,
    pw: u32,
    ph: u32,

    /// Native px per logical px, horizontally.
    pub fn scale(self: Geom) f64 {
        return @as(f64, @floatFromInt(self.pw)) / @as(f64, @floatFromInt(self.w));
    }
};

/// Native size seen in the logical orientation: a 90 or 270 degree transform
/// (odd wl_output.transform values, flipped ones included) swaps the mode.
pub fn nativeSize(mode_w: u32, mode_h: u32, transform: i32) [2]u32 {
    return if (transform & 1 != 0) .{ mode_h, mode_w } else .{ mode_w, mode_h };
}

/// `origin + len` clamped to the i32 range: the numbers come from the compositor.
fn far(origin: i32, len: u32) i32 {
    return @intCast(@min(@as(i64, origin) + len, std.math.maxInt(i32)));
}

pub const Layout = struct {
    geoms: []const Geom,
    /// Origin and size of the bounding box of all outputs, logical.
    bx: i32,
    by: i32,
    bw: u32,
    bh: u32,
    /// Composite px per logical px: the largest output scale.
    s: f64,

    pub fn init(geoms: []const Geom) Layout {
        std.debug.assert(geoms.len > 0);
        var x0: i32 = std.math.maxInt(i32);
        var y0: i32 = std.math.maxInt(i32);
        var x1: i32 = std.math.minInt(i32);
        var y1: i32 = std.math.minInt(i32);
        var s: f64 = 0;
        for (geoms) |g| {
            x0 = @min(x0, g.x);
            y0 = @min(y0, g.y);
            x1 = @max(x1, far(g.x, g.w));
            y1 = @max(y1, far(g.y, g.h));
            s = @max(s, g.scale());
        }
        return .{ .geoms = geoms, .bx = x0, .by = y0, .bw = @intCast(@as(i64, x1) - x0), .bh = @intCast(@as(i64, y1) - y0), .s = s };
    }

    fn edge(self: Layout, logical: i32, origin: i32) i32 {
        const v = @round(@as(f64, @floatFromInt(@as(i64, logical) - origin)) * self.s);
        return @intFromFloat(std.math.clamp(v, std.math.minInt(i32), std.math.maxInt(i32)));
    }

    /// Size of the composite image.
    pub fn size(self: Layout) [2]u32 {
        return .{ @intCast(self.edge(far(self.bx, self.bw), self.bx)), @intCast(self.edge(far(self.by, self.bh), self.by)) };
    }

    /// Where output `i` lies in the composite. Edges are rounded, not sizes: two
    /// outputs that share a logical edge share the composite edge (no gap, no overlap).
    pub fn dest(self: Layout, i: usize) Rect {
        const g = self.geoms[i];
        const x0 = self.edge(g.x, self.bx);
        const y0 = self.edge(g.y, self.by);
        const x1 = self.edge(far(g.x, g.w), self.bx);
        const y1 = self.edge(far(g.y, g.h), self.by);
        return .{ .x = x0, .y = y0, .w = @intCast(x1 - x0), .h = @intCast(y1 - y0) };
    }

    /// A rectangle of the logical layout (a window) in composite px, edges rounded like the
    /// outputs' own so that it lines up with them. It is clipped to the outputs' bounding box
    /// first (the numbers come from the compositor's tree, in any range); null if nothing is left.
    pub fn rectToComposite(self: Layout, x: i32, y: i32, w: u32, h: u32) ?Rect {
        const lx0: i64 = @max(x, self.bx);
        const ly0: i64 = @max(y, self.by);
        const lx1: i64 = @min(@as(i64, x) + w, @as(i64, self.bx) + self.bw);
        const ly1: i64 = @min(@as(i64, y) + h, @as(i64, self.by) + self.bh);
        if (lx1 <= lx0 or ly1 <= ly0) return null;
        const x0 = self.edge(@intCast(lx0), self.bx);
        const y0 = self.edge(@intCast(ly0), self.by);
        const x1 = self.edge(@intCast(lx1), self.bx);
        const y1 = self.edge(@intCast(ly1), self.by);
        if (x1 <= x0 or y1 <= y0) return null;
        return .{ .x = x0, .y = y0, .w = @intCast(x1 - x0), .h = @intCast(y1 - y0) };
    }

    /// A pointer position local to output `i`'s surface (logical px, may lie outside
    /// it during a grab) as a point of the composite.
    pub fn toComposite(self: Layout, i: usize, lx: f64, ly: f64) [2]f64 {
        const g = self.geoms[i];
        return .{
            (lx + @as(f64, @floatFromInt(@as(i64, g.x) - self.bx))) * self.s,
            (ly + @as(f64, @floatFromInt(@as(i64, g.y) - self.by))) * self.s,
        };
    }

    /// The output whose composite rectangle holds the point.
    pub fn outputAt(self: Layout, x: f64, y: f64) ?usize {
        for (0..self.geoms.len) |i| {
            const d = self.dest(i);
            if (x >= @as(f64, @floatFromInt(d.x)) and x < @as(f64, @floatFromInt(d.x + @as(i32, @intCast(d.w)))) and
                y >= @as(f64, @floatFromInt(d.y)) and y < @as(f64, @floatFromInt(d.y + @as(i32, @intCast(d.h))))) return i;
        }
        return null;
    }

    /// The output that holds the whole rectangle, if one does.
    pub fn within(self: Layout, r: Rect) ?usize {
        for (0..self.geoms.len) |i| {
            const d = self.dest(i);
            if (r.x >= d.x and r.y >= d.y and r.x + @as(i32, @intCast(r.w)) <= d.x + @as(i32, @intCast(d.w)) and
                r.y + @as(i32, @intCast(r.h)) <= d.y + @as(i32, @intCast(d.h))) return i;
        }
        return null;
    }

    /// A composite rectangle inside output `i`, in that output's native px.
    pub fn native(self: Layout, i: usize, r: Rect) Rect {
        const d = self.dest(i);
        const g = self.geoms[i];
        const fx = @as(f64, @floatFromInt(g.pw)) / @as(f64, @floatFromInt(d.w));
        const fy = @as(f64, @floatFromInt(g.ph)) / @as(f64, @floatFromInt(d.h));
        const x0: i32 = @intFromFloat(@round(@as(f64, @floatFromInt(r.x - d.x)) * fx));
        const y0: i32 = @intFromFloat(@round(@as(f64, @floatFromInt(r.y - d.y)) * fy));
        const x1: i32 = @intFromFloat(@round(@as(f64, @floatFromInt(r.x - d.x + @as(i32, @intCast(r.w)))) * fx));
        const y1: i32 = @intFromFloat(@round(@as(f64, @floatFromInt(r.y - d.y + @as(i32, @intCast(r.h)))) * fy));
        return .{ .x = x0, .y = y0, .w = @intCast(x1 - x0), .h = @intCast(y1 - y0) };
    }
};

/// Nearest-neighbour blit of a native copy (`sw` x `sh`) into the rectangle `d` of a
/// composite `dst_w` px wide.
pub fn blit(dst: []u32, dst_w: u32, d: Rect, src: []const u32, sw: u32, sh: u32) void {
    var y: u32 = 0;
    while (y < d.h) : (y += 1) {
        const sy: usize = @min(sh - 1, @as(usize, y) * sh / d.h);
        const row = dst[@as(usize, @intCast(d.y + @as(i32, @intCast(y)))) * dst_w ..];
        var x: u32 = 0;
        while (x < d.w) : (x += 1) {
            const sx: usize = @min(sw - 1, @as(usize, x) * sw / d.w);
            row[@intCast(d.x + @as(i32, @intCast(x)))] = src[sy * sw + sx];
        }
    }
}

// ---- the protocol side ----

pub const Info = struct {
    geom: Geom,
    /// Owned by the `List`; empty if the compositor sent none.
    name: []const u8,
    output: *c.wl_output,
};

pub const List = struct {
    gpa: std.mem.Allocator,
    items: []Info,

    pub fn deinit(self: *List) void {
        for (self.items) |it| {
            self.gpa.free(it.name);
            c.wl_output_release(it.output);
        }
        self.gpa.free(self.items);
    }

    pub fn geoms(self: *const List, buf: []Geom) []const Geom {
        for (self.items, 0..) |it, i| buf[i] = it.geom;
        return buf[0..self.items.len];
    }
};

const Pending = struct {
    gpa: std.mem.Allocator,
    output: *c.wl_output,
    x: i32 = 0,
    y: i32 = 0,
    transform: i32 = 0,
    mode_w: u32 = 0,
    mode_h: u32 = 0,
    int_scale: i32 = 1,
    lx: i32 = 0,
    ly: i32 = 0,
    lw: u32 = 0,
    lh: u32 = 0,
    have_xdg: bool = false,
    name: ?[]u8 = null,
};

/// Null once `collect` has returned: the outputs it keeps go on receiving events (a hotplug, a
/// transform) but their listener no longer has anywhere to record them.
fn pend(data: ?*anyopaque) ?*Pending {
    return @ptrCast(@alignCast(data));
}

fn onGeometry(data: ?*anyopaque, _: ?*c.wl_output, x: i32, y: i32, _: i32, _: i32, _: i32, _: [*c]const u8, _: [*c]const u8, transform: i32) callconv(.c) void {
    const p = pend(data) orelse return;
    p.x = x;
    p.y = y;
    p.transform = transform;
}
fn onMode(data: ?*anyopaque, _: ?*c.wl_output, flags: u32, w: i32, h: i32, _: i32) callconv(.c) void {
    if (flags & c.WL_OUTPUT_MODE_CURRENT == 0 or w <= 0 or h <= 0) return;
    const p = pend(data) orelse return;
    p.mode_w = @intCast(w);
    p.mode_h = @intCast(h);
}
fn onDone(_: ?*anyopaque, _: ?*c.wl_output) callconv(.c) void {}
fn onScale(data: ?*anyopaque, _: ?*c.wl_output, factor: i32) callconv(.c) void {
    (pend(data) orelse return).int_scale = @max(1, factor);
}
fn onName(data: ?*anyopaque, _: ?*c.wl_output, name: [*c]const u8) callconv(.c) void {
    const p = pend(data) orelse return;
    if (p.name == null) p.name = p.gpa.dupe(u8, std.mem.span(name)) catch null;
}
fn onDescription(_: ?*anyopaque, _: ?*c.wl_output, _: [*c]const u8) callconv(.c) void {}

const output_listener: c.wl_output_listener = .{ .geometry = onGeometry, .mode = onMode, .done = onDone, .scale = onScale, .name = onName, .description = onDescription };

fn onLogicalPosition(data: ?*anyopaque, _: ?*c.zxdg_output_v1, x: i32, y: i32) callconv(.c) void {
    const p = pend(data) orelse return;
    p.lx = x;
    p.ly = y;
    p.have_xdg = true;
}
fn onLogicalSize(data: ?*anyopaque, _: ?*c.zxdg_output_v1, w: i32, h: i32) callconv(.c) void {
    const p = pend(data) orelse return;
    p.lw = @intCast(@max(0, w));
    p.lh = @intCast(@max(0, h));
}
fn onXdgDone(_: ?*anyopaque, _: ?*c.zxdg_output_v1) callconv(.c) void {}
fn onXdgName(_: ?*anyopaque, _: ?*c.zxdg_output_v1, _: [*c]const u8) callconv(.c) void {}
fn onXdgDescription(_: ?*anyopaque, _: ?*c.zxdg_output_v1, _: [*c]const u8) callconv(.c) void {}

const xdg_listener: c.zxdg_output_v1_listener = .{ .logical_position = onLogicalPosition, .logical_size = onLogicalSize, .done = onXdgDone, .name = onXdgName, .description = onXdgDescription };

/// Bind every wl_output and read its geometry and mode, and the logical position
/// and size from xdg-output (without it: the wl_output position and the mode over
/// the integer scale). Outputs with no mode are skipped.
pub fn collect(gpa: std.mem.Allocator, conn: *wl.Connection) !List {
    var pending: std.ArrayList(*Pending) = .empty;
    // The wl_outputs outlive this call and keep their listener: once `pending` is freed they must
    // carry no user data (see `pend`). Detached after the round trips, or here on an early error.
    var detached = false;
    defer {
        for (pending.items) |p| {
            if (!detached) c.wl_output_set_user_data(p.output, null);
            if (p.name) |n| gpa.free(n);
            gpa.destroy(p);
        }
        pending.deinit(gpa);
    }
    const xdg_mgr: ?*c.zxdg_output_manager_v1 = if (conn.find("zxdg_output_manager_v1")) |g|
        try conn.bind(c.zxdg_output_manager_v1, &c.zxdg_output_manager_v1_interface, g, 3)
    else
        null;
    defer if (xdg_mgr) |m| c.zxdg_output_manager_v1_destroy(m);

    var made: std.ArrayList(*c.zxdg_output_v1) = .empty;
    defer {
        for (made.items) |x| c.zxdg_output_v1_destroy(x);
        made.deinit(gpa);
    }
    for (conn.globals.items) |g| {
        if (!std.mem.eql(u8, g.interface, "wl_output")) continue;
        const out = try conn.bind(c.wl_output, &c.wl_output_interface, g, 4);
        const p = try gpa.create(Pending);
        p.* = .{ .gpa = gpa, .output = out };
        try pending.append(gpa, p);
        _ = c.wl_output_add_listener(out, &output_listener, p);
        if (xdg_mgr) |m| {
            const x = c.zxdg_output_manager_v1_get_xdg_output(m, out) orelse return error.BindFailed;
            try made.append(gpa, x);
            _ = c.zxdg_output_v1_add_listener(x, &xdg_listener, p);
        }
    }
    _ = c.wl_display_roundtrip(conn.display);
    _ = c.wl_display_roundtrip(conn.display);
    for (pending.items) |p| c.wl_output_set_user_data(p.output, null);
    detached = true;

    var items: std.ArrayList(Info) = .empty;
    errdefer {
        for (items.items) |it| {
            gpa.free(it.name);
            c.wl_output_release(it.output);
        }
        items.deinit(gpa);
    }
    for (pending.items) |p| {
        if (p.mode_w == 0 or p.mode_h == 0) {
            c.wl_output_release(p.output);
            continue;
        }
        const nat = nativeSize(p.mode_w, p.mode_h, p.transform);
        const geom: Geom = if (p.have_xdg and p.lw > 0 and p.lh > 0)
            .{ .x = p.lx, .y = p.ly, .w = p.lw, .h = p.lh, .pw = nat[0], .ph = nat[1] }
        else
            .{ .x = p.x, .y = p.y, .w = nat[0] / @as(u32, @intCast(p.int_scale)), .h = nat[1] / @as(u32, @intCast(p.int_scale)), .pw = nat[0], .ph = nat[1] };
        const name = try gpa.dupe(u8, p.name orelse "");
        try items.append(gpa, .{ .geom = geom, .name = name, .output = p.output });
    }
    return .{ .gpa = gpa, .items = try items.toOwnedSlice(gpa) };
}

const t = std.testing;

const one_x: Geom = .{ .x = 0, .y = 0, .w = 1920, .h = 1080, .pw = 1920, .ph = 1080 };
const two_x: Geom = .{ .x = 1920, .y = 0, .w = 1280, .h = 720, .pw = 2560, .ph = 1440 };

test "one output: the composite is its native size, a selection keeps its size" {
    const l = Layout.init(&.{one_x});
    try t.expectEqual([2]u32{ 1920, 1080 }, l.size());
    try t.expectEqual(@as(?usize, 0), l.within(.{ .x = 100, .y = 100, .w = 400, .h = 300 }));
    try t.expectEqual(Rect{ .x = 100, .y = 100, .w = 400, .h = 300 }, l.native(0, .{ .x = 100, .y = 100, .w = 400, .h = 300 }));
}

test "scales 1 and 2: S is 2, a selection in the 1x output is cropped at its native resolution" {
    const l = Layout.init(&.{ one_x, two_x });
    try t.expectEqual(@as(f64, 2), l.s);
    try t.expectEqual([2]u32{ 6400, 2160 }, l.size());
    try t.expectEqual(Rect{ .x = 0, .y = 0, .w = 3840, .h = 2160 }, l.dest(0));
    try t.expectEqual(Rect{ .x = 3840, .y = 0, .w = 2560, .h = 1440 }, l.dest(1));
    // 800x600 composite px in the 1x output = 400x300 native px; in the 2x output, 800x600 native.
    const sel_a: Rect = .{ .x = 200, .y = 200, .w = 800, .h = 600 };
    try t.expectEqual(@as(?usize, 0), l.within(sel_a));
    try t.expectEqual(Rect{ .x = 100, .y = 100, .w = 400, .h = 300 }, l.native(0, sel_a));
    const sel_b: Rect = .{ .x = 4000, .y = 100, .w = 800, .h = 600 };
    try t.expectEqual(@as(?usize, 1), l.within(sel_b));
    try t.expectEqual(Rect{ .x = 160, .y = 100, .w = 800, .h = 600 }, l.native(1, sel_b));
}

test "a selection across scales 1 and 2 is none of the outputs: composite at S, no gap, no shift" {
    const l = Layout.init(&.{ one_x, two_x });
    try t.expectEqual(@as(?usize, null), l.within(.{ .x = 3800, .y = 100, .w = 100, .h = 100 }));
    const gpa = t.allocator;
    const w, const h = l.size();
    const comp = try gpa.alloc(u32, @as(usize, w) * h);
    defer gpa.free(comp);
    @memset(comp, 0);
    const a = try gpa.alloc(u32, 1920 * 1080);
    defer gpa.free(a);
    @memset(a, 1);
    const b = try gpa.alloc(u32, 2560 * 1440);
    defer gpa.free(b);
    @memset(b, 2);
    blit(comp, w, l.dest(0), a, 1920, 1080);
    blit(comp, w, l.dest(1), b, 2560, 1440);
    // The seam: x = 3839 is the 1x output, x = 3840 the 2x one, on every row of the 2x output.
    for ([_]usize{ 0, 700, 1439 }) |y| {
        try t.expectEqual(@as(u32, 1), comp[y * w + 3839]);
        try t.expectEqual(@as(u32, 2), comp[y * w + 3840]);
    }
    // No hole inside the outputs.
    for (0..2160) |y| for (0..3840) |x| try t.expectEqual(@as(u32, 1), comp[y * w + x]);
    for (0..1440) |y| for (3840..6400) |x| try t.expectEqual(@as(u32, 2), comp[y * w + x]);
}

test "fractional scale 1.5 next to 1: the rectangles tile" {
    const a: Geom = .{ .x = 0, .y = 0, .w = 1280, .h = 720, .pw = 1920, .ph = 1080 };
    const b: Geom = .{ .x = 1280, .y = 0, .w = 1920, .h = 1080, .pw = 1920, .ph = 1080 };
    const l = Layout.init(&.{ a, b });
    try t.expectEqual(@as(f64, 1.5), l.s);
    try t.expectEqual([2]u32{ 4800, 1620 }, l.size());
    const da = l.dest(0);
    const db = l.dest(1);
    try t.expectEqual(da.x + @as(i32, @intCast(da.w)), db.x);
    try t.expectEqual(@as(u32, 4800), @as(u32, @intCast(db.x)) + db.w);
}

test "a drag from one output to the other covers both" {
    const l = Layout.init(&.{ one_x, two_x });
    // Press on output 0 at local (1900, 500); the grab keeps sending output 0 coordinates
    // past its edge (2100), where output 1 would say local (180, 500): the same point.
    const press = l.toComposite(0, 1900, 500);
    const grab = l.toComposite(0, 2100, 500);
    const other = l.toComposite(1, 180, 500);
    try t.expectEqual(grab[0], other[0]);
    try t.expectEqual(grab[1], other[1]);
    try t.expectEqual(@as(?usize, 0), l.outputAt(press[0], press[1]));
    try t.expectEqual(@as(?usize, 1), l.outputAt(other[0], other[1]));
    // The rectangle spans the seam (x = 3840): no output holds it whole.
    const r: Rect = .{ .x = @intFromFloat(press[0]), .y = @intFromFloat(press[1]), .w = @intFromFloat(other[0] - press[0]), .h = 100 };
    try t.expectEqual(@as(?usize, null), l.within(r));
    try t.expect(r.x < 3840 and r.x + @as(i32, @intCast(r.w)) > 3840);
}

test "an output left of the origin moves the bounding box" {
    const left: Geom = .{ .x = -1920, .y = 100, .w = 1920, .h = 1080, .pw = 1920, .ph = 1080 };
    const l = Layout.init(&.{ left, one_x });
    try t.expectEqual(@as(i32, -1920), l.bx);
    try t.expectEqual([2]u32{ 3840, 1180 }, l.size());
    try t.expectEqual(Rect{ .x = 0, .y = 100, .w = 1920, .h = 1080 }, l.dest(0));
    try t.expectEqual([2]f64{ 1920, 0 }, l.toComposite(1, 0, 0));
}

test "a rotated output swaps its mode" {
    try t.expectEqual([2]u32{ 1080, 1920 }, nativeSize(1920, 1080, 1));
    try t.expectEqual([2]u32{ 1920, 1080 }, nativeSize(1920, 1080, 0));
    try t.expectEqual([2]u32{ 1080, 1920 }, nativeSize(1920, 1080, 7));
}

test "a window of the layout lands in composite px, lined up with its output" {
    const geoms = [_]Geom{
        .{ .x = 0, .y = 0, .w = 1920, .h = 1080, .pw = 1920, .ph = 1080 },
        .{ .x = 1920, .y = 0, .w = 1280, .h = 720, .pw = 2560, .ph = 1440 },
    };
    const l = Layout.init(&geoms);
    const w = l.rectToComposite(1800, 100, 400, 300).?; // straddles the two outputs
    try std.testing.expectEqual(Rect{ .x = 3600, .y = 200, .w = 800, .h = 600 }, w);
    // A window that fills an output is that output's rectangle.
    try std.testing.expectEqual(l.dest(1), l.rectToComposite(1920, 0, 1280, 720).?);
}

test "a window beyond the outputs is clipped, a stray one dropped, no number overflows" {
    const geoms = [_]Geom{.{ .x = -100, .y = 50, .w = 1920, .h = 1080, .pw = 1920, .ph = 1080 }};
    const l = Layout.init(&geoms);
    try std.testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 1920, .h = 1080 }, l.rectToComposite(-5000, -5000, 20000, 20000).?);
    try std.testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 100, .h = 1080 }, l.rectToComposite(-300, 0, 300, 4000).?);
    // x + w would overflow an i32.
    const max = std.math.maxInt(i32);
    try std.testing.expectEqual(Rect{ .x = 1820, .y = 0, .w = 100, .h = 1080 }, l.rectToComposite(1720, std.math.minInt(i32), std.math.maxInt(u32), std.math.maxInt(u32)).?);
    try std.testing.expectEqual(@as(?Rect, null), l.rectToComposite(max, max, 10, 10));
    try std.testing.expectEqual(@as(?Rect, null), l.rectToComposite(5000, 0, 10, 10));
    try std.testing.expectEqual(@as(?Rect, null), l.rectToComposite(0, 0, 0, 10));
}

test "outputs at the edge of the i32 range do not overflow" {
    const max = std.math.maxInt(i32);
    const geoms = [_]Geom{
        .{ .x = max - 10, .y = 0, .w = 1920, .h = 1080, .pw = 1920, .ph = 1080 },
        .{ .x = std.math.minInt(i32), .y = 0, .w = std.math.maxInt(u32), .h = 1080, .pw = 1920, .ph = 1080 },
    };
    const l = Layout.init(&geoms);
    _ = l.size();
    _ = l.dest(0);
    _ = l.dest(1);
    _ = l.toComposite(0, 1, 1);
    try std.testing.expectEqual(far(max, 5), max);
}

test "an output event after collect reaches no freed memory, and the geometry stays as collected" {
    const mock_mod = @import("wl_mock.zig");
    var mock: mock_mod.Mock = undefined;
    const conn = try mock_mod.Mock.start(t.allocator, &mock, &.{"wl_output"});
    var list = try collect(t.allocator, conn);
    try t.expectEqual(@as(usize, 1), list.items.len);
    try t.expectEqualStrings("MOCK-1", list.items[0].name);
    try t.expectEqual(Geom{ .x = 0, .y = 0, .w = 1920, .h = 1080, .pw = 1920, .ph = 1080 }, list.items[0].geom);
    // The listener's record (`Pending`) is gone: the kept output must not point to it.
    try t.expect(c.wl_output_get_user_data(list.items[0].output) == null);
    // The compositor then moves and rotates the output, and renames it (kanshi, swaymsg output ...).
    var a: mock_mod.Args = .{};
    _ = a.int(100).int(50).int(600).int(340).int(0).str("make").str("model").int(1);
    mock.send(0, a.bytes());
    a = .{};
    _ = a.int(1).int(800).int(600).int(60000);
    mock.send(1, a.bytes());
    a = .{};
    _ = a.str("OTHER");
    mock.send(4, a.bytes());
    mock.send(2, "");
    try t.expect(c.wl_display_roundtrip(conn.display) >= 0);
    try t.expectEqualStrings("MOCK-1", list.items[0].name);
    try t.expectEqual(@as(u32, 1920), list.items[0].geom.w);
    list.deinit();
    conn.deinit();
    mock.finish();
}
