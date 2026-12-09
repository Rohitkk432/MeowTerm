//! What the sessions MeowTerm can see on this Mac used, summed over the current 5-hour window and the current week, from
//! the agents' own transcript files (Claude `projects/*/*.jsonl`, Codex `sessions/**/rollout-*.jsonl`, Kiro
//! `sessions/*/sess_*/messages.jsonl`). Claude and Codex count tokens, Kiro counts credits.
//!
//! The read is byte-incremental: each file keeps the offset it was read to, so a later pass reads only the new bytes.
//! A line adds to a 10-minute bucket of its file (at most about 1000 per file over a week), so a window sum is exact to
//! the bucket. Files are only read, never written. The caller runs this on a worker thread; nothing here starts one.
//!
//! What is counted, as the files state it:
//!  - Claude: `input_tokens + output_tokens + cache_creation_input_tokens` of each assistant message. Cache reads are
//!    left out (they are not what the plan limit is mostly spent on and would swamp the sum). A message that the file
//!    repeats on several lines (one per content block) is counted once.
//!  - Codex: the growth of `total_token_usage.total_tokens` in `token_count` events. Written from the documented layout;
//!    not checked against a real file (no Codex rollout exists on the build machine).
//!  - Kiro: the growth of `creditSplit` (main + delegated + auxiliary), which the file writes as a running total per session.
const std = @import("std");
const fsutil = @import("fsutil.zig");
const files = @import("session_files.zig");

pub const bucket_secs: i64 = 600;
pub const five_secs: i64 = 5 * 3600;
pub const week_secs: i64 = 7 * 86400;
/// A line longer than this is skipped (a pasted image can make one huge); nothing the sums need is that long.
const max_line = 4 * 1024 * 1024;

pub const Kind = enum { claude, codex, kiro };

const Bucket = struct { start: i64, amount: f64 };

pub const File = struct {
    path: []u8,
    offset: u64 = 0,
    size: u64 = 0,
    /// Kiro and Codex write running totals: the last one seen, to take the growth.
    last_total: f64 = 0,
    ids: [8]u64 = @splat(0),
    id_next: u8 = 0,
    project: [40]u8 = undefined,
    project_len: u8 = 0,
    buckets: std.ArrayList(Bucket) = .empty,
    /// Set on each pass; a file that was not listed any more (older than a week) is dropped.
    seen: bool = false,

    pub fn projectText(self: *const File) []const u8 {
        return self.project[0..self.project_len];
    }

    pub fn setProject(self: *File, cwd: []const u8) void {
        if (self.project_len > 0) return;
        const trimmed = std.mem.trimEnd(u8, cwd, "/");
        const base = std.fs.path.basename(trimmed);
        const b = if (base.len == 0) trimmed else base;
        const n = @min(b.len, self.project.len);
        @memcpy(self.project[0..n], b[0..n]);
        self.project_len = @intCast(n);
    }

    fn add(self: *File, gpa: std.mem.Allocator, ts: i64, amount: f64) void {
        if (amount <= 0 or ts <= 0) return;
        const start = ts - @mod(ts, bucket_secs);
        // Lines are mostly in time order: look at the last few buckets before adding one.
        var i = self.buckets.items.len;
        var looked: u8 = 0;
        while (i > 0 and looked < 8) : (looked += 1) {
            i -= 1;
            if (self.buckets.items[i].start == start) {
                self.buckets.items[i].amount += amount;
                return;
            }
        }
        self.buckets.append(gpa, .{ .start = start, .amount = amount }) catch {};
    }

    fn prune(self: *File, cutoff: i64) void {
        var w: usize = 0;
        for (self.buckets.items) |b| {
            if (b.start + bucket_secs <= cutoff) continue;
            self.buckets.items[w] = b;
            w += 1;
        }
        self.buckets.shrinkRetainingCapacity(w);
    }

    pub fn sumSince(self: *const File, since: i64) f64 {
        var s: f64 = 0;
        for (self.buckets.items) |b| if (b.start + bucket_secs > since) {
            s += b.amount;
        };
        return s;
    }

    fn seenId(self: *File, h: u64) bool {
        for (self.ids) |x| if (x == h) return true;
        self.ids[self.id_next] = h;
        self.id_next = (self.id_next + 1) % @as(u8, self.ids.len);
        return false;
    }
};

/// One source of transcripts: the main Claude login, an extra login, Codex, or Kiro.
pub const Source = struct {
    kind: Kind,
    list: std.ArrayList(*File) = .empty,
    /// Reused read buffer and line carry.
    buf: ?[]u8 = null,
    carry: std.ArrayList(u8) = .empty,

    pub fn deinit(self: *Source, gpa: std.mem.Allocator) void {
        for (self.list.items) |f| freeFile(gpa, f);
        self.list.deinit(gpa);
        self.carry.deinit(gpa);
        if (self.buf) |b| gpa.free(b);
    }

    pub fn markAllUnseen(self: *Source) void {
        for (self.list.items) |f| f.seen = false;
    }

    /// Drops the files that were not listed in this pass.
    pub fn dropUnseen(self: *Source, gpa: std.mem.Allocator) void {
        var w: usize = 0;
        for (self.list.items) |f| {
            if (f.seen) {
                self.list.items[w] = f;
                w += 1;
            } else freeFile(gpa, f);
        }
        self.list.shrinkRetainingCapacity(w);
    }

    pub fn find(self: *Source, path: []const u8) ?*File {
        for (self.list.items) |f| if (std.mem.eql(u8, f.path, path)) return f;
        return null;
    }

    /// Reads what `path` gained since the last pass. `size` is its size now (the caller stat-ed it).
    pub fn update(self: *Source, gpa: std.mem.Allocator, path: [:0]const u8, size: u64, cutoff: i64) void {
        const f = self.find(path) orelse blk: {
            const nf = gpa.create(File) catch return;
            nf.* = .{ .path = gpa.dupe(u8, path) catch {
                gpa.destroy(nf);
                return;
            } };
            self.list.append(gpa, nf) catch {
                freeFile(gpa, nf);
                return;
            };
            break :blk nf;
        };
        f.seen = true;
        if (size < f.offset) { // the file was replaced: start over
            f.offset = 0;
            f.last_total = 0;
            f.buckets.clearRetainingCapacity();
        }
        f.size = size;
        if (size > f.offset) self.readNew(gpa, f, path);
        f.prune(cutoff);
    }

    fn readNew(self: *Source, gpa: std.mem.Allocator, f: *File, path: [:0]const u8) void {
        const buf = self.buf orelse blk: {
            const b = gpa.alloc(u8, 512 * 1024) catch return;
            self.buf = b;
            break :blk b;
        };
        self.carry.clearRetainingCapacity();
        var skipping = false;
        var off = f.offset;
        // Only whole lines are consumed: `f.offset` moves to just after the last newline read.
        while (off < f.size) {
            const n = fsutil.readAt(path, off, buf);
            if (n == 0) break;
            var start: usize = 0;
            while (std.mem.indexOfScalarPos(u8, buf[0..n], start, '\n')) |nl| {
                if (!skipping) {
                    if (self.carry.items.len == 0) {
                        feedLine(self.kind, gpa, f, buf[start..nl]);
                    } else {
                        self.carry.appendSlice(gpa, buf[start..nl]) catch {};
                        feedLine(self.kind, gpa, f, self.carry.items);
                    }
                }
                self.carry.clearRetainingCapacity();
                skipping = false;
                f.offset = off + nl + 1;
                start = nl + 1;
            }
            if (start < n and !skipping) {
                self.carry.appendSlice(gpa, buf[start..n]) catch {};
                if (self.carry.items.len > max_line) {
                    self.carry.clearRetainingCapacity();
                    skipping = true;
                }
            }
            off += n;
        }
    }
};

fn freeFile(gpa: std.mem.Allocator, f: *File) void {
    f.buckets.deinit(gpa);
    gpa.free(f.path);
    gpa.destroy(f);
}

// Line parsing: plain text search, no JSON parse, because a line can be megabytes and only a few fields matter.

fn strAfter(line: []const u8, key: []const u8) ?[]const u8 {
    const p = std.mem.indexOf(u8, line, key) orelse return null;
    const s = p + key.len;
    const e = std.mem.indexOfScalarPos(u8, line, s, '"') orelse return null;
    return line[s..e];
}

fn numAt(line: []const u8, from: usize) ?f64 {
    var e = from;
    while (e < line.len and (std.ascii.isDigit(line[e]) or line[e] == '.' or line[e] == '-' or line[e] == '+' or line[e] == 'e' or line[e] == 'E')) e += 1;
    if (e == from) return null;
    return std.fmt.parseFloat(f64, line[from..e]) catch null;
}

fn numAfter(line: []const u8, key: []const u8, from: usize) ?f64 {
    const p = std.mem.indexOfPos(u8, line, from, key) orelse return null;
    return numAt(line, p + key.len);
}

fn tsOf(line: []const u8, last: bool) i64 {
    const key = "\"timestamp\":\"";
    const p = (if (last) std.mem.lastIndexOf(u8, line, key) else std.mem.indexOf(u8, line, key)) orelse return 0;
    const s = p + key.len;
    if (s + 19 > line.len) return 0;
    return files.parseIso(line[s..@min(line.len, s + 24)]);
}

pub const ClaudeUse = struct { ts: i64, tokens: f64, id: u64, cwd: []const u8 };

/// One Claude transcript line: the tokens of an assistant message. Null for any other line.
pub fn parseClaude(line: []const u8) ?ClaudeUse {
    const u_at = std.mem.indexOf(u8, line, "\"usage\":{") orelse return null;
    if (std.mem.indexOf(u8, line, "\"role\":\"assistant\"") == null) return null;
    const input = numAfter(line, "\"input_tokens\":", u_at) orelse 0;
    const output = numAfter(line, "\"output_tokens\":", u_at) orelse 0;
    const created = numAfter(line, "\"cache_creation_input_tokens\":", u_at) orelse 0;
    const id = strAfter(line, "\"id\":\"msg_") orelse "";
    return .{
        .ts = tsOf(line, true),
        .tokens = input + output + created,
        .id = if (id.len > 0) std.hash.Wyhash.hash(0, id) else 0,
        .cwd = strAfter(line, "\"cwd\":\"") orelse "",
    };
}

/// The first workspace folder of a Kiro `session.json` (`"workspacePaths": ["/a/b"]`).
pub fn kiroWorkspace(json: []const u8) ?[]const u8 {
    const k = std.mem.indexOf(u8, json, "\"workspacePaths\"") orelse return null;
    const open = std.mem.indexOfScalarPos(u8, json, k, '[') orelse return null;
    const q = std.mem.indexOfScalarPos(u8, json, open, '"') orelse return null;
    const e = std.mem.indexOfScalarPos(u8, json, q + 1, '"') orelse return null;
    if (std.mem.indexOfScalarPos(u8, json, open, ']')) |close| if (close < q) return null;
    return json[q + 1 .. e];
}

/// The running credit total on a Kiro `creditSplit` line, and its time.
pub fn parseKiro(line: []const u8) ?struct { ts: i64, total: f64 } {
    const k = std.mem.indexOf(u8, line, "\"key\":\"creditSplit\"") orelse return null;
    const main = numAfter(line, "\"main\":", k) orelse return null;
    const deleg = numAfter(line, "\"delegated\":", k) orelse 0;
    const aux = numAfter(line, "\"auxiliary\":", k) orelse 0;
    return .{ .ts = tsOf(line, false), .total = main + deleg + aux };
}

/// The running token total on a Codex `token_count` line, and its time.
pub fn parseCodex(line: []const u8) ?struct { ts: i64, total: f64 } {
    if (std.mem.indexOf(u8, line, "\"type\":\"token_count\"") == null) return null;
    const t = std.mem.indexOf(u8, line, "\"total_token_usage\":") orelse return null;
    const total = numAfter(line, "\"total_tokens\":", t) orelse return null;
    return .{ .ts = tsOf(line, false), .total = total };
}

fn feedLine(kind: Kind, gpa: std.mem.Allocator, f: *File, line: []const u8) void {
    switch (kind) {
        .claude => {
            const c = parseClaude(line) orelse return;
            if (c.cwd.len > 0) f.setProject(c.cwd);
            if (c.id != 0 and f.seenId(c.id)) return;
            f.add(gpa, c.ts, c.tokens);
        },
        .kiro => {
            const k = parseKiro(line) orelse return;
            f.add(gpa, k.ts, growth(f, k.total));
        },
        .codex => {
            if (std.mem.indexOf(u8, line, "\"type\":\"session_meta\"") != null) {
                if (strAfter(line, "\"cwd\":\"")) |cwd| f.setProject(cwd);
                return;
            }
            const k = parseCodex(line) orelse return;
            f.add(gpa, k.ts, growth(f, k.total));
        },
    }
}

/// The growth of a running total. A total that drops starts a new count (the agent began a new baseline).
fn growth(f: *File, total: f64) f64 {
    const d = if (total >= f.last_total) total - f.last_total else total;
    f.last_total = total;
    return d;
}

// Windows and sums

pub const max_rows = 6;

pub const Row = struct {
    label: [40]u8 = undefined,
    label_len: u8 = 0,
    five: f64 = 0,
    week: f64 = 0,

    pub fn text(self: *const Row) []const u8 {
        return self.label[0..self.label_len];
    }
    fn setLabel(self: *Row, s: []const u8) void {
        const n = @min(s.len, self.label.len);
        @memcpy(self.label[0..n], s[0..n]);
        self.label_len = @intCast(n);
    }
};

/// The sums for one source: the top 5 projects by the week, then "Other" for the rest.
pub const Snapshot = struct {
    rows: [max_rows]Row = @splat(.{}),
    n: u8 = 0,
    five: f64 = 0,
    week: f64 = 0,
    files: u32 = 0,
    /// Epoch seconds the sums were taken, and the window starts they used.
    at: i64 = 0,
    five_start: i64 = 0,
    week_start: i64 = 0,
    /// False when a start is "now minus the window length" because no reading gave a reset time.
    five_exact: bool = false,
    week_exact: bool = false,

    pub fn list(self: *const Snapshot) []const Row {
        return self.rows[0..self.n];
    }
};

const Proj = struct { name: [40]u8 = undefined, len: u8 = 0, five: f64 = 0, week: f64 = 0 };

fn byWeek(_: void, a: Proj, b: Proj) bool {
    return a.week > b.week;
}

pub fn summarize(src: *const Source, five_start: i64, week_start: i64, now: i64) Snapshot {
    var out = Snapshot{ .at = now, .five_start = five_start, .week_start = week_start };
    var projs: [64]Proj = undefined;
    var np: usize = 0;
    var overflow = Proj{};
    for (src.list.items) |f| {
        const w = f.sumSince(week_start);
        if (w <= 0) continue;
        const fv = f.sumSince(five_start);
        out.files += 1;
        out.five += fv;
        out.week += w;
        const name = if (f.project_len > 0) f.projectText() else "(unknown)";
        var hit: ?usize = null;
        for (projs[0..np], 0..) |*p, i| if (std.mem.eql(u8, p.name[0..p.len], name)) {
            hit = i;
            break;
        };
        const slot: *Proj = if (hit) |i| &projs[i] else if (np < projs.len) blk: {
            projs[np] = .{};
            const n = @min(name.len, projs[np].name.len);
            @memcpy(projs[np].name[0..n], name[0..n]);
            projs[np].len = @intCast(n);
            np += 1;
            break :blk &projs[np - 1];
        } else &overflow;
        slot.five += fv;
        slot.week += w;
    }
    std.mem.sort(Proj, projs[0..np], {}, byWeek);
    var rest = overflow;
    for (projs[0..np], 0..) |p, i| {
        if (i < 5) {
            out.rows[out.n].setLabel(p.name[0..p.len]);
            out.rows[out.n].five = p.five;
            out.rows[out.n].week = p.week;
            out.n += 1;
        } else {
            rest.five += p.five;
            rest.week += p.week;
        }
    }
    if (rest.week > 0 or rest.five > 0) {
        out.rows[out.n].setLabel("Other");
        out.rows[out.n].five = rest.five;
        out.rows[out.n].week = rest.week;
        out.n += 1;
    }
    return out;
}

/// Window starts from a reading's reset times: the 5-hour window began 5 hours before its reset, the weekly one 7 days
/// before. `five_reset` / `week_reset` are 0 when the reading gave none, and the start is then "now minus the length"
/// and marked not exact.
pub fn windowStarts(five_reset: i64, week_reset: i64, now: i64) struct { five: i64, week: i64, five_exact: bool, week_exact: bool } {
    return .{
        .five = if (five_reset > now) five_reset - five_secs else now - five_secs,
        .week = if (week_reset > now) week_reset - week_secs else now - week_secs,
        .five_exact = five_reset > now,
        .week_exact = week_reset > now,
    };
}

/// What the account's percent says about the other systems. Anthropic and the others publish no tokens per percent, so a
/// share is derivable only at the two ends: the account used nothing, or this Mac used nothing.
pub const Other = union(enum) {
    /// No percent was read, so there is nothing to compare.
    no_reading,
    /// The account is at 0 percent: other systems used nothing in this window either.
    none,
    /// This Mac's sessions used nothing in the window, so all of the account's percent came from other systems.
    all: f64,
    /// Both used something and the files do not say how the percent splits.
    not_derivable: f64,
};

pub fn other(account_pct: ?f64, this_amount: f64) Other {
    const p = account_pct orelse return .no_reading;
    if (p <= 0) return .none;
    if (this_amount <= 0) return .{ .all = p };
    return .{ .not_derivable = p };
}

/// "12.3k", "1.2M", "850"; credits keep two decimals under 10 ("3.41").
pub fn amountText(buf: []u8, v: f64, credits: bool) []const u8 {
    if (credits) return std.fmt.bufPrint(buf, "{d:.2}", .{v}) catch "";
    if (v >= 1_000_000) return std.fmt.bufPrint(buf, "{d:.1}M", .{v / 1_000_000}) catch "";
    if (v >= 10_000) return std.fmt.bufPrint(buf, "{d:.0}k", .{v / 1000}) catch "";
    if (v >= 1000) return std.fmt.bufPrint(buf, "{d:.1}k", .{v / 1000}) catch "";
    return std.fmt.bufPrint(buf, "{d:.0}", .{v}) catch "";
}

/// One "other systems" line for a window. Text is built into `buf`.
pub fn otherLine(buf: []u8, label: []const u8, pct: ?f64, this: f64, credits: bool) []const u8 {
    var ab: [24]u8 = undefined;
    return switch (other(pct, this)) {
        .no_reading => std.fmt.bufPrint(buf, "{s}: not derivable, the account has no reading yet", .{label}) catch "",
        .none => std.fmt.bufPrint(buf, "{s}: none, the account is at 0%", .{label}) catch "",
        .all => |p| std.fmt.bufPrint(buf, "{s}: about {d:.0}% (this Mac used nothing)", .{ label, p }) catch "",
        .not_derivable => |p| std.fmt.bufPrint(buf, "{s}: not derivable (account {d:.0}%, this Mac {s})", .{ label, p, amountText(&ab, this, credits) }) catch "",
    };
}

test "other-systems lines say why a share is not derivable" {
    var b: [160]u8 = undefined;
    try std.testing.expectEqualStrings("5 h: about 40% (this Mac used nothing)", otherLine(&b, "5 h", 40, 0, false));
    try std.testing.expectEqualStrings("Week: none, the account is at 0%", otherLine(&b, "Week", 0, 500, false));
    try std.testing.expectEqualStrings("5 h: not derivable (account 40%, this Mac 12k)", otherLine(&b, "5 h", 40, 12345, false));
    try std.testing.expectEqualStrings("5 h: not derivable, the account has no reading yet", otherLine(&b, "5 h", null, 5, false));
}

fn testFile(gpa: std.mem.Allocator) *File {
    const f = gpa.create(File) catch unreachable;
    f.* = .{ .path = gpa.dupe(u8, "/x") catch unreachable };
    return f;
}

test "claude line: tokens without cache reads, id, time and folder" {
    const line = "{\"cwd\":\"/Users/me/acme-api\",\"message\":{\"id\":\"msg_01A\",\"role\":\"assistant\",\"usage\":{\"input_tokens\":2,\"cache_creation_input_tokens\":100,\"cache_read_input_tokens\":9999,\"output_tokens\":40,\"output_tokens_details\":{\"thinking_tokens\":5}}},\"timestamp\":\"2026-12-09T08:06:52.453Z\"}";
    const c = parseClaude(line).?;
    try std.testing.expectEqual(@as(f64, 142), c.tokens);
    try std.testing.expectEqualStrings("/Users/me/acme-api", c.cwd);
    try std.testing.expect(c.ts > 1_700_000_000);
    try std.testing.expect(parseClaude("{\"role\":\"user\",\"message\":{\"content\":\"hi\"}}") == null);
}

test "a message repeated on several lines counts once, and old buckets drop out of the window" {
    const gpa = std.testing.allocator;
    const f = testFile(gpa);
    defer freeFile(gpa, f);
    const a = "{\"message\":{\"id\":\"msg_A\",\"role\":\"assistant\",\"usage\":{\"input_tokens\":1,\"output_tokens\":9}},\"timestamp\":\"2026-12-09T08:00:00.000Z\"}";
    const b = "{\"message\":{\"id\":\"msg_B\",\"role\":\"assistant\",\"usage\":{\"input_tokens\":0,\"output_tokens\":100}},\"timestamp\":\"2026-12-09T02:00:00.000Z\"}";
    feedLine(.claude, gpa, f, a);
    feedLine(.claude, gpa, f, a);
    feedLine(.claude, gpa, f, b);
    const t8 = files.parseIso("2026-12-09T08:00:00Z");
    try std.testing.expectEqual(@as(f64, 110), f.sumSince(t8 - 7 * 3600));
    // The 5 hour window that began at 05:00 holds only message A.
    try std.testing.expectEqual(@as(f64, 10), f.sumSince(t8 - 3 * 3600));
}

test "running totals give growth, and a drop starts a new count" {
    const gpa = std.testing.allocator;
    const f = testFile(gpa);
    defer freeFile(gpa, f);
    const mk = struct {
        fn line(buf: []u8, ts: []const u8, main: f64) []const u8 {
            return std.fmt.bufPrint(buf, "{{\"timestamp\":\"{s}\",\"payload\":{{\"key\":\"creditSplit\",\"value\":{{\"main\":{d},\"delegated\":0.5,\"auxiliary\":0}}}}}}", .{ ts, main }) catch "";
        }
    };
    var b: [300]u8 = undefined;
    feedLine(.kiro, gpa, f, mk.line(&b, "2026-12-09T10:00:00.000Z", 1.0));
    feedLine(.kiro, gpa, f, mk.line(&b, "2026-12-09T10:30:00.000Z", 3.0));
    // total 1.5, then 3.5: growth 1.5 + 2.0
    try std.testing.expectApproxEqAbs(@as(f64, 3.5), f.sumSince(0), 1e-9);
    feedLine(.kiro, gpa, f, mk.line(&b, "2026-12-09T11:00:00.000Z", 0.25));
    try std.testing.expectApproxEqAbs(@as(f64, 4.25), f.sumSince(0), 1e-9);
}

test "codex token_count growth and project from session_meta" {
    const gpa = std.testing.allocator;
    const f = testFile(gpa);
    defer freeFile(gpa, f);
    feedLine(.codex, gpa, f, "{\"timestamp\":\"2026-12-09T10:00:00.000Z\",\"type\":\"session_meta\",\"payload\":{\"id\":\"x\",\"cwd\":\"/w/proj\"}}");
    feedLine(.codex, gpa, f, "{\"timestamp\":\"2026-12-09T10:01:00.000Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":{\"total_token_usage\":{\"input_tokens\":5,\"total_tokens\":120},\"last_token_usage\":{\"total_tokens\":120}}}}");
    feedLine(.codex, gpa, f, "{\"timestamp\":\"2026-12-09T10:02:00.000Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":{\"total_token_usage\":{\"total_tokens\":200},\"last_token_usage\":{\"total_tokens\":80}}}}");
    try std.testing.expectEqual(@as(f64, 200), f.sumSince(0));
    try std.testing.expectEqualStrings("proj", f.projectText());
}

test "top five projects, then Other, with window sums" {
    const gpa = std.testing.allocator;
    var src = Source{ .kind = .claude };
    defer src.deinit(gpa);
    const t = files.parseIso("2026-12-09T08:00:00Z");
    var i: usize = 0;
    while (i < 8) : (i += 1) {
        const f = testFile(gpa);
        var nb: [8]u8 = undefined;
        const nm = std.fmt.bufPrint(&nb, "p{d}", .{i}) catch "";
        f.setProject(nm);
        f.add(gpa, t - 3600, @floatFromInt(100 * (i + 1))); // inside the 5 hour window
        f.add(gpa, t - 86400, 1000); // inside the week only
        src.list.append(gpa, f) catch unreachable;
    }
    const s = summarize(&src, t - 5 * 3600, t - week_secs, t);
    try std.testing.expectEqual(@as(u8, 6), s.n);
    try std.testing.expectEqualStrings("p7", s.rows[0].text());
    try std.testing.expectEqualStrings("Other", s.rows[5].text());
    // The three smallest projects: five-hour 100+200+300, week adds 3 x 1000.
    try std.testing.expectEqual(@as(f64, 600), s.rows[5].five);
    try std.testing.expectEqual(@as(f64, 3600), s.rows[5].week);
    try std.testing.expectEqual(@as(f64, 3600), s.five);
    try std.testing.expectEqual(@as(f64, 11600), s.week);
}

test "window starts and the other-systems arithmetic" {
    const now: i64 = 1_000_000;
    const w = windowStarts(now + 3600, 0, now);
    try std.testing.expectEqual(now + 3600 - five_secs, w.five);
    try std.testing.expect(w.five_exact and !w.week_exact);
    try std.testing.expectEqual(now - week_secs, w.week);
    try std.testing.expect(other(null, 5) == .no_reading);
    try std.testing.expect(other(0, 5) == .none);
    try std.testing.expectEqual(@as(f64, 37), other(37, 0).all);
    try std.testing.expectEqual(@as(f64, 37), other(37, 1).not_derivable);
}

test "kiro workspace name" {
    try std.testing.expectEqualStrings("/Users/me/acme", kiroWorkspace("{\n  \"workspacePaths\": [\n    \"/Users/me/acme\"\n  ],\n").?);
    try std.testing.expect(kiroWorkspace("{\"workspacePaths\": [],\"x\":\"y\"}") == null);
}

test "an incremental read takes only the new bytes and keeps a half line for later" {
    const gpa = std.testing.allocator;
    var pb: [600]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&pb, "{s}/mt-tally-test-{d}.jsonl", .{ std.mem.trimEnd(u8, fsutil.env("TMPDIR") orelse "/tmp", "/"), std.c.getpid() }, 0);
    defer _ = std.c.unlink(path.ptr);
    const l1 = "{\"message\":{\"id\":\"msg_1\",\"role\":\"assistant\",\"usage\":{\"input_tokens\":10,\"output_tokens\":5}},\"timestamp\":\"2026-12-09T08:00:00.000Z\"}\n";
    const l2 = "{\"message\":{\"id\":\"msg_2\",\"role\":\"assistant\",\"usage\":{\"input_tokens\":1,\"output_tokens\":1}},\"timestamp\":\"2026-12-09T08:05:00.000Z\"}\n";
    // The first pass sees line 1 whole and the first half of line 2.
    try std.testing.expect(fsutil.writeAtomic(path, l1 ++ l2[0..40]));
    var src = Source{ .kind = .claude };
    defer src.deinit(gpa);
    const t = files.parseIso("2026-12-09T08:00:00Z");
    src.update(gpa, path, l1.len + 40, 0);
    try std.testing.expectEqual(@as(f64, 15), src.list.items[0].sumSince(t - 3600));
    // The second pass finishes line 2: only it is added, line 1 is not counted twice.
    try std.testing.expect(fsutil.writeAtomic(path, l1 ++ l2));
    src.update(gpa, path, l1.len + l2.len, 0);
    try std.testing.expectEqual(@as(f64, 17), src.list.items[0].sumSince(t - 3600));
}

test "amount text" {
    var b: [16]u8 = undefined;
    try std.testing.expectEqualStrings("850", amountText(&b, 850, false));
    try std.testing.expectEqualStrings("1.2k", amountText(&b, 1234, false));
    try std.testing.expectEqualStrings("45k", amountText(&b, 45_000, false));
    try std.testing.expectEqualStrings("1.5M", amountText(&b, 1_500_000, false));
    try std.testing.expectEqualStrings("3.41", amountText(&b, 3.412, true));
}
