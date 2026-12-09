//! What `git status --porcelain=v1 -b -uno` and `gh pr view --json number,title,statusCheckRollup` print,
//! as small values for the tab rows: branch, dirty or not, a pull request with its checks. Pure and tested;
//! agent/gitwatch.zig runs the programs on a worker thread.
const std = @import("std");

pub const Status = struct {
    /// The branch, or "HEAD" when detached. A slice of the text parsed.
    branch: []const u8,
    /// Any tracked file with a change (untracked files are not asked for: `-uno` keeps a big repository quick).
    dirty: bool,
    /// Commits ahead of and behind the upstream, from `[ahead 2, behind 1]` (0 without an upstream).
    ahead: u32 = 0,
    behind: u32 = 0,
};

/// The number after `word ` in a status header such as `[ahead 2, behind 1]`; 0 when it is missing.
fn countAfter(head: []const u8, word: []const u8) u32 {
    const at = std.mem.indexOf(u8, head, word) orelse return 0;
    var i = at + word.len;
    var n: u32 = 0;
    while (i < head.len and head[i] >= '0' and head[i] <= '9') : (i += 1) n = n *| 10 +| (head[i] - '0');
    return n;
}

/// The first line is `## main...origin/main [ahead 1]`, `## No commits yet on main` or `## HEAD (no branch)`;
/// each line after it is a changed file. Null when the text is not a status (not a repository, or git failed).
pub fn parseStatus(text: []const u8) ?Status {
    if (!std.mem.startsWith(u8, text, "## ")) return null;
    const nl = std.mem.indexOfScalar(u8, text, '\n') orelse text.len;
    var head = text[3..nl];
    inline for (.{ "No commits yet on ", "Initial commit on " }) |p| {
        if (std.mem.startsWith(u8, head, p)) head = head[p.len..];
    }
    const end = std.mem.indexOf(u8, head, "...") orelse std.mem.indexOfScalar(u8, head, ' ') orelse head.len;
    var branch = head[0..end];
    if (std.mem.startsWith(u8, head, "HEAD (no branch)")) branch = "HEAD";
    if (branch.len == 0) return null;
    const rest = if (nl < text.len) std.mem.trim(u8, text[nl + 1 ..], " \r\n") else "";
    return .{ .branch = branch, .dirty = rest.len > 0, .ahead = countAfter(head, "ahead "), .behind = countAfter(head, "behind ") };
}

pub const Ci = enum { none, passing, failing, running };

pub const Pr = struct {
    number: u32,
    /// Owned by the arena handed to `parsePr`.
    title: []const u8,
    ci: Ci,
};

fn str(o: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const v = o.get(key) orelse return null;
    return if (v == .string) v.string else null;
}

/// One check of the rollup: a check run has `status` and `conclusion`, a commit status has `state`.
fn checkCi(o: std.json.ObjectMap) Ci {
    const eql = std.mem.eql;
    if (str(o, "state")) |st| {
        if (eql(u8, st, "SUCCESS")) return .passing;
        if (eql(u8, st, "PENDING") or eql(u8, st, "EXPECTED")) return .running;
        return .failing;
    }
    if (str(o, "status")) |st| if (!eql(u8, st, "COMPLETED")) return .running;
    const c = str(o, "conclusion") orelse return .none;
    if (eql(u8, c, "SUCCESS") or eql(u8, c, "NEUTRAL") or eql(u8, c, "SKIPPED")) return .passing;
    return .failing;
}

/// The pull request of the current branch. A failing check wins over a running one, which wins over passing.
pub fn parsePr(arena: std.mem.Allocator, json: []const u8) ?Pr {
    const parsed = std.json.parseFromSlice(std.json.Value, arena, json, .{}) catch return null;
    if (parsed.value != .object) return null;
    const o = parsed.value.object;
    const num = o.get("number") orelse return null;
    if (num != .integer or num.integer <= 0 or num.integer > std.math.maxInt(u32)) return null;
    var ci: Ci = .none;
    if (o.get("statusCheckRollup")) |r| if (r == .array) for (r.array.items) |c| {
        if (c != .object) continue;
        const k = checkCi(c.object);
        if (k == .failing or (k == .running and ci != .failing) or (k == .passing and ci == .none)) ci = k;
    };
    return .{ .number = @intCast(num.integer), .title = str(o, "title") orelse "", .ci = ci };
}

pub fn ciText(c: Ci) []const u8 {
    return switch (c) {
        .none => "",
        .passing => "checks passing",
        .failing => "checks failing",
        .running => "checks running",
    };
}

/// A branch with no pull request of its own to look for.
pub fn isDefaultBranch(b: []const u8) bool {
    return std.mem.eql(u8, b, "main") or std.mem.eql(u8, b, "master") or std.mem.eql(u8, b, "HEAD");
}

test "ahead and behind come from the header" {
    const a = parseStatus("## main...origin/main [ahead 2, behind 13]\n").?;
    try std.testing.expectEqual(@as(u32, 2), a.ahead);
    try std.testing.expectEqual(@as(u32, 13), a.behind);
    const b = parseStatus("## main...origin/main [behind 1]\n").?;
    try std.testing.expectEqual(@as(u32, 0), b.ahead);
    try std.testing.expectEqual(@as(u32, 1), b.behind);
    try std.testing.expectEqual(@as(u32, 0), parseStatus("## main\n").?.ahead);
}

test "status: branch and dirty from the first line and the rest" {
    const clean = parseStatus("## main...origin/main\n").?;
    try std.testing.expectEqualStrings("main", clean.branch);
    try std.testing.expect(!clean.dirty);
    const dirty = parseStatus("## fix/parser...origin/fix/parser [ahead 2]\n M src/a.zig\n").?;
    try std.testing.expectEqualStrings("fix/parser", dirty.branch);
    try std.testing.expect(dirty.dirty);
    try std.testing.expectEqualStrings("topic", parseStatus("## topic\n").?.branch);
    try std.testing.expectEqualStrings("main", parseStatus("## No commits yet on main\n").?.branch);
    try std.testing.expectEqualStrings("HEAD", parseStatus("## HEAD (no branch)\n").?.branch);
    try std.testing.expect(parseStatus("") == null);
    try std.testing.expect(parseStatus("fatal: not a git repository") == null);
}

test "pull request: number, title and the worst check" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const pr = parsePr(a, "{\"number\":412,\"title\":\"Fix parser\",\"statusCheckRollup\":[{\"status\":\"COMPLETED\",\"conclusion\":\"SUCCESS\"},{\"status\":\"IN_PROGRESS\"}]}").?;
    try std.testing.expectEqual(@as(u32, 412), pr.number);
    try std.testing.expectEqualStrings("Fix parser", pr.title);
    try std.testing.expectEqual(Ci.running, pr.ci);
    try std.testing.expectEqual(Ci.failing, parsePr(a, "{\"number\":1,\"statusCheckRollup\":[{\"status\":\"COMPLETED\",\"conclusion\":\"FAILURE\"},{\"state\":\"PENDING\"}]}").?.ci);
    try std.testing.expectEqual(Ci.passing, parsePr(a, "{\"number\":1,\"statusCheckRollup\":[{\"state\":\"SUCCESS\"}]}").?.ci);
    try std.testing.expectEqual(Ci.none, parsePr(a, "{\"number\":1,\"statusCheckRollup\":[]}").?.ci);
    try std.testing.expect(parsePr(a, "no pull requests found") == null);
    try std.testing.expect(parsePr(a, "{\"number\":0}") == null);
    try std.testing.expect(isDefaultBranch("main") and !isDefaultBranch("fix/x"));
}
