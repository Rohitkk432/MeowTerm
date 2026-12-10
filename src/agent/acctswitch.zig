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

/// P2C: the wording of the two actions. "Continue" (menus) restarts the same tab under the other login; "Open" (History)
/// starts a new tab and leaves the original one as it is.
pub const continue_entry = "Continue this chat with another account";
pub const switch_entry = "Switch account for this tab";
pub const open_entry = "Open this chat with another account";
pub const idle_note = "Available when the agent is idle";

/// A login in the sub-list while the agent is working: it is named and disabled.
pub fn afterTurnLabel(buf: []u8, name: []const u8) []const u8 {
    return std.fmt.bufPrint(buf, "{s} \u{2013} after this turn", .{name}) catch name;
}

/// The question asked before the restart. Names both accounts and says what happens to the session.
pub fn confirmBody(buf: []u8, from_raw: []const u8, to_raw: []const u8) []const u8 {
    const from = inSentence(from_raw);
    const to = inSentence(to_raw);
    return std.fmt.bufPrint(buf, "This chat continues under {s} instead of {s}. Output already on screen stays.\n\nMeowTerm restarts the agent in this tab with claude --resume under {s}. This happens only while the agent is idle.", .{ to, from, to }) catch "Continue this chat under the other account?";
}

pub fn confirmTitle(_: []u8, _: []const u8, _: []const u8) []const u8 {
    return continue_entry ++ "?";
}

/// The primary button names the target login.
pub fn confirmButton(buf: []u8, to: []const u8) []const u8 {
    return std.fmt.bufPrint(buf, "Continue as {s}", .{inSentence(to)}) catch "Continue";
}

pub const own_login_label = "your own login";

/// The menu target "Your own login" reads "your own login" inside a sentence (P1-12).
pub fn inSentence(name: []const u8) []const u8 {
    return if (std.mem.eql(u8, name, "Your own login")) own_login_label else name;
}

/// History "Open this chat with another account": Claude chats only, and never while the chat runs in another tab
/// (a second `claude --resume` on the same session id would write the same transcript, P1-2).
pub fn openAsAllowed(is_claude: bool, running: bool, move_on: bool, history_on: bool) bool {
    return is_claude and !running and move_on and history_on;
}

/// History: the same chat in a new tab under another login.
pub fn openBody(buf: []u8, from_raw: []const u8, to_raw: []const u8) []const u8 {
    const from = inSentence(from_raw);
    const to = inSentence(to_raw);
    return std.fmt.bufPrint(buf, "A new tab opens with this chat under {s} (now: {s}). The original tab is not changed.\n\nThe new tab runs claude --resume under {s}.", .{ to, from, to }) catch "Open this chat under the other account?";
}

pub fn openTitle() []const u8 {
    return open_entry ++ "?";
}

pub fn openButton(buf: []u8, to: []const u8) []const u8 {
    return std.fmt.bufPrint(buf, "Open as {s}", .{inSentence(to)}) catch "Open";
}

/// Which surface a menu entry sits on; each has its own setting (`acct-entry-*`).
pub const Surface = enum { sidebar, tabstrip, agentbar, history };

pub fn surfaceOn(c: anytype, s: Surface) bool {
    return switch (s) {
        .sidebar => c.acct_entry_sidebar,
        .tabstrip => c.acct_entry_tabstrip,
        .agentbar => c.acct_entry_agentbar,
        .history => c.acct_entry_history,
    };
}

/// Entries are drawn only with at least two logins (yours and one more).
pub fn entriesOffered(logins: usize) bool {
    return logins >= 2;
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

test "confirm text names both logins and the restart" {
    var b: [400]u8 = undefined;
    const body = confirmBody(&b, "friend", "manas");
    try std.testing.expect(std.mem.indexOf(u8, body, "under manas instead of friend") != null);
    try std.testing.expect(std.mem.indexOf(u8, body, "claude --resume") != null);
    var t: [8]u8 = undefined;
    try std.testing.expectEqualStrings("Continue this chat with another account?", confirmTitle(&t, "a", "b"));
    var bb: [40]u8 = undefined;
    try std.testing.expectEqualStrings("Continue as manas", confirmButton(&bb, "manas"));
    var ob: [300]u8 = undefined;
    try std.testing.expect(std.mem.indexOf(u8, openBody(&ob, "friend", "manas"), "original tab is not changed") != null);
    try std.testing.expectEqualStrings("Open as manas", openButton(&bb, "manas"));
    try std.testing.expectEqualStrings("manas \u{2013} after this turn", afterTurnLabel(&bb, "manas"));
}

test "own login reads lowercase inside a sentence" {
    var b: [400]u8 = undefined;
    try std.testing.expect(std.mem.indexOf(u8, confirmBody(&b, "friend", "Your own login"), "under your own login instead of friend") != null);
    var bb: [60]u8 = undefined;
    try std.testing.expectEqualStrings("Continue as your own login", confirmButton(&bb, "Your own login"));
    try std.testing.expectEqualStrings("manas", inSentence("manas"));
}

test "history open-as is not offered for a running chat" {
    try std.testing.expect(openAsAllowed(true, false, true, true));
    try std.testing.expect(!openAsAllowed(true, true, true, true));
    try std.testing.expect(!openAsAllowed(false, false, true, true));
    try std.testing.expect(!openAsAllowed(true, false, false, true));
    try std.testing.expect(!openAsAllowed(true, false, true, false));
}

test "entries need two logins and each surface has its own switch" {
    const C = struct { acct_entry_sidebar: bool, acct_entry_tabstrip: bool, acct_entry_agentbar: bool, acct_entry_history: bool };
    const c = C{ .acct_entry_sidebar = true, .acct_entry_tabstrip = false, .acct_entry_agentbar = true, .acct_entry_history = false };
    try std.testing.expect(surfaceOn(c, .sidebar) and !surfaceOn(c, .tabstrip) and surfaceOn(c, .agentbar) and !surfaceOn(c, .history));
    try std.testing.expect(!entriesOffered(1) and entriesOffered(2));
}
