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
    /// Tokens in the context and the window they count against, when the CLI's files say.
    ctx_used: u64 = 0,
    ctx_window: u64 = 0,
    /// The tool the agent ran last, as "Edit view.zig".
    last_action: [48]u8 = undefined,
    last_action_len: u8 = 0,

    pub fn lastAction(self: *const Reading) ?[]const u8 {
        return if (self.last_action_len == 0) null else self.last_action[0..self.last_action_len];
    }
    pub fn setLastAction(self: *Reading, s: []const u8) void {
        self.last_action_len = copyInto(&self.last_action, s);
    }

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
/// carried over from `old`.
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
    if (new.context == null) {
        new.context = old.context;
        new.ctx_used = old.ctx_used;
        new.ctx_window = old.ctx_window;
    }
    if (new.last_action_len == 0) {
        new.last_action = old.last_action;
        new.last_action_len = old.last_action_len;
    }
}

/// The one threshold rule for every meter: amber from 70 percent, red from 85.
pub const meter_warn: f64 = 0.70;
pub const ctx_danger: f64 = 0.85;
pub const MeterLevel = enum { ok, warn, danger };

pub fn meterLevel(frac: f64) MeterLevel {
    return if (frac >= ctx_danger) .danger else if (frac >= meter_warn) .warn else .ok;
}

pub const Attach = struct { provider: Provider, pid: i64 };

/// Detection: a tab attaches to the foreground process when it is a CLI.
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
    /// When the agent last stopped working (or was first seen idle); 0 while it works.
    idle_since: i64 = 0,
    /// When it began to wait for the person; 0 when it does not.
    needs_since: i64 = 0,
    /// When the last turn ended (a turn of `min_turn_s` or more); 0 until one ends. The inbox's Done group reads it.
    finished_at: i64 = 0,
    /// How long that turn took, in seconds.
    turn_secs: i64 = 0,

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
        tab.idle_since = 0;
        tab.needs_since = 0;
        tab.finished_at = 0;
        return ev;
    }
    var new = new_in.?;
    if (tab.reading) |old| if (old.provider == new.provider) carryOver(old, &new);
    tab.reading = new;
    tab.polled = true;
    if (new.working) {
        tab.idle_since = 0;
        tab.needs_since = 0;
        tab.last_working = now;
        if (!prev_working) {
            tab.turn_since = now;
            tab.finished_at = 0;
            ev.started = true;
        }
        tab.needs_alerted = false;
    } else {
        if (prev_working and tab.turn_since > 0 and now - tab.turn_since >= min_turn_s) {
            ev.finished = true;
            tab.finished_at = now;
            tab.turn_secs = now - tab.turn_since;
        }
        if (prev_working) tab.turn_since = 0;
        if (prev_working or tab.idle_since == 0) tab.idle_since = now;
        if (!new.needs_you) tab.needs_since = 0 else if (tab.needs_since == 0) tab.needs_since = now;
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
            // Codex shows its approval prompt only on screen and writes nothing for it to the rollout file, so
            // "needs you" is not claimed for Codex.
            .codex => {},
            .kiro => {
                if (std.ascii.findIgnoreCase(l, "allow this") != null or std.ascii.findIgnoreCase(l, "trust") != null) ask = true;
                if (std.mem.indexOf(u8, l, "(y/n") != null or std.mem.indexOf(u8, l, "[y/n") != null) yes = true;
            },
        }
    }
    return ask and yes;
}

/// The question an agent asks on its screen, short enough for one line: "Do you want to make this edit to a.go?" gives
/// "Make this edit to a.go?". The last line that ends with a question mark, "" when there is none.
pub fn questionOf(screen: []const u8, buf: []u8) []const u8 {
    var found: []const u8 = "";
    var it = std.mem.splitScalar(u8, screen, '\n');
    while (it.next()) |l| {
        // Kiro and some of Claude's dialogs stand in a frame.
        const t = std.mem.trim(u8, l, " \t\r\u{2502}\u{2503}|");
        const q = std.mem.indexOfScalar(u8, t, '?') orelse continue;
        const tail = std.mem.trim(u8, t[q + 1 ..], " ");
        // "Allow this action? (y/n)" asks too; a question mark inside a sentence or an address does not.
        if (q > 3 and (tail.len == 0 or tail[0] == '(' or tail[0] == '[')) found = t[0 .. q + 1];
    }
    for ([_][]const u8{ "Do you want to ", "Would you like to " }) |p| if (std.mem.startsWith(u8, found, p)) {
        found = found[p.len..];
    };
    var n = @min(found.len, buf.len);
    while (n > 0 and n < found.len and found[n] & 0xC0 == 0x80) n -= 1;
    @memcpy(buf[0..n], found[0..n]);
    if (n > 0) buf[0] = std.ascii.toUpper(buf[0]);
    return buf[0..n];
}

test questionOf {
    var b: [60]u8 = undefined;
    try std.testing.expectEqualStrings("Make this edit to a.go?", questionOf("Read a.go?x=1\n Do you want to make this edit to a.go?\n 1. Yes\n 2. No\n", &b));
    try std.testing.expectEqualStrings("Allow this action?", questionOf("\u{2502} Allow this action? [y/n/t] \u{2502}\n", &b));
    try std.testing.expectEqualStrings("", questionOf("Done.\n> \n", &b));
    var small: [6]u8 = undefined;
    try std.testing.expectEqualStrings("Run it", questionOf("Would you like to run it now?", &small));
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

/// Stay Awake: holds while agents work and for two minutes after; always, or a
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

/// the reference design `StayAwake.left`: "2h 14m left", "1h left", "12m left", "1m left". Whole minutes, rounded up, at least 1.
pub fn timeLeft(buf: []u8, secs: i64) []const u8 {
    const m: i64 = @max(1, @divTrunc(@max(secs, 0) + 59, 60));
    if (m < 60) return std.fmt.bufPrint(buf, "{d}m left", .{m}) catch "";
    if (@mod(m, 60) == 0) return std.fmt.bufPrint(buf, "{d}h left", .{@divTrunc(m, 60)}) catch "";
    return std.fmt.bufPrint(buf, "{d}h {d}m left", .{ @divTrunc(m, 60), @mod(m, 60) }) catch "";
}

/// the reference design `StayAwake.line`, the cup's tooltip. `timer_left` is the seconds a timed mode has left, `grace_left`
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

test "the Stay Awake tooltip reads like the reference design's" {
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

/// Stay Awake with the lid closed: `pmset -a disablesleep 1` turns sleep off for the whole Mac, lid shut included,
/// until `disablesleep 0`. It needs root, so it runs through the system's administrator password prompt.
pub fn lidClosedCmd(on: bool) [:0]const u8 {
    return if (on)
        "/usr/bin/osascript -e 'do shell script \"/usr/bin/pmset -a disablesleep 1\" with administrator privileges' 2>&1"
    else
        "/usr/bin/osascript -e 'do shell script \"/usr/bin/pmset -a disablesleep 0\" with administrator privileges' 2>&1";
}

test "the lid-closed command turns sleep off and back on as admin" {
    try std.testing.expect(std.mem.indexOf(u8, lidClosedCmd(true), "pmset -a disablesleep 1\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, lidClosedCmd(false), "pmset -a disablesleep 0\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, lidClosedCmd(true), "with administrator privileges") != null);
}

/// What an agent row says about the agent: waiting for the person, working, or idle.
pub const RowState = enum { needs_you, working, idle, unknown };

pub fn rowState(tab: Tab) RowState {
    const r = tab.reading orelse return .unknown;
    if (!tab.polled) return .unknown;
    return if (r.needs_you) .needs_you else if (r.working) .working else .idle;
}

/// Seconds the row's state has lasted, for the elapsed time: the turn, the wait, or the idle time.
pub fn stateSecs(tab: Tab, now: i64) i64 {
    const since = switch (rowState(tab)) {
        .working => tab.turn_since,
        .needs_you => tab.needs_since,
        .idle => tab.idle_since,
        .unknown => 0,
    };
    return if (since > 0) @max(0, now - since) else 0;
}

/// "45s", "4m", "3h", "2d": one unit, rounded down, the way a row has room for.
pub fn elapsedText(buf: []u8, secs: i64) []const u8 {
    const s = @max(secs, 0);
    if (s < 60) return std.fmt.bufPrint(buf, "{d}s", .{s}) catch "";
    if (s < 3600) return std.fmt.bufPrint(buf, "{d}m", .{@divTrunc(s, 60)}) catch "";
    if (s < 86400) return std.fmt.bufPrint(buf, "{d}h", .{@divTrunc(s, 3600)}) catch "";
    return std.fmt.bufPrint(buf, "{d}d", .{@divTrunc(s, 86400)}) catch "";
}

pub fn rowStateName(s: RowState) []const u8 {
    return switch (s) {
        .needs_you => "Needs you",
        .working => "Working",
        .idle => "Idle",
        .unknown => "",
    };
}

/// The idle time after which a row is dimmed: the `agent-idle-dim` value in seconds, 0 for "off" or a bad value.
pub fn idleDimSecs(setting: []const u8) i64 {
    if (setting.len < 2 or setting[setting.len - 1] != 'h') return 0;
    const h = std.fmt.parseInt(i64, setting[0 .. setting.len - 1], 10) catch return 0;
    return if (h > 0) h * 3600 else 0;
}

/// An idle agent that has been idle at least `limit_s` (0 never dims).
pub fn idleLong(tab: Tab, now: i64, limit_s: i64) bool {
    if (limit_s <= 0 or rowState(tab) != .idle) return false;
    return stateSecs(tab, now) >= limit_s;
}

pub fn nameOf(p: Provider) []const u8 {
    return switch (p) {
        .claude => "Claude",
        .kiro => "Kiro",
        .codex => "Codex",
    };
}

/// The sidebar row's two lines. `a` is "Claude · model" (tooltip and VoiceOver). `b` is the row's second line:
/// "Working · 4m · Edit view.zig", "Needs you · 2m · api" or "Idle · 18m · docs", then " · 2 agents" for sub-agents.
/// While the agent works the last tool replaces the folder; with no tool known the folder stays.
pub fn detailLines(buf1: []u8, buf2: []u8, folder: []const u8, tab: Tab, now: i64) ?struct { a: []const u8, b: []const u8 } {
    const r = tab.reading orelse return null;
    const name = nameOf(r.provider);
    const a = if (r.modelName()) |m| std.fmt.bufPrint(buf1, "{s} · {s}", .{ name, m }) catch name else name;
    const base = std.fs.path.basename(folder);
    const state = rowState(tab);
    var w = std.Io.Writer.fixed(buf2);
    var first = true;
    if (state != .unknown) {
        w.writeAll(rowStateName(state)) catch {};
        first = false;
        const secs = stateSecs(tab, now);
        if (secs > 0 or state == .working) {
            var eb: [12]u8 = undefined;
            w.print(" · {s}", .{elapsedText(&eb, secs)}) catch {};
        }
    }
    const third: []const u8 = if (state == .working) (r.lastAction() orelse (if (base.len == 0) "/" else base)) else (if (base.len == 0) "/" else base);
    w.print("{s}{s}", .{ if (first) "" else " · ", third }) catch {};
    if (r.sub_agents > 0) w.print(" · {d} agent{s}", .{ r.sub_agents, if (r.sub_agents == 1) "" else "s" }) catch {};
    return .{ .a = a, .b = w.buffered() };
}

/// The index of the smallest positive value: the agent that has waited longest. Null when none waits.
pub fn oldestWaiting(since: []const i64) ?usize {
    var best: ?usize = null;
    for (since, 0..) |t, i| {
        if (t <= 0) continue;
        if (best == null or t < since[best.?]) best = i;
    }
    return best;
}

/// An idle agent with no command running has nothing to lose: closing its tab needs no question.
pub fn closeNeedsAsk(state: RowState) bool {
    return state == .working or state == .needs_you;
}

fn reading(p: Provider, working: bool) Reading {
    return .{ .provider = p, .working = working };
}

test "meter levels share one rule" {
    try std.testing.expectEqual(MeterLevel.ok, meterLevel(0.69));
    try std.testing.expectEqual(MeterLevel.warn, meterLevel(0.70));
    try std.testing.expectEqual(MeterLevel.warn, meterLevel(0.849));
    try std.testing.expectEqual(MeterLevel.danger, meterLevel(0.85));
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
    try std.testing.expect(detailLines(&b1, &b2, "/w/app", t, 100) == null);
    var r = reading(.claude, true);
    r.setModel("opus");
    r.sub_agents = 2;
    _ = step(&t, r, 1);
    var l = detailLines(&b1, &b2, "/w/app", t, 241).?;
    try std.testing.expectEqualStrings("Claude · opus", l.a);
    // No tool known yet: the folder stays.
    try std.testing.expectEqualStrings("Working · 4m · app · 2 agents", l.b);
    r.setLastAction("Edit view.zig");
    _ = step(&t, r, 2);
    l = detailLines(&b1, &b2, "/w/app", t, 241).?;
    try std.testing.expectEqualStrings("Working · 4m · Edit view.zig · 2 agents", l.b);
    var idle = reading(.kiro, false);
    idle.sub_agents = 1;
    var t2 = Tab{};
    _ = step(&t2, idle, 1000);
    const l2 = detailLines(&b1, &b2, "/w/x", t2, 1000 + 18 * 60).?;
    try std.testing.expectEqualStrings("Kiro", l2.a);
    try std.testing.expectEqualStrings("Idle · 18m · x · 1 agent", l2.b);
}

test "elapsed time, idle clock and dimming" {
    var b: [12]u8 = undefined;
    try std.testing.expectEqualStrings("45s", elapsedText(&b, 45));
    try std.testing.expectEqualStrings("4m", elapsedText(&b, 4 * 60 + 59));
    try std.testing.expectEqualStrings("9h", elapsedText(&b, 9 * 3600 + 5));
    try std.testing.expectEqualStrings("3d", elapsedText(&b, 3 * 86400));
    try std.testing.expectEqual(@as(i64, 7200), idleDimSecs("2h"));
    try std.testing.expectEqual(@as(i64, 0), idleDimSecs("off"));
    try std.testing.expectEqual(@as(i64, 0), idleDimSecs("0h"));
    var t = Tab{};
    _ = step(&t, reading(.claude, true), 100);
    try std.testing.expectEqual(@as(i64, 0), t.idle_since);
    _ = step(&t, reading(.claude, false), 200);
    try std.testing.expectEqual(@as(i64, 200), t.idle_since);
    // Another idle poll keeps the first time.
    _ = step(&t, reading(.claude, false), 260);
    try std.testing.expectEqual(@as(i64, 200), t.idle_since);
    try std.testing.expect(!idleLong(t, 200 + 7199, 7200));
    try std.testing.expect(idleLong(t, 200 + 7200, 7200));
    try std.testing.expect(!idleLong(t, 200 + 99999, 0));
    // Working again resets the clock; a working agent never dims.
    _ = step(&t, reading(.claude, true), 300);
    try std.testing.expect(!idleLong(t, 300 + 99999, 7200));
}

test "needs-you clock and the oldest wait" {
    var t = Tab{};
    var r = reading(.claude, false);
    r.needs_you = true;
    _ = step(&t, r, 50);
    _ = step(&t, r, 80);
    try std.testing.expectEqual(@as(i64, 50), t.needs_since);
    try std.testing.expectEqual(RowState.needs_you, rowState(t));
    try std.testing.expectEqual(@as(i64, 30), stateSecs(t, 80));
    r.needs_you = false;
    _ = step(&t, r, 90);
    try std.testing.expectEqual(@as(i64, 0), t.needs_since);
    try std.testing.expectEqual(@as(?usize, 1), oldestWaiting(&.{ 0, 40, 70 }));
    try std.testing.expectEqual(@as(?usize, null), oldestWaiting(&.{ 0, 0 }));
}

test "a finished turn is stamped and a new turn clears it" {
    var t = Tab{};
    _ = step(&t, reading(.claude, true), 100);
    _ = step(&t, reading(.claude, false), 110);
    try std.testing.expectEqual(@as(i64, 110), t.finished_at);
    _ = step(&t, reading(.claude, true), 120);
    try std.testing.expectEqual(@as(i64, 0), t.finished_at);
    // A blip shorter than min_turn_s is no finish.
    _ = step(&t, reading(.claude, false), 121);
    try std.testing.expectEqual(@as(i64, 0), t.finished_at);
}

test "only a working or waiting agent asks before it closes" {
    try std.testing.expect(closeNeedsAsk(.working) and closeNeedsAsk(.needs_you));
    try std.testing.expect(!closeNeedsAsk(.idle) and !closeNeedsAsk(.unknown));
}
