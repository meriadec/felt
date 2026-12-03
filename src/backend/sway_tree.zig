//! The windows of a sway session for the picker, from `$SWAYSOCK` (i3 IPC,
//! GET_TREE). Only views that are `visible` count: that leaves out the other
//! workspaces, the hidden tabs and stacks, and the scratchpad. Order: fullscreen
//! views, then floating ones (topmost first), then tiled ones, so the first
//! rectangle that holds a point is the window shown there. Rectangles are in the
//! compositor's logical layout px. Without sway or on any failure: no windows,
//! and the picker offers the outputs only.
const std = @import("std");
const core = @import("core");

const c = @import("posix_c");

pub const Win = struct { x: i32, y: i32, w: u32, h: u32 };

const Rect = struct { x: i32 = 0, y: i32 = 0, width: i32 = 0, height: i32 = 0 };

const Node = struct {
    type: []const u8 = "",
    name: ?[]const u8 = null,
    visible: ?bool = null,
    fullscreen_mode: ?i64 = null,
    rect: Rect = .{},
    nodes: []Node = &.{},
    floating_nodes: []Node = &.{},
};

/// A tree deeper than this is not sway's; the check keeps the parser's recursion bounded.
const max_depth = 256;
/// More windows than this are not offered (the list is only a convenience for the picker).
const max_windows = 4096;

const Lists = struct {
    gpa: std.mem.Allocator,
    full: std.ArrayList(Win) = .empty,
    floating: std.ArrayList(Win) = .empty,
    tiled: std.ArrayList(Win) = .empty,

    fn deinit(self: *Lists) void {
        self.full.deinit(self.gpa);
        self.floating.deinit(self.gpa);
        self.tiled.deinit(self.gpa);
    }

    fn count(self: *const Lists) usize {
        return self.full.items.len + self.floating.items.len + self.tiled.items.len;
    }

    /// `in_floating`: an ancestor is a floating container, whose views float with it.
    fn walk(self: *Lists, n: *const Node, in_floating: bool) !void {
        // The scratchpad lives in a hidden workspace of the hidden output "__i3".
        if (std.mem.eql(u8, n.type, "output") and std.mem.eql(u8, n.name orelse "", "__i3")) return;
        if (std.mem.eql(u8, n.type, "workspace") and std.mem.eql(u8, n.name orelse "", "__i3_scratch")) return;
        const floating = in_floating or std.mem.eql(u8, n.type, "floating_con");
        const kind_ok = std.mem.eql(u8, n.type, "floating_con") or std.mem.eql(u8, n.type, "con");
        const view = kind_ok and n.nodes.len == 0 and n.floating_nodes.len == 0;
        if (view and n.visible == true and n.rect.width > 0 and n.rect.height > 0 and self.count() < max_windows) {
            const win: Win = .{ .x = n.rect.x, .y = n.rect.y, .w = @intCast(n.rect.width), .h = @intCast(n.rect.height) };
            const list = if ((n.fullscreen_mode orelse 0) != 0) &self.full else if (floating) &self.floating else &self.tiled;
            try list.append(self.gpa, win);
        }
        for (n.nodes) |*k| try self.walk(k, floating);
        for (n.floating_nodes) |*k| try self.walk(k, true);
    }
};

/// The nesting depth of the JSON text (brackets outside strings), stopping above `limit`.
fn jsonDepth(json: []const u8, limit: usize) usize {
    var depth: usize = 0;
    var deepest: usize = 0;
    var in_string = false;
    var escaped = false;
    for (json) |ch| {
        if (in_string) {
            if (escaped) escaped = false else if (ch == '\\') escaped = true else if (ch == '"') in_string = false;
            continue;
        }
        switch (ch) {
            '"' => in_string = true,
            '{', '[' => {
                depth += 1;
                deepest = @max(deepest, depth);
                if (deepest > limit) return deepest;
            },
            '}', ']' => depth -|= 1,
            else => {},
        }
    }
    return deepest;
}

/// The windows in picker order. Caller frees.
pub fn parse(gpa: std.mem.Allocator, json: []const u8) ![]Win {
    if (jsonDepth(json, max_depth) > max_depth) return error.TooDeep;
    const parsed = try std.json.parseFromSlice(Node, gpa, json, .{ .ignore_unknown_fields = true });
    defer parsed.deinit();
    var l: Lists = .{ .gpa = gpa };
    defer l.deinit();
    try l.walk(&parsed.value, false);
    // A workspace lists its floating views bottom to top.
    std.mem.reverse(Win, l.floating.items);
    var out: std.ArrayList(Win) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, l.full.items);
    try out.appendSlice(gpa, l.floating.items);
    try out.appendSlice(gpa, l.tiled.items);
    return out.toOwnedSlice(gpa);
}

const magic = "i3-ipc";
const get_tree = 4;
const max_reply = 16 << 20;

/// The IPC message header for a request with no payload.
pub fn requestHeader(msg_type: u32) [14]u8 {
    var h: [14]u8 = undefined;
    @memcpy(h[0..6], magic);
    std.mem.writeInt(u32, h[6..10], 0, .little);
    std.mem.writeInt(u32, h[10..14], msg_type, .little);
    return h;
}

/// The payload length of a reply header, or null if it is not one.
pub fn replyLength(h: *const [14]u8) ?u32 {
    if (!std.mem.eql(u8, h[0..6], magic)) return null;
    const len = std.mem.readInt(u32, h[6..10], .little);
    return if (len > max_reply) null else len;
}

fn readAll(fd: c_int, buf: []u8) !void {
    var got: usize = 0;
    while (got < buf.len) {
        var p: c.struct_pollfd = .{ .fd = fd, .events = c.POLLIN, .revents = 0 };
        if (c.poll(&p, 1, 1000) <= 0) return error.Timeout; // sway answers at once
        const n = c.read(fd, buf[got..].ptr, buf.len - got);
        if (n <= 0) return error.Closed;
        got += @intCast(n);
    }
}

/// The GET_TREE reply of the sway at `path`. Caller frees.
pub fn fetchTree(gpa: std.mem.Allocator, path: []const u8) ![]u8 {
    var addr = std.mem.zeroes(c.struct_sockaddr_un);
    if (path.len >= addr.sun_path.len) return error.PathTooLong;
    addr.sun_family = c.AF_UNIX;
    for (path, 0..) |ch, i| addr.sun_path[i] = @intCast(ch);
    const fd = c.socket(c.AF_UNIX, c.SOCK_STREAM | c.SOCK_CLOEXEC, 0);
    if (fd < 0) return error.SocketFailed;
    defer _ = c.close(fd);
    if (c.connect(fd, .{ .__sockaddr__ = @ptrCast(&addr) }, @sizeOf(c.struct_sockaddr_un)) != 0) return error.ConnectFailed;
    const req = requestHeader(get_tree);
    if (c.write(fd, &req, req.len) != req.len) return error.WriteFailed;
    var h: [14]u8 = undefined;
    try readAll(fd, &h);
    const len = replyLength(&h) orelse return error.BadReply;
    const body = try gpa.alloc(u8, len);
    errdefer gpa.free(body);
    try readAll(fd, body);
    return body;
}

/// The windows of the running sway; empty without `$SWAYSOCK` or on any failure.
pub fn windows(gpa: std.mem.Allocator) []Win {
    return windowsAt(gpa, core.sys.getenv("SWAYSOCK"));
}

/// The same, for the socket at `sock` (null: no sway).
fn windowsAt(gpa: std.mem.Allocator, sock: ?[]const u8) []Win {
    const path = sock orelse return &.{};
    if (path.len == 0) return &.{};
    const json = fetchTree(gpa, path) catch return &.{};
    defer gpa.free(json);
    return parse(gpa, json) catch &.{};
}

const t = std.testing;

fn fixture(name: []const u8) ![]Win {
    var buf: [128]u8 = undefined;
    const path = try std.fmt.bufPrint(&buf, "tests/fixtures/sway/{s}.json", .{name});
    const json = try core.sys.readFileAlloc(t.allocator, path, 1 << 22);
    defer t.allocator.free(json);
    return parse(t.allocator, json);
}

test "the IPC header" {
    const h = requestHeader(4);
    try t.expectEqualStrings("i3-ipc", h[0..6]);
    try t.expectEqual(@as(u32, 4), std.mem.readInt(u32, h[10..14], .little));
    try t.expectEqual(@as(?u32, 0), replyLength(&h));
    var bad = h;
    bad[0] = 'x';
    try t.expectEqual(@as(?u32, null), replyLength(&bad));
    var big = h;
    std.mem.writeInt(u32, big[6..10], max_reply + 1, .little);
    try t.expectEqual(@as(?u32, null), replyLength(&big));
}

test "an empty tree has no windows" {
    const w = try fixture("empty");
    defer t.allocator.free(w);
    try t.expectEqual(@as(usize, 0), w.len);
}

test "garbage is an error, not a crash" {
    try t.expectError(error.SyntaxError, parse(t.allocator, "not json"));
}

fn expectWins(name: []const u8, want: []const Win) !void {
    const w = try fixture(name);
    defer t.allocator.free(w);
    try t.expectEqualSlices(Win, want, w);
}

// The trees below come from a real sway (scripts/wl-window-smoke.sh dumps them).

test "tiled windows: both, at their rectangles" {
    try expectWins("tiling_two", &.{
        .{ .x = 90, .y = 90, .w = 855, .h = 900 },
        .{ .x = 975, .y = 90, .w = 855, .h = 900 },
    });
}

test "floating windows: the topmost first, whichever it is" {
    const f1: Win = .{ .x = 660, .y = 340, .w = 600, .h = 390 };
    const f2: Win = .{ .x = 710, .y = 390, .w = 498, .h = 299 };
    try expectWins("floating_f1_top", &.{ f1, f2 });
    try expectWins("floating_f2_top", &.{ f2, f1 });
}

test "a floating window comes before a tiled one" {
    try expectWins("floating_and_tiled", &.{
        .{ .x = 480, .y = 135, .w = 960, .h = 806 },
        .{ .x = 0, .y = 0, .w = 1920, .h = 1080 },
    });
}

test "a window of another workspace is not offered" {
    try expectWins("other_workspace", &.{
        .{ .x = 90, .y = 90, .w = 855, .h = 900 },
        .{ .x = 975, .y = 90, .w = 855, .h = 900 },
    });
}

test "only the visible tab is offered" {
    try expectWins("tabbed", &.{.{ .x = 0, .y = 25, .w = 1920, .h = 1055 }});
}

test "the scratchpad is offered only while it is shown" {
    try expectWins("scratchpad_hidden", &.{});
    try expectWins("scratchpad_shown", &.{.{ .x = 480, .y = 135, .w = 960, .h = 806 }});
}

// Both are derived from scratchpad_hidden.json (not recorded): a view that claims to be visible
// is still left out when it hangs below the scratchpad's workspace or below the hidden output,
// each rule alone.
test "the scratchpad's workspace and the hidden output are skipped by name" {
    try expectWins("scratch_workspace_visible_flag", &.{});
    try expectWins("scratch_output_visible_flag", &.{});
}

test "a fullscreen view hides the floating one beneath it" {
    try expectWins("fullscreen", &.{.{ .x = 0, .y = 0, .w = 1920, .h = 1080 }});
}

test "two outputs: windows in the layout's coordinates" {
    try expectWins("two_outputs", &.{
        .{ .x = 480, .y = 135, .w = 960, .h = 806 },
        .{ .x = 1920, .y = 0, .w = 1280, .h = 720 }, // the 2560x1440 output at scale 2
    });
}

test "fullscreen views come first, then floating, then tiled" {
    // Two outputs make this possible for real; the tree is written by hand.
    const json =
        \\{"type":"root","nodes":[{"type":"output","name":"A","nodes":[{"type":"workspace","name":"1",
        \\"nodes":[{"type":"con","visible":true,"rect":{"x":0,"y":0,"width":10,"height":10}}],
        \\"floating_nodes":[{"type":"floating_con","visible":true,"rect":{"x":1,"y":1,"width":2,"height":2}},
        \\{"type":"floating_con","visible":true,"rect":{"x":3,"y":3,"width":2,"height":2}}]}]},
        \\{"type":"output","name":"B","nodes":[{"type":"workspace","name":"2",
        \\"nodes":[{"type":"con","visible":true,"fullscreen_mode":1,"rect":{"x":20,"y":0,"width":10,"height":10}}]}]}]}
    ;
    const w = try parse(t.allocator, json);
    defer t.allocator.free(w);
    try t.expectEqualSlices(Win, &.{
        .{ .x = 20, .y = 0, .w = 10, .h = 10 },
        .{ .x = 3, .y = 3, .w = 2, .h = 2 },
        .{ .x = 1, .y = 1, .w = 2, .h = 2 },
        .{ .x = 0, .y = 0, .w = 10, .h = 10 },
    }, w);
}

test "no sway socket, an empty one or one nobody listens on: no windows, the picker offers the outputs only" {
    try t.expectEqual(@as(usize, 0), windowsAt(t.allocator, null).len);
    try t.expectEqual(@as(usize, 0), windowsAt(t.allocator, "").len);
    try t.expectEqual(@as(usize, 0), windowsAt(t.allocator, "/nonexistent/felt-test-sway.sock").len);
}

test "the views of a floating container float: before the tiled ones, not among them" {
    try expectWins("floating_container", &.{
        .{ .x = 480, .y = 540, .w = 960, .h = 405 },
        .{ .x = 480, .y = 135, .w = 960, .h = 405 },
    });
}

test "a tree nested beyond sway's is refused, brackets in strings do not count" {
    const deep = try t.allocator.alloc(u8, max_depth + 2);
    defer t.allocator.free(deep);
    @memset(deep, '[');
    try t.expectError(error.TooDeep, parse(t.allocator, deep));
    try t.expectEqual(@as(usize, 2), jsonDepth("{\"a\":[1]}", max_depth));
    try t.expectEqual(@as(usize, 1), jsonDepth("{\"a\":\"[[[[ \\\" [[[\"}", max_depth));
}

test "no more windows than the cap" {
    var l: Lists = .{ .gpa = t.allocator };
    defer l.deinit();
    const leaf: Node = .{ .type = "con", .visible = true, .rect = .{ .width = 1, .height = 1 } };
    const n = max_windows + 10;
    var kids: [n]Node = @splat(leaf);
    const root: Node = .{ .type = "root", .nodes = &kids };
    try l.walk(&root, false);
    try t.expectEqual(@as(usize, max_windows), l.count());
}
