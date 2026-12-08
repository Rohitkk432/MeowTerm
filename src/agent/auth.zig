//! Sign-in state of the agent CLIs, from each CLI's own status command (read from `--help`, not guessed):
//!   Claude  `claude auth status --text`   exit 0 and `Email:` / `Login method:` lines when signed in
//!   Codex   `codex login status`          exit 0 and "Logged in ..." when signed in, exit 1 "Not logged in" otherwise
//!   Kiro    `kiro-cli whoami`             exit 0 and "Logged in with ..." / `Email:` when signed in
//! Login commands: `claude auth login`, `codex login`, `kiro-cli login` (each opens the system browser). Only exit codes and
//! the printed account name are used; no token, key or cookie is read, and the rest of the output is dropped.
const std = @import("std");
const files = @import("session_files.zig");

pub const Provider = files.Provider;

pub const Status = enum { unknown, checking, signed_in, signed_out };

pub const Result = struct {
    status: Status = .unknown,
    account: [96]u8 = undefined,
    account_len: u8 = 0,
    /// "Claude Max": from Claude's `Login method:` line when it names a Claude plan. Empty otherwise.
    plan: [24]u8 = undefined,
    plan_len: u8 = 0,

    pub fn planText(self: *const Result) []const u8 {
        return self.plan[0..self.plan_len];
    }

    pub fn accountText(self: *const Result) []const u8 {
        return self.account[0..self.account_len];
    }
};

pub fn statusCommand(p: Provider) []const u8 {
    return switch (p) {
        .claude => "claude auth status --text",
        .codex => "codex login status",
        .kiro => "kiro-cli whoami",
    };
}

pub fn loginCommand(p: Provider) []const u8 {
    return switch (p) {
        .claude => "claude auth login",
        .codex => "codex login",
        .kiro => "kiro-cli login",
    };
}

/// The script run in a login shell: the status command, then its exit code after a marker.
pub fn script(p: Provider) []const u8 {
    return switch (p) {
        .claude => "#!/bin/sh\nclaude auth status --text 2>&1 < /dev/null\necho \"__MT_EXIT__$?\"\n",
        .codex => "#!/bin/sh\ncodex login status 2>&1 < /dev/null\necho \"__MT_EXIT__$?\"\n",
        .kiro => "#!/bin/sh\nkiro-cli whoami 2>&1 < /dev/null\necho \"__MT_EXIT__$?\"\n",
    };
}

pub const marker = "__MT_EXIT__";

/// The exit code printed after the marker, or null when the marker is missing (the shell was killed by the time limit).
pub fn exitCode(output: []const u8) ?i32 {
    const i = std.mem.lastIndexOf(u8, output, marker) orelse return null;
    const rest = std.mem.trim(u8, output[i + marker.len ..], " \r\n");
    return std.fmt.parseInt(i32, rest, 10) catch null;
}

fn printable(s: []const u8) bool {
    for (s) |ch| if (ch < 0x20 or ch == 0x7f) return false;
    return true;
}

fn setAccount(r: *Result, s: []const u8) void {
    const t = std.mem.trim(u8, s, " \t\r");
    if (t.len == 0 or !printable(t)) return;
    const n = @min(t.len, r.account.len);
    @memcpy(r.account[0..n], t[0..n]);
    r.account_len = @intCast(n);
}

/// "Claude Max account" gives "Claude Max". Only a method that starts with "Claude " is a plan; an API key or a cloud
/// provider is not, and leaves the plan empty.
fn setPlan(r: *Result, v: []const u8) void {
    var t = std.mem.trim(u8, v, " \t\r");
    if (std.ascii.endsWithIgnoreCase(t, " account")) t = std.mem.trim(u8, t[0 .. t.len - " account".len], " ");
    if (!std.ascii.startsWithIgnoreCase(t, "claude ") or t.len > r.plan.len or !printable(t)) return;
    // Only a known plan word counts: "Claude Console" and "Claude API" are not plans.
    const word = t["claude ".len..];
    const first = word[0 .. std.mem.indexOfScalar(u8, word, ' ') orelse word.len];
    const known = [_][]const u8{ "free", "pro", "max", "team", "enterprise" };
    var ok = false;
    for (known) |k| {
        if (std.ascii.eqlIgnoreCase(first, k)) ok = true;
    }
    if (!ok) return;
    @memcpy(r.plan[0..t.len], t);
    r.plan_len = @intCast(t.len);
}

fn valueAfter(line: []const u8, key: []const u8) ?[]const u8 {
    if (line.len <= key.len or !std.ascii.eqlIgnoreCase(line[0..key.len], key)) return null;
    return std.mem.trim(u8, line[key.len..], " \t");
}

/// Status and account name from the output of the status command. Only a name line is kept: `Email:` first, else the
/// first line that says how the CLI is logged in (a method such as "Logged in with IAM Identity Center").
pub fn parse(output: []const u8) Result {
    var r = Result{};
    const code = exitCode(output) orelse return r;
    var first_line: ?[]const u8 = null;
    var it = std.mem.splitScalar(u8, output, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or std.mem.startsWith(u8, line, marker)) continue;
        if (first_line == null) first_line = line;
        if (valueAfter(line, "Email:")) |v| setAccount(&r, v);
        if (valueAfter(line, "Login method:")) |v| setPlan(&r, v);
    }
    if (code == 0) {
        r.status = .signed_in;
        if (r.account_len == 0) if (first_line) |l| if (l.len <= 80 and (std.ascii.startsWithIgnoreCase(l, "logged in") or std.ascii.startsWithIgnoreCase(l, "login method"))) setAccount(&r, l);
        return r;
    }
    r.account_len = 0;
    var low: [400]u8 = undefined;
    const n = @min(output.len, low.len);
    for (output[0..n], 0..) |ch, i| low[i] = std.ascii.toLower(ch);
    const text = low[0..n];
    const signals = [_][]const u8{ "not logged in", "not signed in", "logged out", "not authenticated", "no active login", "please log in", "please login" };
    for (signals) |s| if (std.mem.indexOf(u8, text, s) != null) {
        r.status = .signed_out;
        return r;
    };
    return r;
}

test "claude signed in: exit 0 with an Email line" {
    const out = "Login method: Claude Max account\nOrganization: x\nEmail: a@b.co\n__MT_EXIT__0\n";
    const r = parse(out);
    try std.testing.expectEqual(Status.signed_in, r.status);
    try std.testing.expectEqualStrings("a@b.co", r.accountText());
}

test "claude plan comes from the login method line" {
    const r = parse("Login method: Claude Max account\nEmail: a@b.co\n__MT_EXIT__0\n");
    try std.testing.expectEqualStrings("Claude Max", r.planText());
    try std.testing.expectEqual(@as(u8, 0), parse("Login method: Claude Console account\n__MT_EXIT__0\n").plan_len);
    try std.testing.expectEqual(@as(u8, 0), parse("Login method: Anthropic API key\n__MT_EXIT__0\n").plan_len);
    try std.testing.expectEqual(@as(u8, 0), parse("Email: a@b.co\n__MT_EXIT__0\n").plan_len);
}

test "codex signed out: exit 1 with Not logged in" {
    const r = parse("Not logged in\n__MT_EXIT__1\n");
    try std.testing.expectEqual(Status.signed_out, r.status);
    try std.testing.expectEqual(@as(u8, 0), r.account_len);
}

test "kiro signed in: the method line stands in when there is no email" {
    const r = parse("Logged in with Builder ID\n\nProfile:\nx\n__MT_EXIT__0\n");
    try std.testing.expectEqual(Status.signed_in, r.status);
    try std.testing.expectEqualStrings("Logged in with Builder ID", r.accountText());
}

test "a failing command that says nothing about login, or a missing marker, is unknown" {
    try std.testing.expectEqual(Status.unknown, parse("command not found: codex\n__MT_EXIT__127\n").status);
    try std.testing.expectEqual(Status.unknown, parse("Logged in\n").status);
    try std.testing.expectEqual(@as(?i32, 3), exitCode("x\n__MT_EXIT__3\n"));
}
