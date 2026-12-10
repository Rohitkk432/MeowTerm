//! Moving a Claude tab to another login, and switching a tab that has no live session. Pure decisions and texts only: the
//! menus, the confirmation and the restart live in agent/manager.zig and reuse the Reload path (`/exit`, wait for the
//! shell, type `CLAUDE_CONFIG_DIR='<dir>' claude --resume <id>`). A session file is found under the target login because
//! each login's `projects` folder is shared (symlinked); the report says this is not checked by the app.
const std = @import("std");

/// Where a tab stands, as far as moving or switching it is concerned.
pub const Tab = struct {
    claude: bool,
    has_session: bool,
    working: bool,
    signed_out: bool,
    busy_job: bool,
};

pub const Move = enum {
    ok,
    not_claude,
    /// The session id is not known yet: nothing to resume.
    no_session,
    /// A turn is running: the move waits (the menu entry says so).
    working,
    /// A restart is already in progress for this tab.
    busy,
    same_login,
};

/// `cur` and `target` are config folders; null is the main login.
pub fn sameLogin(cur: ?[]const u8, target: ?[]const u8) bool {
    const a = std.mem.trimEnd(u8, cur orelse "", "/");
    const b = std.mem.trimEnd(u8, target orelse "", "/");
    return std.mem.eql(u8, a, b);
}

pub fn moveVerdict(t: Tab, cur: ?[]const u8, target: ?[]const u8) Move {
    if (!t.claude) return .not_claude;
    if (!t.has_session) return .no_session;
    if (t.busy_job) return .busy;
    if (t.working) return .working;
    if (sameLogin(cur, target)) return .same_login;
    return .ok;
}

/// "Switch account" is offered where a move is not possible or useful: a Claude tab that is signed out or has no session.
pub fn switchOffered(t: Tab) bool {
    return t.claude and (t.signed_out or !t.has_session);
}

/// "Move session to account..." is offered for a Claude tab that has a session and is not signed out.
pub fn moveOffered(t: Tab) bool {
    return t.claude and t.has_session and !t.signed_out;
}

pub fn moveNotice(v: Move) []const u8 {
    return switch (v) {
        .ok => "",
        .not_claude => "Only a Claude tab can move to another account.",
        .no_session => "No session id yet. Try again in a moment.",
        .working => "Move waits until the turn ends.",
        .busy => "A restart is already running for this tab.",
        .same_login => "The tab already runs under that account.",
    };
}

/// The question asked before the restart. Names both accounts and says what happens to the session.
pub fn confirmBody(buf: []u8, from: []const u8, to: []const u8) []const u8 {
    return std.fmt.bufPrint(buf, "This ends Claude in this tab and resumes the same session under {s} (now {s}). Both accounts read the same session history through the projects folder, so the conversation continues. Usage counts against {s} from now on.", .{ to, from, to }) catch "Move this session to the other account?";
}

/// A shorter title for the dialog.
pub fn confirmTitle(buf: []u8, from: []const u8, to: []const u8) []const u8 {
    return std.fmt.bufPrint(buf, "Move from {s} to {s}?", .{ from, to }) catch "Move this session?";
}

test "moveVerdict orders its checks" {
    const t: Tab = .{ .claude = true, .has_session = true, .working = false, .signed_out = false, .busy_job = false };
    try std.testing.expectEqual(Move.ok, moveVerdict(t, null, "/h/.claude-friend"));
    try std.testing.expectEqual(Move.same_login, moveVerdict(t, "/h/.claude-friend/", "/h/.claude-friend"));
    try std.testing.expectEqual(Move.same_login, moveVerdict(t, null, null));
    try std.testing.expectEqual(Move.working, moveVerdict(.{ .claude = true, .has_session = true, .working = true, .signed_out = false, .busy_job = false }, null, "/x"));
    try std.testing.expectEqual(Move.no_session, moveVerdict(.{ .claude = true, .has_session = false, .working = false, .signed_out = false, .busy_job = false }, null, "/x"));
    try std.testing.expectEqual(Move.busy, moveVerdict(.{ .claude = true, .has_session = true, .working = false, .signed_out = false, .busy_job = true }, null, "/x"));
    try std.testing.expectEqual(Move.not_claude, moveVerdict(.{ .claude = false, .has_session = true, .working = false, .signed_out = false, .busy_job = false }, null, "/x"));
}

test "move and switch are offered on opposite tabs" {
    const live: Tab = .{ .claude = true, .has_session = true, .working = false, .signed_out = false, .busy_job = false };
    try std.testing.expect(moveOffered(live) and !switchOffered(live));
    var out = live;
    out.signed_out = true;
    try std.testing.expect(!moveOffered(out) and switchOffered(out));
    var fresh = live;
    fresh.has_session = false;
    try std.testing.expect(!moveOffered(fresh) and switchOffered(fresh));
    var kiro = live;
    kiro.claude = false;
    try std.testing.expect(!moveOffered(kiro) and !switchOffered(kiro));
}

test "confirm text names the target and carries no path" {
    var b: [400]u8 = undefined;
    const body = confirmBody(&b, "Claude", "friend");
    try std.testing.expect(std.mem.indexOf(u8, body, "friend") != null);
    try std.testing.expect(std.mem.indexOf(u8, body, "projects folder") != null);
    var t: [80]u8 = undefined;
    try std.testing.expectEqualStrings("Move from your own login to friend?", confirmTitle(&t, "your own login", "friend"));
}
