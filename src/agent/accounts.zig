//! Extra Claude logins. Claude Code keeps one login per config folder (`CLAUDE_CONFIG_DIR`, default `~/.claude`), and a
//! shell function or alias can start it on another folder (`claude-friend`). MeowTerm reads only its own environment, so
//! those folders are found here, from two named places and nowhere else: the `claude-logins` setting (folders separated
//! by `:`) and the shell startup file (`~/.zshrc`), whose functions and aliases that set `CLAUDE_CONFIG_DIR` are read as
//! text. No disk scan. Pure: nothing here touches a file; the manager reads `~/.zshrc` on a worker thread and passes the
//! text in. Nothing in these folders is written by MeowTerm.
const std = @import("std");

/// Extra logins beyond the main one. Account 0 is always the main login (`~/.claude` or the environment's folder).
pub const max_extra = @import("multi.zig").max_accounts;

pub const Login = struct {
    dir: [256]u8 = undefined,
    dir_len: u16 = 0,
    /// "friend": the short name. The screen writes "Claude (friend)".
    name: [24]u8 = undefined,
    name_len: u8 = 0,
    /// The shell function that starts it ("claude-friend"), empty when the login came from the setting.
    cmd: [40]u8 = undefined,
    cmd_len: u8 = 0,
    /// Set for a login found by `claude-multi list --json` (agent/multi.zig): a borrowed login with a masked email.
    multi: bool = false,
    email: [48]u8 = undefined,
    email_len: u8 = 0,
    last_used: i64 = 0,

    pub fn emailText(self: *const Login) []const u8 {
        return self.email[0..self.email_len];
    }
    pub fn dirText(self: *const Login) []const u8 {
        return self.dir[0..self.dir_len];
    }
    pub fn nameText(self: *const Login) []const u8 {
        return self.name[0..self.name_len];
    }
    pub fn cmdText(self: *const Login) []const u8 {
        return self.cmd[0..self.cmd_len];
    }
};

const multi_mod = @import("multi.zig");

pub const List = struct {
    items: [max_extra]Login = @splat(.{}),
    n: u8 = 0,

    pub fn list(self: *const List) []const Login {
        return self.items[0..self.n];
    }

    /// Adds a login unless the folder is the main one or already listed. `main` is the main login's folder.
    pub fn add(self: *List, main: []const u8, dir: []const u8, name: []const u8, cmd: []const u8) void {
        if (self.n >= max_extra or dir.len == 0 or dir.len > 256) return;
        const d = std.mem.trimEnd(u8, dir, "/");
        if (d.len == 0 or std.mem.eql(u8, d, std.mem.trimEnd(u8, main, "/"))) return;
        for (self.list()) |*l| if (std.mem.eql(u8, l.dirText(), d)) return;
        var l = Login{};
        @memcpy(l.dir[0..d.len], d);
        l.dir_len = @intCast(d.len);
        const nn = @min(name.len, l.name.len);
        @memcpy(l.name[0..nn], name[0..nn]);
        l.name_len = @intCast(nn);
        const cn = @min(cmd.len, l.cmd.len);
        @memcpy(l.cmd[0..cn], cmd[0..cn]);
        l.cmd_len = @intCast(cn);
        self.items[self.n] = l;
        self.n += 1;
    }

    /// Adds a borrowed login found by claude-multi; it is started with `claude-multi NAME` (`cmd` holds that text).
    pub fn addMulti(self: *List, main: []const u8, a: *const multi_mod.Account) void {
        const before = self.n;
        self.add(main, a.dirText(), a.nameText(), "");
        if (self.n == before) return;
        var l = &self.items[self.n - 1];
        l.multi = true;
        const e = a.emailText();
        @memcpy(l.email[0..e.len], e);
        l.email_len = @intCast(e.len);
        l.last_used = a.last_used;
        const cmd = std.fmt.bufPrint(&l.cmd, "claude-multi {s}", .{a.nameText()}) catch "";
        l.cmd_len = @intCast(cmd.len);
    }
};

/// The folder a login value names, with `~`, `$HOME` and `${HOME}` replaced. Null for a value that still holds a `$`
/// (another variable we cannot know) or is not an absolute path.
pub fn expand(buf: []u8, raw_in: []const u8, home: []const u8) ?[]const u8 {
    var raw = raw_in;
    var n: usize = 0;
    if (std.mem.startsWith(u8, raw, "~/") or std.mem.eql(u8, raw, "~")) {
        raw = raw[1..];
        if (home.len > buf.len) return null;
        @memcpy(buf[0..home.len], home);
        n = home.len;
    } else if (std.mem.startsWith(u8, raw, "${HOME}")) {
        raw = raw["${HOME}".len..];
        if (home.len > buf.len) return null;
        @memcpy(buf[0..home.len], home);
        n = home.len;
    } else if (std.mem.startsWith(u8, raw, "$HOME")) {
        raw = raw["$HOME".len..];
        if (home.len > buf.len) return null;
        @memcpy(buf[0..home.len], home);
        n = home.len;
    }
    if (std.mem.indexOfScalar(u8, raw, '$') != null or std.mem.indexOfScalar(u8, raw, '`') != null) return null;
    if (n + raw.len > buf.len) return null;
    @memcpy(buf[n .. n + raw.len], raw);
    n += raw.len;
    if (n == 0 or buf[0] != '/') return null;
    return buf[0..n];
}

/// ".claude-friend" reads "friend", "claude_work" reads "work", "acme" reads "acme". Empty for a bare ".claude".
pub fn nameFromDir(dir: []const u8) []const u8 {
    var base = std.fs.path.basename(std.mem.trimEnd(u8, dir, "/"));
    base = std.mem.trimStart(u8, base, ".");
    return stripClaude(base);
}

/// "claude-friend" reads "friend". A name with no such prefix is kept.
fn stripClaude(s: []const u8) []const u8 {
    for ([_][]const u8{ "claude-", "claude_" }) |p| if (std.mem.startsWith(u8, s, p) and s.len > p.len) return s[p.len..];
    return if (std.mem.eql(u8, s, "claude")) "" else s;
}

fn isNameChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '-' or c == '_';
}

/// The value after `CLAUDE_CONFIG_DIR=` in `line`: quoted (to the closing quote) or bare (to a space, `;`, `)` or `'`).
fn valueIn(line: []const u8) ?[]const u8 {
    const key = "CLAUDE_CONFIG_DIR=";
    const at = std.mem.indexOf(u8, line, key) orelse return null;
    const s = line[at + key.len ..];
    if (s.len == 0) return null;
    if (s[0] == '"' or s[0] == '\'') {
        const e = std.mem.indexOfScalarPos(u8, s, 1, s[0]) orelse return null;
        return s[1..e];
    }
    var e: usize = 0;
    while (e < s.len and s[e] != ' ' and s[e] != '\t' and s[e] != ';' and s[e] != ')' and s[e] != '\'' and s[e] != '"' and s[e] != '\\') e += 1;
    return if (e == 0) null else s[0..e];
}

/// The name a function or alias line defines: `name() (`, `name() {`, `function name`, `alias name='...'`. Null otherwise.
fn definedName(line_in: []const u8) ?struct { name: []const u8, alias: bool } {
    const line = std.mem.trim(u8, line_in, " \t");
    if (std.mem.startsWith(u8, line, "alias ")) {
        const rest = std.mem.trimStart(u8, line["alias ".len..], " ");
        const eq = std.mem.indexOfScalar(u8, rest, '=') orelse return null;
        const nm = rest[0..eq];
        for (nm) |c| if (!isNameChar(c)) return null;
        return if (nm.len == 0) null else .{ .name = nm, .alias = true };
    }
    var rest = line;
    if (std.mem.startsWith(u8, rest, "function ")) rest = std.mem.trimStart(u8, rest["function ".len..], " ");
    var e: usize = 0;
    while (e < rest.len and isNameChar(rest[e])) e += 1;
    if (e == 0) return null;
    const after = std.mem.trimStart(u8, rest[e..], " ");
    const is_fn = std.mem.startsWith(u8, line, "function ") or std.mem.startsWith(u8, after, "()");
    if (!is_fn) return null;
    return .{ .name = rest[0..e], .alias = false };
}

/// Reads shell startup text and adds a login for each function (within 12 lines of its first line) or alias that sets
/// `CLAUDE_CONFIG_DIR`. A top-level `export CLAUDE_CONFIG_DIR=...` is the main login and is skipped.
pub fn parseShellRc(text: []const u8, home: []const u8, main: []const u8, out: *List) void {
    var cur: ?[]const u8 = null;
    var left: u8 = 0;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |line| {
        if (std.mem.startsWith(u8, std.mem.trimStart(u8, line, " \t"), "#")) continue;
        if (definedName(line)) |d| {
            cur = d.name;
            left = if (d.alias) 0 else 12;
            if (d.alias) {
                if (valueIn(line)) |v| addFrom(v, d.name, home, main, out);
                cur = null;
                continue;
            }
        } else if (left == 0) cur = null;
        if (cur) |name| {
            if (valueIn(line)) |v| addFrom(v, name, home, main, out);
        }
        if (left > 0) left -= 1;
    }
}

fn addFrom(v: []const u8, name: []const u8, home: []const u8, main: []const u8, out: *List) void {
    var eb: [300]u8 = undefined;
    const dir = expand(&eb, v, home) orelse return;
    const short = stripClaude(name);
    out.add(main, dir, if (short.len > 0) short else nameFromDir(dir), name);
}

/// The `claude-logins` setting: folders separated by `:`, each `~`-expanded.
pub fn parseSetting(csv: []const u8, home: []const u8, main: []const u8, out: *List) void {
    var it = std.mem.splitScalar(u8, csv, ':');
    while (it.next()) |part| {
        const p = std.mem.trim(u8, part, " \t");
        if (p.len == 0) continue;
        var eb: [300]u8 = undefined;
        const dir = expand(&eb, p, home) orelse continue;
        const nm = nameFromDir(dir);
        out.add(main, dir, if (nm.len > 0) nm else "extra", "");
    }
}

/// Which login owns a file path: 0 for the main folder, 1 and up for the extra ones, by folder prefix. A path in none of
/// them counts as main.
pub fn accountOfPath(path: []const u8, main: []const u8, extra: *const List) u8 {
    for (extra.list(), 0..) |*l, i| if (under(path, l.dirText())) return @intCast(i + 1);
    _ = main;
    return 0;
}

fn under(path: []const u8, dir: []const u8) bool {
    return path.len > dir.len and std.mem.startsWith(u8, path, dir) and path[dir.len] == '/';
}

test "the friend function in .zshrc is found" {
    const rc =
        "export PATH=/x\n" ++
        "claude-friend() (\n" ++
        "  export CLAUDE_CONFIG_DIR=\"$HOME/.claude-friend\" CLAUDE_BORROWED=1 \\\n" ++
        "    CLAUDE_CODE_DISABLE_ARTIFACT=1\n" ++
        "  claude --settings \"$HOME/.claude-friend/borrowed.json\" \"$@\"\n" ++
        ")\n";
    var l = List{};
    parseShellRc(rc, "/Users/me", "/Users/me/.claude", &l);
    try std.testing.expectEqual(@as(u8, 1), l.n);
    try std.testing.expectEqualStrings("/Users/me/.claude-friend", l.items[0].dirText());
    try std.testing.expectEqualStrings("friend", l.items[0].nameText());
    try std.testing.expectEqualStrings("claude-friend", l.items[0].cmdText());
}

test "aliases are read, a top-level export and a comment are not" {
    const rc =
        "# claude-old() ( CLAUDE_CONFIG_DIR=/old )\n" ++
        "export CLAUDE_CONFIG_DIR=/Users/me/.claude\n" ++
        "alias cw='CLAUDE_CONFIG_DIR=~/.claude-work claude'\n" ++
        "function claude_alt {\n  CLAUDE_CONFIG_DIR=${HOME}/alt claude \"$@\"\n}\n";
    var l = List{};
    parseShellRc(rc, "/Users/me", "/Users/me/.claude", &l);
    try std.testing.expectEqual(@as(u8, 2), l.n);
    try std.testing.expectEqualStrings("/Users/me/.claude-work", l.items[0].dirText());
    try std.testing.expectEqualStrings("cw", l.items[0].nameText());
    try std.testing.expectEqualStrings("/Users/me/alt", l.items[1].dirText());
    try std.testing.expectEqualStrings("alt", l.items[1].nameText());
}

test "the main folder, a variable we cannot expand and duplicates are dropped" {
    const rc = "f() (\n CLAUDE_CONFIG_DIR=$OTHER/x claude\n)\ng() (\n CLAUDE_CONFIG_DIR=/Users/me/.claude/ claude\n)\n";
    var l = List{};
    parseShellRc(rc, "/Users/me", "/Users/me/.claude", &l);
    try std.testing.expectEqual(@as(u8, 0), l.n);
    parseSetting("~/.claude-a: ~/.claude-a :/abs/b:relative", "/Users/me", "/Users/me/.claude", &l);
    try std.testing.expectEqual(@as(u8, 2), l.n);
    try std.testing.expectEqualStrings("a", l.items[0].nameText());
    try std.testing.expectEqualStrings("b", l.items[1].nameText());
}

test "account of a transcript path" {
    var l = List{};
    l.add("/h/.claude", "/h/.claude-friend", "friend", "claude-friend");
    try std.testing.expectEqual(@as(u8, 1), accountOfPath("/h/.claude-friend/projects/p/s.jsonl", "/h/.claude", &l));
    try std.testing.expectEqual(@as(u8, 0), accountOfPath("/h/.claude/projects/p/s.jsonl", "/h/.claude", &l));
    // A folder that only shares a name prefix is not inside it.
    try std.testing.expectEqual(@as(u8, 0), accountOfPath("/h/.claude-friendly/x.jsonl", "/h/.claude", &l));
}

/// The session ids a login's `history.jsonl` names, stored with that login's number. Claude writes one line per prompt with a
/// `"sessionId":"<uuid>"` field, in the config folder of the login that was used, while the transcripts of every login
/// share one `projects` folder; this is how a transcript is tied to a login. Only the 36-character id is read: the prompt text is
/// never copied. The needle cannot appear inside a prompt, because a quote there is written `\"`.
pub fn collectIds(a: std.mem.Allocator, text: []const u8, acct: u8, map: *std.StringHashMapUnmanaged(u8)) void {
    const needle = "\"sessionId\":\"";
    var at: usize = 0;
    while (std.mem.indexOfPos(u8, text, at, needle)) |i| {
        const s = i + needle.len;
        at = s;
        if (s + 36 > text.len or text[s + 36] != '"') continue;
        const id = text[s .. s + 36];
        if (map.contains(id)) continue;
        const key = a.dupe(u8, id) catch return;
        map.put(a, key, acct) catch return;
    }
}

test "collectIds ties session ids to a login and ignores prompt text" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var map: std.StringHashMapUnmanaged(u8) = .empty;
    const text =
        \\{"display":"has \"sessionId\":\"11111111-1111-1111-1111-111111111111\" inside","timestamp":1,"project":"/x","sessionId":"aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"}
        \\{"display":"b","sessionId":"bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"}
    ;
    collectIds(arena.allocator(), text, 2, &map);
    try std.testing.expectEqual(@as(u32, 2), map.count());
    try std.testing.expectEqual(@as(u8, 2), map.get("aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa").?);
    try std.testing.expect(map.get("11111111-1111-1111-1111-111111111111") == null);
}

test "addMulti keeps the masked email and the start command" {
    var l = List{};
    const gpa = std.testing.allocator;
    const m = multi_mod.parse(gpa, "{\"schema\":1,\"accounts\":[{\"name\":\"friend\",\"dir\":\"/h/.claude-friend\",\"email\":\"someone@example.com\",\"lastUsed\":5}]}").?;
    l.addMulti("/h/.claude", &m.items[0]);
    try std.testing.expectEqual(@as(u8, 1), l.n);
    try std.testing.expect(l.items[0].multi);
    try std.testing.expectEqualStrings("so\u{2022}\u{2022}\u{2022}\u{2022}@example.com", l.items[0].emailText());
    try std.testing.expectEqualStrings("claude-multi friend", l.items[0].cmdText());
    // the main folder is never added
    l.addMulti("/h/.claude-friend", &m.items[0]);
    try std.testing.expectEqual(@as(u8, 1), l.n);
}
