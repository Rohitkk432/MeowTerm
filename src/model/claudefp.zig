//! Fingerprints of claude.ai artifacts (ui/claudeweb.zig). A stored fingerprint is `meta~hash`: `meta` is what the
//! artifact list gives about a version (`updated_at,version count`, empty when it gives neither), `hash` the first 16
//! hex digits of the SHA-256 of the newest content.
const std = @import("std");

/// How a listed artifact compares with its stored fingerprint.
pub const Change = enum { new, changed, meta_only, same };

/// `stored` is `meta~hash` or null (never read). The hash decides whether the content changed; a differing meta with
/// the same hash only refreshes the stored meta (nothing is rewritten). An empty `meta` (the list gives none) compares
/// by hash alone.
pub fn compare(stored: ?[]const u8, meta: []const u8, hash: []const u8) Change {
    const st = stored orelse return .new;
    const i = std.mem.indexOfScalar(u8, st, '~') orelse return .changed;
    if (!std.mem.eql(u8, st[i + 1 ..], hash)) return .changed;
    if (meta.len > 0 and !std.mem.eql(u8, st[0..i], meta)) return .meta_only;
    return .same;
}

test "never stored is new" {
    try std.testing.expectEqual(Change.new, compare(null, "2026-12-07T10:00:00Z,2", "aaaa"));
}

test "same meta and same hash is unchanged" {
    try std.testing.expectEqual(Change.same, compare("2026-12-07T10:00:00Z,2~aaaa", "2026-12-07T10:00:00Z,2", "aaaa"));
}

test "a different hash is changed whatever the meta says" {
    try std.testing.expectEqual(Change.changed, compare("2026-12-07T10:00:00Z,2~aaaa", "2026-12-07T10:00:00Z,2", "bbbb"));
    try std.testing.expectEqual(Change.changed, compare("~aaaa", "", "bbbb"));
}

test "new meta with the same content only refreshes the meta" {
    try std.testing.expectEqual(Change.meta_only, compare("2026-12-07T10:00:00Z,2~aaaa", "2026-12-08T10:00:00Z,3", "aaaa"));
}

test "a list without meta compares by hash alone" {
    try std.testing.expectEqual(Change.same, compare("2026-12-07T10:00:00Z,2~aaaa", "", "aaaa"));
    try std.testing.expectEqual(Change.same, compare("~aaaa", "", "aaaa"));
}

test "a malformed stored value is changed" {
    try std.testing.expectEqual(Change.changed, compare("garbage", "m", "aaaa"));
}
