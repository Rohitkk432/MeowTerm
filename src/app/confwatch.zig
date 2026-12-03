//! Live reload: notices when one of the config files changes on disk. The app calls `check` about
//! once a second; a change in modification time, size or existence of any watched file returns
//! true once. Polling a few files with `stat` costs nothing measurable and needs no event queue.
const std = @import("std");

pub const max_files = 8;

const Stamp = struct { exists: bool = false, sec: i64 = 0, nsec: i64 = 0, size: i64 = 0 };

pub const Watcher = struct {
    stamps: [max_files]Stamp = @splat(.{}),
    n: usize = 0,
    primed: bool = false,

    fn read(path: [:0]const u8) Stamp {
        var st: std.c.Stat = undefined;
        if (std.c.stat(path.ptr, &st) != 0) return .{};
        const t = st.mtime();
        return .{ .exists = true, .sec = @intCast(t.sec), .nsec = @intCast(t.nsec), .size = @intCast(st.size) };
    }

    /// True when something changed since the last call. The first call, and a call with a different
    /// number of files, only record the state.
    pub fn check(self: *Watcher, files: []const [:0]const u8) bool {
        const n = @min(files.len, max_files);
        var now: [max_files]Stamp = @splat(.{});
        for (files[0..n], 0..) |f, i| now[i] = read(f);
        var same = true;
        for (0..n) |i| same = same and std.meta.eql(self.stamps[i], now[i]);
        const changed = self.primed and self.n == n and !same;
        self.stamps = now;
        self.n = n;
        self.primed = true;
        return changed;
    }

    /// Forget the difference: the app wrote the file itself and has already reloaded.
    pub fn rebase(self: *Watcher, files: []const [:0]const u8) void {
        self.primed = false;
        _ = self.check(files);
    }
};

test "a write, a delete and a new file are changes; no change is not" {
    var db: [100]u8 = undefined;
    const dir = try std.fmt.bufPrintSentinel(&db, "/tmp/mt-watch-{d}", .{std.c.getpid()}, 0);
    _ = std.c.mkdir(dir, 0o755);
    var pb: [140]u8 = undefined;
    const p = try std.fmt.bufPrintSentinel(&pb, "{s}/c", .{dir}, 0);
    defer {
        _ = std.c.unlink(p);
        _ = std.c.rmdir(dir);
    }
    var w = Watcher{};
    const list = [_][:0]const u8{p};
    try std.testing.expect(!w.check(&list)); // first call records
    try std.testing.expect(!w.check(&list));
    const f = std.c.fopen(p, "w").?;
    _ = std.c.fwrite("a = 1\n", 1, 6, f);
    _ = std.c.fclose(f);
    try std.testing.expect(w.check(&list)); // created
    try std.testing.expect(!w.check(&list));
    const g = std.c.fopen(p, "w").?;
    _ = std.c.fwrite("a = 22\n", 1, 7, g);
    _ = std.c.fclose(g);
    try std.testing.expect(w.check(&list)); // size changed
    w.rebase(&list);
    try std.testing.expect(!w.check(&list));
    _ = std.c.unlink(p);
    try std.testing.expect(w.check(&list)); // removed
}
