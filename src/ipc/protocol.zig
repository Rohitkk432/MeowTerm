//! The control protocol (DESIGN section 7): one JSON object per line, request and reply, tied
//! together by `id`. Pure Zig: no sockets, no AppKit.
//!
//!   {"id":1,"cmd":"tab.new","cwd":"/tmp","title":"build"}
//!   {"id":1,"ok":true,"tab":7,"pane":8}
//!   {"id":1,"ok":false,"error":"no such tab"}
const std = @import("std");

pub const max_line = 1 << 20;

/// What a client may ask. Unknown fields are ignored so a newer client does not break an older app.
/// `from` is the caller's own tab (MEOWTERM_TAB): commands without a target act on it.
pub const Request = struct {
    id: i64 = 0,
    cmd: []const u8 = "",
    tab: ?u64 = null,
    pane: ?u64 = null,
    from: ?u64 = null,
    window: ?u64 = null,
    cwd: ?[]const u8 = null,
    title: ?[]const u8 = null,
    text: ?[]const u8 = null,
    name: ?[]const u8 = null,
    path: ?[]const u8 = null,
    command: []const []const u8 = &.{},
    focus: bool = false,
    enter: bool = false,
    /// A tab picked by its title (`meow tab focus @build`): the one tab whose title is this, ignoring case.
    match: ?[]const u8 = null,
    /// Target group (group.* commands, tab.move into a group).
    group: ?u64 = null,
    /// tab.move: a 1-based position among all tabs, or a step up (negative) or down.
    to: ?u64 = null,
    by: ?i64 = null,
    /// tab.move: take the tab out of its group.
    out: bool = false,
    /// tab.color, group.color: 0 to 7.
    color: ?i64 = null,
    /// tab.badge: on or off. tab.color and the icon commands use `clear`.
    on: ?bool = null,
    clear: bool = false,
    /// Agent start: "claude" or "kiro". With `value` as a session id to resume.
    provider: ?[]const u8 = null,
    value: ?[]const u8 = null,
    /// board.* and file.open: the board tab and the section a command acts on.
    board: ?u64 = null,
    section: ?u64 = null,
    json: bool = false,
};

pub const ParseError = error{ BadJson, NotObject, NoCommand };

/// Parses one request line. Strings in the result live in `arena`.
pub fn parseRequest(arena: std.mem.Allocator, line: []const u8) ParseError!Request {
    const trimmed = std.mem.trim(u8, line, " \t\r\n");
    if (trimmed.len == 0 or trimmed[0] != '{') return error.NotObject;
    const req = std.json.parseFromSliceLeaky(Request, arena, trimmed, .{ .ignore_unknown_fields = true }) catch return error.BadJson;
    if (req.cmd.len == 0) return error.NoCommand;
    return req;
}

/// The id of a request that did not parse, if it can still be read, so the error reply matches.
pub fn salvageId(line: []const u8) i64 {
    const k = std.mem.indexOf(u8, line, "\"id\"") orelse return 0;
    var i = k + 4;
    while (i < line.len and (line[i] == ' ' or line[i] == ':')) i += 1;
    var j = i;
    if (j < line.len and line[j] == '-') j += 1;
    while (j < line.len and std.ascii.isDigit(line[j])) j += 1;
    return std.fmt.parseInt(i64, line[i..j], 10) catch 0;
}

pub fn errorMessage(e: ParseError) []const u8 {
    return switch (e) {
        error.BadJson => "request is not valid JSON for this command",
        error.NotObject => "request must be one JSON object per line",
        error.NoCommand => "request has no cmd",
    };
}

/// A growing reply or event line.
pub const Out = struct {
    gpa: std.mem.Allocator,
    buf: std.ArrayList(u8) = .empty,

    pub fn init(gpa: std.mem.Allocator) Out {
        return .{ .gpa = gpa };
    }

    pub fn deinit(self: *Out) void {
        self.buf.deinit(self.gpa);
    }

    pub fn reset(self: *Out) void {
        self.buf.clearRetainingCapacity();
    }

    pub fn bytes(self: *const Out) []const u8 {
        return self.buf.items;
    }

    pub fn raw(self: *Out, s: []const u8) !void {
        try self.buf.appendSlice(self.gpa, s);
    }

    pub fn int(self: *Out, n: anytype) !void {
        try self.buf.print(self.gpa, "{d}", .{n});
    }

    pub fn boolean(self: *Out, b: bool) !void {
        try self.raw(if (b) "true" else "false");
    }

    /// A JSON string: quotes, backslashes and control characters escaped. Bytes of UTF-8 pass through.
    pub fn str(self: *Out, s: []const u8) !void {
        try self.buf.append(self.gpa, '"');
        for (s) |ch| switch (ch) {
            '"' => try self.raw("\\\""),
            '\\' => try self.raw("\\\\"),
            '\n' => try self.raw("\\n"),
            '\r' => try self.raw("\\r"),
            '\t' => try self.raw("\\t"),
            0...8, 11, 12, 14...31, 127 => try self.buf.print(self.gpa, "\\u{x:0>4}", .{ch}),
            else => try self.buf.append(self.gpa, ch),
        };
        try self.buf.append(self.gpa, '"');
    }

    /// `,"name":` for the next value.
    pub fn key(self: *Out, name: []const u8) !void {
        try self.raw(",");
        try self.str(name);
        try self.raw(":");
    }

    pub fn optStr(self: *Out, s: ?[]const u8) !void {
        if (s) |v| try self.str(v) else try self.raw("null");
    }
};

/// Starts a success reply; add fields with `key`, then call `end`.
pub fn okStart(o: *Out, id: i64) !void {
    try o.buf.print(o.gpa, "{{\"id\":{d},\"ok\":true", .{id});
}

pub fn end(o: *Out) !void {
    try o.raw("}");
}

pub fn errReply(o: *Out, id: i64, msg: []const u8) !void {
    o.reset();
    try o.buf.print(o.gpa, "{{\"id\":{d},\"ok\":false,\"error\":", .{id});
    try o.str(msg);
    try o.raw("}");
}

/// Reads one reply line: `ok` and the error text, for the client.
pub const Reply = struct { ok: bool = false, @"error": ?[]const u8 = null };

pub fn parseReply(arena: std.mem.Allocator, line: []const u8) ?Reply {
    return std.json.parseFromSliceLeaky(Reply, arena, std.mem.trim(u8, line, " \t\r\n"), .{ .ignore_unknown_fields = true }) catch null;
}

/// `args` as one shell command line: each word single-quoted unless it is plain. Ghostty runs a
/// `command` through the shell, so a word with a space or a quote must survive that.
pub fn shellJoin(o: *Out, args: []const []const u8) !void {
    for (args, 0..) |a, i| {
        if (i > 0) try o.raw(" ");
        if (a.len > 0 and plainWord(a)) {
            try o.raw(a);
            continue;
        }
        try o.raw("'");
        for (a) |ch| {
            if (ch == '\'') try o.raw("'\\''") else try o.buf.append(o.gpa, ch);
        }
        try o.raw("'");
    }
}

fn plainWord(a: []const u8) bool {
    for (a) |ch| if (!(std.ascii.isAlphanumeric(ch) or std.mem.indexOfScalar(u8, "_-./:=+,@%", ch) != null)) return false;
    return true;
}

test "request parses, unknown fields are ignored, ids survive errors" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const r = try parseRequest(arena.allocator(), "{\"id\":7,\"cmd\":\"tab.new\",\"cwd\":\"/tmp\",\"command\":[\"sleep\",\"5\"],\"future\":1}\n");
    try std.testing.expectEqual(@as(i64, 7), r.id);
    try std.testing.expectEqualStrings("tab.new", r.cmd);
    try std.testing.expectEqualStrings("/tmp", r.cwd.?);
    try std.testing.expectEqual(@as(usize, 2), r.command.len);
    try std.testing.expect(!r.focus);
    try std.testing.expectError(error.BadJson, parseRequest(arena.allocator(), "{\"id\":1,\"cmd\":3}"));
    try std.testing.expectError(error.NotObject, parseRequest(arena.allocator(), "hello"));
    try std.testing.expectError(error.NotObject, parseRequest(arena.allocator(), "   "));
    try std.testing.expectError(error.NoCommand, parseRequest(arena.allocator(), "{\"id\":2}"));
    try std.testing.expectEqual(@as(i64, 42), salvageId("{\"cmd\": 3, \"id\": 42}"));
    try std.testing.expectEqual(@as(i64, 0), salvageId("garbage"));
}

test "strings are escaped" {
    var o = Out.init(std.testing.allocator);
    defer o.deinit();
    try o.str("a\"b\\c\nd\te\x01");
    try std.testing.expectEqualStrings("\"a\\\"b\\\\c\\nd\\te\\u0001\"", o.bytes());
}

test "ok and error replies are single JSON objects" {
    var o = Out.init(std.testing.allocator);
    defer o.deinit();
    try okStart(&o, 3);
    try o.key("tab");
    try o.int(@as(u64, 9));
    try end(&o);
    try std.testing.expectEqualStrings("{\"id\":3,\"ok\":true,\"tab\":9}", o.bytes());
    try errReply(&o, 3, "no such \"tab\"");
    try std.testing.expectEqualStrings("{\"id\":3,\"ok\":false,\"error\":\"no such \\\"tab\\\"\"}", o.bytes());
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const rep = parseReply(arena.allocator(), o.bytes()).?;
    try std.testing.expect(!rep.ok);
    try std.testing.expectEqualStrings("no such \"tab\"", rep.@"error".?);
}

test "shell join quotes what the shell would split" {
    var o = Out.init(std.testing.allocator);
    defer o.deinit();
    try shellJoin(&o, &.{ "sleep", "5" });
    try std.testing.expectEqualStrings("sleep 5", o.bytes());
    o.reset();
    try shellJoin(&o, &.{ "echo", "it's here", "", "a;b" });
    try std.testing.expectEqualStrings("echo 'it'\\''s here' '' 'a;b'", o.bytes());
}
