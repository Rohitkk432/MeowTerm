//! claude-multi (`~/.local/bin/claude-multi`): a small CLI that keeps extra, "borrowed" Claude logins, one config folder
//! each. MeowTerm asks it only for `list --json` (schema 1), on a worker thread, and starts tabs with
//! `claude-multi <name>`. Pure helpers here: parsing the list, masking an email, the texts the screens share, the rules
//! of a borrowed login. Nothing here touches a file or starts a process. MeowTerm never reads a token and never writes
//! into an account folder; creating and removing accounts is claude-multi's own work, run in a tab or by the tool.
const std = @import("std");

pub const max_accounts = 8;

pub const Account = struct {
    name: [24]u8 = undefined,
    name_len: u8 = 0,
    dir: [256]u8 = undefined,
    dir_len: u16 = 0,
    /// Masked ("ro••••@gmail.com"). The full address is never kept.
    email: [48]u8 = undefined,
    email_len: u8 = 0,
    /// Unix seconds, 0 when claude-multi gave none.
    last_used: i64 = 0,
    /// null: claude-multi did not check (it checks only with `--check`).
    signed_in: ?bool = null,

    pub fn nameText(self: *const Account) []const u8 {
        return self.name[0..self.name_len];
    }
    pub fn dirText(self: *const Account) []const u8 {
        return self.dir[0..self.dir_len];
    }
    pub fn emailText(self: *const Account) []const u8 {
        return self.email[0..self.email_len];
    }
};

pub const List = struct {
    items: [max_accounts]Account = @splat(.{}),
    n: u8 = 0,

    pub fn list(self: *const List) []const Account {
        return self.items[0..self.n];
    }
};

/// A name claude-multi accepts and a shell can take unquoted: letters, digits, `-` and `_`, 1 to 24 characters, not
/// starting with `-`. Every name typed into a tab goes through this first.
pub fn validName(s: []const u8) bool {
    if (s.len == 0 or s.len > 24 or s[0] == '-') return false;
    for (s) |c| if (!std.ascii.isAlphanumeric(c) and c != '-' and c != '_') return false;
    return true;
}

/// Why `name` cannot be given to a new login, "" when it can. `taken` are the names in use.
pub fn nameProblem(name_in: []const u8, taken: []const []const u8) []const u8 {
    const name = std.mem.trim(u8, name_in, " ");
    for (taken) |t| if (std.ascii.eqlIgnoreCase(t, name)) return "You already use this name.";
    return if (validName(name)) "" else "Use 1 to 24 letters, digits, - or _.";
}

test "the name of a new login" {
    const taken = [_][]const u8{"work"};
    try std.testing.expectEqualStrings("", nameProblem(" client-1 ", &taken));
    try std.testing.expectEqualStrings("You already use this name.", nameProblem("Work", &taken));
    for ([_][]const u8{ "", "a b", "-x", "a/b", "abcdefghijklmnopqrstuvwxy" }) |bad| try std.testing.expect(nameProblem(bad, &taken).len > 0);
}

/// "rohit@gmail.com" reads "ro••••@gmail.com". Without an `@` the text is cut to two characters and stars.
pub fn maskEmail(buf: []u8, email: []const u8) []const u8 {
    const at = std.mem.indexOfScalar(u8, email, '@') orelse {
        return std.fmt.bufPrint(buf, "{s}\u{2022}\u{2022}\u{2022}\u{2022}", .{email[0..@min(2, email.len)]}) catch "\u{2022}\u{2022}\u{2022}\u{2022}";
    };
    const keep = @min(2, at);
    return std.fmt.bufPrint(buf, "{s}\u{2022}\u{2022}\u{2022}\u{2022}{s}", .{ email[0..keep], email[at..] }) catch "\u{2022}\u{2022}\u{2022}\u{2022}";
}

/// Parses `claude-multi list --json`. Null for anything that is not schema 1. Accounts with an invalid name or an
/// empty or oversized folder are skipped; more than `max_accounts` are cut.
pub fn parse(gpa: std.mem.Allocator, text: []const u8) ?List {
    const Row = struct { name: []const u8 = "", dir: []const u8 = "", email: ?[]const u8 = null, lastUsed: ?i64 = null, signedIn: ?bool = null };
    const Doc = struct { schema: i64 = 0, accounts: []const Row = &.{} };
    const parsed = std.json.parseFromSlice(Doc, gpa, text, .{ .ignore_unknown_fields = true }) catch return null;
    defer parsed.deinit();
    if (parsed.value.schema != 1) return null;
    var out = List{};
    for (parsed.value.accounts) |r| {
        if (out.n >= max_accounts) break;
        if (!validName(r.name) or r.dir.len == 0 or r.dir.len > 256 or r.dir[0] != '/') continue;
        var a = Account{};
        @memcpy(a.name[0..r.name.len], r.name);
        a.name_len = @intCast(r.name.len);
        @memcpy(a.dir[0..r.dir.len], r.dir);
        a.dir_len = @intCast(r.dir.len);
        var mb: [64]u8 = undefined;
        const m = maskEmail(&mb, r.email orelse "");
        const mn = @min(m.len, a.email.len);
        if (r.email != null and r.email.?.len > 0) {
            @memcpy(a.email[0..mn], m[0..mn]);
            a.email_len = @intCast(mn);
        }
        a.last_used = r.lastUsed orelse 0;
        a.signed_in = r.signedIn;
        out.items[out.n] = a;
        out.n += 1;
    }
    return out;
}

/// "just now", "5 min ago", "3 h ago", "2 d ago"; "never" for 0.
pub fn agoText(buf: []u8, now: i64, t: i64) []const u8 {
    if (t <= 0) return "never";
    const d = @max(0, now - t);
    if (d < 60) return "just now";
    if (d < 3600) return std.fmt.bufPrint(buf, "{d} min ago", .{@divFloor(d, 60)}) catch "";
    if (d < 86400) return std.fmt.bufPrint(buf, "{d} h ago", .{@divFloor(d, 3600)}) catch "";
    return std.fmt.bufPrint(buf, "{d} d ago", .{@divFloor(d, 86400)}) catch "";
}

/// The line typed into a new tab to start account `name`: the binary's full path, quoted, then `verb` (empty, or "new" to
/// create the account) and the name. Null for a name that is not valid or a path with a quote or line break in it.
pub fn startLine(buf: []u8, bin: []const u8, verb: []const u8, name: []const u8) ?[]const u8 {
    if (!validName(name)) return null;
    if (std.mem.indexOfAny(u8, bin, "'\r\n") != null) return null;
    if (verb.len > 0 and !std.mem.eql(u8, verb, "new")) return null;
    return std.fmt.bufPrint(buf, "'{s}' {s}{s}{s}", .{ bin, verb, if (verb.len > 0) " " else "", name }) catch null;
}

/// What a borrowed login does differently, as claude-multi sets it (read from `claude-multi env`, which prints these
/// four variables). Shown in the badge's tooltip.
pub const rules =
    "Borrowed login. claude-multi starts it with:\n" ++
    "CLAUDE_BORROWED=1\n" ++
    "CLAUDE_CODE_DISABLE_ARTIFACT=1 (no artifacts)\n" ++
    "ENABLE_CLAUDEAI_MCP_SERVERS=false (no claude.ai connectors)\n" ++
    "--settings <folder>/borrowed.json (its own rules)\n" ++
    "MeowTerm never reads its token and never writes into its folder.";

test "validName accepts safe names only" {
    try std.testing.expect(validName("friend"));
    try std.testing.expect(validName("a_b-2"));
    try std.testing.expect(!validName(""));
    try std.testing.expect(!validName("-x"));
    try std.testing.expect(!validName("a b"));
    try std.testing.expect(!validName("a;rm"));
    const long: [25]u8 = @splat('a');
    try std.testing.expect(!validName(&long));
}

test "maskEmail keeps two characters and the domain" {
    var b: [64]u8 = undefined;
    try std.testing.expectEqualStrings("ro\u{2022}\u{2022}\u{2022}\u{2022}@example.com", maskEmail(&b, "rohit@example.com"));
    try std.testing.expectEqualStrings("a\u{2022}\u{2022}\u{2022}\u{2022}@x.io", maskEmail(&b, "a@x.io"));
    try std.testing.expectEqualStrings("ab\u{2022}\u{2022}\u{2022}\u{2022}", maskEmail(&b, "abcdef"));
}

test "parse reads schema 1 and masks emails" {
    const gpa = std.testing.allocator;
    const text =
        \\{"accounts":[{"name":"friend","dir":"/Users/x/.claude-friend","email":"someone@example.com","lastUsed":100,"signedIn":null},
        \\{"name":"bad name","dir":"/x"},{"name":"two","dir":"/Users/x/.claude-friend-two","signedIn":true}],"schema":1}
    ;
    const l = parse(gpa, text).?;
    try std.testing.expectEqual(@as(u8, 2), l.n);
    try std.testing.expectEqualStrings("friend", l.items[0].nameText());
    try std.testing.expectEqualStrings("so\u{2022}\u{2022}\u{2022}\u{2022}@example.com", l.items[0].emailText());
    try std.testing.expectEqual(@as(?bool, null), l.items[0].signed_in);
    try std.testing.expectEqual(@as(?bool, true), l.items[1].signed_in);
    try std.testing.expectEqual(@as(usize, 0), l.items[1].emailText().len);
    try std.testing.expect(parse(gpa, "{\"schema\":2,\"accounts\":[]}") == null);
    try std.testing.expect(parse(gpa, "not json") == null);
}

test "agoText and startLine" {
    var b: [32]u8 = undefined;
    try std.testing.expectEqualStrings("never", agoText(&b, 1000, 0));
    try std.testing.expectEqualStrings("5 min ago", agoText(&b, 1000, 700));
    try std.testing.expectEqualStrings("2 h ago", agoText(&b, 10000, 2000));
    var l: [128]u8 = undefined;
    try std.testing.expectEqualStrings("'/a/claude-multi' friend", startLine(&l, "/a/claude-multi", "", "friend").?);
    try std.testing.expectEqualStrings("'/a/claude-multi' new w", startLine(&l, "/a/claude-multi", "new", "w").?);
    try std.testing.expect(startLine(&l, "/a/claude-multi", "remove", "x") == null);
    try std.testing.expect(startLine(&l, "/a/claude-multi", "", "x;y") == null);
    try std.testing.expect(startLine(&l, "/a/it's", "", "x") == null);
}
