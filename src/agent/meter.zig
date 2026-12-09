//! Plan usage for the three agents, in one shape: up to three limit windows, each with a label, a percent used and
//! a reset time. Pure: parsers take the text a helper process printed, nothing here starts a process.
//!
//! Where each reading comes from (docs/agents-usage-study.md):
//!  - Claude: the control protocol of a short `claude -p` (usage.zig), mapped in `fromClaude`.
//!  - Codex: `codex app-server` over stdio, JSON-RPC `initialize`, `initialized`, `account/rateLimits/read`
//!    (`parseCodex`). Codex keeps and refreshes its own sign-in; MeowTerm never reads auth.json or a token.
//!  - Kiro: `kiro-cli chat --agent-engine v2 --no-interactive /usage`, read leniently (`parseKiro`). One monthly
//!    credit window. The text is not a contract, so a miss is "unavailable", never zero.
const std = @import("std");
const usage = @import("usage.zig");
const files = @import("session_files.zig");

pub const Provider = files.Provider;

pub const Win = struct {
    buf: [32]u8 = undefined,
    len: u8 = 0,
    /// Percent used, 0 to 100 (not clamped: a limit can read past 100).
    used: f64 = 0,
    /// Epoch seconds, 0 when unknown.
    resets_at: i64 = 0,

    pub fn text(self: *const Win) []const u8 {
        return self.buf[0..self.len];
    }

    pub fn setLabel(self: *Win, s: []const u8) void {
        const n = @min(s.len, self.buf.len);
        @memcpy(self.buf[0..n], s[0..n]);
        self.len = @intCast(n);
    }
};

pub const Reading = struct {
    wins: [8]Win = @splat(.{}),
    n: u8 = 0,
    /// The agent answered that nobody is signed in.
    signed_out: bool = false,
    /// The plan the answer itself named ("Codex Pro", "Kiro Power"); empty when it named none. Never guessed.
    plan: [24]u8 = undefined,
    plan_len: u8 = 0,

    pub fn planText(self: *const Reading) []const u8 {
        return self.plan[0..self.plan_len];
    }

    pub fn setPlan(self: *Reading, s: []const u8) void {
        const n = @min(s.len, self.plan.len);
        @memcpy(self.plan[0..n], s[0..n]);
        self.plan_len = @intCast(n);
    }

    pub fn add(self: *Reading, label: []const u8, used: f64, resets_at: i64) void {
        if (self.n >= self.wins.len) return;
        self.wins[self.n] = .{ .used = used, .resets_at = resets_at };
        self.wins[self.n].setLabel(label);
        self.n += 1;
    }

    pub fn list(self: *const Reading) []const Win {
        return self.wins[0..self.n];
    }

    /// The ring's number: the most used window, as a fraction. Null when there is no window.
    pub fn main(self: *const Reading) ?f64 {
        if (self.n == 0) return null;
        var m: f64 = 0;
        for (self.list()) |w| m = @max(m, w.used);
        return std.math.clamp(m / 100.0, 0.0, 1.0);
    }
};

/// "Resets in 3h 34m" under a day, "Resets in 4 Days 13h (Dec 11)" from a day on (`date` empty: no brackets),
/// "Resets soon" under a minute, empty when the window gave no time.
pub fn resetIn(buf: []u8, resets_at: i64, now: i64, date: []const u8) []const u8 {
    if (resets_at <= 0) return "";
    const left = resets_at - now;
    if (left < 60) return "Resets soon";
    const mins = @divFloor(left, 60);
    const hours = @divFloor(mins, 60);
    const out = if (hours < 24)
        std.fmt.bufPrint(buf, "Resets in {d}h {d}m", .{ hours, @mod(mins, 60) })
    else if (date.len > 0)
        std.fmt.bufPrint(buf, "Resets in {d} Days {d}h ({s})", .{ @divFloor(hours, 24), @mod(hours, 24), date })
    else
        std.fmt.bufPrint(buf, "Resets in {d} Days {d}h", .{ @divFloor(hours, 24), @mod(hours, 24) });
    return out catch "";
}

/// Ring colour steps: teal below 70 percent, amber from 70, red from 90.
pub const Level = enum { ok, warn, danger };

pub fn level(frac: f64) Level {
    if (frac >= 0.9) return .danger;
    if (frac >= 0.7) return .warn;
    return .ok;
}

pub fn fromClaude(r: usage.Reading) Reading {
    var out = Reading{ .signed_out = r.signed_out };
    if (r.five_hour) |p| out.add("Current session", p, r.five_hour_resets);
    if (r.week) |p| out.add("All models", p, r.week_resets);
    for (r.extra[0..r.extra_n]) |*e| {
        var lb: [32]u8 = undefined;
        out.add(claudeLabel(&lb, e.name()), e.used, e.resets_at);
    }
    return out;
}

/// "seven_day_opus" reads "Opus", "seven_day_omelette" reads "Omelette", other keys "Some key".
pub fn claudeLabel(buf: []u8, key: []const u8) []const u8 {
    var k = key;
    if (std.mem.startsWith(u8, k, "seven_day_")) k = k["seven_day_".len..];
    if (k.len == 0) return "Limit";
    const n = @min(k.len, buf.len);
    for (k[0..n], 0..) |c, i| buf[i] = if (c == '_') ' ' else c;
    if (buf[0] >= 'a' and buf[0] <= 'z') buf[0] -= 32;
    return buf[0..n];
}

// Codex

/// The words for the plan ids the app-server schema lists (`PlanType`), "Codex Pro" and so on. Null for `unknown` and for
/// an id this build does not know: the card then shows no plan rather than a guess.
pub fn codexPlanName(id: []const u8) ?[]const u8 {
    const table = [_]struct { id: []const u8, name: []const u8 }{
        .{ .id = "free", .name = "Codex Free" },
        .{ .id = "go", .name = "Codex Go" },
        .{ .id = "plus", .name = "Codex Plus" },
        .{ .id = "pro", .name = "Codex Pro" },
        .{ .id = "prolite", .name = "Codex Pro Lite" },
        .{ .id = "promax", .name = "Codex Pro Max" },
        .{ .id = "team", .name = "Codex Team" },
        .{ .id = "business", .name = "Codex Business" },
        .{ .id = "enterprise", .name = "Codex Enterprise" },
        .{ .id = "edu", .name = "Codex Edu" },
    };
    for (table) |e| if (std.mem.eql(u8, e.id, id)) return e.name;
    return null;
}

/// The three lines sent to `codex app-server`: the handshake and the rate-limit read (`id` 2 is the one we wait for).
pub const codex_request_file =
    "{\"id\":1,\"method\":\"initialize\",\"params\":{\"clientInfo\":{\"name\":\"meowterm\",\"title\":\"MeowTerm\",\"version\":\"1\"}}}\n" ++
    "{\"method\":\"initialized\"}\n" ++
    "{\"id\":2,\"method\":\"account/rateLimits/read\"}\n";

/// Sends the request file, keeps stdin open until the `id` 2 answer is in `$2` (20 seconds at most), then lets it close.
pub const codex_script =
    "#!/bin/sh\n: > \"$2\"\n" ++
    "(cat \"$1\"; i=0; while [ $i -lt 40 ]; do grep -q '\"id\":2' \"$2\" 2>/dev/null && break; sleep 0.5; i=$((i+1)); done) " ++
    "| codex app-server 2>/dev/null | tee \"$2\"\n";

/// Kiro: `/usage` of the v2 engine, headless, from a neutral folder (the v3 engine would send `/usage` to the model and
/// spend credits). Both streams are kept: some builds print the card to stderr.
pub const kiro_script =
    "#!/bin/sh\ncd \"$(dirname \"$2\")\" || exit 1\n: > \"$2\"\n" ++
    "kiro-cli chat --agent-engine v2 --no-interactive /usage < /dev/null 2>&1 | tee \"$2\"\n";

fn intOf(v: ?std.json.Value) ?i64 {
    const x = v orelse return null;
    return switch (x) {
        .integer => |i| i,
        .float => |f| @intFromFloat(f),
        else => null,
    };
}

/// "5-hour", "Weekly", "Monthly", else "12 h" or "3 d", from a window's length in minutes.
pub fn windowLabel(buf: []u8, mins: ?i64) []const u8 {
    const m = mins orelse return "Limit";
    if (m == 300) return "5-hour";
    if (m == 10080) return "Weekly";
    if (m >= 40320 and m <= 44640) return "Monthly";
    if (m <= 0) return "Limit";
    if (@mod(m, 1440) == 0) return std.fmt.bufPrint(buf, "{d}-day", .{@divExact(m, 1440)}) catch "Limit";
    if (@mod(m, 60) == 0) return std.fmt.bufPrint(buf, "{d}-hour", .{@divExact(m, 60)}) catch "Limit";
    return std.fmt.bufPrint(buf, "{d}-minute", .{m}) catch "Limit";
}

fn addCodexWindow(out: *Reading, w: ?std.json.Value) void {
    const v = w orelse return;
    if (v != .object) return;
    const used = intOf(v.object.get("usedPercent")) orelse return;
    var lb: [24]u8 = undefined;
    out.add(windowLabel(&lb, intOf(v.object.get("windowDurationMins"))), @floatFromInt(used), intOf(v.object.get("resetsAt")) orelse 0);
}

fn addCodexExtra(out: *Reading, name: []const u8, w: ?std.json.Value) void {
    const v = w orelse return;
    if (v != .object) return;
    const used = intOf(v.object.get("usedPercent")) orelse return;
    var lb: [16]u8 = undefined;
    const wl = windowLabel(&lb, intOf(v.object.get("windowDurationMins")));
    var nb: [32]u8 = undefined;
    const label = std.fmt.bufPrint(&nb, "{s} {s}", .{ name[0..@min(name.len, 14)], wl }) catch name;
    out.add(label, @floatFromInt(used), intOf(v.object.get("resetsAt")) orelse 0);
}

/// The `id` 2 answer in the app-server's output. `result.rateLimits` has `primary` and `secondary` windows
/// `{usedPercent, windowDurationMins, resetsAt}` (checked against `codex app-server generate-json-schema`, codex-cli 0.166.0;
/// not against a live answer, Codex was signed out). An `error` answer means signed out. Null: no answer yet.
pub fn parseCodex(gpa: std.mem.Allocator, output: []const u8) ?Reading {
    var it = std.mem.splitScalar(u8, output, '\n');
    while (it.next()) |line| {
        if (std.mem.indexOf(u8, line, "\"id\":2") == null and std.mem.indexOf(u8, line, "\"id\": 2") == null) continue;
        const parsed = std.json.parseFromSlice(std.json.Value, gpa, line, .{}) catch continue;
        defer parsed.deinit();
        const root = switch (parsed.value) {
            .object => |o| o,
            else => continue,
        };
        if (root.get("error") != null) return .{ .signed_out = true };
        const result = switch (root.get("result") orelse continue) {
            .object => |o| o,
            else => continue,
        };
        var out = Reading{};
        const rl = result.get("rateLimits") orelse return out;
        if (rl != .object) return out;
        // The snapshot carries the plan of the signed-in account; no file is read for it.
        if (rl.object.get("planType")) |pt| if (pt == .string) if (codexPlanName(pt.string)) |nm| out.setPlan(nm);
        addCodexWindow(&out, rl.object.get("primary"));
        addCodexWindow(&out, rl.object.get("secondary"));
        // Extra limits (per-model buckets): every other entry of rateLimitsByLimitId, its windows named after it.
        const own = if (rl.object.get("limitId")) |v| (if (v == .string) v.string else "") else "";
        if (result.get("rateLimitsByLimitId")) |by| if (by == .object) {
            var bi = by.object.iterator();
            while (bi.next()) |kv| {
                if (std.mem.eql(u8, kv.key_ptr.*, own) or kv.value_ptr.* != .object) continue;
                const nm = if (kv.value_ptr.object.get("limitName")) |v| (if (v == .string) v.string else kv.key_ptr.*) else kv.key_ptr.*;
                addCodexExtra(&out, nm, kv.value_ptr.object.get("primary"));
                addCodexExtra(&out, nm, kv.value_ptr.object.get("secondary"));
            }
        };
        return out;
    }
    return null;
}

// Kiro

/// Removes ANSI escape sequences (`ESC [ ... letter`) so the card reads as plain text. Writes into `out`.
pub fn stripAnsi(out: []u8, text: []const u8) []const u8 {
    var n: usize = 0;
    var i: usize = 0;
    while (i < text.len and n < out.len) : (i += 1) {
        if (text[i] == 0x1b) {
            if (i + 1 < text.len and text[i + 1] == '[') {
                i += 2;
                while (i < text.len and !std.ascii.isAlphabetic(text[i])) i += 1;
            }
            continue;
        }
        out[n] = text[i];
        n += 1;
    }
    return out[0..n];
}

fn numberBefore(text: []const u8, end: usize) ?f64 {
    var s = end;
    while (s > 0 and (std.ascii.isDigit(text[s - 1]) or text[s - 1] == '.')) s -= 1;
    if (s == end) return null;
    return std.fmt.parseFloat(f64, text[s..end]) catch null;
}

fn numberAfter(text: []const u8, start: usize) ?f64 {
    var s = start;
    while (s < text.len and (text[s] == ' ' or text[s] == ':' or text[s] == '\t')) s += 1;
    var e = s;
    while (e < text.len and (std.ascii.isDigit(text[e]) or text[e] == '.' or text[e] == ',')) e += 1;
    if (e == s) return null;
    var tmp: [32]u8 = undefined;
    var n: usize = 0;
    for (text[s..e]) |ch| if (ch != ',' and n < tmp.len) {
        tmp[n] = ch;
        n += 1;
    };
    return std.fmt.parseFloat(f64, tmp[0..n]) catch null;
}

/// Days since 1970-01-01 of a civil date (proleptic Gregorian).
fn daysFromCivil(y_in: i64, m: i64, d: i64) i64 {
    const y = if (m <= 2) y_in - 1 else y_in;
    const era = @divFloor(y, 400);
    const yoe = y - era * 400;
    const mp = @mod(m + 9, 12);
    const doy = @divFloor(153 * mp + 2, 5) + d - 1;
    const doe = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;
    return era * 146097 + doe - 719468;
}

/// "resets on 2026-01-01" or "resets on 1/1" (year taken from `now`, next year when that date is already past).
fn resetOf(text: []const u8, now: i64) i64 {
    const key = std.ascii.findIgnoreCase(text, "resets on") orelse std.ascii.findIgnoreCase(text, "reset on") orelse return 0;
    var i = key + "resets on".len;
    while (i < text.len and (text[i] == ' ' or text[i] == ':')) i += 1;
    const rest = text[@min(i, text.len)..];
    var parts: [3]i64 = undefined;
    var np: usize = 0;
    var j: usize = 0;
    var seps: u8 = 0;
    var first_sep: u8 = 0;
    while (j < rest.len and np < 3) {
        var e = j;
        while (e < rest.len and std.ascii.isDigit(rest[e])) e += 1;
        if (e == j) break;
        parts[np] = std.fmt.parseInt(i64, rest[j..e], 10) catch return 0;
        np += 1;
        if (e < rest.len and (rest[e] == '-' or rest[e] == '/')) {
            if (np == 1) first_sep = rest[e];
            seps += 1;
            j = e + 1;
        } else break;
    }
    if (np == 3 and first_sep == '-' and parts[0] > 1999) return daysFromCivil(parts[0], parts[1], parts[2]) * 86400;
    if (np == 2) {
        const days_now = @divFloor(now, 86400);
        // Civil year of `now`: walk from the guess until the date is not after it.
        var year: i64 = 1970 + @divFloor(days_now, 365);
        while (daysFromCivil(year + 1, 1, 1) <= days_now) year += 1;
        while (daysFromCivil(year, 1, 1) > days_now) year -= 1;
        var t = daysFromCivil(year, parts[0], parts[1]) * 86400;
        if (t < now) t = daysFromCivil(year + 1, parts[0], parts[1]) * 86400;
        return t;
    }
    return 0;
}

/// Reads the card `/usage` prints. One window, "Credits": the first percent on the screen, else
/// `Credits used: N` against a total (`of M`, `/ M`). Null when neither is found (the meter says unavailable).
pub fn parseKiro(text_in: []const u8, now: i64) ?Reading {
    var buf: [16 * 1024]u8 = undefined;
    const text = stripAnsi(&buf, text_in[0..@min(text_in.len, buf.len)]);
    var pct: ?f64 = null;
    if (std.mem.indexOfScalar(u8, text, '%')) |p| pct = numberBefore(text, p);
    if (pct == null) {
        if (std.ascii.findIgnoreCase(text, "credits used")) |k| {
            const used = numberAfter(text, k + "credits used".len);
            const after = text[@min(k + "credits used".len, text.len)..];
            const line_end = std.mem.indexOfScalar(u8, after, '\n') orelse after.len;
            const line = after[0..line_end];
            var total: ?f64 = null;
            if (std.ascii.findIgnoreCase(line, " of ")) |o| total = numberAfter(line, o + 4);
            if (total == null) if (std.mem.indexOfScalar(u8, line, '/')) |o| {
                total = numberAfter(line, o + 1);
            };
            if (used != null and total != null and total.? > 0) pct = used.? / total.? * 100.0;
        }
    }
    const p = pct orelse return null;
    if (p < 0 or p > 1000) return null;
    var out = Reading{};
    out.add("Credits", p, resetOf(text, now));
    if (kiroPlan(text)) |pl| out.setPlan(pl.slice());
    return out;
}

const PlanBuf = struct {
    b: [24]u8 = undefined,
    n: usize = 0,
    fn slice(self: *const PlanBuf) []const u8 {
        return self.b[0..self.n];
    }
};

fn isBar(c: u8) bool {
    return c == '|';
}

/// The plan name on the card: the text after `Plan:` up to a bar or the line end, else the part of the "Estimated Usage"
/// line that is neither the title nor the reset date (`Estimated Usage | resets on 2026-12-01 | KIRO PRO`). Shown as
/// "Kiro Pro": words in title case, "Kiro" put in front when the card does not say it. Null when the card names no plan.
pub fn kiroPlan(text: []const u8) ?PlanBuf {
    var raw: []const u8 = "";
    if (std.ascii.findIgnoreCase(text, "plan:")) |k| {
        const rest = text[k + 5 ..];
        const line = rest[0 .. std.mem.indexOfScalar(u8, rest, '\n') orelse rest.len];
        raw = line[0 .. std.mem.indexOfAny(u8, line, "|\xe2") orelse line.len];
    } else if (std.ascii.findIgnoreCase(text, "estimated usage")) |k| {
        const rest = text[k..];
        const line = rest[0 .. std.mem.indexOfScalar(u8, rest, '\n') orelse rest.len];
        var it = std.mem.splitScalar(u8, line, '|');
        _ = it.next();
        while (it.next()) |part| {
            const t = std.mem.trim(u8, part, " \t\r");
            if (t.len == 0 or std.ascii.findIgnoreCase(t, "resets on") != null) continue;
            raw = t;
            break;
        }
    }
    raw = std.mem.trim(u8, raw, " \t\r");
    if (raw.len == 0 or raw.len > 20) return null;
    var out = PlanBuf{};
    var has_kiro = false;
    var words = std.mem.tokenizeAny(u8, raw, " \t");
    var tmp: [24]u8 = undefined;
    var tn: usize = 0;
    while (words.next()) |wd| {
        if (std.ascii.eqlIgnoreCase(wd, "kiro")) has_kiro = true;
        if (tn + wd.len + 1 > tmp.len) return null;
        if (tn > 0) {
            tmp[tn] = ' ';
            tn += 1;
        }
        for (wd, 0..) |ch, i| {
            if (!std.ascii.isPrint(ch) or ch == '[') return null;
            tmp[tn] = if (i == 0) std.ascii.toUpper(ch) else std.ascii.toLower(ch);
            tn += 1;
        }
    }
    if (tn == 0) return null;
    // Closed list: anything else (an overage note, another product's plan) is not shown. Extend once a live card confirms more names.
    const known = [_][]const u8{ "Free", "Pro", "Pro+", "Power" };
    var tier: []const u8 = tmp[0..tn];
    if (has_kiro) {
        if (std.mem.startsWith(u8, tier, "Kiro ")) tier = tier["Kiro ".len..] else return null;
    }
    var ok = false;
    for (known) |k| {
        if (std.mem.eql(u8, tier, k)) ok = true;
    }
    if (!ok) return null;
    const prefix = if (has_kiro) "" else "Kiro ";
    if (prefix.len + tn > out.b.len) return null;
    @memcpy(out.b[0..prefix.len], prefix);
    @memcpy(out.b[prefix.len .. prefix.len + tn], tmp[0..tn]);
    out.n = prefix.len + tn;
    return out;
}

// Polling

/// Seconds to wait before the next read. Success: `floor` (300 for Claude and Codex, Kiro on request). Each failure in a
/// row doubles the wait from 60 s, up to 30 minutes, so a signed-out or broken CLI is not started every few minutes.
pub fn nextDelay(floor: i64, failures: u32) i64 {
    if (failures == 0) return floor;
    const shift: u6 = @intCast(@min(failures - 1, 5));
    return @min(@as(i64, 60) << shift, 1800);
}

/// A reading older than this is drawn dimmed.
pub const stale_secs: i64 = 15 * 60;

test "codex rate limits: primary and secondary windows, labelled by length" {
    const out =
        "{\"id\":1,\"result\":{\"userAgent\":\"x\"}}\n" ++
        "{\"id\":2,\"result\":{\"rateLimits\":{\"primary\":{\"usedPercent\":42,\"windowDurationMins\":300,\"resetsAt\":1800000000}," ++
        "\"secondary\":{\"usedPercent\":71,\"windowDurationMins\":10080,\"resetsAt\":1800500000},\"planType\":\"plus\"}}}\n";
    const r = parseCodex(std.testing.allocator, out).?;
    try std.testing.expectEqual(@as(u8, 2), r.n);
    try std.testing.expectEqualStrings("5-hour", r.wins[0].text());
    try std.testing.expectEqualStrings("Weekly", r.wins[1].text());
    try std.testing.expectEqual(@as(f64, 71), r.wins[1].used);
    try std.testing.expectEqual(@as(i64, 1800000000), r.wins[0].resets_at);
    try std.testing.expectApproxEqAbs(@as(f64, 0.71), r.main().?, 0.0001);
}

test "codex: an error answer is signed out, a missing answer is null, null limits are empty" {
    try std.testing.expect(parseCodex(std.testing.allocator, "{\"id\":2,\"error\":{\"code\":-32600,\"message\":\"x\"}}\n").?.signed_out);
    try std.testing.expect(parseCodex(std.testing.allocator, "{\"id\":1,\"result\":{}}\n") == null);
    try std.testing.expectEqual(@as(u8, 0), parseCodex(std.testing.allocator, "{\"id\":2,\"result\":{\"rateLimits\":null}}\n").?.n);
    try std.testing.expect(parseCodex(std.testing.allocator, "not json {\"id\":2\n") == null);
}

test "window labels" {
    var b: [24]u8 = undefined;
    try std.testing.expectEqualStrings("Monthly", windowLabel(&b, 43200));
    try std.testing.expectEqualStrings("3-day", windowLabel(&b, 4320));
    try std.testing.expectEqualStrings("2-hour", windowLabel(&b, 120));
    try std.testing.expectEqualStrings("Limit", windowLabel(&b, null));
}

test "kiro card: percent, or credits against a total; reset date; nothing found is null" {
    const now: i64 = 1_796_000_000; // 2026-11-30
    const card = "\x1b[1mPlan: Pro\x1b[0m\nCredits used: 12.5 of 50\n\x1b[32m\xe2\x96\x88\xe2\x96\x88\x1b[0m 25%\nResets on 2026-12-01\n";
    const r = parseKiro(card, now).?;
    try std.testing.expectEqual(@as(u8, 1), r.n);
    try std.testing.expectApproxEqAbs(@as(f64, 25), r.wins[0].used, 0.001);
    try std.testing.expectEqual(daysFromCivil(2026, 12, 1) * 86400, r.wins[0].resets_at);
    const no_pct = parseKiro("Credits used: 30 / 120\nresets on 1/1\n", now).?;
    try std.testing.expectApproxEqAbs(@as(f64, 25), no_pct.wins[0].used, 0.001);
    try std.testing.expectEqual(daysFromCivil(2027, 1, 1) * 86400, no_pct.wins[0].resets_at);
    try std.testing.expect(parseKiro("Welcome to Kiro\n", now) == null);
}

test "kiro plan comes from the card, in title case, with Kiro in front" {
    try std.testing.expectEqualStrings("Kiro Power", kiroPlan("Estimated Usage | resets on 2026-12-01 | KIRO POWER\n").?.slice());
    try std.testing.expectEqualStrings("Kiro Pro+", kiroPlan("Estimated Usage | resets on 2026-12-01 | KIRO PRO+").?.slice());
    try std.testing.expectEqualStrings("Kiro Pro", kiroPlan("Plan: Pro\nCredits used: 1 of 2").?.slice());
    try std.testing.expectEqualStrings("Kiro Free", kiroPlan("Plan: KIRO FREE | 3 usage breakdowns\n").?.slice());
    try std.testing.expect(kiroPlan("Estimated Usage | resets on 2026-12-01 | Overages: Off\n") == null);
    try std.testing.expect(kiroPlan("Plan: Q Developer Pro\n") == null);
    try std.testing.expect(kiroPlan("Credits used: 1 of 2\n") == null);
    try std.testing.expect(kiroPlan("Estimated Usage | resets on 2026-12-01\n") == null);
    const r = parseKiro("Estimated Usage | resets on 2026-12-01 | KIRO POWER\n42%\n", 1_796_000_000).?;
    try std.testing.expectEqualStrings("Kiro Power", r.planText());
}

test "codex plan comes from planType and an unknown id shows nothing" {
    const gpa = std.testing.allocator;
    const ok = "{\"id\":2,\"result\":{\"rateLimits\":{\"planType\":\"free\",\"primary\":{\"usedPercent\":3,\"windowDurationMins\":300,\"resetsAt\":9}}}}\n";
    try std.testing.expectEqualStrings("Codex Free", parseCodex(gpa, ok).?.planText());
    const none = "{\"id\":2,\"result\":{\"rateLimits\":{\"planType\":\"unknown\",\"primary\":{\"usedPercent\":3,\"windowDurationMins\":300,\"resetsAt\":9}}}}\n";
    try std.testing.expectEqual(@as(u8, 0), parseCodex(gpa, none).?.plan_len);
    const absent = "{\"id\":2,\"result\":{\"rateLimits\":{\"primary\":{\"usedPercent\":3}}}}\n";
    try std.testing.expectEqual(@as(u8, 0), parseCodex(gpa, absent).?.plan_len);
}

test "ring levels and back-off" {
    try std.testing.expectEqual(Level.ok, level(0.69));
    try std.testing.expectEqual(Level.warn, level(0.7));
    try std.testing.expectEqual(Level.warn, level(0.89));
    try std.testing.expectEqual(Level.danger, level(0.9));
    try std.testing.expectEqual(@as(i64, 300), nextDelay(300, 0));
    try std.testing.expectEqual(@as(i64, 60), nextDelay(300, 1));
    try std.testing.expectEqual(@as(i64, 240), nextDelay(300, 3));
    try std.testing.expectEqual(@as(i64, 1800), nextDelay(300, 20));
}

test "claude reading maps to session and weekly" {
    const r = fromClaude(.{ .five_hour = 10, .week = 80, .five_hour_resets = 5, .week_resets = 9 });
    try std.testing.expectEqualStrings("Current session", r.wins[0].text());
    try std.testing.expectEqualStrings("All models", r.wins[1].text());
    try std.testing.expectApproxEqAbs(@as(f64, 0.8), r.main().?, 0.0001);
}

test "claude per-model windows are kept" {
    const gpa = std.testing.allocator;
    const out = "{\"response\":{\"subtype\":\"success\",\"request_id\":\"mt2\",\"response\":{\"rate_limits\":{\"five_hour\":{\"utilization\":1,\"resets_at\":100},\"seven_day\":{\"utilization\":2,\"resets_at\":100},\"seven_day_opus\":{\"utilization\":30,\"resets_at\":100},\"junk\":5}}}}";
    const r = fromClaude(usage.parse(gpa, out).?);
    try std.testing.expectEqual(@as(u8, 3), r.n);
    try std.testing.expectEqualStrings("Opus", r.wins[2].text());
    try std.testing.expectEqual(@as(f64, 30), r.wins[2].used);
}

test "reset line" {
    var b: [64]u8 = undefined;
    try std.testing.expectEqualStrings("", resetIn(&b, 0, 100, ""));
    try std.testing.expectEqualStrings("Resets soon", resetIn(&b, 130, 100, ""));
    try std.testing.expectEqualStrings("Resets in 3h 34m", resetIn(&b, 100 + (3 * 60 + 34) * 60, 100, "Dec 11"));
    try std.testing.expectEqualStrings("Resets in 4 Days 13h (Dec 11)", resetIn(&b, 100 + (4 * 24 + 13) * 3600, 100, "Dec 11"));
    try std.testing.expectEqualStrings("Resets in 24 Days 13h", resetIn(&b, 100 + (24 * 24 + 13) * 3600, 100, ""));
}

/// The text of the usage pill in the agent bar: "Max \u{b7} 62%", "62%" when no plan is known, a dash without a reading. `plan`
/// comes from the answers of the agent only, never a guess; `frac` is the share used (0 to 1).
pub fn inlineLine(buf: []u8, plan: []const u8, frac: ?f64) []const u8 {
    const f = frac orelse return std.fmt.bufPrint(buf, "{s}{s}\u{2013}", .{ plan, if (plan.len > 0) " \u{b7} " else "" }) catch "";
    if (plan.len == 0) return std.fmt.bufPrint(buf, "{d:.0}%", .{f * 100}) catch "";
    return std.fmt.bufPrint(buf, "{s} \u{b7} {d:.0}%", .{ plan, f * 100 }) catch "";
}

test "usage pill text: plan and percent, percent alone, dash" {
    var b: [64]u8 = undefined;
    try std.testing.expectEqualStrings("Max \u{b7} 62%", inlineLine(&b, "Max", 0.62));
    try std.testing.expectEqualStrings("62%", inlineLine(&b, "", 0.62));
    try std.testing.expectEqualStrings("Kiro Power \u{b7} \u{2013}", inlineLine(&b, "Kiro Power", null));
    try std.testing.expectEqualStrings("\u{2013}", inlineLine(&b, "", null));
}
