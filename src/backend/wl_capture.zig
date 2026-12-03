//! The Wayland capture picker (`felt --capture` under a Wayland compositor):
//! copy every output, show the frozen composite dimmed in one layer-shell
//! overlay per output, run the picker (core/picker.zig) on the pointer and the
//! keyboard, and return the chosen part as a canvas. Cancelled: null.
//!
//! The composite is at the scale `S` of the sharpest output; each overlay shows
//! its slice of it (a buffer of the slice's size, put on the output's logical
//! size by wp_viewporter when they differ). A selection inside one output is
//! cut from that output's native copy; one that straddles outputs from the
//! composite. The pointer is grabbed implicitly during a drag, so its
//! coordinates stay relative to the surface where the press happened, outside it
//! when the drag went over another output: they are mapped through that surface.
const std = @import("std");
const core = @import("core");
const wl = @import("wl");
const config = @import("../config.zig");
const shared = @import("capture_options.zig");
const sway_tree = @import("sway_tree.zig");

const c = wl.c;
const outputs = wl.outputs;
const Canvas = core.canvas.Canvas;
const Rect = core.geom.Rect;
const input = core.input;

pub const Options = shared.Options;

/// How long to wait after the overlays are gone for the screen to repaint, ms.
const min_settle_ms = shared.min_settle_ms;

/// The wait before a live copy: the delay, but never less than the settle time.
pub fn waitMs(delay_ms: u32) u32 {
    return @max(delay_ms, min_settle_ms);
}

/// One output's copy at its native size.
pub const Native = struct { w: u32, h: u32, pixels: []u32 };

/// A copy of the output, upright. Its size must be the output's native size in the logical
/// orientation: anything else would be stretched into place, a wrong picture without a word.
fn copyChecked(gpa: std.mem.Allocator, copier: wl.copy.Copier, it: outputs.Info) !wl.copy.Shot {
    const shot = copier.copyOutput(gpa, it.output) catch |err| {
        std.debug.print("felt: cannot copy output {s}: {s}\n", .{ it.name, @errorName(err) });
        return error.CopyFailed;
    };
    sizeMatches(shot, it.geom) catch |err| {
        std.debug.print("felt: the copy of output {s} is {d}x{d}, expected {d}x{d} (transform {d})\n", .{ it.name, shot.w, shot.h, it.geom.pw, it.geom.ph, shot.transform });
        shot.deinit(gpa);
        return err;
    };
    return shot;
}

fn sizeMatches(shot: wl.copy.Shot, g: outputs.Geom) error{CopySizeMismatch}!void {
    if (shot.w != g.pw or shot.h != g.ph) return error.CopySizeMismatch;
}

fn rectOf(d: outputs.Rect) Rect {
    return Rect.fromSize(d.x, d.y, @intCast(d.w), @intCast(d.h));
}

/// The whole screen as one image at the layout's scale, outputs side by side
/// (gaps stay black).
pub fn compose(gpa: std.mem.Allocator, layout: outputs.Layout, natives: []const Native) !Canvas {
    const size = layout.size();
    var cv = try Canvas.init(gpa, size[0], size[1]);
    errdefer cv.deinit(gpa);
    @memset(cv.pixels, 0xFF000000);
    for (natives, 0..) |n, i| outputs.blit(cv.pixels, size[0], layout.dest(i), n.pixels, n.w, n.h);
    return cv;
}

/// The selection `r` (composite px) as an image: from the native copy of the
/// output that holds it whole, else from the composite.
pub fn cropSelection(gpa: std.mem.Allocator, layout: outputs.Layout, natives: []const Native, frozen: *const Canvas, r: Rect) !Canvas {
    const sel: outputs.Rect = .{ .x = r.x0, .y = r.y0, .w = @intCast(r.width()), .h = @intCast(r.height()) };
    if (layout.within(sel)) |i| {
        const n = layout.native(i, sel);
        const src: Canvas = .{ .width = natives[i].w, .height = natives[i].h, .pixels = natives[i].pixels };
        return core.picker.crop(gpa, &src, Rect.fromSize(n.x, n.y, @intCast(n.w), @intCast(n.h)));
    }
    return core.picker.crop(gpa, frozen, r);
}

/// The picker event for a key press, by evdev code.
pub fn keyEvent(code: u32) ?input.Event {
    return switch (wl.input.keyOf(code)) {
        .escape => .{ .key = .{ .key = .{ .named = .escape } } },
        .tab => .{ .key = .{ .key = .{ .named = .tab } } },
        else => null,
    };
}

const Surf = struct {
    layer: *c.zwlr_layer_surface_v1,
    surface: *c.wl_surface,
    viewport: ?*c.wp_viewport = null,
    chain: ?*wl.shm.Swapchain = null,
    configured: bool = false,
    closed: bool = false,
    /// Painted into the frame since it was last shown.
    dirty: bool = false,
};

fn surfOf(data: ?*anyopaque) *Surf {
    return @ptrCast(@alignCast(data.?));
}

fn onConfigure(data: ?*anyopaque, ls: ?*c.zwlr_layer_surface_v1, serial: u32, _: u32, _: u32) callconv(.c) void {
    c.zwlr_layer_surface_v1_ack_configure(ls, serial);
    surfOf(data).configured = true;
}

fn onClosed(data: ?*anyopaque, _: ?*c.zwlr_layer_surface_v1) callconv(.c) void {
    surfOf(data).closed = true;
}

const layer_listener: c.zwlr_layer_surface_v1_listener = .{ .configure = onConfigure, .closed = onClosed };

const Capture = struct {
    layout: outputs.Layout,
    surfs: []Surf = &.{},
    /// Surfaces created and not yet destroyed (the first `live` of `surfs`).
    live: usize = 0,
    picker: core.picker.Picker,
    /// The surface that has the pointer (and keeps it during a drag).
    focus: ?usize = null,
    shape_mgr: ?*c.wp_cursor_shape_manager_v1 = null,
    shape_dev: ?*c.wp_cursor_shape_device_v1 = null,
    shape_for: ?*c.wl_pointer = null,
    inp: *wl.input.Input = undefined,
    need_render: bool = true,

    /// Take the overlays down (idempotent).
    fn closeOverlays(self: *Capture) void {
        for (self.surfs[0..self.live]) |*s| {
            if (s.chain) |ch| ch.destroy();
            if (s.viewport) |v| c.wp_viewport_destroy(v);
            c.zwlr_layer_surface_v1_destroy(s.layer);
            c.wl_surface_destroy(s.surface);
        }
        self.live = 0;
    }

    fn allConfigured(self: *const Capture) bool {
        for (self.surfs) |s| if (!s.configured) return false;
        return true;
    }

    fn indexOf(self: *const Capture, surface: ?*c.wl_surface) ?usize {
        for (self.surfs, 0..) |s, i| if (s.surface == surface) return i;
        return null;
    }

    fn toPicker(self: *Capture, x: f64, y: f64) struct { x: f32, y: f32 } {
        const i = self.focus orelse return .{ .x = 0, .y = 0 };
        const p = self.layout.toComposite(i, x, y);
        return .{ .x = @floatCast(p[0]), .y = @floatCast(p[1]) };
    }

    fn feed(self: *Capture, ev: input.Event) void {
        if (self.picker.handle(ev).redraw) self.need_render = true;
    }

    fn crosshair(self: *Capture, serial: u32) void {
        const mgr = self.shape_mgr orelse return;
        const ptr = self.inp.pointer orelse return;
        if (self.shape_for != ptr) {
            if (self.shape_dev) |d| c.wp_cursor_shape_device_v1_destroy(d);
            self.shape_dev = c.wp_cursor_shape_manager_v1_get_pointer(mgr, ptr);
            self.shape_for = ptr;
        }
        if (self.shape_dev) |d| c.wp_cursor_shape_device_v1_set_shape(d, serial, c.WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_CROSSHAIR);
    }

    fn onEvent(ctx: ?*anyopaque, ev: wl.input.Event) void {
        const self: *Capture = @ptrCast(@alignCast(ctx.?));
        switch (ev) {
            .enter => |e| {
                self.focus = self.indexOf(e.surface);
                self.crosshair(e.serial);
                const p = self.toPicker(e.x, e.y);
                self.feed(.{ .mouse_move = .{ .x = p.x, .y = p.y } });
            },
            .leave => self.focus = null,
            .motion => |m| {
                const p = self.toPicker(m.x, m.y);
                self.feed(.{ .mouse_move = .{ .x = p.x, .y = p.y } });
            },
            .button => |b| {
                const btn: input.Button = switch (b.code) {
                    272 => .left, // BTN_LEFT
                    273 => .right, // BTN_RIGHT
                    else => return,
                };
                const p = self.toPicker(b.x, b.y);
                self.feed(if (b.pressed)
                    .{ .mouse_down = .{ .x = p.x, .y = p.y, .button = btn } }
                else
                    .{ .mouse_up = .{ .x = p.x, .y = p.y, .button = btn } });
            },
            .key => |k| if (k.pressed) if (keyEvent(k.code)) |e| self.feed(e),
            .keyboard_enter, .keymap_closed => {},
        }
    }

    /// Put the damaged part of the frame (composite px) into each overlay's buffers.
    fn distribute(self: *Capture, dmg: []const Rect) void {
        for (self.surfs, 0..) |*s, i| {
            const chain = s.chain orelse continue;
            const d = self.layout.dest(i);
            const dr = rectOf(d);
            for (dmg) |r| {
                const q = r.intersect(dr);
                if (q.isEmpty()) continue;
                chain.damage(q.x0 - d.x, q.y0 - d.y, @intCast(q.width()), @intCast(q.height()));
                s.dirty = true;
            }
        }
    }

    /// Show every overlay that changed, in a buffer the compositor has released.
    fn present(self: *Capture, frame: *const Canvas) void {
        for (self.surfs, 0..) |*s, i| {
            if (!s.dirty) continue;
            const chain = s.chain.?;
            const k = chain.nextFree() orelse continue; // retried after the next release
            const dmg = wl.shm.takeDamage(&chain.slots[k]);
            const d = self.layout.dest(i);
            const buf = chain.pixels(k);
            if (!dmg.isEmpty()) {
                const n: usize = @intCast(dmg.x1 - dmg.x0);
                var y = dmg.y0;
                while (y < dmg.y1) : (y += 1) {
                    const dst = buf[@as(usize, @intCast(y)) * d.w + @as(usize, @intCast(dmg.x0)) ..][0..n];
                    @memcpy(dst, frame.row(d.y + y, d.x + dmg.x0, d.x + dmg.x1));
                }
            }
            chain.present(k, s.surface, dmg);
            s.dirty = false;
        }
    }

    /// Overlay buffers and viewports, once every surface has its size.
    fn setup(self: *Capture, gpa: std.mem.Allocator, shm: *c.wl_shm, viewporter: ?*c.wp_viewporter, list: *const outputs.List) !void {
        for (self.surfs, 0..) |*s, i| {
            const d = self.layout.dest(i);
            const g = list.items[i].geom;
            s.chain = try wl.shm.Swapchain.create(gpa, shm, d.w, d.h, 2);
            if (d.w != g.w or d.h != g.h) {
                const vp = viewporter orelse return error.MissingViewporter;
                s.viewport = c.wp_viewporter_get_viewport(vp, s.surface);
                c.wp_viewport_set_destination(s.viewport, @intCast(g.w), @intCast(g.h));
            }
        }
    }
};

fn need(conn: *const wl.Connection, name: []const u8) !wl.Global {
    return conn.find(name) orelse {
        std.debug.print("felt: the compositor lacks {s}\n", .{name});
        return error.MissingProtocol;
    };
}

fn ms(ns: u64) f64 {
    return @as(f64, @floatFromInt(ns)) / 1e6;
}

pub fn run(gpa: std.mem.Allocator, opts: Options) !?Canvas {
    var timer = try core.sys.Timer.start();
    const conn = try wl.Connection.connect(gpa, null);
    defer conn.deinit();
    const display = conn.display;
    defer _ = c.wl_display_roundtrip(display); // runs after the overlays are destroyed
    const compositor = try conn.bind(c.wl_compositor, &c.wl_compositor_interface, try need(conn, "wl_compositor"), 4);
    defer c.wl_compositor_destroy(compositor);
    const shell = try conn.bind(c.zwlr_layer_shell_v1, &c.zwlr_layer_shell_v1_interface, try need(conn, "zwlr_layer_shell_v1"), 1);
    // v1 has no destroy request (v3 does): free the client-side proxy, which disconnecting
    // does not; the compositor drops the object with the connection. The editor outlives it.
    defer c.wl_proxy_destroy(@ptrCast(shell));
    const copier = wl.copy.Copier.init(conn) catch {
        std.debug.print("felt: the compositor lacks ext-image-copy-capture\n", .{});
        return error.MissingProtocol;
    };
    defer copier.deinit();
    const viewporter: ?*c.wp_viewporter = if (conn.find("wp_viewporter")) |g| try conn.bind(c.wp_viewporter, &c.wp_viewporter_interface, g, 1) else null;
    defer if (viewporter) |v| c.wp_viewporter_destroy(v);

    var list = try outputs.collect(gpa, conn);
    defer list.deinit();
    if (list.items.len == 0) return error.NoOutputs;
    const geoms = try gpa.alloc(outputs.Geom, list.items.len);
    defer gpa.free(geoms);
    const layout = outputs.Layout.init(list.geoms(geoms));

    // 1. Freeze the screen, before anything of ours is on it.
    const natives = try gpa.alloc(Native, list.items.len);
    defer gpa.free(natives);
    var n_shots: usize = 0;
    defer for (natives[0..n_shots]) |n| gpa.free(n.pixels);
    for (list.items) |it| {
        const shot = try copyChecked(gpa, copier, it);
        natives[n_shots] = .{ .w = shot.w, .h = shot.h, .pixels = shot.pixels };
        n_shots += 1;
    }
    const t_copy = timer.read();
    // One output shown at its native size is the copy itself.
    const size = layout.size();
    const alias = natives.len == 1 and natives[0].w == size[0] and natives[0].h == size[1];
    var frozen: Canvas = if (alias)
        .{ .width = size[0], .height = size[1], .pixels = natives[0].pixels }
    else
        try compose(gpa, layout, natives);
    defer if (!alias) frozen.deinit(gpa);
    var frame = try Canvas.init(gpa, size[0], size[1]);
    defer frame.deinit(gpa);

    var font = try core.font.Font.init(gpa, core.font_ttf);
    defer font.deinit();
    var ui_font = core.ui_font.UiFont.init(gpa, if (opts.config_path) |p| config.load(p) else .{});
    defer ui_font.deinit();
    const ctx = core.draw.Ctx{ .gpa = gpa, .font = &font, .ui = ui_font.get() };

    // The windows of sway (if it is sway), then the outputs: a click outside any window takes
    // the output. The first rectangle that holds a point wins.
    const sway = sway_tree.windows(gpa);
    defer gpa.free(sway);
    var rects = try std.ArrayList(Rect).initCapacity(gpa, sway.len + list.items.len);
    defer rects.deinit(gpa);
    for (sway) |w| if (layout.rectToComposite(w.x, w.y, w.w, w.h)) |r| rects.appendAssumeCapacity(rectOf(r));
    for (0..list.items.len) |i| rects.appendAssumeCapacity(rectOf(layout.dest(i)));
    const windows = rects.items;
    var cap: Capture = .{ .layout = layout, .picker = core.picker.Picker.init(size[0], size[1], windows, opts.delay_ms) };
    var scene = core.picker_draw.Scene{};

    // 2. One overlay per output.
    cap.surfs = try gpa.alloc(Surf, list.items.len);
    defer gpa.free(cap.surfs);
    defer cap.closeOverlays();
    for (list.items) |it| {
        const surface = c.wl_compositor_create_surface(compositor) orelse return error.SurfaceFailed;
        errdefer c.wl_surface_destroy(surface);
        const layer = c.zwlr_layer_shell_v1_get_layer_surface(shell, surface, it.output, c.ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY, "felt-capture") orelse return error.SurfaceFailed;
        cap.surfs[cap.live] = .{ .layer = layer, .surface = surface };
        cap.live += 1;
        _ = c.zwlr_layer_surface_v1_add_listener(layer, &layer_listener, &cap.surfs[cap.live - 1]);
        c.zwlr_layer_surface_v1_set_anchor(layer, c.ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP | c.ZWLR_LAYER_SURFACE_V1_ANCHOR_BOTTOM | c.ZWLR_LAYER_SURFACE_V1_ANCHOR_LEFT | c.ZWLR_LAYER_SURFACE_V1_ANCHOR_RIGHT);
        c.zwlr_layer_surface_v1_set_exclusive_zone(layer, -1);
        c.zwlr_layer_surface_v1_set_keyboard_interactivity(layer, c.ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_EXCLUSIVE);
        c.wl_surface_commit(surface);
    }

    if (conn.find("wp_cursor_shape_manager_v1")) |g| cap.shape_mgr = try conn.bind(c.wp_cursor_shape_manager_v1, &c.wp_cursor_shape_manager_v1_interface, g, 1);
    defer {
        if (cap.shape_dev) |d| c.wp_cursor_shape_device_v1_destroy(d);
        if (cap.shape_mgr) |m| c.wp_cursor_shape_manager_v1_destroy(m);
    }
    cap.inp = wl.input.Input.create(gpa, conn, .{ .ctx = &cap, .on_event = Capture.onEvent }) catch return error.NoSeat;
    defer cap.inp.destroy();

    // 3. Pick.
    var ready = false;
    var frames: u64 = 0;
    while (!cap.picker.finished()) {
        if (c.wl_display_dispatch(display) < 0) return error.ConnectionLost;
        for (cap.surfs) |s| if (s.closed) return error.OutputLost;
        if (!ready and cap.allConfigured()) {
            ready = true;
            try cap.setup(gpa, copier.shm, viewporter, &list);
            cap.need_render = true;
        }
        if (!ready or cap.picker.finished()) continue;
        if (cap.need_render) {
            const dmg = try scene.render(ctx, &cap.picker, &frozen, &frame);
            cap.distribute(dmg.slice());
            cap.need_render = false;
        }
        cap.present(&frame);
        frames += 1;
        if (frames == 1 and opts.timing)
            std.debug.print("timing: copy {d:.1} ms ({d} outputs, {d} windows), first picker frame {d:.1} ms, {d}x{d} at S={d:.2}\n", .{ ms(t_copy), list.items.len, sway.len, ms(timer.read()), size[0], size[1], layout.s });
    }

    // 4. Done. Without a delay the selection is cut from the frozen picture. With one, the
    // overlays go first (the compositor must have unmapped them), then the screen is
    // copied again after the wait, so the capture shows what is there now, without us.
    const rect = cap.picker.result orelse return null;
    if (cap.picker.delay_ms > 0) {
        cap.closeOverlays();
        _ = c.wl_display_roundtrip(display);
        core.sys.sleepNs(@as(u64, waitMs(cap.picker.delay_ms)) * std.time.ns_per_ms);
        for (list.items, natives) |it, *n| {
            gpa.free(n.pixels);
            n.pixels = &.{};
            const shot = try copyChecked(gpa, copier, it);
            n.* = .{ .w = shot.w, .h = shot.h, .pixels = shot.pixels };
        }
        if (alias) frozen.pixels = natives[0].pixels else {
            const fresh = try compose(gpa, layout, natives);
            frozen.deinit(gpa);
            frozen = fresh;
        }
    }
    return try cropSelection(gpa, layout, natives, &frozen, rect);
}

const t = std.testing;

fn fill(gpa: std.mem.Allocator, w: u32, h: u32, color: u32) !Native {
    const px = try gpa.alloc(u32, @as(usize, w) * h);
    @memset(px, color);
    return .{ .w = w, .h = h, .pixels = px };
}

// Two outputs side by side: 1x (1920x1080) then 2x (1280x720 logical, 2560x1440 native).
const two = [_]outputs.Geom{
    .{ .x = 0, .y = 0, .w = 1920, .h = 1080, .pw = 1920, .ph = 1080 },
    .{ .x = 1920, .y = 0, .w = 1280, .h = 720, .pw = 2560, .ph = 1440 },
};

test "a selection inside one output keeps that output's native resolution" {
    const layout = outputs.Layout.init(&two);
    const a = try fill(t.allocator, 1920, 1080, 0xFF0000FF);
    const b = try fill(t.allocator, 2560, 1440, 0xFFFF0000);
    defer t.allocator.free(a.pixels);
    defer t.allocator.free(b.pixels);
    var frozen = try compose(t.allocator, layout, &.{ a, b });
    defer frozen.deinit(t.allocator);
    try t.expectEqual(@as(u32, 6400), frozen.width);
    // On the 1x output, composite px are 2x logical: 800x600 composite is 400x300 native.
    var one = try cropSelection(t.allocator, layout, &.{ a, b }, &frozen, Rect.fromSize(800, 600, 800, 600));
    defer one.deinit(t.allocator);
    try t.expectEqual(@as(u32, 400), one.width);
    try t.expectEqual(@as(u32, 300), one.height);
    try t.expectEqual(@as(u32, 0xFF0000FF), one.pixels[0]);
    // On the 2x output, composite is native.
    var two_x = try cropSelection(t.allocator, layout, &.{ a, b }, &frozen, Rect.fromSize(4000, 100, 800, 600));
    defer two_x.deinit(t.allocator);
    try t.expectEqual(@as(u32, 800), two_x.width);
    try t.expectEqual(@as(u32, 0xFFFF0000), two_x.pixels[0]);
}

test "a selection over two outputs is cut from the composite at the larger scale, without a gap" {
    const layout = outputs.Layout.init(&two);
    const a = try fill(t.allocator, 1920, 1080, 0xFF0000FF);
    const b = try fill(t.allocator, 2560, 1440, 0xFFFF0000);
    defer t.allocator.free(a.pixels);
    defer t.allocator.free(b.pixels);
    var frozen = try compose(t.allocator, layout, &.{ a, b });
    defer frozen.deinit(t.allocator);
    // Logical 1800..2200 x 200..500 is composite 3600..4400 x 400..1000: the edge is at 3840.
    var shot = try cropSelection(t.allocator, layout, &.{ a, b }, &frozen, Rect.fromSize(3600, 400, 800, 600));
    defer shot.deinit(t.allocator);
    try t.expectEqual(@as(u32, 800), shot.width);
    try t.expectEqual(@as(u32, 600), shot.height);
    const row = shot.pixels[0..800];
    for (row[0..240]) |p| try t.expectEqual(@as(u32, 0xFF0000FF), p);
    for (row[240..]) |p| try t.expectEqual(@as(u32, 0xFFFF0000), p);
}

test "a selection from the pointer of either output covers both, whichever way it was dragged" {
    const layout = outputs.Layout.init(&two);
    // Press on output 0 at logical (1800, 200), release over output 1 at (2200, 500): the
    // pointer stays relative to surface 0 (implicit grab), so the release is local x = 2200.
    const press = layout.toComposite(0, 1800, 200);
    const release = layout.toComposite(0, 2200, 500);
    try t.expectEqual([2]f64{ 3600, 400 }, press);
    try t.expectEqual([2]f64{ 4400, 1000 }, release);
    // The other way round: press on output 1 (local 280, 200), release left of it (local -120, 500).
    const p2 = layout.toComposite(1, 280, 200);
    const r2 = layout.toComposite(1, -120, 500);
    try t.expectEqual([2]f64{ 4400, 400 }, p2);
    try t.expectEqual([2]f64{ 3600, 1000 }, r2);
}

test "a click outside any window selects the output it is on" {
    const layout = outputs.Layout.init(&two);
    var wins: [2]Rect = undefined;
    for (&wins, 0..) |*w, i| w.* = rectOf(layout.dest(i));
    var p = core.picker.Picker.init(6400, 2160, &wins, 0);
    const moved = layout.toComposite(1, 100, 100);
    _ = p.handle(.{ .mouse_move = .{ .x = @floatCast(moved[0]), .y = @floatCast(moved[1]) } });
    _ = p.handle(.{ .mouse_down = .{ .x = @floatCast(moved[0]), .y = @floatCast(moved[1]), .button = .left } });
    _ = p.handle(.{ .mouse_up = .{ .x = @floatCast(moved[0]), .y = @floatCast(moved[1]), .button = .left } });
    try t.expectEqual(rectOf(layout.dest(1)), p.result.?);
}

test "the wait before a live copy is the delay, at least the settle time" {
    try t.expectEqual(@as(u32, 100), waitMs(0));
    try t.expectEqual(@as(u32, 100), waitMs(50));
    try t.expectEqual(@as(u32, 1000), waitMs(1000));
}

test "Esc and Tab are read by their evdev codes" {
    try t.expectEqual(input.Event{ .key = .{ .key = .{ .named = .tab } } }, keyEvent(15).?);
    try t.expectEqual(input.Event{ .key = .{ .key = .{ .named = .escape } } }, keyEvent(1).?);
    try t.expect(keyEvent(30) == null);
}

test "Tab acts on the key press, not on its release, and keeps the delay it switched on" {
    var cap: Capture = .{ .layout = outputs.Layout.init(&two), .picker = core.picker.Picker.init(3200, 1080, &.{}, 0) };
    Capture.onEvent(&cap, .{ .key = .{ .code = 15, .pressed = true } });
    try t.expectEqual(@as(u32, 1000), cap.picker.delay_ms);
    Capture.onEvent(&cap, .{ .key = .{ .code = 15, .pressed = false } });
    try t.expectEqual(@as(u32, 1000), cap.picker.delay_ms); // the release did not toggle it back
    Capture.onEvent(&cap, .{ .key = .{ .code = 15, .pressed = true } });
    try t.expectEqual(@as(u32, 0), cap.picker.delay_ms);
}

test "a copy whose size is not the output's native size is refused, not stretched" {
    const g: outputs.Geom = .{ .x = 0, .y = 0, .w = 1920, .h = 1080, .pw = 1920, .ph = 1080 };
    var px: [1]u32 = undefined;
    const ok: wl.copy.Shot = .{ .w = 1920, .h = 1080, .pixels = &px, .transform = 0 };
    try sizeMatches(ok, g);
    var wrong = ok;
    wrong.w = 1080; // a rotated copy that was not turned back
    wrong.h = 1920;
    try t.expectError(error.CopySizeMismatch, sizeMatches(wrong, g));
    wrong = ok;
    wrong.h = 1079;
    try t.expectError(error.CopySizeMismatch, sizeMatches(wrong, g));
}
