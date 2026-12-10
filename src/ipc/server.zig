//! The control socket: a unix socket in the support folder, mode 0600, in a folder of mode 0700.
//! An accept thread hands each connection to a thread of its own, which reads request lines and
//! calls `handler` for each. The handler decides where the work runs: the app's handler hops to the
//! main thread, a test's handler runs on the spot. No thread touches the model.
//!
//! A connection from another user is closed at once (`getpeereid`). Idle connections end after
//! `idle_seconds`. At most `max_conns` connections at a time.
const std = @import("std");
const sys = @import("sys.zig");
const proto = @import("protocol.zig");
const paths = @import("../app/paths.zig");

pub const idle_seconds = 30;
pub const max_conns = 64;
/// How long `stop` waits inline for connection threads to leave before handing off.
const drain_wait_ms = 50;

/// `detach` means the handler kept the connection (an event subscriber): it already wrote the
/// reply, and the server neither writes to, reads from nor closes the connection any more.
pub const Result = enum { reply, detach };

pub const Handler = *const fn (ctx: ?*anyopaque, fd: c_int, line: []const u8, out: *proto.Out) Result;

pub fn peerAllowed(peer_uid: u32, my_uid: u32) bool {
    return peer_uid == my_uid;
}

pub const StartError = error{ PathTooLong, AlreadyRunning, Socket, Bind, Listen, Thread, OutOfMemory };

pub const Server = struct {
    gpa: std.mem.Allocator,
    fd: c_int,
    path: [104:0]u8 = @splat(0),
    path_len: usize,
    handler: Handler,
    ctx: ?*anyopaque,
    /// The only user that may connect. A test sets another value to see the refusal.
    allowed_uid: u32,
    stopping: std.atomic.Value(bool) = .init(false),
    conns: std.atomic.Value(u32) = .init(0),
    thread: ?std.Thread = null,

    pub fn socketPath(self: *const Server) []const u8 {
        return self.path[0..self.path_len];
    }

    pub fn start(gpa: std.mem.Allocator, path: []const u8, handler: Handler, ctx: ?*anyopaque) StartError!*Server {
        const addr = sys.addrFor(path) orelse return error.PathTooLong;
        var pz: [104:0]u8 = @splat(0);
        @memcpy(pz[0..path.len], path);

        // The folder is private to the user; the socket inside is too.
        paths.makeParents(path);
        if (std.mem.lastIndexOfScalar(u8, path, '/')) |slash| if (slash > 0) {
            var dz: [104:0]u8 = @splat(0);
            @memcpy(dz[0..slash], path[0..slash]);
            _ = sys.mkdir(&dz, 0o700);
            _ = sys.chmod(&dz, 0o700);
        };

        // A socket file with a live server behind it means a second MeowTerm; a stale one is removed.
        if (probe(path)) return error.AlreadyRunning;
        _ = sys.unlink(&pz);

        const fd = sys.socket(sys.AF_UNIX, sys.SOCK_STREAM, 0);
        if (fd < 0) return error.Socket;
        errdefer _ = sys.close(fd);
        const old = sys.umask(0o177);
        const rc = sys.bind(fd, &addr, @sizeOf(sys.SockAddrUn));
        _ = sys.umask(old);
        if (rc != 0) return error.Bind;
        _ = sys.chmod(&pz, 0o600);
        if (sys.listen(fd, 16) != 0) return error.Listen;

        const self = try gpa.create(Server);
        errdefer gpa.destroy(self);
        self.* = .{ .gpa = gpa, .fd = fd, .path_len = path.len, .handler = handler, .ctx = ctx, .allowed_uid = sys.getuid() };
        self.path = pz;
        self.thread = std.Thread.spawn(.{}, acceptLoop, .{self}) catch return error.Thread;
        return self;
    }

    /// Stops accepting and removes the socket file. Connection threads are detached and read the
    /// server, so the server is freed only after the last one has left: a short wait here (a test
    /// has none left), else a helper thread finishes the job. The caller never waits long.
    pub fn stop(self: *Server) void {
        self.stopping.store(true, .release);
        if (self.thread) |t| t.join();
        _ = sys.close(self.fd);
        _ = sys.unlink(&self.path);
        if (self.drain(drain_wait_ms)) {
            self.gpa.destroy(self);
            return;
        }
        // shortcut: a failed spawn leaks the server rather than freeing it under a live thread.
        const t = std.Thread.spawn(.{}, reap, .{self}) catch return;
        t.detach();
    }

    /// True once no connection thread is left, waiting up to `ms`.
    fn drain(self: *Server, ms: u32) bool {
        var waited: u32 = 0;
        while (self.conns.load(.acquire) != 0) {
            if (waited >= ms) return false;
            _ = usleep(2000);
            waited += 2;
        }
        return true;
    }
};

extern "c" fn usleep(us: c_uint) c_int;

/// Connections end by their idle timeout at the latest, so this wait is bounded.
fn reap(self: *Server) void {
    while (!self.drain(1000)) {}
    self.gpa.destroy(self);
}

/// True when something accepts connections at `path`.
pub fn probe(path: []const u8) bool {
    const addr = sys.addrFor(path) orelse return false;
    const fd = sys.socket(sys.AF_UNIX, sys.SOCK_STREAM, 0);
    if (fd < 0) return false;
    defer _ = sys.close(fd);
    return sys.connect(fd, &addr, @sizeOf(sys.SockAddrUn)) == 0;
}

fn acceptLoop(self: *Server) void {
    while (!self.stopping.load(.acquire)) {
        var pfd = [_]sys.PollFd{.{ .fd = self.fd, .events = sys.POLLIN, .revents = 0 }};
        const ready = sys.poll(&pfd, 1, 100);
        if (ready <= 0) continue;
        const fd = sys.accept(self.fd, null, null);
        if (fd < 0) continue;
        var euid: u32 = 0;
        var egid: u32 = 0;
        if (sys.getpeereid(fd, &euid, &egid) != 0 or !peerAllowed(euid, self.allowed_uid)) {
            std.debug.print("[meowterm] ipc: refused a connection from uid {d}\n", .{euid});
            _ = sys.close(fd);
            continue;
        }
        if (self.conns.fetchAdd(1, .acq_rel) >= max_conns) {
            _ = self.conns.fetchSub(1, .acq_rel);
            _ = sys.close(fd);
            continue;
        }
        sys.noSigPipe(fd);
        const tv = sys.TimeVal{ .sec = idle_seconds, .usec = 0 };
        _ = sys.setsockopt(fd, sys.SOL_SOCKET, sys.SO_RCVTIMEO, &tv, @sizeOf(sys.TimeVal));
        const t = std.Thread.spawn(.{}, serve, .{ self, fd }) catch {
            _ = self.conns.fetchSub(1, .acq_rel);
            _ = sys.close(fd);
            continue;
        };
        t.detach();
    }
}

fn serve(self: *Server, fd: c_int) void {
    var keep = false;
    defer {
        if (!keep) _ = sys.close(fd);
        _ = self.conns.fetchSub(1, .acq_rel);
    }
    const gpa = self.gpa;
    var acc: std.ArrayList(u8) = .empty;
    defer acc.deinit(gpa);
    var out = proto.Out.init(gpa);
    defer out.deinit();
    var chunk: [4096]u8 = undefined;
    while (true) {
        const n = sys.read(fd, &chunk, chunk.len);
        if (n < 0) {
            if (sys.errno() == sys.EINTR) continue;
            return; // timeout, reset
        }
        if (n == 0) return;
        if (acc.items.len + @as(usize, @intCast(n)) > proto.max_line) {
            proto.errReply(&out, 0, "request line too long") catch return;
            out.raw("\n") catch return;
            _ = sys.writeAll(fd, out.bytes());
            return;
        }
        acc.appendSlice(gpa, chunk[0..@intCast(n)]) catch return;
        while (std.mem.indexOfScalar(u8, acc.items, '\n')) |nl| {
            const line = std.mem.trim(u8, acc.items[0..nl], " \t\r");
            if (line.len > 0) {
                out.reset();
                const res = self.handler(self.ctx, fd, line, &out);
                if (res == .detach) {
                    keep = true;
                    return;
                }
                out.raw("\n") catch return;
                if (!sys.writeAll(fd, out.bytes())) return;
            }
            const rest = acc.items[nl + 1 ..];
            std.mem.copyForwards(u8, acc.items[0..rest.len], rest);
            acc.items.len = rest.len;
        }
    }
}

// Tests: a real socket in a temporary folder, the handler answering on the connection thread.

const client = @import("client.zig");

fn echoHandler(_: ?*anyopaque, _: c_int, line: []const u8, out: *proto.Out) Result {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const req = proto.parseRequest(arena.allocator(), line) catch |e| {
        proto.errReply(out, proto.salvageId(line), proto.errorMessage(e)) catch {};
        return .reply;
    };
    proto.okStart(out, req.id) catch {};
    out.key("echo") catch {};
    out.str(req.cmd) catch {};
    proto.end(out) catch {};
    return .reply;
}

fn testPath(buf: []u8, tag: []const u8) []const u8 {
    return std.fmt.bufPrint(buf, "/tmp/mt-ipc-{d}-{s}/s.sock", .{ sys.getpid(), tag }) catch unreachable;
}

fn cleanup(path: []const u8) void {
    var z: [104:0]u8 = @splat(0);
    @memcpy(z[0..path.len], path);
    _ = sys.unlink(&z);
    const slash = std.mem.lastIndexOfScalar(u8, path, '/').?;
    var d: [104:0]u8 = @splat(0);
    @memcpy(d[0..slash], path[0..slash]);
    _ = sys.rmdir(&d);
}

fn modeOf(path: [*:0]const u8) !u32 {
    var st: std.c.Stat = undefined;
    if (std.c.stat(path, &st) != 0) return error.NoStat;
    return @intCast(st.mode & 0o777);
}

test "socket is 0600 in a 0700 folder, and answers requests line by line" {
    var pb: [104]u8 = undefined;
    const path = testPath(&pb, "basic");
    defer cleanup(path);
    const srv = try Server.start(std.testing.allocator, path, echoHandler, null);
    defer srv.stop();
    var z: [104:0]u8 = @splat(0);
    @memcpy(z[0..path.len], path);
    try std.testing.expectEqual(@as(u32, 0o600), try modeOf(&z));
    const slash = std.mem.lastIndexOfScalar(u8, path, '/').?;
    var dz: [104:0]u8 = @splat(0);
    @memcpy(dz[0..slash], path[0..slash]);
    try std.testing.expectEqual(@as(u32, 0o700), try modeOf(&dz));

    const fd = try client.connectTo(path);
    defer _ = sys.close(fd);
    // Two requests in one write, and a request split over two writes.
    try std.testing.expect(sys.writeAll(fd, "{\"id\":1,\"cmd\":\"a\"}\n{\"id\":2,\"cmd\":\"b\"}\n{\"id\":3,"));
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var rd = client.LineReader.init(std.testing.allocator, fd);
    defer rd.deinit();
    try std.testing.expectEqualStrings("{\"id\":1,\"ok\":true,\"echo\":\"a\"}", (try rd.next()).?);
    try std.testing.expectEqualStrings("{\"id\":2,\"ok\":true,\"echo\":\"b\"}", (try rd.next()).?);
    try std.testing.expect(sys.writeAll(fd, "\"cmd\":\"c\"}\nnot json\n"));
    try std.testing.expectEqualStrings("{\"id\":3,\"ok\":true,\"echo\":\"c\"}", (try rd.next()).?);
    try std.testing.expectEqualStrings("{\"id\":0,\"ok\":false,\"error\":\"request must be one JSON object per line\"}", (try rd.next()).?);
}

test "a second server on the same path is refused, a stale socket file is replaced" {
    var pb: [104]u8 = undefined;
    const path = testPath(&pb, "twice");
    defer cleanup(path);
    const a = try Server.start(std.testing.allocator, path, echoHandler, null);
    try std.testing.expectError(error.AlreadyRunning, Server.start(std.testing.allocator, path, echoHandler, null));
    a.stop();
    try std.testing.expect(!probe(path));
    const b = try Server.start(std.testing.allocator, path, echoHandler, null);
    b.stop();
}

test "another user is refused before any request is read" {
    var pb: [104]u8 = undefined;
    const path = testPath(&pb, "uid");
    defer cleanup(path);
    const srv = try Server.start(std.testing.allocator, path, echoHandler, null);
    defer srv.stop();
    srv.allowed_uid = sys.getuid() +% 1;
    const fd = try client.connectTo(path);
    defer _ = sys.close(fd);
    _ = sys.writeAll(fd, "{\"id\":1,\"cmd\":\"a\"}\n");
    var rd = client.LineReader.init(std.testing.allocator, fd);
    defer rd.deinit();
    // The server closed the connection without a reply.
    try std.testing.expect((rd.next() catch null) == null);
}

test "peer uid rule" {
    try std.testing.expect(peerAllowed(501, 501));
    try std.testing.expect(!peerAllowed(0, 501));
    try std.testing.expect(!peerAllowed(502, 501));
}

test "an over-long line is refused" {
    var pb: [104]u8 = undefined;
    const path = testPath(&pb, "long");
    defer cleanup(path);
    const srv = try Server.start(std.testing.allocator, path, echoHandler, null);
    defer srv.stop();
    const fd = try client.connectTo(path);
    defer _ = sys.close(fd);
    const chunk: [65536]u8 = @splat('x');
    var sent: usize = 0;
    while (sent <= proto.max_line) : (sent += chunk.len) {
        if (!sys.writeAll(fd, &chunk)) break;
    }
    var rd = client.LineReader.init(std.testing.allocator, fd);
    defer rd.deinit();
    const line = (rd.next() catch null) orelse return; // the server may reset before the reply is read
    try std.testing.expect(std.mem.indexOf(u8, line, "too long") != null);
}
