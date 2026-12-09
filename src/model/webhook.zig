//! The phone webhook (round 2, 3o): which URL is accepted and what is sent. Pure Zig.
//! Only https URLs the user typed are used. The body holds the state and the tab title and nothing else (no path, no
//! token, no message text). A tab is sent at most once a minute.
const std = @import("std");

pub const max_url = 300;
pub const min_gap_secs: i64 = 60;

/// https only, a host, no spaces or control bytes, no user info (`user:pass@`).
pub fn validUrl(url: []const u8) bool {
    const prefix = "https://";
    if (url.len <= prefix.len or url.len > max_url) return false;
    if (!std.ascii.startsWithIgnoreCase(url, prefix)) return false;
    for (url) |c| if (c <= ' ' or c == 0x7f or c == '"' or c == '\\' or c == '\'' or c == '`') return false;
    const rest = url[prefix.len..];
    const host_end = std.mem.indexOfAny(u8, rest, "/?#") orelse rest.len;
    const host = rest[0..host_end];
    if (host.len == 0 or std.mem.indexOfScalar(u8, host, '@') != null) return false;
    return true;
}

/// The host (and port) of a valid URL, for the log: never the path, which can carry a topic secret.
pub fn hostOf(url: []const u8) []const u8 {
    const rest = if (url.len > 8) url[8..] else return "";
    return rest[0 .. std.mem.indexOfAny(u8, rest, "/?#") orelse rest.len];
}

pub const State = enum { needs_you, done };

pub fn stateText(s: State) []const u8 {
    return switch (s) {
        .needs_you => "needs you",
        .done => "done",
    };
}

/// `{"state":"needs you","tab":"api"}`. The title is cut at 64 bytes on a character boundary and control bytes become spaces.
pub fn payload(buf: []u8, state: State, title: []const u8) ?[]const u8 {
    var w = std.Io.Writer.fixed(buf);
    w.print("{{\"state\":\"{s}\",\"tab\":\"", .{stateText(state)}) catch return null;
    var n = @min(title.len, 64);
    while (n > 0 and n < title.len and title[n] & 0xC0 == 0x80) n -= 1;
    for (title[0..n]) |c| {
        switch (c) {
            '"' => w.writeAll("\\\"") catch return null,
            '\\' => w.writeAll("\\\\") catch return null,
            0...0x1f, 0x7f => w.writeByte(' ') catch return null,
            else => w.writeByte(c) catch return null,
        }
    }
    w.writeAll("\"}") catch return null;
    return w.buffered();
}

/// One gate key per window, tab and state: tab ids repeat across windows, and a `done` must not wait behind a `needs_you`.
pub fn gateKey(win_uid: u64, tab: u64, state: State) u64 {
    const k = (win_uid *% 1_000_003 +% tab) *% 4 +% @intFromEnum(state) +% 1;
    return if (k == 0) 1 else k;
}

/// Remembers when each tab was last sent, so a loop of prompts is one message a minute.
pub const Gate = struct {
    tabs: [32]u64 = @splat(0),
    at: [32]i64 = @splat(0),
    next: usize = 0,

    pub fn allow(self: *Gate, tab: u64, now: i64) bool {
        for (self.tabs, 0..) |t, i| if (t == tab and tab != 0) {
            if (now - self.at[i] < min_gap_secs) return false;
            self.at[i] = now;
            return true;
        };
        self.tabs[self.next] = tab;
        self.at[self.next] = now;
        self.next = (self.next + 1) % self.tabs.len;
        return true;
    }
};

test "only https URLs with a host are valid" {
    try std.testing.expect(validUrl("https://ntfy.sh/my-topic"));
    try std.testing.expect(validUrl("HTTPS://example.com"));
    try std.testing.expect(!validUrl("http://ntfy.sh/x"));
    try std.testing.expect(!validUrl("https://"));
    try std.testing.expect(!validUrl("https:///path"));
    try std.testing.expect(!validUrl("https://user:pw@host/x"));
    try std.testing.expect(!validUrl("https://a b.com"));
    try std.testing.expect(!validUrl("file:///etc/passwd"));
}

test "the log sees the host only" {
    try std.testing.expectEqualStrings("ntfy.sh", hostOf("https://ntfy.sh/secret-topic?x=1"));
}

test "the body holds the state and the title and escapes both" {
    var b: [256]u8 = undefined;
    try std.testing.expectEqualStrings("{\"state\":\"done\",\"tab\":\"api\"}", payload(&b, .done, "api").?);
    try std.testing.expectEqualStrings("{\"state\":\"needs you\",\"tab\":\"a\\\"b c\"}", payload(&b, .needs_you, "a\"b\nc").?);
}

test "a tab is sent once a minute" {
    var g = Gate{};
    try std.testing.expect(g.allow(7, 1000));
    try std.testing.expect(!g.allow(7, 1030));
    try std.testing.expect(g.allow(8, 1030));
    try std.testing.expect(g.allow(7, 1061));
}

test "the gate keeps windows and states apart" {
    var g = Gate{};
    try std.testing.expect(g.allow(gateKey(1, 3, .needs_you), 100));
    try std.testing.expect(g.allow(gateKey(1, 3, .done), 110));
    try std.testing.expect(g.allow(gateKey(2, 3, .needs_you), 110));
    try std.testing.expect(!g.allow(gateKey(1, 3, .needs_you), 120));
}
