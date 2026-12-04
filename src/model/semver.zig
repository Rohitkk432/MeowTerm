//! Semantic versions for the updater: "0.2.0", "v1.4.3-beta.2" (a leading v is allowed, build metadata is
//! ignored). Pure. Ordering follows semver: a pre-release is older than its release, and pre-release
//! identifiers compare one by one (numbers as numbers, numbers before words).
const std = @import("std");

pub const Version = struct {
    major: u32,
    minor: u32,
    patch: u32,
    /// The text after `-` (without build metadata); empty for a release.
    pre: []const u8 = "",

    pub fn isPre(self: Version) bool {
        return self.pre.len > 0;
    }
};

pub const ParseError = error{BadVersion};

pub fn parse(text: []const u8) ParseError!Version {
    var s = std.mem.trim(u8, text, " \t\r\n");
    if (s.len > 0 and (s[0] == 'v' or s[0] == 'V')) s = s[1..];
    if (std.mem.indexOfScalar(u8, s, '+')) |i| s = s[0..i];
    var pre: []const u8 = "";
    if (std.mem.indexOfScalar(u8, s, '-')) |i| {
        pre = s[i + 1 ..];
        s = s[0..i];
        if (pre.len == 0) return error.BadVersion;
        for (pre) |ch| if (!(std.ascii.isAlphanumeric(ch) or ch == '.' or ch == '-')) return error.BadVersion;
    }
    var it = std.mem.splitScalar(u8, s, '.');
    const a = it.next() orelse return error.BadVersion;
    const b = it.next() orelse return error.BadVersion;
    const c = it.next() orelse return error.BadVersion;
    if (it.next() != null) return error.BadVersion;
    return .{ .major = num(a) orelse return error.BadVersion, .minor = num(b) orelse return error.BadVersion, .patch = num(c) orelse return error.BadVersion, .pre = pre };
}

fn num(s: []const u8) ?u32 {
    if (s.len == 0 or s.len > 9) return null;
    return std.fmt.parseInt(u32, s, 10) catch null;
}

fn isNum(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |ch| if (!std.ascii.isDigit(ch)) return false;
    return true;
}

fn comparePre(a: []const u8, b: []const u8) std.math.Order {
    // No pre-release is the newest.
    if (a.len == 0 and b.len == 0) return .eq;
    if (a.len == 0) return .gt;
    if (b.len == 0) return .lt;
    var ia = std.mem.splitScalar(u8, a, '.');
    var ib = std.mem.splitScalar(u8, b, '.');
    while (true) {
        const x = ia.next();
        const y = ib.next();
        if (x == null and y == null) return .eq;
        if (x == null) return .lt;
        if (y == null) return .gt;
        const nx = isNum(x.?);
        const ny = isNum(y.?);
        if (nx and ny) {
            const vx = std.fmt.parseInt(u64, x.?, 10) catch std.math.maxInt(u64);
            const vy = std.fmt.parseInt(u64, y.?, 10) catch std.math.maxInt(u64);
            const o = std.math.order(vx, vy);
            if (o != .eq) return o;
        } else if (nx != ny) {
            return if (nx) .lt else .gt;
        } else {
            const o = std.mem.order(u8, x.?, y.?);
            if (o != .eq) return o;
        }
    }
}

pub fn order(a: Version, b: Version) std.math.Order {
    const o1 = std.math.order(a.major, b.major);
    if (o1 != .eq) return o1;
    const o2 = std.math.order(a.minor, b.minor);
    if (o2 != .eq) return o2;
    const o3 = std.math.order(a.patch, b.patch);
    if (o3 != .eq) return o3;
    return comparePre(a.pre, b.pre);
}

/// Whether `candidate` is a newer version than `current`. Text that does not parse is never newer.
pub fn isNewer(current: []const u8, candidate: []const u8) bool {
    const c = parse(current) catch return false;
    const n = parse(candidate) catch return false;
    return order(n, c) == .gt;
}

test "parse accepts v, pre-release and build metadata" {
    const v = try parse("v1.2.3-beta.2+build5");
    try std.testing.expectEqual(@as(u32, 1), v.major);
    try std.testing.expectEqual(@as(u32, 2), v.minor);
    try std.testing.expectEqual(@as(u32, 3), v.patch);
    try std.testing.expectEqualStrings("beta.2", v.pre);
    try std.testing.expect(v.isPre());
    try std.testing.expect(!(try parse("0.2.0")).isPre());
}

test "parse rejects malformed versions" {
    for ([_][]const u8{ "", "1.2", "1.2.3.4", "a.b.c", "1.2.x", "1.2.3-", "1.2.3-b@d", "-1.2.3", "99999999999.0.0" }) |bad| {
        try std.testing.expectError(error.BadVersion, parse(bad));
    }
}

test "ordering follows semver" {
    try std.testing.expect(isNewer("0.2.0", "0.2.1"));
    try std.testing.expect(isNewer("0.2.9", "0.10.0"));
    try std.testing.expect(isNewer("0.2.0", "v1.0.0"));
    try std.testing.expect(!isNewer("0.2.0", "0.2.0"));
    try std.testing.expect(!isNewer("0.3.0", "0.2.9"));
    // A release is newer than its own pre-release; a pre-release of the next version is newer than the release.
    try std.testing.expect(isNewer("0.3.0-rc.1", "0.3.0"));
    try std.testing.expect(!isNewer("0.3.0", "0.3.0-rc.1"));
    try std.testing.expect(isNewer("0.3.0", "0.4.0-beta.1"));
    try std.testing.expect(isNewer("0.3.0-beta.2", "0.3.0-beta.10"));
    try std.testing.expect(isNewer("0.3.0-alpha", "0.3.0-alpha.1"));
    try std.testing.expect(isNewer("0.3.0-1", "0.3.0-beta"));
    try std.testing.expect(!isNewer("0.2.0", "garbage"));
    try std.testing.expect(!isNewer("garbage", "0.2.0"));
}
