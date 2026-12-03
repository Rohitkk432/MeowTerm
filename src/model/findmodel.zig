//! The editor's find and replace (R5, after the reference design's `Files/EditorFind.swift` `FindModel`): every match found
//! at once, the current one chosen from the caret, case, whole word and regex toggles, and the text a
//! replacement writes. The view (`ui/fileview.zig`) draws the bar and the fills; this decides. Pure Zig over
//! UTF-8 byte offsets; the view turns them into UTF-16 for the text view.
const std = @import("std");
const regex = @import("regex.zig");

/// More than this many matches stop counting ("10000+").
pub const cap: usize = 10_000;
/// Fills drawn for at most this many matches.
pub const highlight_cap: usize = 2_000;

pub const Span = struct { start: usize, end: usize };

pub const Find = struct {
    gpa: std.mem.Allocator,
    is_open: bool = false,
    show_replace: bool = false,
    query: std.ArrayList(u8) = .empty,
    replacement: std.ArrayList(u8) = .empty,
    case_sensitive: bool = false,
    whole_word: bool = false,
    regex: bool = false,
    matches: std.ArrayList(Span) = .empty,
    current: ?usize = null,
    /// The regular expression does not compile.
    invalid: bool = false,
    re: ?regex.Regex = null,

    pub fn init(gpa: std.mem.Allocator) Find {
        return .{ .gpa = gpa };
    }

    pub fn deinit(self: *Find) void {
        self.query.deinit(self.gpa);
        self.replacement.deinit(self.gpa);
        self.matches.deinit(self.gpa);
        if (self.re) |*r| r.deinit();
    }

    pub fn setQuery(self: *Find, s: []const u8) !void {
        self.query.clearRetainingCapacity();
        try self.query.appendSlice(self.gpa, s);
    }

    pub fn setReplacement(self: *Find, s: []const u8) !void {
        self.replacement.clearRetainingCapacity();
        try self.replacement.appendSlice(self.gpa, s);
    }

    /// "3 of 12", "No results", or nothing while the query is empty (`countLabel`).
    pub fn countLabel(self: *const Find, buf: []u8) []const u8 {
        if (self.query.items.len == 0) return "";
        if (self.matches.items.len == 0) return "No results";
        const cur = (self.current orelse 0) + 1;
        if (self.matches.items.len >= cap) return std.fmt.bufPrint(buf, "{d} of {d}+", .{ cur, cap }) catch "";
        return std.fmt.bufPrint(buf, "{d} of {d}", .{ cur, self.matches.items.len }) catch "";
    }

    /// Works the matches out again for `text`; the current one is the first at or after `caret` (else the first).
    pub fn search(self: *Find, text: []const u8, caret: usize) !void {
        self.matches.clearRetainingCapacity();
        self.current = null;
        self.invalid = false;
        if (self.re) |*r| r.deinit();
        self.re = null;
        const q = self.query.items;
        if (q.len == 0) return;
        if (self.regex or self.whole_word) {
            var pat: std.ArrayList(u8) = .empty;
            defer pat.deinit(self.gpa);
            if (self.whole_word) try pat.appendSlice(self.gpa, "\\b(?:");
            if (self.regex) try pat.appendSlice(self.gpa, q) else try regex.escape(self.gpa, &pat, q);
            if (self.whole_word) try pat.appendSlice(self.gpa, ")\\b");
            self.re = regex.Regex.compile(self.gpa, pat.items, .{ .case_insensitive = !self.case_sensitive }) catch |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                else => {
                    self.invalid = true;
                    return;
                },
            };
            var from: usize = 0;
            while (from <= text.len and self.matches.items.len < cap) {
                const m = regex.find(&self.re.?, text, from) orelse break;
                if (m.end > m.start) {
                    try self.matches.append(self.gpa, .{ .start = m.start, .end = m.end });
                    from = m.end;
                } else from = m.end + 1;
            }
        } else {
            var from: usize = 0;
            while (from + q.len <= text.len and self.matches.items.len < cap) {
                const at = (if (self.case_sensitive) std.mem.indexOfPos(u8, text, from, q) else std.ascii.findIgnoreCasePos(text, from, q)) orelse break;
                try self.matches.append(self.gpa, .{ .start = at, .end = at + q.len });
                from = at + q.len;
            }
        }
        if (self.matches.items.len == 0) return;
        for (self.matches.items, 0..) |m, i| if (m.start >= caret) {
            self.current = i;
            return;
        };
        self.current = 0;
    }

    /// Moves the current match by `delta`, wrapping.
    pub fn step(self: *Find, delta: i64) void {
        const n: i64 = @intCast(self.matches.items.len);
        if (n == 0) return;
        const cur: i64 = if (self.current) |c| @intCast(c) else -delta;
        self.current = @intCast(@mod(cur + delta, n));
    }

    /// What replaces the match `span` of `text`: the replacement as typed, or with a regex the template run over
    /// the found text (`$1` for a group, a backslash for a literal character), as `NSRegularExpression` does.
    pub fn replacementFor(self: *Find, text: []const u8, span: Span, out: *std.ArrayList(u8)) !void {
        out.clearRetainingCapacity();
        if (!self.regex or self.re == null) return out.appendSlice(self.gpa, self.replacement.items);
        const found = text[span.start..span.end];
        var from: usize = 0;
        var copied: usize = 0;
        while (from <= found.len) {
            const m = regex.find(&self.re.?, found, from) orelse break;
            if (m.end == m.start) {
                from = m.end + 1;
                continue;
            }
            try out.appendSlice(self.gpa, found[copied..m.start]);
            try regex.expand(self.gpa, out, self.replacement.items, found, &m);
            copied = m.end;
            from = m.end;
        }
        try out.appendSlice(self.gpa, found[copied..]);
    }
};

// Tests

fn setup(f: *Find, q: []const u8) !void {
    try f.setQuery(q);
}

test "plain search: all matches, case, the current from the caret, the count" {
    var f = Find.init(std.testing.allocator);
    defer f.deinit();
    try setup(&f, "foo");
    const text = "Foo bar foo\nfoofoo";
    try f.search(text, 5);
    try std.testing.expectEqual(@as(usize, 4), f.matches.items.len);
    try std.testing.expectEqual(@as(?usize, 1), f.current); // the first at or after the caret
    var b: [32]u8 = undefined;
    try std.testing.expectEqualStrings("2 of 4", f.countLabel(&b));
    f.case_sensitive = true;
    try f.search(text, 0);
    try std.testing.expectEqual(@as(usize, 3), f.matches.items.len);
    try f.search(text, 99); // past the last: wraps to the first
    try std.testing.expectEqual(@as(?usize, 0), f.current);
    try setup(&f, "zzz");
    try f.search(text, 0);
    try std.testing.expectEqualStrings("No results", f.countLabel(&b));
    try setup(&f, "");
    try f.search(text, 0);
    try std.testing.expectEqualStrings("", f.countLabel(&b));
}

test "whole word and regex, and a pattern that does not compile" {
    var f = Find.init(std.testing.allocator);
    defer f.deinit();
    try setup(&f, "foo");
    f.whole_word = true;
    try f.search("foo foobar xfoo foo", 0);
    try std.testing.expectEqual(@as(usize, 2), f.matches.items.len);
    f.whole_word = false;
    f.regex = true;
    try setup(&f, "fo+");
    try f.search("f fo foo", 0);
    try std.testing.expectEqual(@as(usize, 2), f.matches.items.len);
    try setup(&f, "(");
    try f.search("anything", 0);
    try std.testing.expect(f.invalid);
    try std.testing.expectEqual(@as(usize, 0), f.matches.items.len);
    // An empty match is not a match.
    try setup(&f, "x*");
    try f.search("abc", 0);
    try std.testing.expectEqual(@as(usize, 0), f.matches.items.len);
}

test "step wraps both ways" {
    var f = Find.init(std.testing.allocator);
    defer f.deinit();
    try setup(&f, "a");
    try f.search("a a a", 0);
    f.step(-1);
    try std.testing.expectEqual(@as(?usize, 2), f.current);
    f.step(1);
    try std.testing.expectEqual(@as(?usize, 0), f.current);
}

test "replacement text: literal, or a template over the found text" {
    const gpa = std.testing.allocator;
    var f = Find.init(gpa);
    defer f.deinit();
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try setup(&f, "a.c");
    try f.setReplacement("$1");
    try f.search("a.c abc", 0);
    try f.replacementFor("a.c abc", f.matches.items[0], &out);
    try std.testing.expectEqualStrings("$1", out.items); // not a regex: as typed
    f.regex = true;
    try setup(&f, "(\\w+)@(\\w+)");
    try f.setReplacement("$2:$1");
    const text = "bob@home";
    try f.search(text, 0);
    try f.replacementFor(text, f.matches.items[0], &out);
    try std.testing.expectEqualStrings("home:bob", out.items);
}
