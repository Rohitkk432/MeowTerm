//! `.gitignore` rules for the file walk behind Go to File and project search (the reference design lists files through git or
//! `rg`, which both honour them). Pure Zig. Supports comments, `!` negation, a trailing `/` (folders only),
//! anchoring by a leading or inner `/`, `*`, `?`, `[...]` and `**`. A `.gitignore` applies below its own folder;
//! the deepest and last matching rule wins.
//! shortcut: no global ignore file (`core.excludesFile`) and no escaped trailing spaces; add when a user's global
//! ignores matter.
const std = @import("std");

pub const Rule = struct {
    pattern: []u8,
    negate: bool,
    dir_only: bool,
    anchored: bool,
    /// The folder of the `.gitignore`, relative to the walk's root, no trailing slash ("" for the root).
    base: []u8,
};

pub fn freeRules(gpa: std.mem.Allocator, rules: *std.ArrayList(Rule), keep: usize) void {
    while (rules.items.len > keep) {
        const r = rules.pop().?;
        gpa.free(r.pattern);
        gpa.free(r.base);
    }
}

/// Adds the rules of one `.gitignore` file's text, which sits in `base`.
pub fn parse(gpa: std.mem.Allocator, rules: *std.ArrayList(Rule), text: []const u8, base: []const u8) !void {
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |raw| {
        var line = std.mem.trimEnd(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        var negate = false;
        if (line[0] == '!') {
            negate = true;
            line = line[1..];
        }
        var dir_only = false;
        if (line.len > 0 and line[line.len - 1] == '/') {
            dir_only = true;
            line = line[0 .. line.len - 1];
        }
        if (line.len == 0) continue;
        const anchored = std.mem.indexOfScalar(u8, line, '/') != null;
        if (line[0] == '/') line = line[1..];
        if (line.len == 0) continue;
        const pat = try gpa.dupe(u8, line);
        errdefer gpa.free(pat);
        const b = try gpa.dupe(u8, base);
        errdefer gpa.free(b);
        try rules.append(gpa, .{ .pattern = pat, .negate = negate, .dir_only = dir_only, .anchored = anchored, .base = b });
    }
}

/// True when a path (relative to the walk's root, `/` separated) is ignored.
pub fn ignored(rules: []const Rule, path: []const u8, is_dir: bool) bool {
    var out = false;
    for (rules) |r| {
        if (r.dir_only and !is_dir) continue;
        var sub = path;
        if (r.base.len > 0) {
            if (!std.mem.startsWith(u8, path, r.base) or path.len <= r.base.len or path[r.base.len] != '/') continue;
            sub = path[r.base.len + 1 ..];
        }
        const hit = if (r.anchored) glob(r.pattern, sub) else glob(r.pattern, std.fs.path.basename(sub));
        if (hit) out = !r.negate;
    }
    return out;
}

/// Shell-style match of `s` against `p`: `*` and `?` stop at `/`, `**` does not.
pub fn glob(p: []const u8, s: []const u8) bool {
    var pi: usize = 0;
    var si: usize = 0;
    while (pi < p.len) {
        const c = p[pi];
        if (c == '*') {
            if (pi + 1 < p.len and p[pi + 1] == '*') {
                var q = pi + 2;
                if (q < p.len and p[q] == '/') {
                    q += 1;
                    var k = si;
                    while (true) {
                        if (glob(p[q..], s[k..])) return true;
                        const nx = std.mem.indexOfScalar(u8, s[k..], '/') orelse return false;
                        k += nx + 1;
                    }
                }
                if (q == p.len) return true;
                var k = si;
                while (k <= s.len) : (k += 1) if (glob(p[q..], s[k..])) return true;
                return false;
            }
            const rest = p[pi + 1 ..];
            var k = si;
            while (true) {
                if (glob(rest, s[k..])) return true;
                if (k >= s.len or s[k] == '/') return false;
                k += 1;
            }
        }
        if (si >= s.len) return false;
        if (c == '?') {
            if (s[si] == '/') return false;
            pi += 1;
            si += 1;
            continue;
        }
        if (c == '[') {
            if (std.mem.indexOfScalarPos(u8, p, pi + 2, ']')) |end| {
                var set = p[pi + 1 .. end];
                var neg = false;
                if (set.len > 0 and (set[0] == '!' or set[0] == '^')) {
                    neg = true;
                    set = set[1..];
                }
                var found = false;
                var i: usize = 0;
                while (i < set.len) : (i += 1) {
                    if (i + 2 < set.len and set[i + 1] == '-') {
                        if (s[si] >= set[i] and s[si] <= set[i + 2]) found = true;
                        i += 2;
                    } else if (set[i] == s[si]) found = true;
                }
                if (s[si] == '/' or found == neg) return false;
                pi = end + 1;
                si += 1;
                continue;
            }
        }
        var lit = c;
        if (c == '\\' and pi + 1 < p.len) {
            pi += 1;
            lit = p[pi];
        }
        if (lit != s[si]) return false;
        pi += 1;
        si += 1;
    }
    return si == s.len;
}

test "glob" {
    const t = std.testing;
    try t.expect(glob("*.log", "a.log"));
    try t.expect(!glob("*.log", "d/a.log"));
    try t.expect(glob("a?c", "abc"));
    try t.expect(glob("[a-c]x", "bx"));
    try t.expect(!glob("[!a-c]x", "bx"));
    try t.expect(glob("**/gen", "gen"));
    try t.expect(glob("**/gen", "a/b/gen"));
    try t.expect(glob("a/**/z", "a/z"));
    try t.expect(glob("a/**/z", "a/b/c/z"));
    try t.expect(glob("out/**", "out/x/y"));
    try t.expect(!glob("src/*", "src/a/b"));
}

test "rules: names at any depth, anchors, folders only, negation, nested files" {
    const gpa = std.testing.allocator;
    var rules: std.ArrayList(Rule) = .empty;
    defer {
        freeRules(gpa, &rules, 0);
        rules.deinit(gpa);
    }
    try parse(gpa, &rules, "# c\n*.log\n/build\ndocs/gen/\nout/\n!keep.log\ntmp\n", "");
    try parse(gpa, &rules, "secret.txt\n", "pkg");
    const t = std.testing;
    try t.expect(ignored(rules.items, "a.log", false));
    try t.expect(ignored(rules.items, "x/y/a.log", false));
    try t.expect(!ignored(rules.items, "x/keep.log", false));
    try t.expect(ignored(rules.items, "build", true));
    try t.expect(!ignored(rules.items, "src/build", true)); // anchored to the root
    try t.expect(ignored(rules.items, "docs/gen", true));
    try t.expect(!ignored(rules.items, "docs/gen", false)); // folders only
    try t.expect(ignored(rules.items, "a/out", true));
    try t.expect(ignored(rules.items, "pkg/secret.txt", false));
    try t.expect(!ignored(rules.items, "other/secret.txt", false)); // a nested file applies below its folder only
    try t.expect(!ignored(rules.items, "src/main.zig", false));
}
