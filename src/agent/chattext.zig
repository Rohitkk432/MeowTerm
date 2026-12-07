//! The text rules behind search inside chats and the message count: what a transcript line says, a short
//! snippet around a match, a block reader. Pure and tested; agent/chatsearch.zig adds the worker thread.
//! Everything reads only: Claude's and Kiro's session files are never written.
const std = @import("std");
const fsutil = @import("fsutil.zig");
const history = @import("../model/history.zig");

const Provider = history.Provider;

/// The most bytes of one chat a search reads.
pub const file_cap: u64 = 3 * 1024 * 1024;
/// The most bytes of one chat the message count reads.
pub const count_cap: u64 = 64 * 1024 * 1024;
pub const block_size: usize = 1024 * 1024;
pub const max_needle = 200;
const snippet_before = 36;
const snippet_after = 64;
pub const snippet_max = 3 + snippet_before + max_needle + snippet_after + 3 + 8;

fn appendParts(a: std.mem.Allocator, content: std.json.Value, out: *std.ArrayList(u8)) void {
    switch (content) {
        .string => |s| out.appendSlice(a, s) catch {},
        .array => |arr| for (arr.items) |part| {
            if (part != .object) continue;
            const t = part.object.get("type") orelse continue;
            if (t != .string or !(std.mem.eql(u8, t.string, "text") or std.mem.eql(u8, t.string, "input_text") or std.mem.eql(u8, t.string, "output_text"))) continue;
            const tx = part.object.get("text") orelse continue;
            if (tx != .string) continue;
            if (out.items.len > 0) out.append(a, '\n') catch {};
            out.appendSlice(a, tx.string) catch {};
        },
        else => {},
    }
}

fn objOf(v: ?std.json.Value) ?std.json.ObjectMap {
    const x = v orelse return null;
    return if (x == .object) x.object else null;
}

fn isChatKind(o: std.json.ObjectMap) bool {
    const t = o.get("type") orelse return false;
    return t == .string and (std.mem.eql(u8, t.string, "user") or std.mem.eql(u8, t.string, "assistant"));
}

/// The words of one transcript line: a Claude `user` or `assistant` line (`message.content`) or a Kiro
/// message (`payload.content`). Tool results, tool calls and bookkeeping lines have none. Text starting
/// with `<` in a Claude line (command caveats) is not words either.
pub fn messageText(a: std.mem.Allocator, provider: Provider, line: []const u8) ?[]const u8 {
    const parsed = std.json.parseFromSlice(std.json.Value, a, line, .{}) catch return null;
    const root = objOf(parsed.value) orelse return null;
    const body = switch (provider) {
        .claude => blk: {
            if (!isChatKind(root)) break :blk null;
            break :blk objOf(root.get("message"));
        },
        .kiro => blk: {
            const p = objOf(root.get("payload")) orelse break :blk null;
            if (!isChatKind(p)) break :blk null;
            break :blk p;
        },
        // Codex rollout: {"type":"response_item","payload":{"type":"message","role":"user"|"assistant","content":[{"type":"input_text"|"output_text","text":...}]}}
        .codex => blk: {
            const p = objOf(root.get("payload")) orelse break :blk null;
            const t = p.get("type") orelse break :blk null;
            if (t != .string or !std.mem.eql(u8, t.string, "message")) break :blk null;
            const role = p.get("role") orelse break :blk null;
            if (role != .string or !(std.mem.eql(u8, role.string, "user") or std.mem.eql(u8, role.string, "assistant"))) break :blk null;
            break :blk p;
        },
    } orelse return null;
    var out: std.ArrayList(u8) = .empty;
    appendParts(a, body.get("content") orelse return null, &out);
    if (out.items.len == 0) return null;
    if (provider != .kiro and out.items[0] == '<') return null;
    return out.items;
}

fn needsEscape(needle: []const u8) bool {
    for (needle) |c| if (c == '"' or c == '\\' or c < 0x20 or c >= 0x80) return true;
    return false;
}

/// A short piece of `text` around the first match of `needle`, whitespace folded, in `buf`. Null when the
/// text does not hold the needle. Cut ends carry an ellipsis.
pub fn snippetIn(buf: []u8, text: []const u8, needle: []const u8) ?[]const u8 {
    const pos = std.ascii.findIgnoreCase(text, needle) orelse return null;
    var start = pos -| snippet_before;
    while (start < pos and text[start] & 0xC0 == 0x80) start += 1;
    var end = @min(text.len, pos + needle.len + snippet_after);
    while (end < text.len and text[end] & 0xC0 == 0x80) end += 1;
    var n: usize = 0;
    const ell = "\u{2026}";
    if (start > 0 and buf.len >= ell.len) {
        @memcpy(buf[0..ell.len], ell);
        n = ell.len;
    }
    var space = true;
    const room = buf.len -| (ell.len + 4);
    for (text[start..end]) |c| {
        if (n >= room) break;
        if (c == ' ' or c == '\t' or c == '\n' or c == '\r' or c < 0x20) {
            if (!space) {
                buf[n] = ' ';
                n += 1;
            }
            space = true;
        } else {
            buf[n] = c;
            n += 1;
            space = false;
        }
    }
    while (n > 0 and buf[n - 1] == ' ') n -= 1;
    // A cut inside a character: drop the broken tail.
    while (n > 0 and !std.unicode.utf8ValidateSlice(buf[0..n])) n -= 1;
    if (end < text.len and n + ell.len <= buf.len) {
        @memcpy(buf[n .. n + ell.len], ell);
        n += ell.len;
    }
    return buf[0..n];
}

/// The first chat message of `block` (whole lines) that holds `needle`, as a snippet in `buf`.
pub fn searchBlock(arena: *std.heap.ArenaAllocator, block: []const u8, provider: Provider, needle: []const u8, buf: []u8) ?[]const u8 {
    const prefilter = !needsEscape(needle);
    var it = std.mem.splitScalar(u8, block, '\n');
    while (it.next()) |line| {
        if (line.len < 8) continue;
        if (prefilter and std.ascii.findIgnoreCase(line, needle) == null) continue;
        defer _ = arena.reset(.retain_capacity);
        const text = messageText(arena.allocator(), provider, line) orelse continue;
        if (snippetIn(buf, text, needle)) |s| return s;
    }
    return null;
}

/// The messages in `block` (whole lines): user and assistant lines. Claude tool results are user lines
/// without words, and sub-agent lines belong to another chat, so neither counts.
pub fn countBlock(block: []const u8, provider: Provider) u32 {
    var n: u32 = 0;
    var it = std.mem.splitScalar(u8, block, '\n');
    while (it.next()) |line| {
        if (line.len < 8) continue;
        switch (provider) {
            .claude => {
                if (std.mem.indexOf(u8, line, "\"isSidechain\":true") != null) continue;
                if (std.mem.indexOf(u8, line, "\"type\":\"assistant\"") != null) {
                    n += 1;
                } else if (std.mem.indexOf(u8, line, "\"type\":\"user\"") != null and std.mem.indexOf(u8, line, "\"tool_result\"") == null) {
                    n += 1;
                }
            },
            .codex => {
                if (std.mem.indexOf(u8, line, "\"type\":\"message\"") != null and (std.mem.indexOf(u8, line, "\"role\":\"user\"") != null or std.mem.indexOf(u8, line, "\"role\":\"assistant\"") != null)) n += 1;
            },
            .kiro => {
                if (std.mem.indexOf(u8, line, "\"payload\":{\"type\":\"user\"") != null or std.mem.indexOf(u8, line, "\"payload\":{\"type\":\"assistant\"") != null) n += 1;
            },
        }
    }
    return n;
}

/// Whole lines of a file, one block at a time, up to `limit` bytes.
pub const Reader = struct {
    buf: []u8,
    path: [:0]const u8,
    offset: u64 = 0,
    limit: u64,

    pub fn next(self: *Reader) ?[]const u8 {
        if (self.offset >= self.limit) return null;
        const want: usize = @intCast(@min(@as(u64, self.buf.len), self.limit - self.offset));
        const n = fsutil.readAt(self.path, self.offset, self.buf[0..want]);
        if (n == 0) return null;
        var end = n;
        if (n == want) {
            if (std.mem.lastIndexOfScalar(u8, self.buf[0..n], '\n')) |i| end = i + 1;
        }
        self.offset += end;
        return self.buf[0..end];
    }
};

// Tests

test "message text: claude strings and parts, kiro payloads, and what carries no words" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("Fix the parser", messageText(a, .claude, "{\"type\":\"user\",\"message\":{\"content\":\"Fix the parser\"}}").?);
    try std.testing.expectEqualStrings("one\ntwo", messageText(a, .claude, "{\"type\":\"assistant\",\"message\":{\"content\":[{\"type\":\"text\",\"text\":\"one\"},{\"type\":\"tool_use\",\"name\":\"x\"},{\"type\":\"text\",\"text\":\"two\"}]}}").?);
    try std.testing.expect(messageText(a, .claude, "{\"type\":\"user\",\"message\":{\"content\":[{\"type\":\"tool_result\",\"content\":\"zzz\"}]}}") == null);
    try std.testing.expect(messageText(a, .claude, "{\"type\":\"user\",\"message\":{\"content\":\"<command-name>/clear</command-name>\"}}") == null);
    try std.testing.expect(messageText(a, .claude, "{\"type\":\"summary\",\"summary\":\"x\"}") == null);
    try std.testing.expect(messageText(a, .claude, "not json at all") == null);
    try std.testing.expectEqualStrings("hello", messageText(a, .kiro, "{\"id\":\"1\",\"payload\":{\"type\":\"user\",\"content\":\"hello\"}}").?);
    try std.testing.expect(messageText(a, .kiro, "{\"id\":\"1\",\"payload\":{\"type\":\"turn_start\",\"content\":\"x\"}}") == null);
    // A Kiro message is not a Claude line and the other way round.
    try std.testing.expect(messageText(a, .claude, "{\"id\":\"1\",\"payload\":{\"type\":\"user\",\"content\":\"hello\"}}") == null);
}

test "snippet: around the match, whitespace folded, ellipses where cut, whole characters" {
    var buf: [snippet_max]u8 = undefined;
    try std.testing.expectEqualStrings("the parser rejects", snippetIn(&buf, "the parser rejects", "PARSER").?);
    const long = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa the\n\n parser rejects a trailing comma bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";
    const s = snippetIn(&buf, long, "parser").?;
    try std.testing.expect(std.mem.startsWith(u8, s, "\u{2026}"));
    try std.testing.expect(std.mem.endsWith(u8, s, "\u{2026}"));
    try std.testing.expect(std.mem.indexOf(u8, s, "the parser rejects a trailing comma") != null);
    try std.testing.expect(std.mem.indexOfScalar(u8, s, '\n') == null);
    try std.testing.expect(snippetIn(&buf, "nothing here", "parser") == null);
    // Two-byte characters around the cut stay whole.
    const acc = "\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}parser";
    try std.testing.expect(std.unicode.utf8ValidateSlice(snippetIn(&buf, acc, "parser").?));
}

test "search block finds the first chat message that holds the text and skips other lines" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buf: [snippet_max]u8 = undefined;
    const text =
        "{\"type\":\"user\",\"message\":{\"content\":[{\"type\":\"tool_result\",\"content\":\"parser in a tool result\"}]}}\n" ++
        "{\"type\":\"user\",\"message\":{\"content\":\"nothing\"}}\n" ++
        "{\"type\":\"assistant\",\"message\":{\"content\":[{\"type\":\"text\",\"text\":\"The parser rejects a trailing comma.\"}]}}\n";
    const s = searchBlock(&arena, text, .claude, "parser", &buf).?;
    try std.testing.expectEqualStrings("The parser rejects a trailing comma.", s);
    try std.testing.expect(searchBlock(&arena, text, .claude, "absent", &buf) == null);
    // A needle with a quote cannot be prefiltered on the raw line: the text is still found.
    const q = "{\"type\":\"user\",\"message\":{\"content\":\"say \\\"hi\\\" now\"}}\n";
    try std.testing.expect(searchBlock(&arena, q, .claude, "\"hi\"", &buf) != null);
}

test "count block: claude skips tool results and sub-agent lines, kiro counts payload messages" {
    const claude =
        "{\"type\":\"user\",\"message\":{\"content\":\"a\"}}\n" ++
        "{\"type\":\"assistant\",\"message\":{\"content\":[]}}\n" ++
        "{\"type\":\"user\",\"message\":{\"content\":[{\"type\":\"tool_result\"}]}}\n" ++
        "{\"type\":\"assistant\",\"isSidechain\":true,\"message\":{}}\n" ++
        "{\"type\":\"summary\",\"summary\":\"x\"}\n";
    try std.testing.expectEqual(@as(u32, 2), countBlock(claude, .claude));
    const kiro =
        "{\"id\":\"1\",\"payload\":{\"type\":\"user\",\"content\":\"a\"}}\n" ++
        "{\"id\":\"2\",\"payload\":{\"type\":\"turn_start\"}}\n" ++
        "{\"id\":\"3\",\"payload\":{\"type\":\"assistant\",\"content\":\"b\"}}\n";
    try std.testing.expectEqual(@as(u32, 2), countBlock(kiro, .kiro));
}

test "reader hands out whole lines across blocks" {
    var buf: [16]u8 = undefined;
    var rd = Reader{ .buf = &buf, .path = "/nonexistent/chat.jsonl", .limit = 100 };
    try std.testing.expect(rd.next() == null);
}
