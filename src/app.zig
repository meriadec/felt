//! App: wires the core together for one image (font, document, editor,
//! compositor) and runs editor commands that need IO: save and copy.
//! Backends own an App, feed it events, and present its frame.
const std = @import("std");
const core = @import("core");
const clipboard = @import("clipboard.zig");
const config = @import("config.zig");

const Canvas = core.canvas.Canvas;
const Editor = core.editor.Editor;

pub const Clipboard = union(enum) {
    /// Pipe the PNG to wl-copy (Wayland session) or xclip (clipboard.zig).
    system,
    /// Write the PNG to this path (headless tests).
    file: []const u8,
    none,
};

/// Where a placed image goes: a scene point, or a magnet side of the image placed last.
pub const Placement = union(enum) { pos: [2]i32, side: core.magnet.Side };

pub const Config = struct {
    /// Ctrl+S target; null disables save.
    output_path: ?[]const u8,
    clipboard: Clipboard = .system,
    /// Ctrl+S target once the scene holds 2+ images through the browser:
    /// `<first stem>.montage.png`, so the first image is never overwritten.
    /// Null: the target stays (an explicit -o, a capture).
    montage_output: ?[]const u8 = null,
    /// Settings at startup (config file and command line, see config.zig).
    settings: core.settings.Settings = .{},
    /// Config file to write on a settings change; null: never write (headless).
    settings_path: ?[]const u8 = null,
};

pub const Result = struct {
    redraw: bool = false,
    quit: bool = false,
    /// The capture button was pressed: the backend runs the picker.
    capture: bool = false,
};

pub const App = struct {
    gpa: std.mem.Allocator,
    font: core.font.Font,
    ui_font: core.ui_font.UiFont,
    image: Canvas,
    doc: core.document.Document = .{},
    editor: Editor,
    comp: core.compositor.Compositor,
    cfg: Config,

    /// Takes ownership of `image` on success only: on error the caller still owns it.
    pub fn create(gpa: std.mem.Allocator, image: Canvas, w: u32, h: u32, cfg: Config) !*App {
        var font = try core.font.Font.init(gpa, core.font_ttf);
        errdefer font.deinit();
        var ui_font = core.ui_font.UiFont.init(gpa, cfg.settings);
        errdefer ui_font.deinit();
        const self = try gpa.create(App);
        errdefer gpa.destroy(self);
        self.* = .{
            .gpa = gpa,
            .font = font,
            .ui_font = ui_font,
            .image = image,
            .editor = undefined,
            .comp = .{ .gpa = gpa },
            .cfg = cfg,
        };
        try self.doc.seed(gpa, image.width, image.height, &self.image);
        errdefer self.doc.deinit(gpa);
        self.editor = Editor.init(gpa, &self.font, &self.doc, w, h);
        self.editor.startWith(cfg.settings);
        return self;
    }

    pub fn destroy(self: *App) void {
        self.comp.deinit();
        self.editor.deinit();
        self.doc.deinit(self.gpa);
        self.font.deinit();
        self.ui_font.deinit();
        self.image.deinit(self.gpa);
        self.gpa.destroy(self);
    }

    pub fn ctx(self: *App) core.draw.Ctx {
        return .{ .gpa = self.gpa, .font = &self.font, .ui = self.ui_font.get(), .pad = self.editor.settings.padding };
    }

    pub fn handle(self: *App, ev: core.input.Event) !Result {
        const eff = try self.editor.handle(ev);
        var res = Result{ .redraw = eff.redraw };
        if (eff.command) |cmd| switch (cmd) {
            .quit => res.quit = true,
            .save => {
                self.save();
                res.redraw = true;
            },
            .copy => {
                self.copy();
                res.redraw = true;
            },
            .save_settings => self.saveSettings(),
            .capture => res.capture = true,
            .add_image => {
                self.addDropped();
                res.redraw = true;
            },
        };
        return res;
    }

    /// Finish a drop from the file browser (`Command.add_image`): load the
    /// file, add it at the slot the editor chose (one undo step), switch the
    /// save target to the montage name. A file that does not load: a toast.
    fn addDropped(self: *App) void {
        const a = self.editor.takeAdd() orelse return;
        self.addImageFile(.{ .path = a.path, .at = Placement{ .pos = .{ a.x, a.y } } }) catch {
            self.editor.imageAddFailed();
            return;
        };
        if (self.cfg.montage_output) |m| self.cfg.output_path = m;
        self.editor.imageAdded();
    }

    /// Take the results of the browser's background work. True: redraw.
    pub fn pump(self: *App) bool {
        return self.editor.browser.pump();
    }

    pub fn render(self: *App) !core.compositor.Damage {
        return self.comp.render(self.ctx(), &self.doc, &self.editor);
    }

    pub fn frame(self: *const App) *const Canvas {
        return &self.comp.frame.?;
    }

    /// Load the PNG of `a.path` and place it on the scene: at a scene point,
    /// or `magnet.gap` away from the image placed last, on a side of it
    /// (left, right: same top edge; top, bottom: same left edge). One undo step.
    pub fn addImageFile(self: *App, a: anytype) !void {
        const cv = try self.gpa.create(Canvas);
        errdefer self.gpa.destroy(cv);
        cv.* = try core.image_io.load(self.gpa, a.path);
        errdefer cv.deinit(self.gpa);
        const w: i32 = @intCast(cv.width);
        const h: i32 = @intCast(cv.height);
        const imgs = self.doc.scene.images.items;
        const r = switch (a.at) {
            .pos => |p| core.geom.Rect.fromSize(p[0], p[1], w, h),
            .side => |s| core.magnet.slotRect(imgs[imgs.len - 1].rect(), s, w, h),
        };
        _ = try self.doc.addImage(self.gpa, cv.width, cv.height, r.x0, r.y0, cv, true);
        if (self.doc.scene.images.items.len == 2) self.editor.montageStarted();
    }

    /// Take ownership of a captured screenshot and append it to the montage.
    /// Failure also consumes and frees `image`.
    pub fn addCapturedImage(self: *App, image: Canvas) !void {
        const cv = self.gpa.create(Canvas) catch |err| {
            var owned = image;
            owned.deinit(self.gpa);
            return err;
        };
        cv.* = image;
        errdefer {
            cv.deinit(self.gpa);
            self.gpa.destroy(cv);
        }
        const w: i32 = @intCast(cv.width);
        const h: i32 = @intCast(cv.height);
        const imgs = self.doc.scene.images.items;
        const r = core.magnet.slotRect(imgs[imgs.len - 1].rect(), .right, w, h);
        _ = try self.doc.addImage(self.gpa, cv.width, cv.height, r.x0, r.y0, cv, true);
        if (self.doc.scene.images.items.len == 2) self.editor.montageStarted();
        if (self.cfg.montage_output) |m| self.cfg.output_path = m;
        self.editor.imageAdded();
        self.editor.fit();
        self.editor.setToast("Screenshot added", .{});
    }

    /// Full-resolution image with annotations. Caller owns it.
    pub fn exportImage(self: *App) !Canvas {
        return core.exporter.render(self.ctx(), &self.doc, self.editor.settings.canvas_bg.color());
    }

    /// Persist the settings (window mode only). A failure keeps the
    /// setting for the session and says so.
    fn saveSettings(self: *App) void {
        const p = self.cfg.settings_path orelse return;
        config.save(p, self.editor.settings) catch |err| {
            self.editor.setToast("Canvas: {s} (not saved: {s}, {s})", .{ @tagName(self.editor.settings.canvas_bg), @errorName(err), p });
        };
    }

    fn save(self: *App) void {
        const path = self.cfg.output_path orelse {
            self.editor.setToast("Save is off (headless run without -o).", .{});
            return;
        };
        self.saveTo(path) catch |err| {
            self.editor.setToast("Save failed: {s} ({s})", .{ @errorName(err), path });
            return;
        };
        self.editor.markSaved();
        self.editor.setToast("Saved {s}", .{path});
    }

    fn saveTo(self: *App, path: []const u8) !void {
        var out = try self.exportImage();
        defer out.deinit(self.gpa);
        try core.image_io.savePng(self.gpa, &out, path);
    }

    fn copy(self: *App) void {
        self.copyImpl() catch |err| {
            switch (err) {
                error.FileNotFound => self.editor.setToast("Copy failed: {s}", .{clipboard.currentTool().missingHint()}),
                else => self.editor.setToast("Copy failed: {s}", .{@errorName(err)}),
            }
            return;
        };
        self.editor.markSaved(); // the clipboard keeps the image after quit
        self.editor.setToast("Copied to clipboard", .{});
    }

    fn copyImpl(self: *App) !void {
        if (self.cfg.clipboard == .none) return error.ClipboardDisabled;
        var out = self.exportImage() catch |err| {
            std.debug.print("felt: copy export failed: {s}\n", .{@errorName(err)});
            return err;
        };
        defer out.deinit(self.gpa);
        const png = core.image_io.encodePng(self.gpa, &out) catch |err| {
            std.debug.print("felt: copy PNG encoding failed for {d}x{d}: {s}\n", .{ out.width, out.height, @errorName(err) });
            return err;
        };
        defer self.gpa.free(png);
        switch (self.cfg.clipboard) {
            .system => clipboard.copyPng(self.gpa, png) catch |err| {
                if (!clipboard.quiet) std.debug.print("felt: copy clipboard transfer failed for {d}x{d} PNG ({d} bytes): {s}\n", .{ out.width, out.height, png.len, @errorName(err) });
                return err;
            },
            .file => |p| core.sys.cwd().writeFile(core.sys.io(), .{ .sub_path = p, .data = png }) catch |err| {
                std.debug.print("felt: copy PNG write failed for {d}x{d} to {s}: {s}\n", .{ out.width, out.height, p, @errorName(err) });
                return err;
            },
            .none => unreachable,
        }
    }
};

test "a failed create frees all it allocated and leaves the image to the caller" {
    const gpa = std.testing.allocator;
    var fail_at: usize = 0;
    while (fail_at < 64) : (fail_at += 1) {
        var failing = std.testing.FailingAllocator.init(gpa, .{ .fail_index = fail_at });
        var image = try Canvas.init(gpa, 40, 30);
        const app = App.create(failing.allocator(), image, 200, 150, .{ .output_path = null, .clipboard = .none }) catch {
            image.deinit(gpa); // still ours
            continue;
        };
        app.destroy(); // frees the image through the failing allocator, which forwards to gpa
        if (!failing.has_induced_failure) break; // every allocation of create was covered
    }
    try std.testing.expect(fail_at > 0 and fail_at < 64);
}

test "b switches the canvas, writes the config file, and is no undo step" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try core.sys.realPathAlloc(tmp.dir, ".", gpa);
    defer gpa.free(dir);
    const p = try std.fs.path.join(gpa, &.{ dir, "felt", "config" });
    defer gpa.free(p);
    const image = try Canvas.init(gpa, 40, 30);
    const app = try App.create(gpa, image, 200, 150, .{ .output_path = null, .clipboard = .none, .settings = .{ .canvas_bg = .dark }, .settings_path = p });
    defer app.destroy();
    try std.testing.expectEqual(core.settings.CanvasBg.dark, app.editor.settings.canvas_bg);
    const b = core.input.Event{ .key = .{ .key = .{ .char = 'b' } } };
    _ = try app.handle(b);
    try std.testing.expectEqual(core.settings.CanvasBg.light, app.editor.settings.canvas_bg);
    try std.testing.expectEqualStrings("Canvas: light", app.editor.toast().?);
    try std.testing.expectEqual(core.settings.CanvasBg.light, config.load(p).canvas_bg);
    try std.testing.expect(!app.editor.canUndo());
    try std.testing.expect(!app.editor.dirty()); // quits without a warning
    _ = try app.handle(b);
    try std.testing.expectEqual(core.settings.CanvasBg.dark, config.load(p).canvas_bg);
}

test "a config file that cannot be written keeps the setting and says so" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(core.sys.io(), .{ .sub_path = "file", .data = "" });
    const dir = try core.sys.realPathAlloc(tmp.dir, ".", gpa);
    defer gpa.free(dir);
    const p = try std.fs.path.join(gpa, &.{ dir, "file", "config" }); // under a file: fails
    defer gpa.free(p);
    const image = try Canvas.init(gpa, 40, 30);
    const app = try App.create(gpa, image, 200, 150, .{ .output_path = null, .clipboard = .none, .settings_path = p });
    defer app.destroy();
    _ = try app.handle(.{ .key = .{ .key = .{ .char = 'b' } } });
    try std.testing.expectEqual(core.settings.CanvasBg.dark, app.editor.settings.canvas_bg);
    try std.testing.expect(std.mem.startsWith(u8, app.editor.toast().?, "Canvas: dark (not saved: "));
}

test "a canvas switch over a grown canvas is an unsaved change until saved or switched back" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try core.sys.realPathAlloc(tmp.dir, ".", gpa);
    defer gpa.free(dir);
    const out = try std.fs.path.join(gpa, &.{ dir, "out.png" });
    defer gpa.free(out);
    const image = try Canvas.init(gpa, 100, 50);
    const app = try App.create(gpa, image, 400, 300, .{ .output_path = out, .clipboard = .none, .settings = .{ .canvas_bg = .dark } });
    defer app.destroy();
    app.editor.tool = .callout; // a straight arrow: a drag, then Enter (set here, not the startup defaults)
    app.editor.arrow_style = .straight;
    const b = core.input.Event{ .key = .{ .key = .{ .char = 'b' } } };
    // Image at (150, 125)..(250, 175): an arrow out past the right edge grows the canvas.
    _ = try app.handle(.{ .mouse_down = .{ .x = 200, .y = 150 } });
    _ = try app.handle(.{ .mouse_move = .{ .x = 310, .y = 150 } });
    _ = try app.handle(.{ .mouse_up = .{ .x = 310, .y = 150 } });
    _ = try app.handle(.{ .key = .{ .key = .{ .char = 's' }, .mods = .{ .ctrl = true } } });
    try std.testing.expect(!app.editor.dirty());
    _ = try app.handle(b);
    try std.testing.expect(app.editor.dirty()); // the export would be light now
    _ = try app.handle(b);
    try std.testing.expect(!app.editor.dirty()); // back to what was saved
    _ = try app.handle(b);
    _ = try app.handle(.{ .key = .{ .key = .{ .char = 's' }, .mods = .{ .ctrl = true } } });
    try std.testing.expect(!app.editor.dirty());
    var saved = try core.image_io.load(gpa, out);
    defer saved.deinit(gpa);
    try std.testing.expectEqual(core.settings.color_light.toPixel(), saved.at(@as(i32, @intCast(saved.width)) - 2, 2));
}

fn montageApp(gpa: std.mem.Allocator) !*App {
    const image = try Canvas.init(gpa, 40, 30);
    return App.create(gpa, image, 200, 150, .{ .output_path = null, .clipboard = .none });
}

fn addTile(app: *App) !void {
    try app.addImageFile(.{ .path = "tests/fixtures/tile_a.png", .at = Placement{ .side = .right } });
}

test "captured screenshot appends to montage and becomes the save target" {
    const gpa = std.testing.allocator;
    const base = try Canvas.init(gpa, 40, 30);
    const app = try App.create(gpa, base, 200, 150, .{
        .output_path = "screen.png",
        .montage_output = "screen.montage.png",
        .clipboard = .none,
    });
    defer app.destroy();
    const shot = try Canvas.init(gpa, 20, 10);

    try app.addCapturedImage(shot);

    try std.testing.expectEqual(@as(usize, 2), app.doc.scene.images.items.len);
    try std.testing.expectEqual(@as(i32, 104), app.doc.scene.images.items[1].x);
    try std.testing.expectEqual(@as(i32, 0), app.doc.scene.images.items[1].y);
    try std.testing.expectEqualStrings("screen.montage.png", app.cfg.output_path.?);
    try std.testing.expect(app.editor.fitted);
    try std.testing.expect(app.editor.canUndo());
    try std.testing.expectEqualStrings("Screenshot added", app.editor.toast().?);
}

test "montage start: an untouched padding becomes the 3rd entry (96 px), once, view unchanged" {
    const gpa = std.testing.allocator;
    const app = try montageApp(gpa);
    defer app.destroy();
    try std.testing.expectEqual(@as(u16, 0), app.editor.settings.padding); // one image
    _ = app.editor.syncView();
    app.editor.fit();
    const view = app.editor.view.xf;
    try addTile(app);
    try std.testing.expectEqual(core.settings.padding_steps[2], app.editor.settings.padding);
    try std.testing.expect(std.meta.eql(view, app.editor.view.xf));
    // The padding is no document step: undo of the image keeps it.
    try std.testing.expect(app.editor.canUndo());
    _ = try app.handle(.{ .key = .{ .key = .{ .char = 'z' }, .mods = .{ .ctrl = true } } });
    try std.testing.expectEqual(core.settings.padding_steps[2], app.editor.settings.padding);
    // The user lowers it to 0: a third image does not bring it back.
    _ = try app.handle(.{ .key = .{ .key = .{ .char = ',' } } });
    _ = try app.handle(.{ .key = .{ .key = .{ .char = ',' } } });
    try std.testing.expectEqual(@as(u16, 0), app.editor.settings.padding);
    try addTile(app);
    try std.testing.expectEqual(@as(u16, 0), app.editor.settings.padding);
}

test "montage start: a padding the user chose stays (0 or 128)" {
    const gpa = std.testing.allocator;
    for ([_]u16{ 0, 128 }) |want| {
        const app = try montageApp(gpa);
        defer app.destroy();
        _ = try app.handle(.{ .key = .{ .key = .{ .char = '.' } } }); // 64
        while (app.editor.settings.padding != want) {
            const k: u8 = if (app.editor.settings.padding < want) '.' else ',';
            _ = try app.handle(.{ .key = .{ .key = .{ .char = k } } });
        }
        try addTile(app);
        try std.testing.expectEqual(want, app.editor.settings.padding);
    }
}

test "Ctrl+C in a Wayland session without wl-copy says so in a toast" {
    const gpa = std.testing.allocator;
    defer clipboard.useWayland(false);
    defer clipboard.quiet = false;
    defer clipboard.program_override = null;
    clipboard.useWayland(true);
    clipboard.quiet = true;
    clipboard.program_override = "felt-test-no-such-program";

    const image = try Canvas.init(gpa, 40, 30);
    const app = try App.create(gpa, image, 200, 150, .{ .output_path = null, .clipboard = .system });
    defer app.destroy();
    _ = try app.handle(.{ .key = .{ .key = .{ .char = 'c' }, .mods = .{ .ctrl = true } } });
    try std.testing.expectEqualStrings("Copy failed: wl-copy not found. Install wl-clipboard.", app.editor.toast().?);
}
