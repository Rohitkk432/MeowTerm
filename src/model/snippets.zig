//! Prompt snippets: the file `~/.config/meowterm/snippets.toml` read into a list for the agent bar's menu.
//! A small subset of TOML, enough for this file: `[[snippet]]` tables with `name`, `text` and an optional
//! `agent` ("claude" or "kiro"; none means both). Strings are "basic" with the usual escapes, `"""multi-line"""`,
//! or 'literal'. Anything else on a line is ignored, so a mistake costs one snippet, not the menu. Pure and tested.
const std = @import("std");

pub const Provider = enum { claude, kiro };

pub const Snippet = struct {
    name: []const u8,
    text: []const u8,
    /// Null: offered to both agents.
    agent: ?Provider = null,
};

pub const max_snippets = 64;
pub const max_name = 80;
pub const max_text = 16 * 1024;

/// What a new file holds: a comment that explains the format and one disabled example.
pub const template =
    \\# Prompt snippets for the agent bar. Each [[snippet]] has a name, the text to paste and,
    \\# optionally, the agent it is for ("claude" or "kiro"). The text is pasted into the prompt
    \\# and never sent: you press Return yourself.
    \\#
    \\# [[snippet]]
    \\# name = "Review the staged diff"
    \\# text = "Review the staged diff. List bugs first, then style."
    \\# agent = "claude"
    \\#
    \\# [[snippet]]
    \\# name = "Explain this error"
    \\# text = """
    \\# Explain this error and the smallest fix:
    \\# """
    \\
;

const Value = struct { text: []const u8, end: usize };

fn unescape(a: std.mem.Allocator, raw: []const u8, multiline: bool) ?[]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < raw.len) : (i += 1) {
        const c = raw[i];
        if (c != '\\' or i + 1 >= raw.len) {
            out.append(a, c) catch return null;
            continue;
        }
        i += 1;
        switch (raw[i]) {
            'n' => out.append(a, '\n') catch return null,
            't' => out.append(a, '\t') catch return null,
            'r' => {},
            '"' => out.append(a, '"') catch return null,
            '\\' => out.append(a, '\\') catch return null,
            // A backslash before a line break joins the lines in a multi-line string.
            '\n' => if (multiline) {
                while (i + 1 < raw.len and (raw[i + 1] == ' ' or raw[i + 1] == '\t' or raw[i + 1] == '\n')) i += 1;
            } else out.append(a, '\n') catch return null,
            else => |o| {
                out.append(a, '\\') catch return null;
                out.append(a, o) catch return null;
            },
        }
    }
    return out.items;
}

fn parseValue(a: std.mem.Allocator, src: []const u8, at: usize) ?Value {
    if (at >= src.len) return null;
    const triple_basic = std.mem.startsWith(u8, src[at..], "\"\"\"");
    const triple_lit = std.mem.startsWith(u8, src[at..], "'''");
    if (triple_basic or triple_lit) {
        var p = at + 3;
        if (p < src.len and src[p] == '\r') p += 1;
        if (p < src.len and src[p] == '\n') p += 1;
        const close = std.mem.indexOfPos(u8, src, p, if (triple_basic) "\"\"\"" else "'''") orelse return null;
        const raw = std.mem.trimEnd(u8, src[p..close], "\r");
        const text = if (triple_basic) unescape(a, raw, true) orelse return null else a.dupe(u8, raw) catch return null;
        return .{ .text = text, .end = close + 3 };
    }
    const q = src[at];
    if (q != '"' and q != '\'') return null;
    var p = at + 1;
    while (p < src.len and src[p] != '\n') : (p += 1) {
        if (q == '"' and src[p] == '\\') {
            p += 1;
            continue;
        }
        if (src[p] == q) {
            const raw = src[at + 1 .. p];
            const text = if (q == '"') unescape(a, raw, false) orelse return null else a.dupe(u8, raw) catch return null;
            return .{ .text = text, .end = p + 1 };
        }
    }
    return null;
}

const Partial = struct {
    name: ?[]const u8 = null,
    text: ?[]const u8 = null,
    agent: ?Provider = null,
    open: bool = false,
};

fn flush(a: std.mem.Allocator, out: *std.ArrayList(Snippet), cur: Partial) void {
    if (!cur.open or out.items.len >= max_snippets) return;
    const name = std.mem.trim(u8, cur.name orelse return, " \t\r\n");
    const text = std.mem.trim(u8, cur.text orelse return, "\r\n");
    if (name.len == 0 or text.len == 0 or text.len > max_text) return;
    out.append(a, .{ .name = name[0..@min(name.len, max_name)], .text = text, .agent = cur.agent }) catch {};
}

/// The snippets of `src`, in file order. Strings are allocated in `a`.
pub fn parse(a: std.mem.Allocator, src: []const u8) []Snippet {
    var out: std.ArrayList(Snippet) = .empty;
    var cur = Partial{};
    var i: usize = 0;
    while (i < src.len) {
        const eol = std.mem.indexOfScalarPos(u8, src, i, '\n') orelse src.len;
        const raw = src[i..eol];
        const lead = raw.len - std.mem.trimStart(u8, raw, " \t").len;
        const line = std.mem.trimEnd(u8, raw[lead..], " \t\r");
        const line_at = i + lead;
        i = eol + 1;
        if (line.len == 0 or line[0] == '#') continue;
        if (std.mem.eql(u8, line, "[[snippet]]")) {
            flush(a, &out, cur);
            cur = .{ .open = true };
            continue;
        }
        if (line[0] == '[') {
            flush(a, &out, cur);
            cur = .{};
            continue;
        }
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        if (!cur.open) continue;
        const key = std.mem.trim(u8, line[0..eq], " \t");
        var vat = line_at + eq + 1;
        while (vat < src.len and (src[vat] == ' ' or src[vat] == '\t')) vat += 1;
        const v = parseValue(a, src, vat) orelse continue;
        // A multi-line value runs past this line: go on after its end.
        if (v.end > eol) i = (std.mem.indexOfScalarPos(u8, src, v.end, '\n') orelse src.len) + 1;
        if (std.mem.eql(u8, key, "name")) {
            cur.name = v.text;
        } else if (std.mem.eql(u8, key, "text")) {
            cur.text = v.text;
        } else if (std.mem.eql(u8, key, "agent")) {
            cur.agent = if (std.ascii.eqlIgnoreCase(v.text, "claude")) .claude else if (std.ascii.eqlIgnoreCase(v.text, "kiro")) .kiro else null;
        }
    }
    flush(a, &out, cur);
    return out.items;
}

/// Whether `s` is offered to `p`.
pub fn offered(s: Snippet, p: Provider) bool {
    return s.agent == null or s.agent.? == p;
}

test "snippets: basic, multi-line, literal strings, agent filter, order" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        "# my prompts\n" ++
        "[[snippet]]\nname = \"Review staged diff\"\ntext = \"Review the staged diff.\\nBugs first.\"\nagent = \"claude\"\n\n" ++
        "[[snippet]]\nname = 'Write PR title'\ntext = '''\nWrite the PR title.\nOne line.\n'''\n\n" ++
        "[[snippet]]\nname = \"Explain\"\ntext = \"\"\"\nExplain this \\\n  error.\n\"\"\"\nagent = \"kiro\"\n";
    const l = parse(a, src);
    try std.testing.expectEqual(@as(usize, 3), l.len);
    try std.testing.expectEqualStrings("Review staged diff", l[0].name);
    try std.testing.expectEqualStrings("Review the staged diff.\nBugs first.", l[0].text);
    try std.testing.expectEqual(@as(?Provider, .claude), l[0].agent);
    try std.testing.expectEqualStrings("Write the PR title.\nOne line.", l[1].text);
    try std.testing.expectEqual(@as(?Provider, null), l[1].agent);
    try std.testing.expectEqualStrings("Explain this error.", l[2].text);
    try std.testing.expect(offered(l[1], .claude) and offered(l[1], .kiro));
    try std.testing.expect(offered(l[0], .claude) and !offered(l[0], .kiro));
}

test "snippets: a broken entry costs only itself; the template holds none" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src = "[[snippet]]\nname = \"No text\"\n\n[[snippet]]\nname = \"Unclosed\"\ntext = \"oops\n\n[[snippet]]\nname = \"Fine\"\ntext = \"ok\"\n[other]\nx = 1\n";
    const l = parse(a, src);
    try std.testing.expectEqual(@as(usize, 1), l.len);
    try std.testing.expectEqualStrings("Fine", l[0].name);
    try std.testing.expectEqual(@as(usize, 0), parse(a, template).len);
    try std.testing.expectEqual(@as(usize, 0), parse(a, "").len);
}
