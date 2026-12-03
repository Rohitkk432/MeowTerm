//! What MeowTerm knows about the agent in one tab, and the decisions made from it: whether a tab
//! is an agent tab, when a turn has finished (the alert), whether the Mac should stay awake, how many
//! agents are working (close and quit questions) and the text shown in the sidebar row. Pure.
const std = @import("std");
const files = @import("session_files.zig");

pub const Provider = files.Provider;

pub const Reading = struct {
    provider: Provider,
    pid: i64 = 0,
    working: bool = false,
    session_id: [64]u8 = undefined,
    session_len: u8 = 0,
    model: [64]u8 = undefined,
    model_len: u8 = 0,
    /// Claude mode id or Kiro `vibe`/`spec`.
    mode: [24]u8 = undefined,
    mode_len: u8 = 0,
    effort: [12]u8 = undefined,
    effort_len: u8 = 0,
    /// 0 to 1 when known.
    context: ?f64 = null,
    remote: bool = false,
    sub_agents: u32 = 0,
    needs_you: bool = false,

    pub fn sessionId(self: *const Reading) ?[]const u8 {
        return if (self.session_len == 0) null else self.session_id[0..self.session_len];
    }
    pub fn modelName(self: *const Reading) ?[]const u8 {
        return if (self.model_len == 0) null else self.model[0..self.model_len];
    }
    pub fn modeId(self: *const Reading) ?[]const u8 {
        return if (self.mode_len == 0) null else self.mode[0..self.mode_len];
    }
    pub fn effortName(self: *const Reading) ?[]const u8 {
        return if (self.effort_len == 0) null else self.effort[0..self.effort_len];
    }
    pub fn setSession(self: *Reading, s: []const u8) void {
        self.session_len = copyInto(&self.session_id, s);
    }
    pub fn setModel(self: *Reading, s: []const u8) void {
        self.model_len = copyInto(&self.model, s);
    }
    pub fn setMode(self: *Reading, s: []const u8) void {
        self.mode_len = copyInto(&self.mode, s);
    }
    pub fn setEffort(self: *Reading, s: []const u8) void {
        self.effort_len = copyInto(&self.effort, s);
    }
};

fn copyInto(dst: []u8, s: []const u8) u8 {
    const n = @min(dst.len, s.len);
    @memcpy(dst[0..n], s[0..n]);
    return @intCast(n);
}

/// A reading that failed to parse keeps the previous value: fields the new reading does not know are
/// carried over from `old` (Kore clears them; MeowTerm does not, so a half-written file cannot blank the bar).
pub fn carryOver(old: Reading, new: *Reading) void {
    if (new.session_len == 0) {
        new.session_id = old.session_id;
        new.session_len = old.session_len;
    }
    if (new.model_len == 0) {
        new.model = old.model;
        new.model_len = old.model_len;
    }
    if (new.mode_len == 0) {
        new.mode = old.mode;
        new.mode_len = old.mode_len;
    }
    if (new.effort_len == 0) {
        new.effort = old.effort;
        new.effort_len = old.effort_len;
    }
    if (new.context == null) new.context = old.context;
}

pub const Attach = struct { provider: Provider, pid: i64 };

/// Detection (Kore `ShellTab.swift:75-109`): a tab attaches to the foreground process when it is a CLI.
/// While attached, only that pid decides: another tool taking the foreground does not flip the tab. When the
/// pid is gone the tab reverts to a plain terminal.
pub fn nextAttach(current: ?Attach, fg_pid: i64, fg_provider: ?Provider, current_alive: bool) ?Attach {
    if (current) |c| {
        if (current_alive) return c;
    }
    if (fg_provider) |p| return .{ .provider = p, .pid = fg_pid };
    return null;
}

pub const Events = struct {
    /// A turn ended: working went true to false after `min_turn_s`.
    finished: bool = false,
    started: bool = false,
    needs_you: bool = false,
    /// The CLI exited.
    detached: bool = false,
};

/// A turn shorter than this does not alert: a blip between two tool calls is not a finish.
pub const min_turn_s: i64 = 3;

pub const Tab = struct {
    attach: ?Attach = null,
    reading: ?Reading = null,
    /// When the current turn began; 0 when idle.
    turn_since: i64 = 0,
    /// Idle after the first poll shows "Idle"; before it, nothing.
    polled: bool = false,
    /// Last time this tab was seen working (the awake grace uses it).
    last_working: i64 = 0,
    needs_alerted: bool = false,

    pub fn isWorking(self: *const Tab) bool {
        return if (self.reading) |r| r.working else false;
    }
};

/// Folds a new reading into the tab and says what happened.
pub fn step(tab: *Tab, new_in: ?Reading, now: i64) Events {
    var ev = Events{};
    const prev_working = tab.isWorking();
    if (new_in == null) {
        if (tab.reading != null) ev.detached = true;
        tab.reading = null;
        tab.turn_since = 0;
        tab.polled = false;
        tab.needs_alerted = false;
        return ev;
    }
    var new = new_in.?;
    if (tab.reading) |old| if (old.provider == new.provider) carryOver(old, &new);
    tab.reading = new;
    tab.polled = true;
    if (new.working) {
        tab.last_working = now;
        if (!prev_working) {
            tab.turn_since = now;
            ev.started = true;
        }
        tab.needs_alerted = false;
    } else {
        if (prev_working and tab.turn_since > 0 and now - tab.turn_since >= min_turn_s) ev.finished = true;
        if (prev_working) tab.turn_since = 0;
        // One approval alert per wait.
        if (new.needs_you and !tab.needs_alerted) {
            ev.needs_you = true;
            tab.needs_alerted = true;
        }
        if (!new.needs_you) tab.needs_alerted = false;
    }
    return ev;
}

/// Approval prompts on screen (inferred from Claude's dialog text; verify against a live session).
pub fn screenNeedsApproval(p: Provider, screen: []const u8) bool {
    var last: [8][]const u8 = undefined;
    var n: usize = 0;
    var it = std.mem.splitScalar(u8, screen, '\n');
    while (it.next()) |l| {
        if (std.mem.trim(u8, l, " \t\r").len == 0) continue;
        if (n == last.len) {
            std.mem.copyForwards([]const u8, last[0 .. last.len - 1], last[1..]);
            n -= 1;
        }
        last[n] = l;
        n += 1;
    }
    var yes = false;
    var ask = false;
    for (last[0..n]) |l| {
        switch (p) {
            .claude => {
                if (std.mem.indexOf(u8, l, "Do you want to") != null or std.mem.indexOf(u8, l, "Would you like to") != null) ask = true;
                if (std.mem.indexOf(u8, l, "1. Yes") != null) yes = true;
            },
            .kiro => {
                if (std.ascii.findIgnoreCase(l, "allow this") != null or std.ascii.findIgnoreCase(l, "trust") != null) ask = true;
                if (std.mem.indexOf(u8, l, "(y/n") != null or std.mem.indexOf(u8, l, "[y/n") != null) yes = true;
            },
        }
    }
    return ask and yes;
}

/// How many tabs hold a working agent (close tab, close window and quit ask about these).
pub fn workingCount(tabs: []const Tab) usize {
    var n: usize = 0;
    for (tabs) |t| if (t.isWorking()) {
        n += 1;
    };
    return n;
}

pub const AwakeMode = enum { off, agents, always, hour1, hour4 };

pub fn parseAwake(s: []const u8) ?AwakeMode {
    if (std.mem.eql(u8, s, "off")) return .off;
    if (std.mem.eql(u8, s, "agents")) return .agents;
    if (std.mem.eql(u8, s, "always")) return .always;
    if (std.mem.eql(u8, s, "1h")) return .hour1;
    if (std.mem.eql(u8, s, "4h")) return .hour4;
    return null;
}

pub fn awakeName(m: AwakeMode) []const u8 {
    return switch (m) {
        .off => "off",
        .agents => "agents",
        .always => "always",
        .hour1 => "1h",
        .hour4 => "4h",
    };
}

pub const grace_s: i64 = 120;
pub const battery_floor: u8 = 20;

pub const AwakeState = enum { holding, waiting, paused, off };

pub const AwakeInput = struct {
    mode: AwakeMode,
    working: usize,
    last_working: i64,
    now: i64,
    /// Epoch second a timed mode ends; 0 when none.
    timer_until: i64 = 0,
    battery_pct: ?u8 = null,
    on_battery: bool = false,
};

/// Stay Awake (Kore `StayAwake.swift`): holds while agents work and for two minutes after; always, or a
/// timer, hold regardless; below 20 percent on battery it pauses.
pub fn awake(i: AwakeInput) AwakeState {
    if (i.mode == .off) return .off;
    if (i.on_battery) if (i.battery_pct) |b| if (b < battery_floor) return .paused;
    return switch (i.mode) {
        .off => .off,
        .always => .holding,
        .hour1, .hour4 => if (i.timer_until > i.now) .holding else .off,
        .agents => if (i.working > 0 or (i.last_working > 0 and i.now - i.last_working < grace_s)) .holding else .waiting,
    };
}

pub fn timerEnd(m: AwakeMode, now: i64) i64 {
    return switch (m) {
        .hour1 => now + 3600,
        .hour4 => now + 4 * 3600,
        else => 0,
    };
}

/// Kore `StayAwake.left`: "2h 14m left", "1h left", "12m left", "1m left". Whole minutes, rounded up, at least 1.
pub fn timeLeft(buf: []u8, secs: i64) []const u8 {
    const m: i64 = @max(1, @divTrunc(@max(secs, 0) + 59, 60));
    if (m < 60) return std.fmt.bufPrint(buf, "{d}m left", .{m}) catch "";
    if (@mod(m, 60) == 0) return std.fmt.bufPrint(buf, "{d}h left", .{@divTrunc(m, 60)}) catch "";
    return std.fmt.bufPrint(buf, "{d}h {d}m left", .{ @divTrunc(m, 60), @mod(m, 60) }) catch "";
}

/// Kore `StayAwake.line`, the cup's tooltip. `timer_left` is the seconds a timed mode has left, `grace_left`
/// the seconds the two-minute hold after the last agent has left.
pub fn awakeLine(buf: []u8, s: AwakeState, mode: AwakeMode, working: usize, timer_left: i64, grace_left: i64, pct: ?u8) []const u8 {
    switch (s) {
        .off => return "Stay awake",
        .paused => return std.fmt.bufPrint(buf, "Paused · battery {d}%", .{pct orelse 0}) catch "Paused",
        .waiting => return "Awake while agents work",
        .holding => {},
    }
    switch (mode) {
        .always => return "Awake until turned off",
        .hour1, .hour4 => {
            var lb: [24]u8 = undefined;
            return std.fmt.bufPrint(buf, "Awake · {s}", .{timeLeft(&lb, timer_left)}) catch "Awake";
        },
        .off, .agents => {
            if (working > 0) return std.fmt.bufPrint(buf, "Keeping awake · {d} agent{s}", .{ working, if (working == 1) "" else "s" }) catch "Keeping awake";
            return std.fmt.bufPrint(buf, "Keeping awake · ends in {d}m", .{@max(1, @divTrunc(@max(grace_left, 0) + 59, 60))}) catch "Keeping awake";
        },
    }
}

test "the Stay Awake tooltip reads like Kore's" {
    var b: [64]u8 = undefined;
    try std.testing.expectEqualStrings("Stay awake", awakeLine(&b, .off, .off, 0, 0, 0, null));
    try std.testing.expectEqualStrings("Paused · battery 19%", awakeLine(&b, .paused, .always, 0, 0, 0, 19));
    try std.testing.expectEqualStrings("Awake while agents work", awakeLine(&b, .waiting, .agents, 0, 0, 0, null));
    try std.testing.expectEqualStrings("Awake until turned off", awakeLine(&b, .holding, .always, 0, 0, 0, null));
    try std.testing.expectEqualStrings("Awake · 2h 14m left", awakeLine(&b, .holding, .hour4, 0, 2 * 3600 + 14 * 60, 0, null));
    try std.testing.expectEqualStrings("Awake · 1h left", awakeLine(&b, .holding, .hour1, 0, 3600, 0, null));
    try std.testing.expectEqualStrings("Awake · 1m left", awakeLine(&b, .holding, .hour1, 0, 5, 0, null));
    try std.testing.expectEqualStrings("Keeping awake · 2 agents", awakeLine(&b, .holding, .agents, 2, 0, 0, null));
    try std.testing.expectEqualStrings("Keeping awake · 1 agent", awakeLine(&b, .holding, .agents, 1, 0, 0, null));
    try std.testing.expectEqualStrings("Keeping awake · ends in 2m", awakeLine(&b, .holding, .agents, 0, 0, 120, null));
}

/// The sidebar row's two lines: "Claude · model" and "folder · Working · 2 agents".
pub fn detailLines(buf1: []u8, buf2: []u8, folder: []const u8, tab: Tab) ?struct { a: []const u8, b: []const u8 } {
    const r = tab.reading orelse return null;
    const name = if (r.provider == .claude) "Claude" else "Kiro";
    const a = if (r.modelName()) |m| std.fmt.bufPrint(buf1, "{s} · {s}", .{ name, m }) catch name else name;
    const base = std.fs.path.basename(folder);
    const state: []const u8 = if (!tab.polled) "" else if (r.needs_you) "Needs you" else if (r.working) "Working" else "Idle";
    var w = std.Io.Writer.fixed(buf2);
    w.writeAll(if (base.len == 0) "/" else base) catch {};
    if (state.len > 0) w.print(" · {s}", .{state}) catch {};
    if (r.sub_agents > 0) w.print(" · {d} agent{s}", .{ r.sub_agents, if (r.sub_agents == 1) "" else "s" }) catch {};
    return .{ .a = a, .b = w.buffered() };
}

fn reading(p: Provider, working: bool) Reading {
    return .{ .provider = p, .working = working };
}

test "attach: the pid decides while it lives, then the foreground again" {
    const a = nextAttach(null, 10, .claude, false).?;
    try std.testing.expectEqual(@as(i64, 10), a.pid);
    // A tool taking the foreground does not flip the tab.
    try std.testing.expectEqual(@as(i64, 10), nextAttach(a, 99, null, true).?.pid);
    try std.testing.expectEqual(@as(i64, 10), nextAttach(a, 99, .kiro, true).?.pid);
    // The pid died: revert, or adopt the new CLI.
    try std.testing.expect(nextAttach(a, 99, null, false) == null);
    try std.testing.expectEqual(Provider.kiro, nextAttach(a, 99, .kiro, false).?.provider);
    try std.testing.expect(nextAttach(null, 5, null, false) == null);
}

test "a finished turn alerts once, a blip does not" {
    var t = Tab{};
    var ev = step(&t, reading(.claude, true), 100);
    try std.testing.expect(ev.started and !ev.finished);
    ev = step(&t, reading(.claude, true), 105);
    try std.testing.expect(!ev.started);
    ev = step(&t, reading(.claude, false), 110);
    try std.testing.expect(ev.finished);
    ev = step(&t, reading(.claude, false), 111);
    try std.testing.expect(!ev.finished);
    // A one second blip: no alert.
    _ = step(&t, reading(.claude, true), 200);
    ev = step(&t, reading(.claude, false), 201);
    try std.testing.expect(!ev.finished);
    // The CLI exits.
    ev = step(&t, null, 300);
    try std.testing.expect(ev.detached);
    try std.testing.expect(t.reading == null and !t.polled);
    ev = step(&t, null, 301);
    try std.testing.expect(!ev.detached);
}

test "needs-you alerts once per wait" {
    var t = Tab{};
    var r = reading(.claude, false);
    r.needs_you = true;
    var ev = step(&t, r, 10);
    try std.testing.expect(ev.needs_you);
    ev = step(&t, r, 11);
    try std.testing.expect(!ev.needs_you);
    r.needs_you = false;
    _ = step(&t, r, 12);
    r.needs_you = true;
    ev = step(&t, r, 13);
    try std.testing.expect(ev.needs_you);
}

test "a failed read keeps what was known" {
    var t = Tab{};
    var a = reading(.claude, true);
    a.setSession("sid-1");
    a.setModel("opus");
    a.setMode("plan");
    a.context = 0.4;
    _ = step(&t, a, 1);
    _ = step(&t, reading(.claude, true), 2);
    try std.testing.expectEqualStrings("sid-1", t.reading.?.sessionId().?);
    try std.testing.expectEqualStrings("opus", t.reading.?.modelName().?);
    try std.testing.expectEqualStrings("plan", t.reading.?.modeId().?);
    try std.testing.expectEqual(@as(?f64, 0.4), t.reading.?.context);
    // A different CLI in the tab starts clean.
    _ = step(&t, reading(.kiro, false), 3);
    try std.testing.expect(t.reading.?.modelName() == null);
}

test "approval prompts are recognised near the bottom of the screen" {
    try std.testing.expect(screenNeedsApproval(.claude, "Edit file\n Do you want to make this edit?\n ❯ 1. Yes\n 2. No\n"));
    try std.testing.expect(!screenNeedsApproval(.claude, "Do you want to know more?\n"));
    try std.testing.expect(!screenNeedsApproval(.claude, "plain output\n"));
    try std.testing.expect(screenNeedsApproval(.kiro, "Allow this action? [y/n/t]"));
    try std.testing.expect(!screenNeedsApproval(.kiro, "I trust you"));
}

test "working count and stay awake rules" {
    var a = Tab{};
    var b = Tab{};
    _ = step(&a, reading(.claude, true), 1);
    _ = step(&b, reading(.kiro, false), 1);
    try std.testing.expectEqual(@as(usize, 1), workingCount(&.{ a, b }));
    try std.testing.expectEqual(AwakeState.off, awake(.{ .mode = .off, .working = 3, .last_working = 0, .now = 10 }));
    try std.testing.expectEqual(AwakeState.holding, awake(.{ .mode = .agents, .working = 1, .last_working = 0, .now = 10 }));
    try std.testing.expectEqual(AwakeState.holding, awake(.{ .mode = .agents, .working = 0, .last_working = 100, .now = 200 }));
    try std.testing.expectEqual(AwakeState.waiting, awake(.{ .mode = .agents, .working = 0, .last_working = 100, .now = 221 }));
    try std.testing.expectEqual(AwakeState.waiting, awake(.{ .mode = .agents, .working = 0, .last_working = 0, .now = 1000 }));
    try std.testing.expectEqual(AwakeState.holding, awake(.{ .mode = .always, .working = 0, .last_working = 0, .now = 1 }));
    try std.testing.expectEqual(AwakeState.paused, awake(.{ .mode = .always, .working = 0, .last_working = 0, .now = 1, .on_battery = true, .battery_pct = 19 }));
    try std.testing.expectEqual(AwakeState.holding, awake(.{ .mode = .always, .working = 0, .last_working = 0, .now = 1, .on_battery = true, .battery_pct = 20 }));
    try std.testing.expectEqual(AwakeState.holding, awake(.{ .mode = .hour1, .working = 0, .last_working = 0, .now = 100, .timer_until = timerEnd(.hour1, 0) }));
    try std.testing.expectEqual(AwakeState.off, awake(.{ .mode = .hour1, .working = 0, .last_working = 0, .now = 4000, .timer_until = 3600 }));
    try std.testing.expectEqual(@as(i64, 14400), timerEnd(.hour4, 0));
    try std.testing.expectEqual(AwakeMode.hour4, parseAwake("4h").?);
    try std.testing.expect(parseAwake("2h") == null);
    try std.testing.expectEqualStrings("agents", awakeName(.agents));
}

test "sidebar detail lines" {
    var b1: [96]u8 = undefined;
    var b2: [96]u8 = undefined;
    var t = Tab{};
    try std.testing.expect(detailLines(&b1, &b2, "/w/app", t) == null);
    var r = reading(.claude, true);
    r.setModel("opus");
    r.sub_agents = 2;
    _ = step(&t, r, 1);
    const l = detailLines(&b1, &b2, "/w/app", t).?;
    try std.testing.expectEqualStrings("Claude · opus", l.a);
    try std.testing.expectEqualStrings("app · Working · 2 agents", l.b);
    var idle = reading(.kiro, false);
    idle.sub_agents = 1;
    var t2 = Tab{};
    _ = step(&t2, idle, 1);
    const l2 = detailLines(&b1, &b2, "/w/x", t2).?;
    try std.testing.expectEqualStrings("Kiro", l2.a);
    try std.testing.expectEqualStrings("x · Idle · 1 agent", l2.b);
}
