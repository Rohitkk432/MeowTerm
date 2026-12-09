//! Which login a Claude transcript belongs to. The logins that claude-multi creates share one `projects` folder (a symlink
//! to the main login's), so the folder says nothing about the login. Each login's own `history.jsonl` does: it names the
//! session ids that login ran (agent/accounts.zig `collectIds`). Read-only, on a worker thread; nothing is written.
const std = @import("std");
const fsutil = @import("fsutil.zig");
const accounts = @import("accounts.zig");

extern "c" fn realpath(path: [*:0]const u8, out: [*]u8) ?[*:0]u8;

/// Session id to login number (1 and up). An id not in the map belongs to the main login (0).
pub const Map = struct {
    m: std.StringHashMapUnmanaged(u8) = .empty,

    pub fn ownerOf(self: *const Map, id: []const u8) u8 {
        return self.m.get(id) orelse 0;
    }
};

/// Reads `history.jsonl` of each extra login (`dirs[i]` is login i+1). The last 4 MB of each file; keys live in `a`.
pub fn build(a: std.mem.Allocator, dirs: []const []const u8) Map {
    var map = Map{};
    for (dirs, 0..) |d, i| {
        var pb: [700]u8 = undefined;
        const p = fsutil.pathZ(&pb, "{s}/history.jsonl", .{d}) orelse continue;
        const text = fsutil.tailOf(a, p, 4 * 1024 * 1024) orelse continue;
        accounts.collectIds(a, text, @intCast(i + 1), &map.m);
    }
    return map;
}

fn real(buf: *[1100]u8, dir: []const u8) ?[]const u8 {
    var pb: [700]u8 = undefined;
    const p = fsutil.pathZ(&pb, "{s}/projects", .{dir}) orelse return null;
    const r = realpath(p.ptr, buf) orelse return null;
    return std.mem.span(r);
}

/// Both logins' `projects` folders are the same folder (a symlink): their transcripts are the same files.
pub fn sharesProjects(main: []const u8, other: []const u8) bool {
    var b1: [1100]u8 = undefined;
    var b2: [1100]u8 = undefined;
    const x = real(&b1, main) orelse return false;
    const y = real(&b2, other) orelse return false;
    return std.mem.eql(u8, x, y);
}

/// The state of a login that moved from list slot `k` to slot `i` (a login before it was removed or the order changed).
/// A read still running was started for slot `k`; its result is dropped by the folder check, so the moved state
/// must not keep `busy`, or no later read could clear it. A login that stays in its slot keeps `busy`.
pub fn carry(comptime T: type, old: T, i: usize, k: usize) T {
    var n = old;
    if (i != k) n.busy = false;
    return n;
}

test "carry clears busy only when the login changed slot" {
    const S = struct { busy: bool = false, next: i64 = 0 };
    const moved = carry(S, .{ .busy = true, .next = 7 }, 0, 1);
    try std.testing.expect(!moved.busy);
    try std.testing.expectEqual(@as(i64, 7), moved.next);
    try std.testing.expect(carry(S, .{ .busy = true }, 1, 1).busy);
}
