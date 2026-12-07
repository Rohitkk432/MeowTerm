//! Plan usage for the bar's meters. Claude answers a `get_usage` control request
//! from a short-lived `claude -p` that is sent no
//! message. This file builds the two request lines and reads the answer; the process runs in the manager.
//! The request is experimental in the CLI: when the answer does not parse the meters show a dash.
const std = @import("std");
const control = @import("control.zig");

pub const init_line = "{\"type\":\"control_request\",\"request_id\":\"mt1\",\"request\":{\"subtype\":\"initialize\"}}";
pub const usage_line = "{\"type\":\"control_request\",\"request_id\":\"mt2\",\"request\":{\"subtype\":\"get_usage\",\"skip_behaviors\":true}}";

pub const Reading = struct {
    /// Percent used, 0 to 100.
    five_hour: ?f64 = null,
    week: ?f64 = null,
    /// Epoch seconds when the window resets.
    five_hour_resets: i64 = 0,
    week_resets: i64 = 0,
    signed_out: bool = false,
    /// Every other limit the answer carries (per-model weekly windows), in the order the CLI listed them.
    extra: [5]Extra = undefined,
    extra_n: u8 = 0,
};

pub const Extra = struct {
    key: [32]u8 = undefined,
    key_len: u8 = 0,
    used: f64 = 0,
    resets_at: i64 = 0,

    pub fn name(self: *const Extra) []const u8 {
        return self.key[0..self.key_len];
    }
};

fn num(v: ?std.json.Value) ?f64 {
    const x = v orelse return null;
    return switch (x) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        else => null,
    };
}

fn when(v: ?std.json.Value) i64 {
    const x = v orelse return 0;
    return switch (x) {
        .integer => |i| if (i > 100_000_000_000) @divFloor(i, 1000) else i,
        .float => |f| if (f > 1e11) @intFromFloat(f / 1000) else @intFromFloat(f),
        .string => |s| @import("session_files.zig").parseIso(s),
        else => 0,
    };
}

/// Reads the `mt2` answer out of the CLI's output (several JSON lines). Null when it is not there.
pub fn parse(gpa: std.mem.Allocator, output: []const u8) ?Reading {
    var it = std.mem.splitScalar(u8, output, '\n');
    while (it.next()) |line| {
        // Matches `"request_id":"mt2"` however the CLI spaces its JSON.
        if (std.mem.indexOf(u8, line, "\"mt2\"") == null or std.mem.indexOf(u8, line, "request_id") == null) continue;
        const parsed = std.json.parseFromSlice(std.json.Value, gpa, line, .{}) catch continue;
        defer parsed.deinit();
        const root = switch (parsed.value) {
            .object => |o| o,
            else => continue,
        };
        const resp = switch (root.get("response") orelse continue) {
            .object => |o| o,
            else => continue,
        };
        if (resp.get("subtype")) |st| if (st == .string and std.mem.eql(u8, st.string, "error")) return .{ .signed_out = true };
        const body = switch (resp.get("response") orelse continue) {
            .object => |o| o,
            else => continue,
        };
        if (body.get("rate_limits_available")) |a| if (a == .bool and !a.bool) return .{};
        const limits = switch (body.get("rate_limits") orelse return .{}) {
            .object => |o| o,
            else => return .{},
        };
        var r = Reading{};
        if (limits.get("five_hour")) |w| if (w == .object) {
            r.five_hour = num(w.object.get("utilization"));
            r.five_hour_resets = when(w.object.get("resets_at"));
        };
        if (limits.get("seven_day")) |w| if (w == .object) {
            r.week = num(w.object.get("utilization"));
            r.week_resets = when(w.object.get("resets_at"));
        };
        // Any other window the protocol reports (seven_day_opus, seven_day_sonnet, ...) is kept under its key.
        var lit = limits.iterator();
        while (lit.next()) |kv| {
            if (r.extra_n >= r.extra.len) break;
            if (std.mem.eql(u8, kv.key_ptr.*, "five_hour") or std.mem.eql(u8, kv.key_ptr.*, "seven_day")) continue;
            if (kv.value_ptr.* != .object) continue;
            const used = num(kv.value_ptr.object.get("utilization")) orelse continue;
            var e = Extra{ .used = used, .resets_at = when(kv.value_ptr.object.get("resets_at")) };
            const n = @min(kv.key_ptr.len, e.key.len);
            @memcpy(e.key[0..n], kv.key_ptr.*[0..n]);
            e.key_len = @intCast(n);
            r.extra[r.extra_n] = e;
            r.extra_n += 1;
        }
        return r;
    }
    return null;
}

/// The two request lines, one file the script reads.
pub const request_file = init_line ++ "\n" ++ usage_line ++ "\n";

/// The script that asks Claude once. `$1` is the request file, `$2` a file the answer is copied to. Claude's input stays
/// open until the `mt2` answer shows in `$2` (20 seconds at most): a fixed sleep closed it before a slow start had
/// answered, and the meters showed a dash.
pub const script =
    "#!/bin/sh\n: > \"$2\"\n" ++
    "(cat \"$1\"; i=0; while [ $i -lt 40 ]; do grep -q '\"mt2\"' \"$2\" 2>/dev/null && break; sleep 0.5; i=$((i+1)); done) " ++
    "| claude -p --input-format stream-json --output-format stream-json --verbose 2>/dev/null | tee \"$2\"\n";

/// Folders installers put `claude` in: the native installer's `~/.local/bin`, the older local install, Homebrew.
/// `{h}` is the home folder.
pub const install_dirs = [_][]const u8{ "{h}/.local/bin", "{h}/.claude/local", "/opt/homebrew/bin", "/usr/local/bin" };

/// The line the login shell runs to ask Claude, owned by the caller. An app started from the Finder has a bare PATH,
/// and a non-interactive login shell never reads `.zshrc`, where the native installer puts `~/.local/bin` on PATH:
/// without help `claude` was not found and the meters never showed. So PATH is the interactive shell's
/// (`login_path`, null while it is not known yet), then the install folders; `prefix` (`agent-path`, from
/// `control.pathPrefix`) goes in front of both.
pub fn shellLine(gpa: std.mem.Allocator, login_path: ?[]const u8, home: []const u8, prefix: []const u8, script_p: []const u8, req_p: []const u8, out_p: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    if (login_path) |lp| if (lp.len > 0) {
        try out.appendSlice(gpa, "export PATH=");
        try control.quote(&out, gpa, lp);
        try out.appendSlice(gpa, "; ");
    };
    try out.appendSlice(gpa, "export PATH=\"$PATH\"");
    for (install_dirs) |d| {
        try out.append(gpa, ':');
        if (std.mem.startsWith(u8, d, "{h}")) {
            const dir = try std.fmt.allocPrint(gpa, "{s}{s}", .{ home, d[3..] });
            defer gpa.free(dir);
            try control.quote(&out, gpa, dir);
        } else try control.quote(&out, gpa, d);
    }
    try out.appendSlice(gpa, "; ");
    try out.appendSlice(gpa, prefix);
    try out.appendSlice(gpa, "sh ");
    for ([_][]const u8{ script_p, req_p, out_p }, 0..) |a, i| {
        if (i > 0) try out.append(gpa, ' ');
        try control.quote(&out, gpa, a);
    }
    return out.toOwnedSlice(gpa);
}

/// "resets in 2 h 10 min", "resets in 3 d 4 h", "resets soon". Empty when the window gave no time.
pub fn resetText(buf: []u8, resets_at: i64, now: i64) []const u8 {
    if (resets_at <= 0) return "";
    const left = resets_at - now;
    if (left < 60) return "resets soon";
    const mins = @divFloor(left, 60);
    if (mins < 60) return std.fmt.bufPrint(buf, "resets in {d} min", .{mins}) catch "";
    const hours = @divFloor(mins, 60);
    if (hours < 24) return std.fmt.bufPrint(buf, "resets in {d} h {d} min", .{ hours, @mod(mins, 60) }) catch "";
    return std.fmt.bufPrint(buf, "resets in {d} d {d} h", .{ @divFloor(hours, 24), @mod(hours, 24) }) catch "";
}

test "reset text" {
    var b: [40]u8 = undefined;
    try std.testing.expectEqualStrings("", resetText(&b, 0, 100));
    try std.testing.expectEqualStrings("resets soon", resetText(&b, 130, 100));
    try std.testing.expectEqualStrings("resets in 45 min", resetText(&b, 100 + 45 * 60, 100));
    try std.testing.expectEqualStrings("resets in 2 h 10 min", resetText(&b, 100 + 130 * 60, 100));
    try std.testing.expectEqualStrings("resets in 3 d 4 h", resetText(&b, 100 + (3 * 24 + 4) * 3600, 100));
}

test "answer with spaced JSON is read" {
    const out = "{\"type\": \"control_response\", \"response\": {\"subtype\": \"success\", \"request_id\": \"mt2\", \"response\": {\"rate_limits\": {\"five_hour\": {\"utilization\": 7, \"resets_at\": 1764600000}}}}}\n";
    const r = parse(std.testing.allocator, out).?;
    try std.testing.expectEqual(@as(?f64, 7), r.five_hour);
}

test "usage answer is read from among other lines" {
    const gpa = std.testing.allocator;
    const out =
        "{\"type\":\"system\",\"subtype\":\"init\"}\n" ++
        "{\"type\":\"control_response\",\"response\":{\"subtype\":\"success\",\"request_id\":\"mt1\",\"response\":{}}}\n" ++
        "{\"type\":\"control_response\",\"response\":{\"subtype\":\"success\",\"request_id\":\"mt2\",\"response\":{\"rate_limits_available\":true,\"rate_limits\":{\"five_hour\":{\"utilization\":42.5,\"resets_at\":\"2026-12-01T15:00:00Z\"},\"seven_day\":{\"utilization\":10,\"resets_at\":1764600000}}}}}\n";
    const r = parse(gpa, out).?;
    try std.testing.expectEqual(@as(?f64, 42.5), r.five_hour);
    try std.testing.expectEqual(@as(?f64, 10), r.week);
    try std.testing.expectEqual(@as(i64, 1764600000), r.week_resets);
    try std.testing.expect(r.five_hour_resets > 1_700_000_000);
}

test "no answer, an error and unavailable limits" {
    const gpa = std.testing.allocator;
    try std.testing.expect(parse(gpa, "") == null);
    try std.testing.expect(parse(gpa, "garbage\n") == null);
    const err = parse(gpa, "{\"response\":{\"subtype\":\"error\",\"request_id\":\"mt2\",\"error\":\"x\"}}").?;
    try std.testing.expect(err.signed_out);
    const none = parse(gpa, "{\"response\":{\"subtype\":\"success\",\"request_id\":\"mt2\",\"response\":{\"rate_limits_available\":false}}}").?;
    try std.testing.expect(none.five_hour == null);
}

test "usage shell line puts the login PATH and install folders on PATH" {
    const gpa = std.testing.allocator;
    const line = try shellLine(gpa, "/usr/bin:/Users/me/.local/bin", "/Users/me", "", "/s/usage.sh", "/s/req.txt", "/s/it's.txt");
    defer gpa.free(line);
    try std.testing.expectEqualStrings(
        "export PATH='/usr/bin:/Users/me/.local/bin'; " ++
            "export PATH=\"$PATH\":'/Users/me/.local/bin':'/Users/me/.claude/local':'/opt/homebrew/bin':'/usr/local/bin'; " ++
            "sh '/s/usage.sh' '/s/req.txt' '/s/it'\\''s.txt'",
        line,
    );
}

test "usage shell line without a login PATH keeps agent-path in front" {
    const gpa = std.testing.allocator;
    const prefix = try control.pathPrefix(gpa, "/opt/claude/bin");
    defer gpa.free(prefix);
    const line = try shellLine(gpa, null, "/h", prefix, "a", "b", "c");
    defer gpa.free(line);
    try std.testing.expect(std.mem.startsWith(u8, line, "export PATH=\"$PATH\":'/h/.local/bin'"));
    const at = std.mem.indexOf(u8, line, "export PATH='/opt/claude/bin':\"$PATH\"; sh 'a' 'b' 'c'").?;
    try std.testing.expect(at > 0);
}
