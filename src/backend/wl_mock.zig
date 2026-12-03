//! A mini compositor for tests, on a socketpair, written by hand against the wire format:
//! it advertises one `wl_output` (v4), answers `sync`, and sends that output's events when it
//! is bound. `connect` hands libwayland its end through `WAYLAND_SOCKET`.
const std = @import("std");
const wl = @import("wl.zig");

extern "c" fn socketpair(domain: c_uint, sock_type: c_uint, protocol: c_uint, sv: *[2]c_int) c_int;
extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;
extern "c" fn close(fd: c_int) c_int;

pub const Mock = struct {
    server_fd: c_int,
    thread: std.Thread,
    /// The output's id on the wire, once bound (0 before): for `send`.
    output_id: std.atomic.Value(u32) = .init(0),

    /// A mock and a connection to it.
    pub fn start(gpa: std.mem.Allocator, mock: *Mock) !*wl.Connection {
        var sv: [2]c_int = undefined;
        if (socketpair(1, 1, 0, &sv) != 0) return error.SocketFailed; // AF_UNIX, SOCK_STREAM
        var buf: [16:0]u8 = undefined;
        const fd = try std.fmt.bufPrintSentinel(&buf, "{d}", .{sv[1]}, 0);
        if (setenv("WAYLAND_SOCKET", fd, 1) != 0) return error.SocketFailed;
        mock.* = .{ .server_fd = sv[0], .thread = try std.Thread.spawn(.{}, serve, .{mock}) };
        return wl.Connection.connect(gpa, null);
    }

    /// After the connection is closed.
    pub fn finish(self: *Mock) void {
        self.thread.join();
        _ = close(self.server_fd);
    }

    /// An event of the bound output, sent as the compositor would on its own (opcode and arguments
    /// of wl_output).
    pub fn send(self: *Mock, opcode: u16, args: []const u8) void {
        writeMsg(self.server_fd, self.output_id.load(.acquire), opcode, args);
    }
};

fn readAll(fd: c_int, buf: []u8) bool {
    var n: usize = 0;
    while (n < buf.len) {
        const r = std.c.read(fd, buf[n..].ptr, buf.len - n);
        if (r <= 0) return false;
        n += @intCast(r);
    }
    return true;
}

fn writeMsg(fd: c_int, obj: u32, opcode: u16, args: []const u8) void {
    var msg: [512]u8 = undefined;
    const size: u32 = @intCast(8 + args.len);
    std.mem.writeInt(u32, msg[0..4], obj, .little);
    std.mem.writeInt(u32, msg[4..8], size << 16 | opcode, .little);
    @memcpy(msg[8..][0..args.len], args);
    _ = std.c.write(fd, &msg, size);
}

/// Wire arguments: `u32`/`i32` words and strings (length with NUL, padded to 4).
pub const Args = struct {
    buf: [256]u8 = undefined,
    len: usize = 0,

    pub fn int(self: *Args, v: i32) *Args {
        std.mem.writeInt(i32, self.buf[self.len..][0..4], v, .little);
        self.len += 4;
        return self;
    }
    pub fn str(self: *Args, s: []const u8) *Args {
        const n: u32 = @intCast(s.len + 1);
        std.mem.writeInt(u32, self.buf[self.len..][0..4], n, .little);
        @memset(self.buf[self.len + 4 ..][0..std.mem.alignForward(usize, n, 4)], 0);
        @memcpy(self.buf[self.len + 4 ..][0..s.len], s);
        self.len += 4 + std.mem.alignForward(usize, n, 4);
        return self;
    }
    pub fn bytes(self: *const Args) []const u8 {
        return self.buf[0..self.len];
    }
};

/// The events a freshly bound output sends: geometry, mode, scale, name, done.
fn sendOutput(fd: c_int, id: u32) void {
    var a: Args = .{};
    _ = a.int(0).int(0).int(600).int(340).int(0).str("make").str("model").int(0);
    writeMsg(fd, id, 0, a.bytes());
    a = .{};
    _ = a.int(1).int(1920).int(1080).int(60000);
    writeMsg(fd, id, 1, a.bytes());
    a = .{};
    _ = a.int(1);
    writeMsg(fd, id, 3, a.bytes());
    a = .{};
    _ = a.str("MOCK-1");
    writeMsg(fd, id, 4, a.bytes());
    writeMsg(fd, id, 2, "");
}

fn serve(m: *Mock) void {
    const fd = m.server_fd;
    var registry: u32 = 0;
    while (true) {
        var head: [8]u8 = undefined;
        if (!readAll(fd, &head)) return; // the client closed
        const obj = std.mem.readInt(u32, head[0..4], .little);
        const word = std.mem.readInt(u32, head[4..8], .little);
        const size: usize = word >> 16;
        const opcode: u16 = @intCast(word & 0xffff);
        var body: [256]u8 = undefined;
        if (size < 8 or size - 8 > body.len or !readAll(fd, body[0 .. size - 8])) return;
        if (obj == 1 and opcode == 1) { // wl_display.get_registry(new_id)
            registry = std.mem.readInt(u32, body[0..4], .little);
            var a: Args = .{};
            _ = a.int(1).str("wl_output").int(4);
            writeMsg(fd, registry, 0, a.bytes());
        } else if (obj == 1 and opcode == 0) { // wl_display.sync(new_id): wl_callback.done
            writeMsg(fd, std.mem.readInt(u32, body[0..4], .little), 0, &.{ 0, 0, 0, 0 });
        } else if (obj == registry and registry != 0 and opcode == 0) { // wl_registry.bind
            // name, interface (string), version, new id
            const slen = std.mem.readInt(u32, body[4..8], .little);
            const at = 8 + std.mem.alignForward(usize, slen, 4);
            const id = std.mem.readInt(u32, body[at + 4 ..][0..4], .little);
            m.output_id.store(id, .release);
            sendOutput(fd, id);
        }
    }
}
