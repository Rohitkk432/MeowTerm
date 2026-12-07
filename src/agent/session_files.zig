//! Reads the state of a running Claude or Kiro CLI from what it leaves behind: the footer on the
//! terminal screen and the session files. Ported from the reference design's CLISessionReader.swift. Every function
//! takes the text it parses, so each one is tested with fixture strings and no CLI runs.
//! Nothing here writes to a CLI's files.
const std = @import("std");

pub const ClaudeMode = enum {
    default,
    acceptEdits,
    plan,
    auto,
    bypassPermissions,
    dontAsk,

    pub fn id(self: ClaudeMode) []const u8 {
        return @tagName(self);
    }
};

/// Claude's mode as its footer shows it on the visible screen: the marker among the last six
/// non-empty lines wins over any file. Null when the footer shows no mode and is not the plain default
/// footer (a picker or a dialog is open), so the caller keeps what it had.
pub fn claudeScreenMode(screen: []const u8) ?ClaudeMode {
    var tail: [6][]const u8 = undefined;
    var n: usize = 0;
    var it = std.mem.splitScalar(u8, screen, '\n');
    while (it.next()) |line| {
        if (line.len == 0) continue;
        if (n < tail.len) {
            tail[n] = line;
            n += 1;
        } else {
            std.mem.copyForwards([]const u8, tail[0 .. tail.len - 1], tail[1..]);
            tail[tail.len - 1] = line;
        }
    }
    const markers = [_]struct { []const u8, ClaudeMode }{
        .{ "plan mode on", .plan },
        .{ "accept edits on", .acceptEdits },
        .{ "auto mode on", .auto },
        .{ "bypass permissions on", .bypassPermissions },
        .{ "don't ask on", .dontAsk },
        .{ "manual mode on", .default },
    };
    var i = n;
    while (i > 0) {
        i -= 1;
        for (markers) |m| if (std.ascii.findIgnoreCase(tail[i], m[0]) != null) return m[1];
    }
    for (tail[0..n]) |line| if (std.ascii.findIgnoreCase(line, "? for shortcuts") != null) return .default;
    return null;
}

pub const KiroFooter = struct {
    /// "vibe" or "spec" (Kiro's Default and Spec agents).
    mode: ?[]const u8 = null,
    model: ?[]const u8 = null,
    effort: ?[]const u8 = null,
};

const effort_levels = [_][]const u8{ "low", "medium", "high", "xhigh", "max" };

fn hasPercent(line: []const u8) bool {
    var i: usize = 0;
    while (i < line.len) : (i += 1) {
        if (line[i] == '%' and i > 0 and std.ascii.isDigit(line[i - 1])) return true;
    }
    return false;
}

/// Kiro V3's footer above its prompt: "Default · claude-sonnet-5.5 · approve for me · high · ◔ 2%".
/// The slices point into `screen`. Null when no footer is on screen.
pub fn kiroFooter(screen: []const u8) ?KiroFooter {
    const sep = " · ";
    var found: ?[]const u8 = null;
    var it = std.mem.splitScalar(u8, screen, '\n');
    while (it.next()) |line| {
        if (std.mem.count(u8, line, sep) >= 2 and hasPercent(line)) found = line;
    }
    const line = found orelse return null;
    // The folder sits at the line's far right after a run of spaces.
    var body = line;
    var chunks = std.mem.splitSequence(u8, line, "   ");
    while (chunks.next()) |ch| {
        if (std.mem.trim(u8, ch, " \t").len > 0) {
            body = ch;
            break;
        }
    }
    var out = KiroFooter{};
    var parts = std.mem.splitSequence(u8, body, sep);
    var idx: usize = 0;
    while (parts.next()) |raw| : (idx += 1) {
        const p = std.mem.trim(u8, raw, " \t");
        if (idx == 0) {
            if (std.ascii.eqlIgnoreCase(p, "default")) out.mode = "vibe" else if (std.ascii.eqlIgnoreCase(p, "spec")) out.mode = "spec";
        } else if (idx == 1 and p.len > 0) {
            out.model = p;
        }
        if (out.effort == null) for (effort_levels) |l| if (std.ascii.eqlIgnoreCase(p, l)) {
            out.effort = l;
        };
    }
    return out;
}

pub const Draft = union(enum) {
    /// No input box on screen: a picker or dialog replaced it. Type nothing.
    no_box,
    empty,
    one_line: []const u8,
    multi_line,
};

fn isRule(line: []const u8) bool {
    const t = std.mem.trim(u8, line, " \t\r");
    if (!std.mem.startsWith(u8, t, "──")) return false;
    // "─" is three bytes: count whole characters.
    var n: usize = 0;
    var i: usize = 0;
    while (i + 3 <= t.len) {
        if (std.mem.eql(u8, t[i .. i + 3], "─")) n += 1;
        i += 3;
        if (n >= 20) return true;
    }
    return n >= 20;
}

/// What sits in Claude's input box: the lines between the last two horizontal rules, the `❯` dropped.
pub fn claudeDraft(screen: []const u8) Draft {
    var lines: [128][]const u8 = undefined;
    var n: usize = 0;
    var it = std.mem.splitScalar(u8, screen, '\n');
    while (it.next()) |l| {
        if (n == lines.len) {
            std.mem.copyForwards([]const u8, lines[0 .. lines.len - 1], lines[1..]);
            n -= 1;
        }
        lines[n] = l;
        n += 1;
    }
    var last: ?usize = null;
    var first: ?usize = null;
    var i = n;
    while (i > 0) {
        i -= 1;
        if (!isRule(lines[i])) continue;
        if (last == null) last = i else {
            first = i;
            break;
        }
    }
    const f = first orelse return .no_box;
    const l = last.?;
    var count: usize = 0;
    var text: []const u8 = "";
    for (lines[f + 1 .. l]) |raw| {
        var t = std.mem.trim(u8, raw, " \t\r");
        if (std.mem.startsWith(u8, t, "❯")) t = std.mem.trim(u8, t["❯".len..], " \t") else if (std.mem.startsWith(u8, t, ">")) t = std.mem.trim(u8, t[1..], " \t");
        if (t.len == 0) continue;
        count += 1;
        text = t;
    }
    return switch (count) {
        0 => .empty,
        1 => .{ .one_line = text },
        else => .multi_line,
    };
}

/// One `<configDir>/sessions/<pid>.json` of Claude: whether it names `session_id`, its pid, and whether a turn runs.
pub const ClaudeLive = struct { pid: i64, busy: bool };

pub fn claudeLiveFile(gpa: std.mem.Allocator, json: []const u8, session_id: []const u8) ?ClaudeLive {
    const parsed = std.json.parseFromSlice(std.json.Value, gpa, json, .{}) catch return null;
    defer parsed.deinit();
    const o = switch (parsed.value) {
        .object => |o| o,
        else => return null,
    };
    const sid = strField(o, "sessionId") orelse return null;
    if (!std.mem.eql(u8, sid, session_id)) return null;
    const pid: i64 = switch (o.get("pid") orelse return null) {
        .integer => |v| v,
        else => return null,
    };
    const st = strField(o, "status") orelse "";
    return .{ .pid = pid, .busy = std.mem.eql(u8, st, "busy") };
}

/// Same file, found by pid instead of session id (an agent the user started by hand): its session id.
pub fn claudeLiveBySessionPid(gpa: std.mem.Allocator, json: []const u8, want_pid: i64, id_buf: []u8) ?struct { id: []const u8, busy: bool, remote: bool } {
    const parsed = std.json.parseFromSlice(std.json.Value, gpa, json, .{}) catch return null;
    defer parsed.deinit();
    const o = switch (parsed.value) {
        .object => |o| o,
        else => return null,
    };
    const pid: i64 = switch (o.get("pid") orelse return null) {
        .integer => |v| v,
        else => return null,
    };
    if (pid != want_pid) return null;
    const sid = strField(o, "sessionId") orelse return null;
    if (sid.len > id_buf.len) return null;
    @memcpy(id_buf[0..sid.len], sid);
    const bridge = strField(o, "bridgeSessionId") orelse "";
    return .{ .id = id_buf[0..sid.len], .busy = std.mem.eql(u8, strField(o, "status") orelse "", "busy"), .remote = bridge.len > 0 };
}

fn strField(o: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    return switch (o.get(key) orelse return null) {
        .string => |s| s,
        else => null,
    };
}

/// Whether Remote Control is on: a non-empty `bridgeSessionId` in the live file.
pub fn claudeRemoteOn(gpa: std.mem.Allocator, json: []const u8, session_id: []const u8) bool {
    const parsed = std.json.parseFromSlice(std.json.Value, gpa, json, .{}) catch return false;
    defer parsed.deinit();
    const o = switch (parsed.value) {
        .object => |o| o,
        else => return false,
    };
    const sid = strField(o, "sessionId") orelse return false;
    if (!std.mem.eql(u8, sid, session_id)) return false;
    const bridge: []const u8 = strField(o, "bridgeSessionId") orelse "";
    return bridge.len > 0;
}

/// A Claude `settings.json`: `model` and `effortLevel`. Slices are copied into the buffers.
pub const ClaudeSettings = struct { model: ?[]const u8 = null, effort: ?[]const u8 = null };

pub fn claudeSettings(gpa: std.mem.Allocator, json: []const u8, model_buf: []u8, effort_buf: []u8) ClaudeSettings {
    const parsed = std.json.parseFromSlice(std.json.Value, gpa, json, .{}) catch return .{};
    defer parsed.deinit();
    const o = switch (parsed.value) {
        .object => |o| o,
        else => return .{},
    };
    var out = ClaudeSettings{};
    if (strField(o, "model")) |m| if (m.len <= model_buf.len and isRealModel(m)) {
        @memcpy(model_buf[0..m.len], m);
        out.model = model_buf[0..m.len];
    };
    if (strField(o, "effortLevel")) |e| if (e.len <= effort_buf.len) {
        @memcpy(effort_buf[0..e.len], e);
        out.effort = effort_buf[0..e.len];
    };
    return out;
}

pub const KiroSession = struct {
    id_buf: [64]u8 = undefined,
    id_len: usize = 0,
    working: bool = false,
    /// "vibe" or "spec" when the file says so.
    mode: ?[]const u8 = null,
    model_buf: [64]u8 = undefined,
    model_len: usize = 0,
    created_at: i64 = 0,

    pub fn id(self: *const KiroSession) []const u8 {
        return self.id_buf[0..self.id_len];
    }
    pub fn model(self: *const KiroSession) ?[]const u8 {
        return if (self.model_len == 0) null else self.model_buf[0..self.model_len];
    }
};

/// Parses one Kiro `session.json`. With `want_id` the id must match; otherwise `folder` must be one of
/// the workspace paths, the session must have been created at or after `since - 5` (epoch seconds),
/// and an agent named `wf-*` (a Kiro IDE workflow in the same folder) is skipped.
pub fn kiroSession(gpa: std.mem.Allocator, json: []const u8, folder: []const u8, since: i64, want_id: ?[]const u8) ?KiroSession {
    const parsed = std.json.parseFromSlice(std.json.Value, gpa, json, .{}) catch return null;
    defer parsed.deinit();
    const o = switch (parsed.value) {
        .object => |o| o,
        else => return null,
    };
    const sid = strField(o, "id") orelse return null;
    if (sid.len > 64) return null;
    const created = if (strField(o, "createdAt")) |s| parseIso(s) else 0;
    if (want_id) |w| {
        // "*" accepts the file as it is: the caller already found the folder.
        if (!std.mem.eql(u8, w, "*") and !std.mem.eql(u8, w, sid)) return null;
    } else {
        if (!pathsContain(o, "workspacePaths", folder) and !pathsContain(o, "rootPaths", folder)) return null;
        if (std.mem.startsWith(u8, strField(o, "agentMode") orelse "", "wf-")) return null;
        if (created == 0 or created < since - 5) return null;
    }
    var out = KiroSession{ .created_at = created };
    @memcpy(out.id_buf[0..sid.len], sid);
    out.id_len = sid.len;
    out.working = std.mem.eql(u8, strField(o, "status") orelse "", "in_progress");
    if (strField(o, "agentMode")) |m| {
        if (std.mem.eql(u8, m, "vibe")) out.mode = "vibe" else if (std.mem.eql(u8, m, "spec")) out.mode = "spec";
    }
    if (strField(o, "modelId")) |m| if (m.len <= out.model_buf.len and isRealModel(m)) {
        @memcpy(out.model_buf[0..m.len], m);
        out.model_len = m.len;
    };
    return out;
}

fn pathsContain(o: std.json.ObjectMap, key: []const u8, folder: []const u8) bool {
    const v = o.get(key) orelse return false;
    const arr = switch (v) {
        .array => |a| a,
        else => return false,
    };
    for (arr.items) |item| switch (item) {
        .string => |s| if (std.mem.eql(u8, s, folder)) return true,
        else => {},
    };
    return false;
}

/// "2026-12-01T10:43:09.123Z" to epoch seconds (UTC); 0 when it does not parse.
pub fn parseIso(s: []const u8) i64 {
    if (s.len < 19) return 0;
    const y = std.fmt.parseInt(i64, s[0..4], 10) catch return 0;
    const mo = std.fmt.parseInt(i64, s[5..7], 10) catch return 0;
    const d = std.fmt.parseInt(i64, s[8..10], 10) catch return 0;
    const h = std.fmt.parseInt(i64, s[11..13], 10) catch return 0;
    const mi = std.fmt.parseInt(i64, s[14..16], 10) catch return 0;
    const se = std.fmt.parseInt(i64, s[17..19], 10) catch return 0;
    // days from civil (Howard Hinnant)
    const yy = if (mo <= 2) y - 1 else y;
    const era = @divFloor(yy, 400);
    const yoe = yy - era * 400;
    const mp = @mod(mo + 9, 12);
    const doy = @divFloor(153 * mp + 2, 5) + d - 1;
    const doe = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;
    const days = era * 146097 + doe - 719468;
    return days * 86400 + h * 3600 + mi * 60 + se;
}

pub const ContextUse = struct { fraction: f64, used: ?u64 = null, window: ?u64 = null };

/// The number that follows the last occurrence of `needle` in `text`.
fn lastNumberAfter(text: []const u8, needle: []const u8) ?struct { value: f64, at: usize } {
    const pos = std.mem.lastIndexOf(u8, text, needle) orelse return null;
    var i = pos + needle.len;
    const start = i;
    while (i < text.len and (std.ascii.isDigit(text[i]) or text[i] == '.')) i += 1;
    if (i == start) return null;
    const v = std.fmt.parseFloat(f64, text[start..i]) catch return null;
    return .{ .value = v, .at = pos };
}

fn countAfter(text: []const u8, key: []const u8) u64 {
    const r = lastNumberAfter(text, key) orelse return 0;
    return @intFromFloat(r.value);
}

/// Claude: the last assistant reply's `usage` (input plus both cache counts) against the window.
/// shortcut: 200k, or 1M once the context is past 200k or the model id says 1m; Claude's own
/// effective window (where it compacts) is lower, so this reads a little low.
pub fn claudeContext(tail: []const u8) ?ContextUse {
    const r = lastNumberAfter(tail, "\"usage\":{\"input_tokens\":") orelse return null;
    const rest = tail[r.at..@min(tail.len, r.at + 600)];
    const used: u64 = @as(u64, @intFromFloat(r.value)) + countAfter(rest, "\"cache_creation_input_tokens\":") + countAfter(rest, "\"cache_read_input_tokens\":");
    if (used == 0) return null;
    var one_m = used > 200_000;
    if (std.mem.lastIndexOf(u8, tail, "\"model\":\"")) |p| {
        const end = std.mem.indexOfScalarPos(u8, tail, p + 9, '"') orelse tail.len;
        if (std.ascii.findIgnoreCase(tail[p + 9 .. end], "1m") != null) one_m = true;
    }
    const window: u64 = if (one_m) 1_000_000 else 200_000;
    return .{ .fraction = @min(@as(f64, @floatFromInt(used)) / @as(f64, @floatFromInt(window)), 1), .used = used, .window = window };
}

/// Kiro: the last `contextUsage` line of `messages.jsonl`, a percentage of its window.
pub fn kiroContext(tail: []const u8) ?ContextUse {
    const r = lastNumberAfter(tail, "\"key\":\"contextUsage\",\"value\":{\"usagePercentage\":") orelse return null;
    return .{ .fraction = std.math.clamp(r.value / 100, 0, 1) };
}

/// A real model id: starts with a letter or digit, then letters, digits and `._-:/[]`. Claude Code writes the
/// placeholder `<synthetic>` on messages it makes itself (interrupts, API errors); that is not a model.
pub fn isRealModel(m: []const u8) bool {
    if (m.len == 0 or !std.ascii.isAlphanumeric(m[0])) return false;
    for (m) |c| if (!std.ascii.isAlphanumeric(c) and std.mem.indexOfScalar(u8, "._-:/[]", c) == null) return false;
    return true;
}

/// The last real `"model":"..."` of a transcript tail, skipping placeholders like `<synthetic>`; the slice points
/// into `tail`.
pub fn claudeModel(tail: []const u8) ?[]const u8 {
    var end_at = tail.len;
    while (std.mem.lastIndexOf(u8, tail[0..end_at], "\"model\":\"")) |p| {
        const s = p + 9;
        end_at = p;
        const end = std.mem.indexOfScalarPos(u8, tail, s, '"') orelse continue;
        if (isRealModel(tail[s..end])) return tail[s..end];
    }
    return null;
}

/// The string value that follows `key` (given with its opening quote, like `"name":"`) in `text`, up to the next
/// unescaped quote. Null when absent or empty.
fn strAfter(text: []const u8, key: []const u8) ?[]const u8 {
    const p = std.mem.indexOf(u8, text, key) orelse return null;
    const s = p + key.len;
    var i = s;
    while (i < text.len) : (i += 1) {
        if (text[i] == '\\') {
            i += 1;
            continue;
        }
        if (text[i] == '"') break;
    }
    if (i >= text.len or i == s) return null;
    return text[s..i];
}

/// "Edit view.zig": the tool name and what it touches, written into `buf`. A file shows its base name, a shell command
/// its first words. `call` starts at the tool call and may run on past it.
fn actionOf(call: []const u8, name_key: []const u8, path_keys: []const []const u8, buf: []u8) ?[]const u8 {
    const name = strAfter(call, name_key) orelse return null;
    var w = std.Io.Writer.fixed(buf);
    w.writeAll(name) catch return null;
    // The arguments sit within the first part of the call; look no further, so a later call's file is not taken.
    const head = call[0..@min(call.len, 600)];
    for (path_keys) |k| if (strAfter(head, k)) |v| {
        const arg = if (std.mem.eql(u8, k, "\"command\":\"")) v[0..@min(v.len, 28)] else std.fs.path.basename(v);
        w.print(" {s}", .{arg}) catch {};
        break;
    };
    return w.buffered();
}

/// The tool a Claude agent called last, read from the end of its transcript.
pub fn claudeLastAction(tail: []const u8, buf: []u8) ?[]const u8 {
    const p = std.mem.lastIndexOf(u8, tail, "\"type\":\"tool_use\"") orelse return null;
    return actionOf(tail[p..], "\"name\":\"", &.{ "\"file_path\":\"", "\"notebook_path\":\"", "\"command\":\"", "\"pattern\":\"" }, buf);
}

/// The same for a Kiro `messages.jsonl`: the last `toolName` and its `path` or `command`.
pub fn kiroLastAction(tail: []const u8, buf: []u8) ?[]const u8 {
    const p = std.mem.lastIndexOf(u8, tail, "\"toolName\":\"") orelse return null;
    return actionOf(tail[p..], "\"toolName\":\"", &.{ "\"path\":\"", "\"command\":\"" }, buf);
}

test "the last tool call becomes a short action" {
    var b: [48]u8 = undefined;
    const claude =
        \\{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t1","name":"Read","input":{"file_path":"/p/old.zig"}}]}}
        \\{"type":"assistant","message":{"content":[{"type":"text","text":"ok"},{"type":"tool_use","id":"t2","name":"Edit","input":{"file_path":"/p/src/view.zig","old_string":"a"}}]}}
    ;
    try std.testing.expectEqualStrings("Edit view.zig", claudeLastAction(claude, &b).?);
    const bash =
        \\{"type":"tool_use","id":"t3","name":"Bash","input":{"command":"zig build test --summary all"}}
    ;
    try std.testing.expectEqualStrings("Bash zig build test --summary all", claudeLastAction(bash, &b).?);
    try std.testing.expect(claudeLastAction("{\"type\":\"user\"}", &b) == null);
    const kiro =
        \\{"kind":"tool_call","toolName":"fs_write","args":{"path":"/p/a/main.zig","text":"x"}}
    ;
    try std.testing.expectEqualStrings("fs_write main.zig", kiroLastAction(kiro, &b).?);
}

/// Claude's project key: the folder with every character but ASCII letters and digits replaced by `-`.
pub fn claudeProjectKey(folder: []const u8, buf: []u8) ?[]const u8 {
    if (folder.len > buf.len) return null;
    for (folder, 0..) |ch, i| buf[i] = if (std.ascii.isAlphanumeric(ch)) ch else '-';
    return buf[0..folder.len];
}

/// The CLI a foreground process belongs to, from its executable name and (for `node`, `bun`, `deno`,
/// `env`) its script path. The reference design's rule (`ShellTab.swift:121-148`).
pub const Provider = enum { claude, kiro, codex };

pub fn providerOfProcess(exe: []const u8, script: ?[]const u8) ?Provider {
    const base = std.fs.path.basename(exe);
    if (providerOfName(base)) |p| return p;
    const runners = [_][]const u8{ "node", "bun", "deno", "env" };
    for (runners) |r| if (std.mem.eql(u8, base, r)) {
        if (script) |s| return providerOfName(std.fs.path.basename(s));
    };
    return null;
}

/// What the tail of a Codex rollout file (`~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl`) says. A turn starts with an
/// `event_msg` whose payload type is `task_started` and ends with `task_complete` or `turn_aborted` (newer builds may say
/// `turn_started`, `turn_complete`); the newest of these decides `working`. `model` is the last `turn_context` model.
/// Written from the documented layout and codenotch's reading of it; not checked against a real rollout here.
pub const CodexTail = struct { working: ?bool = null, model: ?[]const u8 = null };

pub fn codexTail(tail: []const u8) CodexTail {
    var out = CodexTail{};
    var it = std.mem.splitBackwardsScalar(u8, tail, '\n');
    while (it.next()) |line| {
        if (line.len < 12) continue;
        if (out.working == null and std.mem.indexOf(u8, line, "\"event_msg\"") != null) {
            if (std.mem.indexOf(u8, line, "\"type\":\"task_started\"") != null or std.mem.indexOf(u8, line, "\"type\":\"turn_started\"") != null) {
                out.working = true;
            } else if (std.mem.indexOf(u8, line, "\"type\":\"task_complete\"") != null or std.mem.indexOf(u8, line, "\"type\":\"turn_complete\"") != null or std.mem.indexOf(u8, line, "\"type\":\"turn_aborted\"") != null) {
                out.working = false;
            }
        }
        if (out.model == null and std.mem.indexOf(u8, line, "\"turn_context\"") != null) {
            if (std.mem.indexOf(u8, line, "\"model\":\"")) |p| {
                const s = p + "\"model\":\"".len;
                if (std.mem.indexOfScalarPos(u8, line, s, '"')) |e| if (e > s and e - s <= 64) {
                    out.model = line[s..e];
                };
            }
        }
        if (out.working != null and out.model != null) break;
    }
    return out;
}

/// The session id in a rollout file name `rollout-<time>-<uuid>.jsonl`: the last 36 characters before `.jsonl`.
pub fn codexRolloutId(name: []const u8) ?[]const u8 {
    if (!std.mem.endsWith(u8, name, ".jsonl")) return null;
    const stem = name[0 .. name.len - ".jsonl".len];
    if (stem.len < 36) return null;
    const id = stem[stem.len - 36 ..];
    for (id, 0..) |ch, i| {
        if (i == 8 or i == 13 or i == 18 or i == 23) {
            if (ch != '-') return null;
        } else if (!std.ascii.isHex(ch)) return null;
    }
    return id;
}

test "codex tail: newest turn event decides working; model from turn_context" {
    const t1 = "{\"type\":\"turn_context\",\"payload\":{\"model\":\"gpt-5-codex\"}}\n{\"type\":\"event_msg\",\"payload\":{\"type\":\"task_started\"}}\n";
    try std.testing.expectEqual(@as(?bool, true), codexTail(t1).working);
    try std.testing.expectEqualStrings("gpt-5-codex", codexTail(t1).model.?);
    const t2 = t1 ++ "{\"type\":\"event_msg\",\"payload\":{\"type\":\"task_complete\"}}\n";
    try std.testing.expectEqual(@as(?bool, false), codexTail(t2).working);
    try std.testing.expectEqual(@as(?bool, null), codexTail("{\"type\":\"session_meta\"}\n").working);
    try std.testing.expectEqualStrings("0197aaaa-bbbb-cccc-dddd-eeeeffff0001", codexRolloutId("rollout-2026-12-01T10-00-00-0197aaaa-bbbb-cccc-dddd-eeeeffff0001.jsonl").?);
    try std.testing.expect(codexRolloutId("rollout-x.jsonl") == null);
}

fn providerOfName(name: []const u8) ?Provider {
    if (std.mem.eql(u8, name, "claude")) return .claude;
    if (std.mem.eql(u8, name, "codex")) return .codex;
    if (std.mem.eql(u8, name, "kiro") or std.mem.eql(u8, name, "kiro-cli") or std.mem.eql(u8, name, "kiro-cli-chat")) return .kiro;
    return null;
}

test "claude screen mode reads the footer marker, newest line first" {
    try std.testing.expectEqual(@as(?ClaudeMode, .plan), claudeScreenMode("hello\n  ⏸ plan mode on (shift+tab to cycle)\n"));
    try std.testing.expectEqual(@as(?ClaudeMode, .acceptEdits), claudeScreenMode("x\n⏵⏵ accept edits on (shift+tab)\n"));
    try std.testing.expectEqual(@as(?ClaudeMode, .auto), claudeScreenMode("Auto mode on"));
    try std.testing.expectEqual(@as(?ClaudeMode, .bypassPermissions), claudeScreenMode("bypass permissions on"));
    try std.testing.expectEqual(@as(?ClaudeMode, .dontAsk), claudeScreenMode("don't ask on"));
    try std.testing.expectEqual(@as(?ClaudeMode, .default), claudeScreenMode("manual mode on"));
    try std.testing.expectEqual(@as(?ClaudeMode, .default), claudeScreenMode("  ? for shortcuts\n"));
    try std.testing.expectEqual(@as(?ClaudeMode, null), claudeScreenMode("Select a model\n  1. Default\n"));
    // A marker older than the last six lines is ignored.
    try std.testing.expectEqual(@as(?ClaudeMode, null), claudeScreenMode("plan mode on\na\nb\nc\nd\ne\nf\n"));
    // The newest marker wins when two are on screen.
    try std.testing.expectEqual(@as(?ClaudeMode, .auto), claudeScreenMode("plan mode on\nauto mode on\n"));
}

test "kiro footer gives mode, model and effort" {
    const f = kiroFooter("blah\nDefault · claude-sonnet-5.5 · approve for me · high · ◔ 2%      ~/Developer\n").?;
    try std.testing.expectEqualStrings("vibe", f.mode.?);
    try std.testing.expectEqualStrings("claude-sonnet-5.5", f.model.?);
    try std.testing.expectEqualStrings("high", f.effort.?);
    const g = kiroFooter("Spec · auto · approve for me · ◔ 40%").?;
    try std.testing.expectEqualStrings("spec", g.mode.?);
    try std.testing.expect(g.effort == null);
    try std.testing.expect(kiroFooter("no footer here\n50% done") == null);
    try std.testing.expect(kiroFooter("a · b · c without percent") == null);
}

test "claude draft: empty, one line, many lines, no box" {
    const rule = "────────────────────────────────────────";
    const empty = rule ++ "\n❯ \n" ++ rule ++ "\n  ? for shortcuts";
    try std.testing.expect(claudeDraft(empty) == .empty);
    const one = "output\n" ++ rule ++ "\n❯ fix the bug\n" ++ rule ++ "\n";
    switch (claudeDraft(one)) {
        .one_line => |t| try std.testing.expectEqualStrings("fix the bug", t),
        else => return error.TestUnexpectedResult,
    }
    const multi = rule ++ "\n❯ line a\n  line b\n" ++ rule;
    try std.testing.expect(claudeDraft(multi) == .multi_line);
    try std.testing.expect(claudeDraft("Select a model\n1. Default\n") == .no_box);
    try std.testing.expect(claudeDraft(rule ++ "\nonly one rule") == .no_box);
}

test "claude live file: busy, wrong session, bad json" {
    const gpa = std.testing.allocator;
    const j = "{\"pid\":4242,\"sessionId\":\"abc\",\"status\":\"busy\",\"cwd\":\"/x\"}";
    const l = claudeLiveFile(gpa, j, "abc").?;
    try std.testing.expectEqual(@as(i64, 4242), l.pid);
    try std.testing.expect(l.busy);
    try std.testing.expect(claudeLiveFile(gpa, j, "zzz") == null);
    try std.testing.expect(claudeLiveFile(gpa, "not json", "abc") == null);
    const idle = claudeLiveFile(gpa, "{\"pid\":1,\"sessionId\":\"abc\",\"status\":\"idle\"}", "abc").?;
    try std.testing.expect(!idle.busy);
    try std.testing.expect(!claudeRemoteOn(gpa, j, "abc"));
    try std.testing.expect(claudeRemoteOn(gpa, "{\"sessionId\":\"abc\",\"bridgeSessionId\":\"br_1\"}", "abc"));
    var buf: [64]u8 = undefined;
    const by = claudeLiveBySessionPid(gpa, j, 4242, &buf).?;
    try std.testing.expectEqualStrings("abc", by.id);
    try std.testing.expect(claudeLiveBySessionPid(gpa, j, 1, &buf) == null);
}

test "claude settings give model and effort" {
    var mb: [32]u8 = undefined;
    var eb: [16]u8 = undefined;
    const s = claudeSettings(std.testing.allocator, "{\"model\":\"opus\",\"effortLevel\":\"high\",\"x\":1}", &mb, &eb);
    try std.testing.expectEqualStrings("opus", s.model.?);
    try std.testing.expectEqualStrings("high", s.effort.?);
    const none = claudeSettings(std.testing.allocator, "[]", &mb, &eb);
    try std.testing.expect(none.model == null);
}

test "kiro session matches by folder and creation time, skips wf agents" {
    const gpa = std.testing.allocator;
    const j = "{\"id\":\"sess_1\",\"status\":\"in_progress\",\"modelId\":\"auto\",\"agentMode\":\"spec\",\"createdAt\":\"2026-12-01T10:00:00.250Z\",\"workspacePaths\":[\"/w/a\"]}";
    const since = parseIso("2026-12-01T10:00:00Z");
    const s = kiroSession(gpa, j, "/w/a", since, null).?;
    try std.testing.expectEqualStrings("sess_1", s.id());
    try std.testing.expect(s.working);
    try std.testing.expectEqualStrings("spec", s.mode.?);
    try std.testing.expectEqualStrings("auto", s.model().?);
    try std.testing.expect(kiroSession(gpa, j, "/w/b", since, null) == null);
    try std.testing.expect(kiroSession(gpa, j, "/w/a", since + 600, null) == null);
    try std.testing.expect(kiroSession(gpa, j, "/other", 0, "sess_1") != null);
    try std.testing.expect(kiroSession(gpa, j, "/w/a", since, "sess_2") == null);
    const wf = "{\"id\":\"s\",\"agentMode\":\"wf-coder\",\"createdAt\":\"2026-12-01T10:00:00Z\",\"workspacePaths\":[\"/w/a\"]}";
    try std.testing.expect(kiroSession(gpa, wf, "/w/a", since, null) == null);
}

test "iso time parses to epoch seconds" {
    try std.testing.expectEqual(@as(i64, 0), parseIso("1970-01-01T00:00:00Z"));
    try std.testing.expectEqual(@as(i64, 1764582189), parseIso("2025-12-01T09:43:09.5Z"));
    try std.testing.expectEqual(@as(i64, 0), parseIso("bad"));
}

test "context readers" {
    const c = claudeContext("{\"message\":{\"model\":\"claude-opus\",\"usage\":{\"input_tokens\":10,\"cache_creation_input_tokens\":20000,\"cache_read_input_tokens\":30000,\"output_tokens\":5}}}").?;
    try std.testing.expectEqual(@as(?u64, 50010), c.used);
    try std.testing.expectEqual(@as(?u64, 200_000), c.window);
    try std.testing.expect(c.fraction > 0.25 and c.fraction < 0.26);
    const big = claudeContext("\"usage\":{\"input_tokens\":300000").?;
    try std.testing.expectEqual(@as(?u64, 1_000_000), big.window);
    const m = claudeContext("\"model\":\"claude-opus-4[1m]\" \"usage\":{\"input_tokens\":1000").?;
    try std.testing.expectEqual(@as(?u64, 1_000_000), m.window);
    try std.testing.expect(claudeContext("nothing") == null);
    const k = kiroContext("{\"key\":\"contextUsage\",\"value\":{\"usagePercentage\":12.5}}\n{\"key\":\"contextUsage\",\"value\":{\"usagePercentage\":42.25}}").?;
    try std.testing.expectEqual(@as(f64, 0.4225), k.fraction);
    try std.testing.expect(kiroContext("") == null);
    try std.testing.expectEqualStrings("m2", claudeModel("\"model\":\"m1\" \"model\":\"m2\"").?);
    // A trailing `<synthetic>` placeholder is skipped back to the last real model; none left gives null.
    try std.testing.expectEqualStrings("claude-opus-4-5", claudeModel("\"model\":\"claude-opus-4-5\" \"model\":\"<synthetic>\"").?);
    try std.testing.expect(claudeModel("\"model\":\"<synthetic>\"") == null);
    try std.testing.expect(!isRealModel("<synthetic>") and !isRealModel("") and isRealModel("claude-opus-4-5[1m]"));
}

test "project key and process names" {
    var b: [64]u8 = undefined;
    try std.testing.expectEqualStrings("-Users-x-Developer-my-app", claudeProjectKey("/Users/x/Developer/my_app", &b).?);
    try std.testing.expectEqual(@as(?Provider, .claude), providerOfProcess("/usr/local/bin/claude", null));
    try std.testing.expectEqual(@as(?Provider, .kiro), providerOfProcess("kiro-cli-chat", null));
    try std.testing.expectEqual(@as(?Provider, .claude), providerOfProcess("/usr/bin/node", "/x/bin/claude"));
    try std.testing.expectEqual(@as(?Provider, null), providerOfProcess("/usr/bin/vim", "claude"));
    try std.testing.expectEqual(@as(?Provider, null), providerOfProcess("/usr/bin/node", "/x/server.js"));
}

// The files a Claude turn changed, read from the session transcript the CLI keeps.
// Only reads text it is given; nothing here opens or writes a CLI file.

pub const FileTouch = struct { path: []const u8, added: usize, removed: usize, writing: bool = false };

fn splitLines(a: std.mem.Allocator, s: []const u8) ![]const []const u8 {
    if (s.len == 0) return &.{};
    var l: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, s, '\n');
    while (it.next()) |x| try l.append(a, x);
    if (s[s.len - 1] == '\n') _ = l.pop();
    return l.items;
}

/// Lines added and removed when `old` becomes `new`: the lines both share at the start and the end are not counted.
fn changedLines(a: std.mem.Allocator, old: []const u8, new: []const u8) !struct { added: usize, removed: usize } {
    const o = try splitLines(a, old);
    const n = try splitLines(a, new);
    var head: usize = 0;
    while (head < o.len and head < n.len and std.mem.eql(u8, o[head], n[head])) head += 1;
    var tail: usize = 0;
    while (tail < o.len - head and tail < n.len - head and std.mem.eql(u8, o[o.len - 1 - tail], n[n.len - 1 - tail])) tail += 1;
    return .{ .added = n.len - head - tail, .removed = o.len - head - tail };
}

fn jsonStr(v: std.json.Value, key: []const u8) ?[]const u8 {
    if (v != .object) return null;
    const f = v.object.get(key) orelse return null;
    return if (f == .string) f.string else null;
}

fn addTouch(a: std.mem.Allocator, out: *std.ArrayList(FileTouch), path: []const u8, added: usize, removed: usize) !usize {
    for (out.items, 0..) |*t, i| if (std.mem.eql(u8, t.path, path)) {
        t.added += added;
        t.removed += removed;
        return i;
    };
    try out.append(a, .{ .path = try a.dupe(u8, path), .added = added, .removed = removed });
    return out.items.len - 1;
}

/// `tail` is the end of a Claude session transcript (JSON lines). Fills `out` with the files the latest turn (from the last
/// prompt of the person) changed with Edit, MultiEdit, Write or NotebookEdit, counting lines; a file whose tool call has no
/// result yet is `writing`. A partial first line is skipped. Strings in `out` live in `a`.
pub fn claudeTurnTouches(a: std.mem.Allocator, tail: []const u8, out: *std.ArrayList(FileTouch)) !void {
    var open = std.StringHashMap(usize).init(a);
    var it = std.mem.splitScalar(u8, tail, '\n');
    while (it.next()) |line| {
        const is_user = std.mem.indexOf(u8, line, "\"type\":\"user\"") != null;
        if (!is_user and std.mem.indexOf(u8, line, "\"tool_use\"") == null) continue;
        const root = std.json.parseFromSliceLeaky(std.json.Value, a, line, .{}) catch continue;
        if (root != .object) continue;
        if (root.object.get("isSidechain")) |sc| if (sc == .bool and sc.bool) continue;
        const msg = root.object.get("message") orelse continue;
        if (msg != .object) continue;
        const content = msg.object.get("content") orelse continue;
        if (is_user) {
            if (root.object.get("isMeta")) |m| if (m == .bool and m.bool) continue;
            var prompt = false;
            if (content == .string) prompt = content.string.len > 0 else if (content == .array) {
                for (content.array.items) |b| {
                    const ty = jsonStr(b, "type") orelse continue;
                    if (std.mem.eql(u8, ty, "tool_result")) {
                        if (jsonStr(b, "tool_use_id")) |id| _ = open.remove(id);
                    } else if (std.mem.eql(u8, ty, "text") or std.mem.eql(u8, ty, "image")) prompt = true;
                }
            }
            if (prompt) {
                out.clearRetainingCapacity();
                open.clearRetainingCapacity();
            }
            continue;
        }
        if (content != .array) continue;
        for (content.array.items) |b| {
            const ty = jsonStr(b, "type") orelse continue;
            if (!std.mem.eql(u8, ty, "tool_use")) continue;
            const name = jsonStr(b, "name") orelse continue;
            const input = b.object.get("input") orelse continue;
            const path = jsonStr(input, "file_path") orelse jsonStr(input, "notebook_path") orelse continue;
            var added: usize = 0;
            var removed: usize = 0;
            if (std.mem.eql(u8, name, "Write")) {
                added = (try splitLines(a, jsonStr(input, "content") orelse "")).len;
            } else if (std.mem.eql(u8, name, "Edit")) {
                const c = try changedLines(a, jsonStr(input, "old_string") orelse "", jsonStr(input, "new_string") orelse "");
                added = c.added;
                removed = c.removed;
            } else if (std.mem.eql(u8, name, "MultiEdit")) {
                if (input.object.get("edits")) |edits| if (edits == .array) for (edits.array.items) |e| {
                    const c = try changedLines(a, jsonStr(e, "old_string") orelse "", jsonStr(e, "new_string") orelse "");
                    added += c.added;
                    removed += c.removed;
                };
            } else if (!std.mem.eql(u8, name, "NotebookEdit")) continue;
            const idx = try addTouch(a, out, path, added, removed);
            if (jsonStr(b, "id")) |id| try open.put(try a.dupe(u8, id), idx);
        }
    }
    var left = open.valueIterator();
    while (left.next()) |idx| out.items[idx.*].writing = true;
}

/// The same for the end of a Kiro `messages.jsonl`. The write tools are read from real session files (read only): a
/// `tool_call` payload with `toolName` `fs_write` (args `path`, `text`: the whole file), `fs_append` (`path`, `text`)
/// and `str_replace` (`path`, `oldStr`, `newStr`); its `tool_result` has the same `toolCallId`. A `user` payload starts a
/// turn. Another tool that writes (a shell command) is not seen, as with Claude.
pub fn kiroTurnTouches(a: std.mem.Allocator, tail: []const u8, out: *std.ArrayList(FileTouch)) !void {
    var open = std.StringHashMap(usize).init(a);
    var seen = std.StringHashMap(void).init(a);
    var it = std.mem.splitScalar(u8, tail, '\n');
    while (it.next()) |line| {
        const user = std.mem.indexOf(u8, line, "\"payload\":{\"type\":\"user\"") != null;
        const call = std.mem.indexOf(u8, line, "\"payload\":{\"type\":\"tool_call\"") != null;
        const res = std.mem.indexOf(u8, line, "\"payload\":{\"type\":\"tool_result\"") != null;
        if (!user and !call and !res) continue;
        const root = std.json.parseFromSliceLeaky(std.json.Value, a, line, .{}) catch continue;
        if (root != .object) continue;
        const pl = root.object.get("payload") orelse continue;
        if (pl != .object) continue;
        if (user) {
            out.clearRetainingCapacity();
            open.clearRetainingCapacity();
            seen.clearRetainingCapacity();
            continue;
        }
        const id = jsonStr(pl, "toolCallId") orelse continue;
        if (res) {
            _ = open.remove(id);
            continue;
        }
        if (seen.contains(id)) continue;
        const name = jsonStr(pl, "toolName") orelse continue;
        const args = pl.object.get("args") orelse continue;
        if (args != .object) continue;
        const path = jsonStr(args, "path") orelse jsonStr(pl, "filePath") orelse continue;
        var added: usize = 0;
        var removed: usize = 0;
        if (std.mem.eql(u8, name, "fs_write") or std.mem.eql(u8, name, "fs_append")) {
            added = (try splitLines(a, jsonStr(args, "text") orelse "")).len;
        } else if (std.mem.eql(u8, name, "str_replace")) {
            const c = try changedLines(a, jsonStr(args, "oldStr") orelse "", jsonStr(args, "newStr") orelse "");
            added = c.added;
            removed = c.removed;
        } else continue;
        try seen.put(try a.dupe(u8, id), {});
        const idx = try addTouch(a, out, path, added, removed);
        try open.put(try a.dupe(u8, id), idx);
    }
    var left = open.valueIterator();
    while (left.next()) |idx| out.items[idx.*].writing = true;
}

test "a Kiro turn's writes count lines and a call without a result is writing" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const log =
        \\{"id":"1","payload":{"type":"user","content":"first"}}
        \\{"id":"2","payload":{"type":"tool_call","toolCallId":"c0","toolName":"fs_write","args":{"path":"/p/old.txt","text":"x\n"}}}
        \\{"id":"3","payload":{"type":"user","content":"second"}}
        \\{"id":"4","payload":{"type":"tool_call","toolCallId":"c1","toolName":"str_replace","args":{"path":"/p/a.zig","oldStr":"keep\nold1\nold2\nend","newStr":"keep\nnew\nend"}}}
        \\{"id":"5","payload":{"type":"tool_result","toolCallId":"c1","content":"ok"}}
        \\{"id":"6","payload":{"type":"tool_call","toolCallId":"c2","toolName":"fs_append","args":{"path":"/p/b.txt","text":"a\nb\n"}}}
        \\{"id":"7","payload":{"type":"tool_call","toolCallId":"c3","toolName":"execute_bash","args":{"command":"ls"}}}
        \\{"id":"8","payload":{"type":"tool_call","toolCallId":"c2","toolName":"fs_append","args":{"path":"/p/b.txt","text":"a\nb\n"}}}
    ;
    var out: std.ArrayList(FileTouch) = .empty;
    try kiroTurnTouches(a, log, &out);
    try std.testing.expectEqual(@as(usize, 2), out.items.len);
    try std.testing.expectEqualStrings("/p/a.zig", out.items[0].path);
    try std.testing.expectEqual(@as(usize, 1), out.items[0].added);
    try std.testing.expectEqual(@as(usize, 2), out.items[0].removed);
    try std.testing.expect(!out.items[0].writing);
    try std.testing.expectEqual(@as(usize, 2), out.items[1].added);
    try std.testing.expect(out.items[1].writing);
}

test "a turn's edits count lines, a later prompt starts a new turn, a call with no result is writing" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const log =
        \\{"type":"user","message":{"role":"user","content":"first prompt"}}
        \\{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t0","name":"Write","input":{"file_path":"/p/old.txt","content":"x\n"}}]}}
        \\{"type":"user","message":{"role":"user","content":[{"type":"text","text":"second prompt"}]}}
        \\{"type":"assistant","message":{"content":[{"type":"text","text":"ok"},{"type":"tool_use","id":"t1","name":"Edit","input":{"file_path":"/p/a.zig","old_string":"keep\nold1\nold2\nend","new_string":"keep\nnew\nend"}}]}}
        \\{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"done"}]}}
        \\{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t2","name":"Write","input":{"file_path":"/p/b.txt","content":"a\nb\nc\n"}},{"type":"tool_use","id":"t3","name":"MultiEdit","input":{"file_path":"/p/a.zig","edits":[{"old_string":"x","new_string":"x\ny"}]}}]}}
        \\{"type":"assistant","isSidechain":true,"message":{"content":[{"type":"tool_use","id":"t9","name":"Write","input":{"file_path":"/p/side.txt","content":"z"}}]}}
    ;
    var out: std.ArrayList(FileTouch) = .empty;
    try claudeTurnTouches(a, log, &out);
    try std.testing.expectEqual(@as(usize, 2), out.items.len);
    try std.testing.expectEqualStrings("/p/a.zig", out.items[0].path);
    // Edit: old1, old2 became new (2 removed, 1 added); MultiEdit adds one line.
    try std.testing.expectEqual(@as(usize, 2), out.items[0].added);
    try std.testing.expectEqual(@as(usize, 2), out.items[0].removed);
    try std.testing.expect(out.items[0].writing); // t3 has no result
    try std.testing.expectEqualStrings("/p/b.txt", out.items[1].path);
    try std.testing.expectEqual(@as(usize, 3), out.items[1].added);
    try std.testing.expect(out.items[1].writing);
}

test "no tool calls and a cut first line give no touches" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var out: std.ArrayList(FileTouch) = .empty;
    try claudeTurnTouches(arena.allocator(), "ntent\":\"x\"}]}}\n{\"type\":\"user\",\"message\":{\"content\":\"hi\"}}", &out);
    try std.testing.expectEqual(@as(usize, 0), out.items.len);
}
