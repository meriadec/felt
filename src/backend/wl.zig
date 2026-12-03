//! Wayland client base: the one C import (libwayland-client and the vendored
//! protocol headers), a connection with a snapshot of the registry, and the
//! `wl_list` / `wl_array` walks that the C macros do and translate-c cannot.
const std = @import("std");

pub const c = @import("wl_c");
pub const outputs = @import("wl_outputs.zig");
pub const copy = @import("wl_copy.zig");
pub const shm = @import("wl_shm.zig");
pub const input = @import("wl_input.zig");
pub const mock = @import("wl_mock.zig"); // tests and tools/wl-mock.zig only

pub const Error = error{ NoCompositor, RegistryFailed, BindFailed };

pub const Global = struct {
    name: u32,
    interface: []const u8,
    version: u32,
};

/// A connection to a compositor with the globals it advertised (after one
/// round trip). Heap allocated: the registry listener keeps a pointer to it.
pub const Connection = struct {
    gpa: std.mem.Allocator,
    display: *c.wl_display,
    registry: *c.wl_registry,
    globals: std.ArrayList(Global) = .empty,

    /// `name` null: `$WAYLAND_DISPLAY` (libwayland's rule). A name that does not
    /// connect gives `NoCompositor`.
    pub fn connect(gpa: std.mem.Allocator, name: ?[*:0]const u8) !*Connection {
        const display = c.wl_display_connect(name) orelse return error.NoCompositor;
        errdefer c.wl_display_disconnect(display);
        const registry = c.wl_display_get_registry(display) orelse return error.RegistryFailed;
        errdefer c.wl_registry_destroy(registry);
        const self = try gpa.create(Connection);
        errdefer gpa.destroy(self);
        self.* = .{ .gpa = gpa, .display = display, .registry = registry };
        // The listener fills `globals` during the round trip: a compositor that hangs up after
        // announcing them must not leave them behind.
        errdefer {
            for (self.globals.items) |g| gpa.free(g.interface);
            self.globals.deinit(gpa);
        }
        if (c.wl_registry_add_listener(registry, &registry_listener, self) != 0) return error.RegistryFailed;
        if (c.wl_display_roundtrip(display) < 0) return error.RegistryFailed;
        return self;
    }

    pub fn deinit(self: *Connection) void {
        for (self.globals.items) |g| self.gpa.free(g.interface);
        self.globals.deinit(self.gpa);
        c.wl_registry_destroy(self.registry);
        c.wl_display_disconnect(self.display);
        self.gpa.destroy(self);
    }

    pub fn find(self: *const Connection, interface: []const u8) ?Global {
        for (self.globals.items) |g| if (std.mem.eql(u8, g.interface, interface)) return g;
        return null;
    }

    /// Bind `global` at `version` (clamped to what the compositor offers).
    /// Pass the generated `*_interface` of the protocol.
    pub fn bind(self: *const Connection, comptime T: type, iface: *const c.wl_interface, global: Global, version: u32) Error!*T {
        const v = @min(version, global.version);
        const p = c.wl_registry_bind(self.registry, global.name, iface, v) orelse return error.BindFailed;
        return @ptrCast(@alignCast(p));
    }
};

fn onGlobal(data: ?*anyopaque, _: ?*c.wl_registry, name: u32, interface: [*c]const u8, version: u32) callconv(.c) void {
    const self: *Connection = @ptrCast(@alignCast(data.?));
    const iface = self.gpa.dupe(u8, std.mem.span(interface)) catch return;
    self.globals.append(self.gpa, .{ .name = name, .interface = iface, .version = version }) catch self.gpa.free(iface);
}

fn onGlobalRemove(_: ?*anyopaque, _: ?*c.wl_registry, _: u32) callconv(.c) void {}

const registry_listener: c.wl_registry_listener = .{ .global = onGlobal, .global_remove = onGlobalRemove };

/// The elements of a `wl_array` of `T` (what `wl_array_for_each` walks).
pub fn arrayItems(comptime T: type, arr: *const c.wl_array) []const T {
    if (arr.size == 0) return &.{};
    const p: [*]const T = @ptrCast(@alignCast(arr.data.?));
    return p[0 .. arr.size / @sizeOf(T)];
}

/// The containers of a `wl_list`, in order (what `wl_list_for_each` walks).
/// `T` embeds the `wl_list` link in its field `field`.
pub fn ListIter(comptime T: type, comptime field: []const u8) type {
    return struct {
        head: *const c.wl_list,
        cur: *c.wl_list,

        pub fn init(head: *const c.wl_list) @This() {
            return .{ .head = head, .cur = head.next };
        }

        pub fn next(self: *@This()) ?*T {
            if (self.cur == self.head) return null;
            const item: *T = @fieldParentPtr(field, self.cur);
            self.cur = self.cur.next;
            return item;
        }
    };
}

test "the vendored protocol code is compiled and linked" {
    try std.testing.expectEqualStrings("ext_image_copy_capture_manager_v1", std.mem.span(c.ext_image_copy_capture_manager_v1_interface.name));
    try std.testing.expectEqualStrings("zwlr_layer_shell_v1", std.mem.span(c.zwlr_layer_shell_v1_interface.name));
    try std.testing.expectEqualStrings("wp_cursor_shape_manager_v1", std.mem.span(c.wp_cursor_shape_manager_v1_interface.name));
}

test "a compositor that hangs up after the globals leaves nothing behind" {
    var m: mock.Mock = undefined;
    try m.beginWith(&.{ "wl_shm", "wl_output", "wl_compositor" }, true);
    try std.testing.expectError(error.RegistryFailed, Connection.connect(std.testing.allocator, null));
    m.finish();
}

test "arrayItems walks a wl_array" {
    var arr: c.wl_array = undefined;
    c.wl_array_init(&arr);
    defer c.wl_array_release(&arr);
    try std.testing.expectEqual(@as(usize, 0), arrayItems(u32, &arr).len);
    for ([_]u32{ 7, 8, 9 }) |v| {
        const slot: *u32 = @ptrCast(@alignCast(c.wl_array_add(&arr, @sizeOf(u32)).?));
        slot.* = v;
    }
    try std.testing.expectEqualSlices(u32, &.{ 7, 8, 9 }, arrayItems(u32, &arr));
}

test "ListIter walks a wl_list in insertion order" {
    const Item = struct { v: u32, link: c.wl_list };
    var head: c.wl_list = undefined;
    c.wl_list_init(&head);
    var items: [3]Item = undefined;
    for (&items, 0..) |*it, i| {
        it.v = @intCast(i + 1);
        c.wl_list_insert(head.prev, &it.link); // append
    }
    var it = ListIter(Item, "link").init(&head);
    var sum: [3]u32 = undefined;
    var n: usize = 0;
    while (it.next()) |item| : (n += 1) sum[n] = item.v;
    try std.testing.expectEqualSlices(u32, &.{ 1, 2, 3 }, sum[0..n]);
}

test "a socket path that does not connect is NoCompositor" {
    try std.testing.expectError(error.NoCompositor, Connection.connect(std.testing.allocator, "/nonexistent/felt-test-wayland-socket"));
}

test {
    _ = outputs;
    _ = copy;
    _ = shm;
    _ = input;
}
