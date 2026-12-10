//! Pure text and layout rules of the History popover redesign (picks H1 to H7): the two times of a row,
//! the tooltip with both, the per-agent lines of the empty and loading states, how many filters are on,
//! and how many chips of a row fit. The UI in ui/historyui.zig only draws what these return.
const std = @import("std");

const day: i64 = 86400;

const Civil = struct { year: i64, month: usize, day: i64, hour: i64, min: i64 };

/// The calendar date and clock of Unix second `t` shifted by `tz` seconds (the zone's offset from UTC).
fn civil(t: i64, tz: i64) Civil {
    const at = t + tz;
    const days = @divFloor(at, day);
    const secs = @mod(at, day);
    const z = days + 719468;
    const era = @divFloor(z, 146097);
    const doe = z - era * 146097;
    const yoe = @divFloor(doe - @divFloor(doe, 1460) + @divFloor(doe, 36524) - @divFloor(doe, 146096), 365);
    const y = yoe + era * 400;
    const doy = doe - (365 * yoe + @divFloor(yoe, 4) - @divFloor(yoe, 100));
    const mp = @divFloor(5 * doy + 2, 153);
    const d = doy - @divFloor(153 * mp + 2, 5) + 1;
    const m: usize = @intCast(if (mp < 10) mp + 3 else mp - 9);
    return .{ .year = if (m <= 2) y + 1 else y, .month = m, .day = d, .hour = @divFloor(secs, 3600), .min = @divFloor(@mod(secs, 3600), 60) };
}

const month_names = [_][]const u8{ "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" };

/// "just now", "2m ago", "3h ago", "4d ago", "2mo ago", "1y ago". Empty when `then` is unknown (0 or less) or after `now`.
pub fn relAgo(buf: []u8, now: i64, then: i64) []const u8 {
    if (then <= 0) return "";
    const d = @max(now - then, 0);
    if (d < 60) return "just now";
    const r = if (d < 3600)
        std.fmt.bufPrint(buf, "{d}m ago", .{@divFloor(d, 60)})
    else if (d < day)
        std.fmt.bufPrint(buf, "{d}h ago", .{@divFloor(d, 3600)})
    else if (d < 30 * day)
        std.fmt.bufPrint(buf, "{d}d ago", .{@divFloor(d, day)})
    else if (d < 365 * day)
        std.fmt.bufPrint(buf, "{d}mo ago", .{@divFloor(d, 30 * day)})
    else
        std.fmt.bufPrint(buf, "{d}y ago", .{@divFloor(d, 365 * day)});
    return r catch "";
}

/// "Dec 9, 21:10", with the year ("Dec 9 2025, 21:10") when it differs from `now`'s. Empty when `t` is unknown.
pub fn absText(buf: []u8, now: i64, t: i64, tz: i64) []const u8 {
    if (t <= 0) return "";
    const c = civil(t, tz);
    const cur = civil(now, tz);
    if (c.year == cur.year) {
        return std.fmt.bufPrint(buf, "{s} {d}, {d:0>2}:{d:0>2}", .{ month_names[c.month - 1], c.day, @as(u64, @intCast(c.hour)), @as(u64, @intCast(c.min)) }) catch "";
    }
    return std.fmt.bufPrint(buf, "{s} {d} {d}, {d:0>2}:{d:0>2}", .{ month_names[c.month - 1], c.day, c.year, @as(u64, @intCast(c.hour)), @as(u64, @intCast(c.min)) }) catch "";
}

/// The row's created line: "Created 3d ago", or "Created unknown" when the agent gave no creation time (never a guess).
pub fn createdLine(buf: []u8, now: i64, created: i64) []const u8 {
    if (created <= 0) return "Created unknown";
    var rb: [24]u8 = undefined;
    return std.fmt.bufPrint(buf, "Created {s}", .{relAgo(&rb, now, created)}) catch "";
}

/// One line of the tooltip or the detail pane: "Dec 9, 21:10 (14h ago)", or "unknown".
pub fn whenText(buf: []u8, now: i64, t: i64, tz: i64) []const u8 {
    if (t <= 0) return "unknown";
    var ab: [32]u8 = undefined;
    var rb: [24]u8 = undefined;
    return std.fmt.bufPrint(buf, "{s} ({s})", .{ absText(&ab, now, t, tz), relAgo(&rb, now, t) }) catch "";
}

/// H5: the tooltip of a row's time, both times with the absolute date and the relative age.
pub fn tipText(buf: []u8, now: i64, created: i64, updated: i64, tz_created: i64, tz_updated: i64) []const u8 {
    var ub: [64]u8 = undefined;
    var cb: [64]u8 = undefined;
    const u = whenText(&ub, now, updated, tz_updated);
    const c = whenText(&cb, now, created, tz_created);
    if (created <= 0) return std.fmt.bufPrint(buf, "Updated {s}\nCreated unknown", .{u}) catch "";
    return std.fmt.bufPrint(buf, "Updated {s}\nCreated {s}", .{ u, c }) catch "";
}

/// H1: the second line of a row: the branch when it is a real one ("HEAD" is no branch), the folder when the
/// list has no folder heading, then the created line. Pieces are joined by " . ".
pub fn twoLineMeta(buf: []u8, folder: []const u8, branch: []const u8, created: []const u8) []const u8 {
    var n: usize = 0;
    const real_branch = branch.len > 0 and !std.mem.eql(u8, branch, "HEAD");
    const parts = [_][]const u8{ folder, if (real_branch) branch else "", created };
    for (parts) |p| {
        if (p.len == 0) continue;
        if (n > 0) n = put(buf, n, " \u{b7} ");
        n = put(buf, n, p);
    }
    return buf[0..n];
}

fn put(buf: []u8, at: usize, text: []const u8) usize {
    const k = @min(text.len, buf.len - at);
    @memcpy(buf[at .. at + k], text[0..k]);
    return at + k;
}

pub const AgentState = enum { ready, off, not_installed };

pub fn agentState(enabled: bool, installed: bool) AgentState {
    if (!enabled) return .off;
    return if (installed) .ready else .not_installed;
}

pub const AgentInfo = struct { name: []const u8, state: AgentState, count: usize };

/// H6: "Claude 12 · Kiro 0 · Codex off": what each agent holds, or why it holds nothing.
pub fn agentSummary(buf: []u8, agents: []const AgentInfo) []const u8 {
    var n: usize = 0;
    for (agents) |a| {
        if (n > 0) n = put(buf, n, " \u{b7} ");
        n = put(buf, n, a.name);
        n = put(buf, n, " ");
        switch (a.state) {
            .off => n = put(buf, n, "off"),
            .not_installed => n = put(buf, n, "not installed"),
            .ready => {
                var cb: [24]u8 = undefined;
                n = put(buf, n, std.fmt.bufPrint(&cb, "{d}", .{a.count}) catch "");
            },
        }
    }
    return buf[0..n];
}

/// H6: "Reading Claude, Kiro" while the scan runs. The scan reports no per-agent progress, so this only names the agents it reads.
pub fn readingLine(buf: []u8, agents: []const AgentInfo) []const u8 {
    var n = put(buf, 0, "Reading ");
    var any = false;
    for (agents) |a| {
        if (a.state != .ready) continue;
        if (any) n = put(buf, n, ", ");
        n = put(buf, n, a.name);
        any = true;
    }
    if (!any) return "No agent to read";
    return buf[0..n];
}

/// How many filters narrow the list (the folder scope counts only when it is narrower than all folders).
pub fn activeFilters(search: bool, agent: bool, login: bool, starred: bool, date: bool, this_folder: bool) usize {
    var n: usize = 0;
    for ([_]bool{ search, agent, login, starred, date, this_folder }) |on| {
        if (on) n += 1;
    }
    return n;
}

/// "2 filters on" / "1 filter on"; empty for none.
pub fn filtersText(buf: []u8, n: usize) []const u8 {
    if (n == 0) return "";
    return std.fmt.bufPrint(buf, "{d} {s} on", .{ n, if (n == 1) "filter" else "filters" }) catch "";
}

/// How many of `widths` fit left to right from `x` up to `limit`, `gap` apart. A chip that does not fit is not drawn,
/// and neither are the ones after it.
pub fn fitCount(widths: []const f64, gap: f64, x: f64, limit: f64) usize {
    var at = x;
    for (widths, 0..) |w, i| {
        if (at + w > limit) return i;
        at += w + gap;
    }
    return widths.len;
}

/// How many skeleton rows the loading state draws.
pub const skeleton_rows: usize = 3;

test "relative age steps from now to years and never invents a time" {
    var b: [24]u8 = undefined;
    try std.testing.expectEqualStrings("just now", relAgo(&b, 1000, 990));
    try std.testing.expectEqualStrings("2m ago", relAgo(&b, 1000, 1000 - 125));
    try std.testing.expectEqualStrings("14h ago", relAgo(&b, 100000, 100000 - 14 * 3600 - 5));
    try std.testing.expectEqualStrings("5d ago", relAgo(&b, 10 * day, 10 * day - 5 * day - 1));
    try std.testing.expectEqualStrings("2mo ago", relAgo(&b, 400 * day, 400 * day - 65 * day));
    try std.testing.expectEqualStrings("1y ago", relAgo(&b, 800 * day, 800 * day - 400 * day));
    try std.testing.expectEqualStrings("", relAgo(&b, 1000, 0));
    // A clock that runs behind the file's time reads "just now", not a negative age.
    try std.testing.expectEqualStrings("just now", relAgo(&b, 1000, 1500));
}

test "absolute time is in the given zone, with the year only when it is not this year" {
    var b: [40]u8 = undefined;
    // 2026-12-09 21:10:00 UTC
    const t: i64 = 1796850600;
    try std.testing.expectEqualStrings("Dec 9, 21:10", absText(&b, t + 100, t, 0));
    try std.testing.expectEqualStrings("Dec 10, 02:40", absText(&b, t + 100, t, 5 * 3600 + 1800));
    try std.testing.expectEqualStrings("Dec 9 2026, 21:10", absText(&b, t + 400 * day, t, 0));
    try std.testing.expectEqualStrings("", absText(&b, t, 0, 0));
    // Western zone moves to the day before.
    try std.testing.expectEqualStrings("Dec 9, 16:10", absText(&b, t + 100, t, -5 * 3600));
}

test "created line says unknown for 0 and the tooltip carries both times" {
    var b: [96]u8 = undefined;
    const now: i64 = 1796850600 + 14 * 3600;
    try std.testing.expectEqualStrings("Created unknown", createdLine(&b, now, 0));
    try std.testing.expectEqualStrings("Created 14h ago", createdLine(&b, now, 1796850600));
    try std.testing.expectEqualStrings("Updated Dec 9, 21:10 (14h ago)\nCreated Dec 9, 21:10 (14h ago)", tipText(&b, now, 1796850600, 1796850600, 0, 0));
    try std.testing.expectEqualStrings("Updated Dec 9, 21:10 (14h ago)\nCreated unknown", tipText(&b, now, 0, 1796850600, 0, 0));
    try std.testing.expectEqualStrings("Updated unknown\nCreated unknown", tipText(&b, now, 0, 0, 0, 0));
    // each time uses its own zone offset (a DST change between the two)
    try std.testing.expectEqualStrings("Updated Dec 9, 22:10 (14h ago)\nCreated Dec 9, 21:10 (14h ago)", tipText(&b, now, 1796850600, 1796850600, 0, 3600));
}

test "second line drops HEAD and joins what is known" {
    var b: [120]u8 = undefined;
    try std.testing.expectEqualStrings("Created 3d ago", twoLineMeta(&b, "", "HEAD", "Created 3d ago"));
    try std.testing.expectEqualStrings("main \u{b7} Created 3d ago", twoLineMeta(&b, "", "main", "Created 3d ago"));
    try std.testing.expectEqualStrings("api \u{b7} fix/x \u{b7} Created unknown", twoLineMeta(&b, "api", "fix/x", "Created unknown"));
    try std.testing.expectEqualStrings("", twoLineMeta(&b, "", "", ""));
}

test "agent lines say what each agent holds or why it holds nothing" {
    var b: [120]u8 = undefined;
    const a = [_]AgentInfo{
        .{ .name = "Claude", .state = agentState(true, true), .count = 12 },
        .{ .name = "Kiro", .state = agentState(true, false), .count = 0 },
        .{ .name = "Codex", .state = agentState(false, true), .count = 0 },
    };
    try std.testing.expectEqualStrings("Claude 12 \u{b7} Kiro not installed \u{b7} Codex off", agentSummary(&b, &a));
    try std.testing.expectEqualStrings("Reading Claude", readingLine(&b, &a));
    try std.testing.expectEqualStrings("No agent to read", readingLine(&b, a[1..]));
}

test "filters are counted and worded" {
    var b: [24]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 0), activeFilters(false, false, false, false, false, false));
    try std.testing.expectEqual(@as(usize, 3), activeFilters(true, true, false, false, true, false));
    try std.testing.expectEqualStrings("", filtersText(&b, 0));
    try std.testing.expectEqualStrings("1 filter on", filtersText(&b, 1));
    try std.testing.expectEqualStrings("2 filters on", filtersText(&b, 2));
}

test "chips that do not fit are left out, in order" {
    const w = [_]f64{ 50, 50, 50 };
    try std.testing.expectEqual(@as(usize, 3), fitCount(&w, 6, 10, 200));
    try std.testing.expectEqual(@as(usize, 2), fitCount(&w, 6, 10, 150));
    try std.testing.expectEqual(@as(usize, 0), fitCount(&w, 6, 10, 40));
}
