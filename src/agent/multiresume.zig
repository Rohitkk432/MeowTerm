//! Resuming a Claude tab that ran under a borrowed claude-multi account. The account name is saved next to the session id
//! in `agent-tabs.json` (agent/manager.zig `saveAgentTabs`); after a restart `plan` decides what to type. Pure: no file,
//! no process. The name and the id come from disk, so both are checked here before a command is built, and the command is
//! built from the checked words only.
const std = @import("std");
const control = @import("control.zig");
const multi = @import("multi.zig");

/// Why a saved account was not used. `none` with a command means the borrowed command is used.
pub const Fallback = enum { none, bad_name, not_installed, no_account };

pub const Input = struct {
    /// The saved account name; null or empty for your own login.
    name: ?[]const u8,
    /// The saved Claude session id; null or empty when it was not known.
    id: ?[]const u8,
    /// Where claude-multi is installed, null when it is not.
    bin: ?[]const u8,
    /// The account is in the last `claude-multi list` and its folder exists.
    listed: bool,
};

pub const Plan = struct {
    /// The line to type; null means "use the own-account resume" (`fallback` says whether that is a fallback).
    line: ?[]const u8 = null,
    fallback: Fallback = .none,
};

/// A saved session id that may be put in a command.
pub fn validId(id: []const u8) bool {
    return id.len <= 64 and control.safeWord(id);
}

/// The text of a fallback, for the quiet note.
pub fn noteText(buf: []u8, f: Fallback, name: []const u8) []const u8 {
    return switch (f) {
        .none => "",
        .bad_name => "Saved account name was not valid. Resumed under your own login.",
        .not_installed => "claude-multi is not installed. Resumed under your own login.",
        .no_account => std.fmt.bufPrint(buf, "Account '{s}' no longer exists. Resumed under your own login.", .{name}) catch "Account no longer exists. Resumed under your own login.",
    };
}

/// `buf` holds the line. An own-account record (no name) gives `line == null` and `fallback == .none`: today's path.
pub fn plan(buf: []u8, in: Input) Plan {
    const name = in.name orelse return .{};
    if (name.len == 0) return .{};
    if (!multi.validName(name)) return .{ .fallback = .bad_name };
    const bin = in.bin orelse return .{ .fallback = .not_installed };
    if (!in.listed) return .{ .fallback = .no_account };
    const id: []const u8 = if (in.id) |i| (if (validId(i)) i else "") else "";
    const base = multi.startLine(buf, bin, "", name) orelse return .{ .fallback = .not_installed };
    if (id.len == 0) return .{ .line = base };
    // `base` already lives at the start of `buf`: the suffix goes right after it.
    const suffix = std.fmt.bufPrint(buf[base.len..], " --resume {s}", .{id}) catch return .{ .fallback = .not_installed };
    return .{ .line = buf[0 .. base.len + suffix.len] };
}

/// `,"account":"<name>"` for a borrowed tab, nothing otherwise. A name that is not valid is never written.
pub fn writeField(out: *std.ArrayList(u8), gpa: std.mem.Allocator, name: ?[]const u8) void {
    const n = name orelse return;
    if (!multi.validName(n)) return;
    out.print(gpa, ",\"account\":\"{s}\"", .{n}) catch {};
}

/// The account of one saved record (`o` is its JSON object): the name when it is a string and valid, else null.
pub fn readField(o: std.json.ObjectMap) ?[]const u8 {
    const v = o.get("account") orelse return null;
    if (v != .string or !multi.validName(v.string)) return null;
    return v.string;
}

fn expectLine(in: Input, want: []const u8) !void {
    var b: [400]u8 = undefined;
    const p = plan(&b, in);
    try std.testing.expectEqual(Fallback.none, p.fallback);
    try std.testing.expectEqualStrings(want, p.line.?);
}

test "plan: borrowed account resumes through claude-multi" {
    try expectLine(.{ .name = "friend", .id = "abc-123", .bin = "/h/.local/bin/claude-multi", .listed = true }, "'/h/.local/bin/claude-multi' friend --resume abc-123");
}

test "plan: unknown id starts the account without --resume" {
    try expectLine(.{ .name = "friend", .id = null, .bin = "/b/claude-multi", .listed = true }, "'/b/claude-multi' friend");
    try expectLine(.{ .name = "friend", .id = "", .bin = "/b/claude-multi", .listed = true }, "'/b/claude-multi' friend");
    try expectLine(.{ .name = "friend", .id = "a b;rm", .bin = "/b/claude-multi", .listed = true }, "'/b/claude-multi' friend");
}

test "plan: own account keeps today's path" {
    var b: [200]u8 = undefined;
    const p = plan(&b, .{ .name = null, .id = "abc", .bin = "/b/claude-multi", .listed = true });
    try std.testing.expect(p.line == null and p.fallback == .none);
    const q = plan(&b, .{ .name = "", .id = "abc", .bin = null, .listed = false });
    try std.testing.expect(q.line == null and q.fallback == .none);
}

test "plan: invalid name never reaches a command" {
    var b: [200]u8 = undefined;
    for ([_][]const u8{ "x;rm -rf ~", "a b", "-x", "$(id)", "x\ny", "a'b" }) |n| {
        const p = plan(&b, .{ .name = n, .id = "abc", .bin = "/b/claude-multi", .listed = true });
        try std.testing.expect(p.line == null);
        try std.testing.expectEqual(Fallback.bad_name, p.fallback);
    }
}

test "plan: fallback when claude-multi or the account is missing" {
    var b: [200]u8 = undefined;
    const a = plan(&b, .{ .name = "friend", .id = "abc", .bin = null, .listed = false });
    try std.testing.expect(a.line == null and a.fallback == .not_installed);
    const c = plan(&b, .{ .name = "friend", .id = "abc", .bin = "/b/claude-multi", .listed = false });
    try std.testing.expect(c.line == null and c.fallback == .no_account);
    var nb: [120]u8 = undefined;
    try std.testing.expect(std.mem.indexOf(u8, noteText(&nb, .no_account, "friend"), "'friend'") != null);
}

test "plan: a bin path with a quote is refused, not typed" {
    var b: [200]u8 = undefined;
    const p = plan(&b, .{ .name = "friend", .id = "abc", .bin = "/it's/claude-multi", .listed = true });
    try std.testing.expect(p.line == null);
}

test "account field roundtrip through JSON" {
    const gpa = std.testing.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try out.appendSlice(gpa, "[{\"window\":0");
    writeField(&out, gpa, "friend");
    try out.appendSlice(gpa, "},{\"window\":1");
    writeField(&out, gpa, null);
    try out.appendSlice(gpa, "},{\"window\":2");
    writeField(&out, gpa, "bad name");
    try out.appendSlice(gpa, "}]");
    const parsed = try std.json.parseFromSlice(std.json.Value, gpa, out.items, .{});
    defer parsed.deinit();
    const items = parsed.value.array.items;
    try std.testing.expectEqualStrings("friend", readField(items[0].object).?);
    try std.testing.expect(readField(items[1].object) == null);
    try std.testing.expect(readField(items[2].object) == null);
    // A hand-edited file with a hostile name reads as own account.
    const evil = try std.json.parseFromSlice(std.json.Value, gpa, "{\"account\":\"x;rm\"}", .{});
    defer evil.deinit();
    try std.testing.expect(readField(evil.value.object) == null);
}
