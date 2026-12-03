//! Where a PDF or a media file was left, kept when its view is made again (the file changed on disk, a reload): the reference design
//! keeps a renderer's place with its tab (`RendererMemory`). The last 8 files, by path; nothing is written to disk.
const std = @import("std");

pub const Place = struct {
    path_hash: u64 = 0,
    /// A PDF: the page. Media: the play position in seconds.
    at: f64 = 0,
    /// A PDF: the zoom, and whether it still fits the width.
    scale: f64 = 0,
    fit: bool = true,
    thumbs: bool = false,
};

var slots: [8]Place = @splat(.{});
var next: usize = 0;

fn hash(path: []const u8) u64 {
    return std.hash.Wyhash.hash(0, path);
}

pub fn save(path: []const u8, p: Place) void {
    var q = p;
    q.path_hash = hash(path);
    for (&slots) |*s| if (s.path_hash == q.path_hash) {
        s.* = q;
        return;
    };
    slots[next] = q;
    next = (next + 1) % slots.len;
}

pub fn take(path: []const u8) ?Place {
    const h = hash(path);
    for (&slots) |*s| if (s.path_hash == h) {
        const r = s.*;
        s.path_hash = 0;
        return r;
    };
    return null;
}

test "a place is taken once, by path, and the oldest is replaced after eight" {
    save("/a.pdf", .{ .at = 3, .scale = 1.5, .fit = false });
    const got = take("/a.pdf").?;
    try std.testing.expectEqual(@as(f64, 3), got.at);
    try std.testing.expect(!got.fit);
    try std.testing.expect(take("/a.pdf") == null);
    var i: usize = 0;
    var name: [16]u8 = undefined;
    while (i < 9) : (i += 1) save(std.fmt.bufPrint(&name, "/f{d}", .{i}) catch "", .{ .at = @floatFromInt(i) });
    try std.testing.expect(take("/f0") == null);
    try std.testing.expectEqual(@as(f64, 8), take("/f8").?.at);
}
