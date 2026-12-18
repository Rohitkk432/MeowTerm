//! The little HTTP and WebSocket the phone remote speaks, as pure functions on byte slices: request head parsing, the
//! WebSocket handshake key, frame encode and decode, cookie lookup. No sockets here (ipc/remote.zig owns those).
const std = @import("std");

pub const max_head = 16 * 1024;
pub const max_frame = 256 * 1024;

pub const ParseError = error{ Incomplete, Bad, TooLarge };

pub const Head = struct {
    method: []const u8,
    /// Path and query, as sent.
    target: []const u8,
    path: []const u8,
    query: []const u8,
    host: []const u8 = "",
    origin: ?[]const u8 = null,
    cookie: []const u8 = "",
    content_length: usize = 0,
    content_type: []const u8 = "",
    upgrade_ws: bool = false,
    ws_key: []const u8 = "",
    forwarded_for: []const u8 = "",
    /// Offset of the first body byte.
    len: usize,
    /// The raw header block (after the request line), for the proxy to copy from.
    headers: []const u8,

    pub fn is(self: *const Head, m: []const u8) bool {
        return std.mem.eql(u8, self.method, m);
    }
};

fn eqi(a: []const u8, b: []const u8) bool {
    return std.ascii.eqlIgnoreCase(a, b);
}

pub fn parseHead(buf: []const u8) ParseError!Head {
    const end = std.mem.indexOf(u8, buf, "\r\n\r\n") orelse return if (buf.len >= max_head) error.TooLarge else error.Incomplete;
    const block = buf[0..end];
    // A bare CR or LF would be read as a line break by the dev server behind the proxy, so a phone could add headers there.
    for (block, 0..) |c, i| {
        if (c == 0) return error.Bad;
        if (c == '\n' and (i == 0 or block[i - 1] != '\r')) return error.Bad;
        if (c == '\r' and (i + 1 >= block.len or block[i + 1] != '\n')) return error.Bad;
    }
    const nl = std.mem.indexOf(u8, block, "\r\n") orelse block.len;
    const line = block[0..nl];
    var it = std.mem.splitScalar(u8, line, ' ');
    const method = it.next() orelse return error.Bad;
    const target = it.next() orelse return error.Bad;
    const version = it.next() orelse return error.Bad;
    if (!std.mem.startsWith(u8, version, "HTTP/1.") or method.len == 0 or method.len > 8) return error.Bad;
    for (method) |c| if (!std.ascii.isUpper(c)) return error.Bad;
    if (target.len == 0 or target[0] != '/' or target.len > 2048) return error.Bad;
    for (target) |c| if (c <= 0x20 or c == 0x7f) return error.Bad;
    const q = std.mem.indexOfScalar(u8, target, '?');
    var h = Head{
        .method = method,
        .target = target,
        .path = if (q) |i| target[0..i] else target,
        .query = if (q) |i| target[i + 1 ..] else "",
        .len = end + 4,
        .headers = if (nl < block.len) block[nl + 2 ..] else "",
    };
    var upgrade = false;
    var conn_upgrade = false;
    var lines = std.mem.splitSequence(u8, h.headers, "\r\n");
    while (lines.next()) |l| {
        const c = std.mem.indexOfScalar(u8, l, ':') orelse continue;
        const name = std.mem.trim(u8, l[0..c], " \t");
        const val = std.mem.trim(u8, l[c + 1 ..], " \t");
        if (eqi(name, "host")) h.host = val else if (eqi(name, "origin")) h.origin = val else if (eqi(name, "cookie")) h.cookie = val else if (eqi(name, "content-type")) h.content_type = val else if (eqi(name, "sec-websocket-key")) h.ws_key = val else if (eqi(name, "x-forwarded-for")) h.forwarded_for = val else if (eqi(name, "content-length")) {
            h.content_length = std.fmt.parseInt(usize, val, 10) catch return error.Bad;
        } else if (eqi(name, "upgrade")) {
            upgrade = eqi(val, "websocket");
        } else if (eqi(name, "connection")) {
            var parts = std.mem.splitScalar(u8, val, ',');
            while (parts.next()) |p| if (eqi(std.mem.trim(u8, p, " "), "upgrade")) {
                conn_upgrade = true;
            };
        } else if (eqi(name, "transfer-encoding")) return error.Bad;
    }
    h.upgrade_ws = upgrade and conn_upgrade and h.ws_key.len > 0;
    return h;
}

/// The value of cookie `name` in a `Cookie:` header, or null.
pub fn cookieValue(header: []const u8, name: []const u8) ?[]const u8 {
    var it = std.mem.splitScalar(u8, header, ';');
    while (it.next()) |part| {
        const p = std.mem.trim(u8, part, " \t");
        const eq = std.mem.indexOfScalar(u8, p, '=') orelse continue;
        if (std.mem.eql(u8, p[0..eq], name)) return p[eq + 1 ..];
    }
    return null;
}

/// The first address of an `X-Forwarded-For` list.
pub fn firstForwarded(v: []const u8) []const u8 {
    const c = std.mem.indexOfScalar(u8, v, ',') orelse v.len;
    return std.mem.trim(u8, v[0..c], " ");
}

pub fn wsAccept(key: []const u8, out: *[28]u8) []const u8 {
    var h = std.crypto.hash.Sha1.init(.{});
    h.update(key);
    h.update("258EAFA5-E914-47DA-95CA-C5AB0DC85B11");
    var d: [20]u8 = undefined;
    h.final(&d);
    return std.base64.standard.Encoder.encode(out, &d);
}

pub const Op = enum(u4) { cont = 0, text = 1, binary = 2, close = 8, ping = 9, pong = 10, _ };

/// One server frame (never masked) appended to `out`.
pub fn encodeFrame(out: *std.ArrayList(u8), gpa: std.mem.Allocator, op: Op, payload: []const u8) !void {
    try out.append(gpa, 0x80 | @as(u8, @backingInt(op)));
    if (payload.len < 126) {
        try out.append(gpa, @intCast(payload.len));
    } else if (payload.len <= 0xffff) {
        try out.append(gpa, 126);
        try out.appendSlice(gpa, &std.mem.toBytes(std.mem.nativeToBig(u16, @intCast(payload.len))));
    } else {
        try out.append(gpa, 127);
        try out.appendSlice(gpa, &std.mem.toBytes(std.mem.nativeToBig(u64, payload.len)));
    }
    try out.appendSlice(gpa, payload);
}

pub const Frame = struct { op: Op, fin: bool, payload: []u8, used: usize };

pub const FrameError = error{ Incomplete, NotMasked, TooLarge };

/// The first client frame in `buf` (which may be changed: the payload is unmasked in place).
pub fn decodeFrame(buf: []u8) FrameError!Frame {
    if (buf.len < 2) return error.Incomplete;
    const fin = buf[0] & 0x80 != 0;
    const op: Op = @fromBackingInt(@intCast(buf[0] & 0x0f));
    if (buf[1] & 0x80 == 0) return error.NotMasked;
    var len: usize = buf[1] & 0x7f;
    var off: usize = 2;
    if (len == 126) {
        if (buf.len < 4) return error.Incomplete;
        len = std.mem.readInt(u16, buf[2..4], .big);
        off = 4;
    } else if (len == 127) {
        if (buf.len < 10) return error.Incomplete;
        const l = std.mem.readInt(u64, buf[2..10], .big);
        if (l > max_frame) return error.TooLarge;
        len = @intCast(l);
        off = 10;
    }
    if (len > max_frame) return error.TooLarge;
    if (buf.len < off + 4 + len) return error.Incomplete;
    const mask = buf[off .. off + 4];
    const payload = buf[off + 4 .. off + 4 + len];
    for (payload, 0..) |*b, i| b.* ^= mask[i & 3];
    return .{ .op = op, .fin = fin, .payload = payload, .used = off + 4 + len };
}

pub fn statusText(code: u16) []const u8 {
    return switch (code) {
        200 => "OK",
        204 => "No Content",
        400 => "Bad Request",
        401 => "Unauthorized",
        403 => "Forbidden",
        404 => "Not Found",
        405 => "Method Not Allowed",
        413 => "Payload Too Large",
        429 => "Too Many Requests",
        500 => "Internal Server Error",
        502 => "Bad Gateway",
        503 => "Service Unavailable",
        else => "OK",
    };
}

test "a request head is parsed, headers are found in any case" {
    const raw = "POST /api/pair?x=1 HTTP/1.1\r\nHost: m.tail1.ts.net\r\nORIGIN: https://m.tail1.ts.net\r\nCookie: a=1; mt_dev=abc.def\r\nContent-Length: 12\r\nContent-Type: application/json\r\n\r\n{\"a\":\"b\"}xx";
    const h = try parseHead(raw);
    try std.testing.expect(h.is("POST"));
    try std.testing.expectEqualStrings("/api/pair", h.path);
    try std.testing.expectEqualStrings("x=1", h.query);
    try std.testing.expectEqualStrings("m.tail1.ts.net", h.host);
    try std.testing.expectEqualStrings("https://m.tail1.ts.net", h.origin.?);
    try std.testing.expectEqual(@as(usize, 12), h.content_length);
    try std.testing.expectEqualStrings("abc.def", cookieValue(h.cookie, "mt_dev").?);
    try std.testing.expect(cookieValue(h.cookie, "zz") == null);
    try std.testing.expectEqualStrings("{\"a\":\"b\"}xx", raw[h.len..]);
}

test "bad and incomplete heads" {
    try std.testing.expectError(error.Incomplete, parseHead("GET / HTTP/1.1\r\nHost: x"));
    try std.testing.expectError(error.Bad, parseHead("GET http://evil/ HTTP/1.1\r\n\r\n"));
    try std.testing.expectError(error.Bad, parseHead("GET /a b HTTP/1.1\r\n\r\n"));
    try std.testing.expectError(error.Bad, parseHead("GET / SPDY/3\r\n\r\n"));
    try std.testing.expectError(error.Bad, parseHead("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n"));
    try std.testing.expectError(error.Bad, parseHead("POST / HTTP/1.1\r\nContent-Length: -4\r\n\r\n"));
    try std.testing.expectError(error.Bad, parseHead("GET / HTTP/1.1\r\nX-A: 1\nHost: evil\r\n\r\n"));
    try std.testing.expectError(error.Bad, parseHead("GET / HTTP/1.1\r\nX-A: 1\rHost: evil\r\n\r\n"));
    try std.testing.expectError(error.Bad, parseHead("get / HTTP/1.1\r\n\r\n"));
}

test "websocket upgrade is recognised and the accept key matches RFC 6455" {
    const h = try parseHead("GET /ws HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: keep-alive, Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n");
    try std.testing.expect(h.upgrade_ws);
    var out: [28]u8 = undefined;
    try std.testing.expectEqualStrings("s3pPLMBiTxaQ9kYGzzhZRbK+xOo=", wsAccept(h.ws_key, &out));
    const plain = try parseHead("GET /ws HTTP/1.1\r\nHost: x\r\n\r\n");
    try std.testing.expect(!plain.upgrade_ws);
}

test "frames: encode small and medium, decode a masked client frame" {
    const gpa = std.testing.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try encodeFrame(&out, gpa, .text, "hi");
    try std.testing.expectEqualSlices(u8, &.{ 0x81, 2, 'h', 'i' }, out.items);
    out.clearRetainingCapacity();
    const big: [300]u8 = @splat('x');
    try encodeFrame(&out, gpa, .text, &big);
    try std.testing.expectEqual(@as(u8, 126), out.items[1]);
    try std.testing.expectEqual(@as(usize, 4 + 300), out.items.len);
    // RFC 6455 section 5.7: a masked "Hello".
    var f = [_]u8{ 0x81, 0x85, 0x37, 0xfa, 0x21, 0x3d, 0x7f, 0x9f, 0x4d, 0x51, 0x58 };
    const d = try decodeFrame(&f);
    try std.testing.expectEqual(Op.text, d.op);
    try std.testing.expectEqualStrings("Hello", d.payload);
    try std.testing.expectEqual(@as(usize, 11), d.used);
}

test "frames: unmasked, partial and oversized client frames are refused" {
    var a = [_]u8{ 0x81, 0x02, 'h', 'i' };
    try std.testing.expectError(error.NotMasked, decodeFrame(&a));
    var b = [_]u8{ 0x81, 0x85, 1, 2, 3 };
    try std.testing.expectError(error.Incomplete, decodeFrame(&b));
    var c = [_]u8{ 0x81, 0xff, 0, 0, 0, 0, 0, 0x10, 0, 0, 1, 2, 3, 4 };
    try std.testing.expectError(error.TooLarge, decodeFrame(&c));
}
