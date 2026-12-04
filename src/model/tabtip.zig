//! The text of a tab's tooltip: title, folder with the git branch, the agent with its running time, and the session.
//! Pure formatting plus one small read of `.git/HEAD`, made when the tooltip is asked for and never while drawing rows.
const std = @import("std");
const fsutil = @import("../agent/fsutil.zig");

pub const Info = struct {
    title: []const u8,
    /// The tab's folder, as the shell reports it.
    folder: ?[]const u8 = null,
    home: ?[]const u8 = null,
    branch: ?[]const u8 = null,
    /// Uncommitted changes in tracked files: the branch is followed by `*`.
    dirty: bool = false,
    /// "#412 \u{b7} Fix the parser \u{b7} checks passing", when the branch has a pull request.
    pr_line: ?[]const u8 = null,
    /// "Claude · Opus 4.5" for an agent tab.
    agent: ?[]const u8 = null,
    /// Seconds since the agent was seen starting; zero when unknown.
    running_secs: i64 = 0,
    session: ?[]const u8 = null,
    /// The row's state line, for a tab whose row does not show it (collapsed rail, compact row).
    state_line: ?[]const u8 = null,
};

/// `/Users/me/work/api` as `~/work/api` when `home` is its prefix.
pub fn tildePath(buf: []u8, path: []const u8, home: ?[]const u8) []const u8 {
    if (home) |h| if (h.len > 1 and std.mem.startsWith(u8, path, h) and (path.len == h.len or path[h.len] == '/')) {
        return std.fmt.bufPrint(buf, "~{s}", .{path[h.len..]}) catch path;
    };
    return path;
}

/// "42s", "12m", "1h 12m", "2d 3h".
pub fn runText(buf: []u8, secs: i64) []const u8 {
    const s = @max(secs, 0);
    const r = if (s < 60)
        std.fmt.bufPrint(buf, "{d}s", .{s})
    else if (s < 3600)
        std.fmt.bufPrint(buf, "{d}m", .{@divTrunc(s, 60)})
    else if (s < 86400)
        std.fmt.bufPrint(buf, "{d}h {d}m", .{ @divTrunc(s, 3600), @divTrunc(@mod(s, 3600), 60) })
    else
        std.fmt.bufPrint(buf, "{d}d {d}h", .{ @divTrunc(s, 86400), @divTrunc(@mod(s, 86400), 3600) });
    return r catch "";
}

/// Lines joined by newlines, written into `buf`; a line that does not fit is dropped with the ones after it.
pub fn format(buf: []u8, info: Info) []const u8 {
    var n: usize = 0;
    add(buf, &n, info.title);
    var fb: [512]u8 = undefined;
    if (info.folder) |f| if (f.len > 0) {
        const shown = tildePath(&fb, f, info.home);
        var line: [640]u8 = undefined;
        const text = if (info.branch) |b| std.fmt.bufPrint(&line, "{s} \u{b7} {s}{s}", .{ shown, b, if (info.dirty) "*" else "" }) catch shown else shown;
        add(buf, &n, text);
    };
    if (info.pr_line) |l| add(buf, &n, l);
    if (info.agent) |a| {
        var rb: [24]u8 = undefined;
        var line: [200]u8 = undefined;
        const text = if (info.running_secs > 0) std.fmt.bufPrint(&line, "{s} \u{b7} {s}", .{ a, runText(&rb, info.running_secs) }) catch a else a;
        add(buf, &n, text);
    }
    if (info.state_line) |s| if (s.len > 0) add(buf, &n, s);
    if (info.session) |s| if (s.len > 0) {
        var line: [96]u8 = undefined;
        add(buf, &n, std.fmt.bufPrint(&line, "session {s}", .{s[0..@min(s.len, 36)]}) catch "");
    };
    return buf[0..n];
}

fn add(buf: []u8, n: *usize, line: []const u8) void {
    if (line.len == 0) return;
    const sep: usize = if (n.* > 0) 1 else 0;
    if (n.* + sep + line.len > buf.len) return;
    if (sep == 1) buf[n.*] = '\n';
    @memcpy(buf[n.* + sep ..][0..line.len], line);
    n.* += sep + line.len;
}

/// The branch a `HEAD` file names ("ref: refs/heads/fix/parser"), or the first seven characters of a detached commit.
pub fn branchFromHead(text: []const u8) ?[]const u8 {
    const t = std.mem.trim(u8, text, " \t\r\n");
    const ref = "ref: refs/heads/";
    if (std.mem.startsWith(u8, t, ref)) return if (t.len > ref.len) t[ref.len..] else null;
    if (t.len >= 7 and std.mem.indexOfScalar(u8, t, ' ') == null) return t[0..7];
    return null;
}

/// The current branch of the repository holding `folder`, found by looking up to 16 folders upward for `.git`.
/// `out` receives the name. Null when the folder is not in a repository.
/// shortcut: reads HEAD only, so no dirty mark and no worktree-specific refs. Rows use agent/gitwatch.zig, which does both;
/// this stays the fallback for the first moments before that has answered.
pub fn branchOf(folder: []const u8, out: []u8) ?[]const u8 {
    var dir = folder;
    var hops: usize = 0;
    var pb: [std.fs.max_path_bytes]u8 = undefined;
    while (hops < 16) : (hops += 1) {
        if (fsutil.pathZ(&pb, "{s}/.git/HEAD", .{dir})) |p| {
            if (fsutil.readFile(std.heap.c_allocator, p, 512)) |text| {
                defer std.heap.c_allocator.free(text);
                const b = branchFromHead(text) orelse return null;
                const n = @min(b.len, out.len);
                @memcpy(out[0..n], b[0..n]);
                return out[0..n];
            }
        }
        // A worktree's `.git` is a file naming the real folder.
        if (fsutil.pathZ(&pb, "{s}/.git", .{dir})) |p| {
            if (fsutil.readFile(std.heap.c_allocator, p, 1024)) |text| {
                defer std.heap.c_allocator.free(text);
                const t = std.mem.trim(u8, text, " \t\r\n");
                const key = "gitdir: ";
                if (std.mem.startsWith(u8, t, key)) {
                    var hb: [std.fs.max_path_bytes]u8 = undefined;
                    const gd = t[key.len..];
                    const abs = if (std.fs.path.isAbsolute(gd)) gd else (std.fmt.bufPrint(&hb, "{s}/{s}", .{ dir, gd }) catch return null);
                    var hp: [std.fs.max_path_bytes]u8 = undefined;
                    const hz = fsutil.pathZ(&hp, "{s}/HEAD", .{abs}) orelse return null;
                    const head = fsutil.readFile(std.heap.c_allocator, hz, 512) orelse return null;
                    defer std.heap.c_allocator.free(head);
                    const b = branchFromHead(head) orelse return null;
                    const n = @min(b.len, out.len);
                    @memcpy(out[0..n], b[0..n]);
                    return out[0..n];
                }
            }
        }
        const up = std.fs.path.dirname(dir) orelse return null;
        if (up.len == dir.len) return null;
        dir = up;
    }
    return null;
}

test "tilde and run text" {
    var b: [64]u8 = undefined;
    try std.testing.expectEqualStrings("~/work/api", tildePath(&b, "/Users/me/work/api", "/Users/me"));
    try std.testing.expectEqualStrings("/Users/meow/x", tildePath(&b, "/Users/meow/x", "/Users/me"));
    try std.testing.expectEqualStrings("~", tildePath(&b, "/Users/me", "/Users/me"));
    try std.testing.expectEqualStrings("42s", runText(&b, 42));
    try std.testing.expectEqualStrings("12m", runText(&b, 12 * 60 + 5));
    try std.testing.expectEqualStrings("1h 12m", runText(&b, 3600 + 12 * 60));
    try std.testing.expectEqualStrings("2d 3h", runText(&b, 2 * 86400 + 3 * 3600));
}

test "branch from HEAD text" {
    try std.testing.expectEqualStrings("main", branchFromHead("ref: refs/heads/main\n").?);
    try std.testing.expectEqualStrings("fix/parser", branchFromHead("ref: refs/heads/fix/parser").?);
    try std.testing.expectEqualStrings("0123456", branchFromHead("0123456789abcdef\n").?);
    try std.testing.expect(branchFromHead("garbage here") == null);
    try std.testing.expect(branchFromHead("") == null);
}

test "tooltip text" {
    var b: [400]u8 = undefined;
    const plain = format(&b, .{ .title = "proj", .folder = "/Users/me/proj", .home = "/Users/me", .branch = "main" });
    try std.testing.expectEqualStrings("proj\n~/proj \u{b7} main", plain);
    const agent = format(&b, .{ .title = "api", .folder = "/x/api", .agent = "Claude \u{b7} Opus 4.5", .running_secs = 4320, .session = "abc123", .state_line = "Idle \u{b7} 3m" });
    try std.testing.expectEqualStrings("api\n/x/api\nClaude \u{b7} Opus 4.5 \u{b7} 1h 12m\nIdle \u{b7} 3m\nsession abc123", agent);
    var tiny: [8]u8 = undefined;
    try std.testing.expectEqualStrings("proj", format(&tiny, .{ .title = "proj", .folder = "/a/long/folder" }));
}
