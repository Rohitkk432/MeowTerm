//! Lists the sessions the CLIs keep: Claude's `<config>/projects/*/<id>.jsonl` and Kiro's session
//! folders or `kiro-cli chat --list-sessions --format json`. Everything is read only. The parsers
//! take text so they are tested with fixtures; the scanners add only file reading around them.
//! shortcut: no cache between scans, each scan re-reads 2 x 128 KB per Claude file. Add a
//! (path, size, mtime) cache when a history of thousands of sessions feels slow.
const std = @import("std");
const files = @import("session_files.zig");
const accounts = @import("accounts.zig");
const acctmap = @import("acctmap.zig");
const fsutil = @import("fsutil.zig");
const history = @import("../model/history.zig");

pub const Summary = history.Summary;
pub const chunk = 128 * 1024;

const ClaudeInfo = struct { title: []const u8, updated: i64, created: i64, cwd: []const u8, branch: []const u8 = "", prompt: []const u8 = "" };

fn jsonStrAfter(line: []const u8, key: []const u8) ?[]const u8 {
    const p = std.mem.indexOf(u8, line, key) orelse return null;
    const s = p + key.len;
    const e = std.mem.indexOfScalarPos(u8, line, s, '"') orelse return null;
    return line[s..e];
}

fn firstLine(s: []const u8) []const u8 {
    const t = std.mem.trim(u8, s, " \t\r\n");
    const e = std.mem.indexOfScalar(u8, t, '\n') orelse t.len;
    return std.mem.trim(u8, t[0..e], " \t\r");
}

/// The prompt text of a `user` line: `message.content` as a string, or the first `text` part.
/// Text starting with `<` (command caveats, tool results) never titles a chat.
fn promptOf(arena: std.mem.Allocator, line: []const u8) ?[]const u8 {
    const parsed = std.json.parseFromSlice(std.json.Value, arena, line, .{}) catch return null;
    const root = switch (parsed.value) {
        .object => |o| o,
        else => return null,
    };
    const msg = switch (root.get("message") orelse return null) {
        .object => |o| o,
        else => return null,
    };
    const content = msg.get("content") orelse return null;
    var text: ?[]const u8 = null;
    switch (content) {
        .string => |s| text = s,
        .array => |a| for (a.items) |part| {
            if (part != .object) continue;
            const t = part.object.get("type") orelse continue;
            if (t != .string or !std.mem.eql(u8, t.string, "text")) continue;
            const tx = part.object.get("text") orelse continue;
            if (tx == .string) {
                text = tx.string;
                break;
            }
        },
        else => {},
    }
    const t = text orelse return null;
    if (std.mem.startsWith(u8, t, "<")) return null;
    const l = firstLine(t);
    return if (l.len == 0) null else l;
}

const Acc = struct {
    custom: ?[]const u8 = null,
    ai: ?[]const u8 = null,
    prompt: ?[]const u8 = null,
    updated: i64 = 0,
    created: i64 = 0,
    cwd: ?[]const u8 = null,
    branch: ?[]const u8 = null,
};

fn feed(arena: std.mem.Allocator, buf: []const u8, drop_first: bool, st: *Acc) void {
    var it = std.mem.splitScalar(u8, buf, '\n');
    var first = true;
    while (it.next()) |line| {
        if (first) {
            first = false;
            if (drop_first) continue;
        }
        if (line.len < 8) continue;
        if (st.cwd == null) if (jsonStrAfter(line, "\"cwd\":\"")) |c| {
            st.cwd = arena.dupe(u8, c) catch null;
        };
        if (st.branch == null) if (jsonStrAfter(line, "\"gitBranch\":\"")) |b| {
            if (b.len > 0) st.branch = arena.dupe(u8, b) catch null;
        };
        if (std.mem.indexOf(u8, line, "\"type\":\"custom-title\"") != null) {
            if (jsonStrAfter(line, "\"customTitle\":\"")) |t| st.custom = arena.dupe(u8, t) catch st.custom;
        } else if (std.mem.indexOf(u8, line, "\"type\":\"ai-title\"") != null) {
            if (jsonStrAfter(line, "\"aiTitle\":\"")) |t| st.ai = arena.dupe(u8, t) catch st.ai;
        } else {
            const user = std.mem.indexOf(u8, line, "\"type\":\"user\"") != null;
            const asst = std.mem.indexOf(u8, line, "\"type\":\"assistant\"") != null;
            if (!user and !asst) continue;
            if (jsonStrAfter(line, "\"timestamp\":\"")) |ts| {
                const v = files.parseIso(ts);
                if (v > st.updated) st.updated = v;
                if (st.created == 0 or (v > 0 and v < st.created)) st.created = v;
            }
            if (user and st.prompt == null and std.mem.indexOf(u8, line, "\"isSidechain\":true") == null and std.mem.indexOf(u8, line, "\"isMeta\":true") == null) {
                st.prompt = promptOf(arena, line);
            }
        }
    }
}

/// Title (rename, else AI title, else the first prompt's first line) and the last message's time from
/// the head and tail of a transcript. Null when nothing was ever said. `partial_tail` is true when the
/// tail starts mid-file, so its first line is cut and skipped.
pub fn claudeSummary(arena: std.mem.Allocator, head: []const u8, tail: []const u8, partial_tail: bool) ?ClaudeInfo {
    var st: Acc = .{};
    feed(arena, head, false, &st);
    feed(arena, tail, partial_tail, &st);
    const title = st.custom orelse st.ai orelse st.prompt orelse return null;
    return .{ .title = title, .updated = st.updated, .created = st.created, .cwd = st.cwd orelse "", .branch = st.branch orelse "", .prompt = if (st.custom orelse st.ai) |_| st.prompt orelse "" else "" };
}

/// Scans every project folder of Claude's config directory. `only_key` limits it to one project key.
pub fn scanClaude(arena: std.mem.Allocator, only_key: ?[]const u8, extra: *const accounts.List) []Summary {
    var out: std.ArrayList(Summary) = .empty;
    var cb: [512]u8 = undefined;
    const main = fsutil.claudeDir(&cb);
    // Logins made by claude-multi share the main login's `projects` folder, so a transcript's login comes from the logins' own
    // history files (agent/acctmap.zig). A login with a folder of its own is scanned as before.
    var dirs: [accounts.max_extra][]const u8 = undefined;
    for (extra.list(), 0..) |*l, i| dirs[i] = l.dirText();
    const map = acctmap.build(arena, dirs[0..extra.n]);
    if (main) |cdir| {
        const first = out.items.len;
        scanClaudeDir(arena, cdir, 0, only_key, &out);
        for (out.items[first..]) |*sm| sm.account = map.ownerOf(sm.id);
    }
    for (extra.list(), 0..) |*l, i| {
        if (main) |m| if (acctmap.sharesProjects(m, l.dirText())) continue;
        scanClaudeDir(arena, l.dirText(), @intCast(i + 1), only_key, &out);
    }
    return out.items;
}

fn scanClaudeDir(arena: std.mem.Allocator, cdir: []const u8, acct: u8, only_key: ?[]const u8, out: *std.ArrayList(Summary)) void {
    var pb: [700]u8 = undefined;
    const projects = fsutil.pathZ(&pb, "{s}/projects", .{cdir}) orelse return;
    var dirs = fsutil.listDir(arena, projects);
    for (dirs.items) |d| {
        if (only_key) |k| if (!std.mem.eql(u8, k, d)) continue;
        var db: [900]u8 = undefined;
        const dpath = fsutil.pathZ(&db, "{s}/{s}", .{ projects, d }) orelse continue;
        const names = fsutil.listDir(arena, dpath);
        for (names.items) |n| {
            if (!std.mem.endsWith(u8, n, ".jsonl")) continue;
            // Old Claude builds wrote sub-agent transcripts as `agent-*.jsonl` beside the sessions.
            if (std.mem.startsWith(u8, n, "agent-")) continue;
            var fb: [1100]u8 = undefined;
            const fpath = fsutil.pathZ(&fb, "{s}/{s}", .{ dpath, n }) orelse continue;
            const ends = fsutil.headTail(arena, fpath, chunk) orelse continue;
            const info = claudeSummary(arena, ends.head, ends.tail, ends.tail.len > 0) orelse continue;
            const st = fsutil.stat(fpath);
            const id = arena.dupe(u8, n[0 .. n.len - ".jsonl".len]) catch continue;
            out.append(arena, .{
                .provider = .claude,
                .id = id,
                .title = clip(info.title),
                .updated = if (info.updated > 0) info.updated else if (st) |s| s.mtime else 0,
                .created = info.created,
                .folder = info.cwd,
                .branch = info.branch,
                .prompt = info.prompt,
                .path = arena.dupe(u8, fpath) catch "",
                .account = acct,
            }) catch break;
        }
    }
    _ = &dirs;
}

/// Codex rollout files: `<codex home>/sessions/YYYY/MM/DD/rollout-<time>-<uuid>.jsonl`. Each line is
/// `{"timestamp":..., "type":"session_meta"|"event_msg"|"response_item"|"turn_context", "payload":{...}}`.
/// The first line (`session_meta`) carries `payload.id` and `payload.cwd`; the user's prompt is the `event_msg`
/// whose payload type is `user_message` (field `message`). Written from the documented layout; not checked against a
/// real file here (Codex was signed out on the build machine).
pub const CodexInfo = struct { id: []const u8, title: []const u8, updated: i64, created: i64, cwd: []const u8 };

pub fn codexSummary(arena: std.mem.Allocator, head: []const u8, tail: []const u8) ?CodexInfo {
    var id: []const u8 = "";
    var cwd: []const u8 = "";
    var prompt: ?[]const u8 = null;
    var created: i64 = 0;
    var it = std.mem.splitScalar(u8, head, '\n');
    while (it.next()) |line| {
        if (line.len < 8 or line[0] != '{') continue;
        const is_meta = std.mem.indexOf(u8, line, "\"type\":\"session_meta\"") != null;
        const is_user = std.mem.indexOf(u8, line, "\"type\":\"user_message\"") != null;
        if (!is_meta and !is_user) continue;
        const parsed = std.json.parseFromSlice(std.json.Value, arena, line, .{}) catch continue;
        if (parsed.value != .object) continue;
        const o = parsed.value.object;
        const pl = o.get("payload") orelse continue;
        if (pl != .object) continue;
        if (is_meta and id.len == 0) {
            id = pickStr(pl.object, &.{"id"}) orelse "";
            cwd = pickStr(pl.object, &.{"cwd"}) orelse "";
            created = timeOf(pl.object.get("timestamp"));
            if (created == 0) created = timeOf(o.get("timestamp"));
        } else if (is_user and prompt == null) {
            const m = pickStr(pl.object, &.{"message"}) orelse continue;
            if (std.mem.startsWith(u8, m, "<")) continue;
            const l = firstLine(m);
            if (l.len > 0) prompt = l;
        }
        if (id.len > 0 and prompt != null) break;
    }
    if (id.len == 0) return null;
    var updated = created;
    var rit = std.mem.splitBackwardsScalar(u8, tail, '\n');
    while (rit.next()) |line| {
        if (jsonStrAfter(line, "\"timestamp\":\"")) |ts| {
            const v = files.parseIso(ts);
            if (v > 0) {
                if (v > updated) updated = v;
                break;
            }
        }
    }
    return .{ .id = id, .title = prompt orelse "Untitled", .updated = updated, .created = created, .cwd = cwd };
}

/// Walks the dated folders of Codex's `sessions` directory.
pub fn scanCodex(arena: std.mem.Allocator) []Summary {
    var out: std.ArrayList(Summary) = .empty;
    var cb: [512]u8 = undefined;
    const cdir = fsutil.codexDir(&cb) orelse return &.{};
    var rb: [600]u8 = undefined;
    const root = fsutil.pathZ(&rb, "{s}/sessions", .{cdir}) orelse return &.{};
    for (fsutil.listDir(arena, root).items) |y| {
        var yb: [700]u8 = undefined;
        const yp = fsutil.pathZ(&yb, "{s}/{s}", .{ root, y }) orelse continue;
        for (fsutil.listDir(arena, yp).items) |m| {
            var mb: [800]u8 = undefined;
            const mp = fsutil.pathZ(&mb, "{s}/{s}", .{ yp, m }) orelse continue;
            for (fsutil.listDir(arena, mp).items) |d| {
                var db: [900]u8 = undefined;
                const dp = fsutil.pathZ(&db, "{s}/{s}", .{ mp, d }) orelse continue;
                for (fsutil.listDir(arena, dp).items) |n| {
                    if (!std.mem.startsWith(u8, n, "rollout-") or !std.mem.endsWith(u8, n, ".jsonl")) continue;
                    var fb: [1100]u8 = undefined;
                    const fpath = fsutil.pathZ(&fb, "{s}/{s}", .{ dp, n }) orelse continue;
                    const ends = fsutil.headTail(arena, fpath, chunk) orelse continue;
                    const info = codexSummary(arena, ends.head, ends.tail) orelse continue;
                    const st = fsutil.stat(fpath);
                    out.append(arena, .{
                        .provider = .codex,
                        .id = info.id,
                        .title = clip(info.title),
                        .updated = if (info.updated > 0) info.updated else if (st) |s| s.mtime else 0,
                        .created = info.created,
                        .folder = info.cwd,
                        .path = arena.dupe(u8, fpath) catch "",
                    }) catch return out.items;
                }
            }
        }
    }
    return out.items;
}

fn clip(s: []const u8) []const u8 {
    return history.clampTitle(s);
}

fn pickStr(o: std.json.ObjectMap, keys: []const []const u8) ?[]const u8 {
    for (keys) |k| if (o.get(k)) |v| if (v == .string) return v.string;
    return null;
}

fn timeOf(v: ?std.json.Value) i64 {
    const x = v orelse return 0;
    return switch (x) {
        .string => |s| files.parseIso(s),
        .integer => |i| if (i > 100_000_000_000) @divFloor(i, 1000) else i,
        .float => |f| if (f > 1e11) @intFromFloat(f / 1000) else @intFromFloat(f),
        else => 0,
    };
}

/// A Kiro sub-agent session carries `rootConversationId`, the id of the main session that spawned it,
/// and that id differs from its own. Main sessions have no such field (checked on 3,592 session.json
/// files: 220 have it, none equal to their own id). `wf-*` workflow agents stay hidden as before.
fn kiroIsSub(o: std.json.ObjectMap, id: []const u8) bool {
    if (std.mem.startsWith(u8, pickStr(o, &.{"agentMode"}) orelse "", "wf-")) return true;
    const root = pickStr(o, &.{"rootConversationId"}) orelse return false;
    return root.len > 0 and !std.mem.eql(u8, root, id);
}

/// Whether the user started this session in an interactive `kiro-cli chat`. Every session.json has
/// `_meta.kiro`; interactive chats write `executionTarget` there (`policyPreset` in the September 2026
/// format). Sessions made by other programs do not: Kiro Crew and other ACP clients (they add
/// `customAgents`), `/usage` probes run in a temp folder, and scripted prompts (`_meta.kiro` empty).
/// Checked on 3,648 files: 32 carry a marker, none of them `customAgents`.
/// shortcut: a file with no `_meta` at all (an older or hand-written one) counts as the user's, until
/// a format without `_meta` shows up in the real store.
fn kiroUserStarted(o: std.json.ObjectMap) bool {
    const meta = o.get("_meta") orelse return true;
    if (meta != .object) return true;
    const k = meta.object.get("kiro") orelse return false;
    if (k != .object) return false;
    if (k.object.get("customAgents") != null) return false;
    return k.object.get("executionTarget") != null or k.object.get("policyPreset") != null;
}

/// `kiro-cli chat --list-sessions --format json`:
/// `[{"cwd":..., "sessions":[{"sessionId","title","updatedAt","status",...}]}]`.
pub fn kiroFromList(arena: std.mem.Allocator, json: []const u8) []Summary {
    return kiroFromListSkipping(arena, json, &.{});
}

/// As `kiroFromList`, but drops sessions whose id is in `subs` (hidden ones found in the files) or that
/// tag themselves as sub-agents.
pub fn kiroFromListSkipping(arena: std.mem.Allocator, json: []const u8, subs: []const []const u8) []Summary {
    const parsed = std.json.parseFromSlice(std.json.Value, arena, json, .{}) catch return &.{};
    const groups = switch (parsed.value) {
        .array => |a| a,
        else => return &.{},
    };
    var out: std.ArrayList(Summary) = .empty;
    for (groups.items) |g| {
        if (g != .object) continue;
        const cwd = pickStr(g.object, &.{"cwd"}) orelse "";
        const sessions = switch (g.object.get("sessions") orelse continue) {
            .array => |a| a,
            else => continue,
        };
        for (sessions.items) |s| {
            if (s != .object) continue;
            const id = pickStr(s.object, &.{ "sessionId", "id" }) orelse continue;
            if (kiroIsSub(s.object, id)) continue;
            if (for (subs) |x| {
                if (std.mem.eql(u8, x, id)) break true;
            } else false) continue;
            const title = pickStr(s.object, &.{"title"}) orelse "";
            const t = timeOf(s.object.get("updatedAt"));
            out.append(arena, .{
                .provider = .kiro,
                .id = id,
                .title = clip(if (title.len == 0) "Untitled" else firstLine(title)),
                .updated = t,
                .created = timeOf(s.object.get("createdAt")),
                .folder = cwd,
            }) catch break;
        }
    }
    return out.items;
}

/// One `~/.kiro/sessions/<hash>/sess_<id>/session.json`: `id`, `title`, `lastModifiedAt`, `workspacePaths`.
pub fn kiroFromSessionJson(arena: std.mem.Allocator, json: []const u8) ?Summary {
    return kiroClassify(arena, json, null);
}

/// Null for a hidden session, a sub-agent or one another program started (its id is appended to `subs`
/// when given, so the CLI list cannot add it back), or an unreadable file.
pub fn kiroClassify(arena: std.mem.Allocator, json: []const u8, subs: ?*std.ArrayList([]const u8)) ?Summary {
    const parsed = std.json.parseFromSlice(std.json.Value, arena, json, .{}) catch return null;
    const o = switch (parsed.value) {
        .object => |o| o,
        else => return null,
    };
    const id = pickStr(o, &.{ "id", "sessionId" }) orelse return null;
    if (kiroIsSub(o, id) or !kiroUserStarted(o)) {
        if (subs) |l| l.append(arena, id) catch {};
        return null;
    }
    var folder: []const u8 = "";
    if (o.get("workspacePaths")) |w| if (w == .array and w.array.items.len > 0 and w.array.items[0] == .string) {
        folder = w.array.items[0].string;
    };
    const title = pickStr(o, &.{"title"}) orelse "";
    return .{
        .provider = .kiro,
        .id = id,
        .title = clip(if (title.len == 0) "Untitled" else firstLine(title)),
        .updated = timeOf(o.get("lastModifiedAt")),
        .created = timeOf(o.get("createdAt")),
        .folder = folder,
    };
}

/// Fallback listing: read each Kiro `session.json` directly.
pub fn scanKiroFiles(arena: std.mem.Allocator, subs: *std.ArrayList([]const u8)) []Summary {
    var out: std.ArrayList(Summary) = .empty;
    var rb: [600]u8 = undefined;
    const root = fsutil.pathZ(&rb, "{s}/.kiro/sessions", .{fsutil.home()}) orelse return &.{};
    const hashes = fsutil.listDir(arena, root);
    for (hashes.items) |h| {
        var hb: [800]u8 = undefined;
        const hp = fsutil.pathZ(&hb, "{s}/{s}", .{ root, h }) orelse continue;
        const names = fsutil.listDir(arena, hp);
        for (names.items) |n| {
            if (!std.mem.startsWith(u8, n, "sess_")) continue;
            var jb: [1000]u8 = undefined;
            const jp = fsutil.pathZ(&jb, "{s}/{s}/session.json", .{ hp, n }) orelse continue;
            const bytes = fsutil.readFile(arena, jp, 1024 * 1024) orelse continue;
            if (kiroClassify(arena, bytes, subs)) |s| {
                var item = s;
                if (fsutil.pathZ(&jb, "{s}/{s}/messages.jsonl", .{ hp, n })) |mp| item.path = arena.dupe(u8, mp) catch "";
                out.append(arena, item) catch break;
            }
        }
    }
    return out.items;
}

/// The files and folders that belong to a session on disk, for the second delete confirmation. Only
/// paths that exist are returned.
pub fn agentFiles(arena: std.mem.Allocator, s: Summary) []const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    switch (s.provider) {
        .claude => {
            var cb: [512]u8 = undefined;
            // The login's folder is the part of the transcript path before `/projects/`; the main folder when unknown.
            const cdir = if (std.mem.indexOf(u8, s.path, "/projects/")) |at| s.path[0..at] else (fsutil.claudeDir(&cb) orelse return &.{});
            var kb: [700]u8 = undefined;
            const key = files.claudeProjectKey(s.folder, &kb) orelse return &.{};
            var pb: [1200]u8 = undefined;
            if (fsutil.pathZ(&pb, "{s}/projects/{s}/{s}.jsonl", .{ cdir, key, s.id })) |p| {
                if (fsutil.exists(p)) if (arena.dupe(u8, p)) |c| out.append(arena, c) catch {} else |_| {};
            }
            if (fsutil.pathZ(&pb, "{s}/projects/{s}/{s}", .{ cdir, key, s.id })) |p| {
                if (fsutil.exists(p)) if (arena.dupe(u8, p)) |c| out.append(arena, c) catch {} else |_| {};
            }
        },
        .codex => if (s.path.len > 0) {
            var pb: [1200]u8 = undefined;
            if (fsutil.pathZ(&pb, "{s}", .{s.path})) |p| {
                if (fsutil.exists(p)) out.append(arena, arena.dupe(u8, p) catch return &.{}) catch {};
            }
        },
        .kiro => {
            var rb: [600]u8 = undefined;
            const root = fsutil.pathZ(&rb, "{s}/.kiro/sessions", .{fsutil.home()}) orelse return &.{};
            const hashes = fsutil.listDir(arena, root);
            for (hashes.items) |h| {
                var pb: [1200]u8 = undefined;
                if (fsutil.pathZ(&pb, "{s}/{s}/{s}", .{ root, h, s.id })) |p| {
                    if (fsutil.exists(p)) out.append(arena, arena.dupe(u8, p) catch continue) catch {};
                }
            }
        },
    }
    return out.items;
}

test "codex summary: id and cwd from session_meta, prompt from the first user_message, time from the tail" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const head =
        "{\"timestamp\":\"2026-12-01T10:00:00.000Z\",\"type\":\"session_meta\",\"payload\":{\"id\":\"0197aaaa-bbbb-cccc-dddd-eeeeffff0001\",\"timestamp\":\"2026-12-01T10:00:00.000Z\",\"cwd\":\"/w/app\"}}\n" ++
        "{\"timestamp\":\"2026-12-01T10:00:01.000Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"user_message\",\"message\":\"<environment_context>x</environment_context>\"}}\n" ++
        "{\"timestamp\":\"2026-12-01T10:00:02.000Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"user_message\",\"message\":\"Add a retry\\nplease\"}}\n";
    const tail = "cut line\n{\"timestamp\":\"2026-12-01T10:30:00.000Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"task_complete\"}}\n";
    const info = codexSummary(a, head, tail).?;
    try std.testing.expectEqualStrings("0197aaaa-bbbb-cccc-dddd-eeeeffff0001", info.id);
    try std.testing.expectEqualStrings("/w/app", info.cwd);
    try std.testing.expectEqualStrings("Add a retry", info.title);
    try std.testing.expectEqual(files.parseIso("2026-12-01T10:30:00Z"), info.updated);
    try std.testing.expect(codexSummary(a, "not json\n", "") == null);
}

test "claude summary: rename beats AI title beats first prompt; time from the last message" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const head =
        "{\"type\":\"user\",\"cwd\":\"/w/app\",\"timestamp\":\"2026-12-01T10:00:00.000Z\",\"message\":{\"role\":\"user\",\"content\":\"Fix the login bug\\nmore text\"}}\n" ++
        "{\"type\":\"assistant\",\"timestamp\":\"2026-12-01T10:05:00.000Z\",\"message\":{}}\n" ++
        "{\"type\":\"ai-title\",\"aiTitle\":\"Login fix\"}\n";
    const info = claudeSummary(a, head, "", false).?;
    try std.testing.expectEqualStrings("Login fix", info.title);
    try std.testing.expectEqualStrings("/w/app", info.cwd);
    try std.testing.expectEqual(files.parseIso("2026-12-01T10:05:00Z"), info.updated);
    try std.testing.expectEqual(files.parseIso("2026-12-01T10:00:00Z"), info.created);
    const tail = "partial garbage that is cut\n{\"type\":\"custom-title\",\"customTitle\":\"Mine\"}\n{\"type\":\"user\",\"timestamp\":\"2026-12-01T11:00:00.000Z\",\"message\":{\"content\":\"hi\"}}\n";
    const info2 = claudeSummary(a, head, tail, true).?;
    try std.testing.expectEqualStrings("Mine", info2.title);
    try std.testing.expectEqual(files.parseIso("2026-12-01T11:00:00Z"), info2.updated);
    const prompt_only = "{\"type\":\"user\",\"timestamp\":\"2026-12-01T10:00:00.000Z\",\"message\":{\"content\":[{\"type\":\"text\",\"text\":\"Write docs\\nplease\"}]}}\n";
    try std.testing.expectEqualStrings("Write docs", claudeSummary(a, prompt_only, "", false).?.title);
    // The first prompt is kept for the detail pane only when the title says something else.
    try std.testing.expectEqualStrings("", claudeSummary(a, prompt_only, "", false).?.prompt);
    try std.testing.expectEqualStrings("Write docs", claudeSummary(a, prompt_only ++ "{\"type\":\"ai-title\",\"aiTitle\":\"Docs\"}\n", "", false).?.prompt);
}

test "claude summary skips caveats, sidechains and empty sessions" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text =
        "{\"type\":\"user\",\"message\":{\"content\":\"<command-name>/clear</command-name>\"}}\n" ++
        "{\"type\":\"user\",\"isSidechain\":true,\"message\":{\"content\":\"sub agent prompt\"}}\n" ++
        "{\"type\":\"user\",\"isMeta\":true,\"message\":{\"content\":\"meta\"}}\n" ++
        "{\"type\":\"user\",\"message\":{\"content\":\"The real one\"}}\n";
    try std.testing.expectEqualStrings("The real one", claudeSummary(a, text, "", false).?.title);
    try std.testing.expect(claudeSummary(a, "{\"type\":\"summary\"}\n", "", false) == null);
    try std.testing.expect(claudeSummary(a, "", "", false) == null);
}

test "kiro list json and session json" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const j = "[{\"cwd\":\"/w/app\",\"sessions\":[{\"sessionId\":\"sess_a\",\"title\":\"Do it\\nsecond line\",\"updatedAt\":\"2026-12-01T10:00:00Z\",\"status\":\"idle\"},{\"sessionId\":\"sess_b\",\"title\":\"\",\"updatedAt\":1764583389000},{\"x\":1}]},{\"cwd\":\"/w/o\"}]";
    const list = kiroFromList(a, j);
    try std.testing.expectEqual(@as(usize, 2), list.len);
    try std.testing.expectEqualStrings("sess_a", list[0].id);
    try std.testing.expectEqualStrings("Do it", list[0].title);
    try std.testing.expectEqualStrings("/w/app", list[0].folder);
    try std.testing.expectEqual(files.parseIso("2026-12-01T10:00:00Z"), list[0].updated);
    try std.testing.expectEqualStrings("Untitled", list[1].title);
    try std.testing.expectEqual(@as(i64, 1764583389), list[1].updated);
    try std.testing.expectEqual(@as(usize, 0), kiroFromList(a, "nope").len);
    const s = kiroFromSessionJson(a, "{\"id\":\"sess_c\",\"title\":\"T\",\"lastModifiedAt\":\"2026-12-01T10:00:00Z\",\"workspacePaths\":[\"/w/x\"]}").?;
    try std.testing.expectEqualStrings("/w/x", s.folder);
    try std.testing.expect(kiroFromSessionJson(a, "{\"id\":\"s\",\"agentMode\":\"wf-coder\"}") == null);
    try std.testing.expect(kiroFromSessionJson(a, "{}") == null);
}

test "kiro sub-agent sessions are told apart by rootConversationId and hidden" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var subs: std.ArrayList([]const u8) = .empty;
    const main = "{\"id\":\"sess_m\",\"title\":\"Main\",\"agentMode\":\"vibe\",\"workspacePaths\":[\"/w\"]}";
    const sub = "{\"id\":\"sess_s\",\"title\":\"Sub\",\"agentMode\":\"semantic_reviewer\",\"rootConversationId\":\"sess_m\"}";
    const own_root = "{\"id\":\"sess_r\",\"title\":\"Root\",\"rootConversationId\":\"sess_r\"}";
    try std.testing.expect(kiroClassify(a, main, &subs) != null);
    try std.testing.expect(kiroClassify(a, own_root, &subs) != null);
    try std.testing.expect(kiroClassify(a, sub, &subs) == null);
    try std.testing.expectEqual(@as(usize, 1), subs.items.len);
    try std.testing.expectEqualStrings("sess_s", subs.items[0]);
    const j = "[{\"cwd\":\"/w\",\"sessions\":[{\"sessionId\":\"sess_m\",\"title\":\"Main\"},{\"sessionId\":\"sess_s\",\"title\":\"Sub\"},{\"sessionId\":\"sess_t\",\"rootConversationId\":\"sess_m\"}]}]";
    const l = kiroFromListSkipping(a, j, subs.items);
    try std.testing.expectEqual(@as(usize, 1), l.len);
    try std.testing.expectEqualStrings("sess_m", l[0].id);
}

test "kiro history keeps only sessions the user started in kiro-cli" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var hidden: std.ArrayList([]const u8) = .empty;
    const typed = "{\"id\":\"sess_u\",\"title\":\"Mine\",\"agentMode\":\"vibe\",\"_meta\":{\"kiro\":{\"executionTarget\":{\"kind\":\"local\"},\"settings\":{}}}}";
    const old_typed = "{\"id\":\"sess_o\",\"title\":\"Old\",\"_meta\":{\"kiro\":{\"policyPreset\":\"x\",\"shellType\":\"zsh\"}}}";
    const crew = "{\"id\":\"sess_c\",\"title\":\"Crew\",\"agentMode\":\"kirocrew-worker\",\"_meta\":{\"kiro\":{\"customAgents\":[],\"modeId\":\"kirocrew-worker\"}}}";
    const crew_marked = "{\"id\":\"sess_x\",\"_meta\":{\"kiro\":{\"customAgents\":[],\"executionTarget\":{}}}}";
    const probe = "{\"id\":\"sess_p\",\"title\":\"Usage\",\"agentMode\":\"vibe\",\"_meta\":{\"kiro\":{\"settings\":{\"goal\":{}}}}}";
    const scripted = "{\"id\":\"sess_s\",\"title\":\"say hi\",\"_meta\":{\"kiro\":{}}}";
    try std.testing.expect(kiroClassify(a, typed, &hidden) != null);
    try std.testing.expect(kiroClassify(a, old_typed, &hidden) != null);
    try std.testing.expect(kiroClassify(a, crew, &hidden) == null);
    try std.testing.expect(kiroClassify(a, crew_marked, &hidden) == null);
    try std.testing.expect(kiroClassify(a, probe, &hidden) == null);
    try std.testing.expect(kiroClassify(a, scripted, &hidden) == null);
    try std.testing.expectEqual(@as(usize, 4), hidden.items.len);
    // The CLI list cannot bring a hidden one back.
    const j = "[{\"cwd\":\"/w\",\"sessions\":[{\"sessionId\":\"sess_u\"},{\"sessionId\":\"sess_c\"}]}]";
    const l = kiroFromListSkipping(a, j, hidden.items);
    try std.testing.expectEqual(@as(usize, 1), l.len);
    try std.testing.expectEqualStrings("sess_u", l[0].id);
}

test "E2E fixture chats list: compact claude lines with a string prompt, kiro times in milliseconds" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text =
        "{\"type\":\"user\",\"cwd\":\"/w/p\",\"timestamp\":\"2026-11-30T10:00:00.000Z\",\"message\":{\"role\":\"user\",\"content\":\"Fix the parser bug\"}}\n" ++
        "{\"type\":\"assistant\",\"cwd\":\"/w/p\",\"timestamp\":\"2026-11-30T10:00:00.000Z\",\"message\":{\"role\":\"assistant\",\"content\":[{\"type\":\"text\",\"text\":\"ok\"}]}}\n";
    const info = claudeSummary(a, text, "", false).?;
    try std.testing.expectEqualStrings("Fix the parser bug", info.title);
    try std.testing.expectEqualStrings("/w/p", info.cwd);
    const k = kiroFromSessionJson(a, "{\"id\":\"sess_e2e0\",\"title\":\"Refactor the sidebar\",\"lastModifiedAt\":1795000000000,\"createdAt\":1794999940000,\"workspacePaths\":[\"/w/p\"]}").?;
    try std.testing.expectEqual(@as(i64, 1795000000), k.updated);
    try std.testing.expectEqual(@as(i64, 1794999940), k.created);
}

test "claude summary records the git branch of the first line that has one" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text =
        "{\"type\":\"user\",\"cwd\":\"/w/p\",\"gitBranch\":\"\",\"timestamp\":\"2026-11-30T10:00:00.000Z\",\"message\":{\"content\":\"Hi there\"}}\n" ++
        "{\"type\":\"assistant\",\"cwd\":\"/w/p\",\"gitBranch\":\"fix/parser\",\"timestamp\":\"2026-11-30T10:01:00.000Z\",\"message\":{}}\n" ++
        "{\"type\":\"assistant\",\"gitBranch\":\"later\",\"timestamp\":\"2026-11-30T10:02:00.000Z\",\"message\":{}}\n";
    try std.testing.expectEqualStrings("fix/parser", claudeSummary(a, text, "", false).?.branch);
    try std.testing.expectEqualStrings("", claudeSummary(a, "{\"type\":\"user\",\"message\":{\"content\":\"x\"}}\n", "", false).?.branch);
}
