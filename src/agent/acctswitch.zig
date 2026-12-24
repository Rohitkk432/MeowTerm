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

/// "Continue this chat as" is offered for a Claude tab that has a session and is not signed out.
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
pub const open_entry = "Open this chat with another login";
pub const idle_note = "Wait until Claude is idle";
/// The name of the login in `~/.claude` in every menu and list.
pub const own_login = "My login";

/// "Continue this chat as work…"
pub fn continueEntry(buf: []u8, to: []const u8) []const u8 {
    return std.fmt.bufPrint(buf, "Continue this chat as {s}\u{2026}", .{to}) catch "Continue this chat\u{2026}";
}

/// "New tab as work"
pub fn newTabEntry(buf: []u8, to: []const u8) []const u8 {
    return std.fmt.bufPrint(buf, "New tab as {s}", .{to}) catch "New tab";
}

/// The question asked before the restart: what happens, what stays, and which login the chat leaves.
pub fn confirmBody(buf: []u8, from: []const u8, _: []const u8) []const u8 {
    return std.fmt.bufPrint(buf, "Claude restarts in this tab and picks up the same chat. What is on screen stays. The chat stops using \u{201c}{s}\u{201d}.", .{from}) catch "Claude restarts in this tab and picks up the same chat.";
}

pub fn confirmTitle(buf: []u8, _: []const u8, to: []const u8) []const u8 {
    return std.fmt.bufPrint(buf, "Continue as {s}?", .{to}) catch "Continue as another login?";
}

pub fn confirmButton(_: []u8, _: []const u8) []const u8 {
    return "Continue";
}

/// History "Open this chat with another account": Claude chats only, and never while the chat runs in another tab
/// (a second `claude --resume` on the same session id would write the same transcript, P1-2).
pub fn openAsAllowed(is_claude: bool, running: bool, move_on: bool) bool {
    return is_claude and !running and move_on;
}

/// History: the same chat in a new tab under another login.
pub fn openBody(buf: []u8, _: []const u8, to: []const u8) []const u8 {
    return std.fmt.bufPrint(buf, "A new tab opens with this chat as \u{201c}{s}\u{201d}. The tab it came from does not change.", .{to}) catch "A new tab opens with this chat under the other login.";
}

pub fn openTitle() []const u8 {
    return open_entry ++ "?";
}

pub fn openButton(buf: []u8, to: []const u8) []const u8 {
    return std.fmt.bufPrint(buf, "Open as {s}", .{to}) catch "Open";
}

/// Where a menu is opened: the agent bar's says which login the tab uses and leads to the usage of all of them.
pub const Surface = enum { sidebar, tabstrip, agentbar };

/// The switches `acct-entry-*` of the config file: which menus offer the logins.
pub fn surfaceOn(c: anytype, s: Surface) bool {
    return switch (s) {
        .sidebar => c.acct_entry_sidebar,
        .tabstrip => c.acct_entry_tabstrip,
        .agentbar => c.acct_entry_agentbar,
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

test "a chat can move only from a live Claude tab" {
    const live: Tab = .{ .claude = true, .has_session = true, .working = false, .signed_out = false, .busy_job = false };
    try std.testing.expect(moveOffered(live));
    var other = live;
    other.signed_out = true;
    try std.testing.expect(!moveOffered(other));
    other = live;
    other.has_session = false;
    try std.testing.expect(!moveOffered(other));
    other = live;
    other.claude = false;
    try std.testing.expect(!moveOffered(other));
}

test "the question names the login it moves to and the one it leaves" {
    var b: [400]u8 = undefined;
    var t: [64]u8 = undefined;
    try std.testing.expectEqualStrings("Continue as My login?", confirmTitle(&t, "work", own_login));
    try std.testing.expect(std.mem.indexOf(u8, confirmBody(&b, "work", own_login), "stops using \u{201c}work\u{201d}") != null);
    try std.testing.expectEqualStrings("Continue this chat as work\u{2026}", continueEntry(&b, "work"));
    try std.testing.expectEqualStrings("New tab as My login", newTabEntry(&b, own_login));
    try std.testing.expectEqualStrings("Open as work", openButton(&b, "work"));
}

test "history open-as is not offered for a running chat, another agent, or with moving off" {
    try std.testing.expect(openAsAllowed(true, false, true));
    try std.testing.expect(!openAsAllowed(true, true, true));
    try std.testing.expect(!openAsAllowed(false, false, true));
    try std.testing.expect(!openAsAllowed(true, false, false));
    try std.testing.expect(!entriesOffered(1) and entriesOffered(2));
}
