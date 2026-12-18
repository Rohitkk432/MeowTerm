//! The agents in MeowTerm's tabs: finding which tab runs Claude or Kiro, reading their state once a
//! second, alerting when a turn ends, typing into them safely, the history store, Stay Awake and the
//! usage meters. The decisions are in the pure modules (state.zig, control.zig, session_files.zig,
//! model/history.zig); this file reads files and the terminal screen and calls them.
//! shortcut: the poll runs on the main thread (the Ghostty surface calls are not known to be
//! thread-safe). Each tick reads a few small files; move it to a worker when a window holds many agents.
//! Nothing here writes into a CLI's folders. Typed text is never logged.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const applog = @import("../app/log.zig");
const objc = u.objc;
const ws = @import("../model/workspace.zig");
const groups = @import("../model/agentgroups.zig");
const window = @import("../ui/window.zig");
const overlay = @import("../ui/overlay.zig");
const resources = @import("../app/resources.zig");
const Win = window.Win;
const runtime = @import("../ghostty/runtime.zig");
const surface_view = @import("../ghostty/surface_view.zig");
const Surface = surface_view.Surface;
const inbox = @import("../model/inbox.zig");
const notifications = @import("../ui/notifications.zig");
const notify = @import("../app/notify.zig");
const toast = @import("../ui/toast.zig");
const ports_agent = @import("ports.zig");
const webhook_send = @import("../app/webhook_send.zig");
const paths = @import("../app/paths.zig");
const files = @import("session_files.zig");
const control = @import("control.zig");
const st = @import("state.zig");
const fsutil = @import("fsutil.zig");
const procinfo = @import("procinfo.zig");
const program = @import("program.zig");
const listing = @import("listing.zig");
const trustfile = @import("trustfile.zig");
const usage = @import("usage.zig");
const accounts = @import("accounts.zig");
const multi = @import("multi.zig");
const acctmap = @import("acctmap.zig");
const acctswitch = @import("acctswitch.zig");
const tally = @import("tally.zig");
const restore_match = @import("restore_match.zig");
const multiresume = @import("multiresume.zig");
const reported = @import("reported.zig");
const subagents = @import("subagents.zig");
const rules = @import("tailrules.zig");
const proto = @import("../ipc/protocol.zig");
const history = @import("../model/history.zig");
const gpa = std.heap.c_allocator;

pub const Provider = files.Provider;

/// A file the latest turn of an agent changed. The path is owned by the entry.
pub const Touch = struct { path: []u8, added: usize, removed: usize, writing: bool };

fn freeTouches(e: *Entry) void {
    for (e.touches) |t| gpa.free(t.path);
    if (e.touches.len > 0) gpa.free(e.touches);
    e.touches = &.{};
}

/// The turn changes in `tail` (the end of a Claude transcript, or a Kiro `messages.jsonl` with `kiro`), as a list the
/// caller owns (paths and slice from `gpa`). Empty when there are none or the text cannot be read.
fn parseTouches(tail: []const u8, kiro: bool) []Touch {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    var list: std.ArrayList(files.FileTouch) = .empty;
    (if (kiro) files.kiroTurnTouches(arena.allocator(), tail, &list) else files.claudeTurnTouches(arena.allocator(), tail, &list)) catch return &.{};
    const fresh = gpa.alloc(Touch, list.items.len) catch return &.{};
    var n: usize = 0;
    for (list.items) |t| {
        const p = gpa.dupe(u8, t.path) catch continue;
        fresh[n] = .{ .path = p, .added = t.added, .removed = t.removed, .writing = t.writing };
        n += 1;
    }
    if (n == 0) {
        gpa.free(fresh);
        return &.{};
    }
    return gpa.realloc(fresh, n) catch fresh[0..n];
}

/// What the agents of a window did to one file in their latest turn: counts add up across agents.
pub const TurnTouch = struct { added: usize = 0, removed: usize = 0, writing: bool = false, running: bool = false, provider: Provider = .claude };

pub fn fileTouch(w: *Win, path: []const u8) ?TurnTouch {
    var out: ?TurnTouch = null;
    for (entries.items) |e| {
        if (e.uid != w.uid) continue;
        for (e.touches) |t| if (std.mem.eql(u8, t.path, path)) {
            var o = out orelse TurnTouch{ .provider = if (e.reading()) |r| r.provider else .claude };
            o.added += t.added;
            o.removed += t.removed;
            o.writing = o.writing or t.writing;
            o.running = o.running or e.state.isWorking();
            out = o;
        };
    }
    return out;
}

/// "Claude \u{B7} tab name" for each agent whose turn changed `path`, comma separated (the reference design `Touch.help`, the explorer's
/// "Changed by" hover). Null when none did.
pub fn touchHelp(w: *Win, path: []const u8, buf: []u8) ?[]const u8 {
    var n: usize = 0;
    for (entries.items) |e| {
        if (e.uid != w.uid) continue;
        const hit = for (e.touches) |t| {
            if (std.mem.eql(u8, t.path, path)) break true;
        } else false;
        if (!hit) continue;
        const prov = control.providerName(if (e.reading()) |r| r.provider else .claude);
        const part = std.fmt.bufPrint(buf[n..], "{s}{s} \u{B7} {s}", .{ if (n > 0) ", " else "", prov, w.model.displayTitle(e.tab) }) catch break;
        n += part.len;
    }
    return if (n == 0) null else buf[0..n];
}

/// True when a changed file lies under `dir`: the folder's row shows a point.
pub fn folderTouched(w: *Win, dir: []const u8) bool {
    for (entries.items) |e| {
        if (e.uid != w.uid) continue;
        for (e.touches) |t| if (t.path.len > dir.len and t.path[dir.len] == '/' and std.mem.startsWith(u8, t.path, dir)) return true;
    }
    return false;
}

const key_return: u32 = 36;
const key_tab: u32 = 48;
const key_escape: u32 = 53;
const key_c: u32 = 8;
const key_e: u32 = 14;
const key_u: u32 = 32;
const mod_shift: c_uint = 1;
const mod_ctrl: c_uint = 2;

pub const Entry = struct {
    uid: u64,
    pane: ws.Id,
    tab: ws.Id,
    state: st.Tab = .{},
    pending: control.Pending = .{},
    attached_at: i64 = 0,
    launched_id: [64]u8 = undefined,
    launched_len: u8 = 0,
    kiro_dir: [700]u8 = undefined,
    kiro_dir_len: u16 = 0,
    transcript: [700]u8 = undefined,
    transcript_len: u16 = 0,
    notice: [120]u8 = undefined,
    notice_len: u8 = 0,
    notice_until: i64 = 0,
    copied_until: i64 = 0,
    checkpointed: bool = false,
    tick_no: u32 = 0,
    /// Wall clock second before which the next look for a missing session file (Claude transcript, Kiro folder, Codex rollout) is not started (`rules.find_poll_secs`).
    next_find: i64 = 0,
    /// A mode, relaunch or reload in progress: the bar shows "· pending".
    busy_job: bool = false,
    /// The files the latest Claude turn changed, read from the transcript (explorer marks, path row, notice bar).
    touches: []Touch = &.{},
    touch_sig: u64 = 0,
    touch_changed: bool = false,
    /// The last transcript tail the worker read (see `tailWorker`): the model, context and last action it found. `tail_gen`
    /// counts the sessions this entry had, so a result for an older one is dropped; `tail_busy` is set while a job runs.
    tail_busy: bool = false,
    tail_gen: u32 = 0,
    /// The generation the running job was started with (see `rules.verdict`).
    tail_job_gen: u32 = 0,
    /// Kiro and Codex: what the worker last read from the session files (session, working, model, mode, context,
    /// last action), applied on every poll. `kiro_json_*` is the stat of the `session.json` it parsed.
    snap: st.Reading = .{ .provider = .kiro },
    kiro_json_mtime: i64 = 0,
    kiro_json_size: u64 = 0,
    kiro_json_read_at: i64 = 0,
    /// Claude transcript or Kiro `messages.jsonl`: the stat taken before the last read (skipped while unchanged and idle).
    tl_mtime: i64 = 0,
    tl_size: u64 = 0,
    tl_read_at: i64 = 0,
    /// A tail job ran and could not read the file (missing). While the file stays unstatable no new job starts.
    tail_failed: bool = false,
    /// Seconds (`fsutil.now`) when the last failed read ended; `rules.failedRetryDue` retries it after a minute.
    tail_failed_at: i64 = 0,
    /// Sub-agent count and the modification second of the folder it was counted at (-1: never).
    sub_count: u32 = 0,
    sub_mtime: i64 = -1,
    /// The newest working sub-agent transcripts of that look (for the row tooltip, so a hover lists no folder).
    sub_rows: [5]SubRow = undefined,
    sub_rows_n: u8 = 0,
    /// Claude: what `sessions/<pid>.json` said when it was last parsed (`pj_*` is its stat), so an unchanged file is not read every poll.
    pj_mtime: i64 = -1,
    pj_size: u64 = 0,
    pj_read_at: i64 = 0,
    pj_live: bool = false,
    pj_busy: bool = false,
    pj_remote: bool = false,
    pj_id: [64]u8 = undefined,
    pj_id_len: u8 = 0,
    /// Claude: which login this process runs under (0 the main one, 1 and up `logins`), found from the folder that holds
    /// its `sessions/<pid>.json`; `acct_pid` is the process it was found for (-1: not found yet).
    acct: u8 = 0,
    acct_pid: i64 = -1,
    /// Earliest second (`fsutil.now`) for the next look for the login folder (a failed look waits 5 s).
    acct_next: i64 = 0,
    /// A session search (Kiro folder, Codex rollout, Claude transcript) is running on a worker; `find_gen` is the `tail_gen` it started with.
    find_busy: bool = false,
    find_gen: u32 = 0,
    /// Wall clock second before which the folders are not searched in full again, and the signature of the folders at the last look (`rules.findDue`).
    next_full: i64 = 0,
    /// When the last full session search finished (`rules.searchWanted` allows a folder-change search about every 6 s: 5 s gap plus tick alignment).
    last_search: i64 = 0,
    find_sig: u64 = 0,
    tail_model: [64]u8 = undefined,
    tail_model_len: u8 = 0,
    tail_ctx: ?files.ContextUse = null,
    tail_action: [48]u8 = undefined,
    tail_action_len: u8 = 0,
    /// The context was at or past the danger line at the last poll; the meter pulses once when it crosses.
    ctx_high: bool = false,
    /// Wall clock milliseconds of that crossing; 0 when none.
    ctx_pulse_ms: i64 = 0,

    pub fn reading(self: *const Entry) ?*const st.Reading {
        return if (self.state.reading) |*r| r else null;
    }
    pub fn launchedId(self: *const Entry) ?[]const u8 {
        return if (self.launched_len == 0) null else self.launched_id[0..self.launched_len];
    }
    pub fn noticeText(self: *const Entry, now: i64) ?[]const u8 {
        return if (self.notice_len > 0 and now < self.notice_until) self.notice[0..self.notice_len] else null;
    }
};

var entries: std.ArrayList(*Entry) = .empty;
var started = false;
var tick_count: u64 = 0;

/// The bar and the sidebar redraw through this (set by ui/agentbar.zig).
pub var on_change: ?*const fn (w: *Win) void = null;
/// History rows reload through this when a listing arrives (set by ui/historyui.zig).
pub var on_history: ?*const fn () void = null;
/// The launch strip learns of a new listing through this (set by ui/agentbar.zig).
pub var on_listing: ?*const fn () void = null;

fn cfg() *const @import("../app/config.zig").Config {
    return &runtime.settings;
}

fn supportPath(buf: []u8, comptime name: []const u8) ?[:0]const u8 {
    var sb: [500]u8 = undefined;
    const dir = paths.supportDir(&sb) orelse return null;
    return fsutil.pathZ(buf, "{s}/" ++ name, .{dir});
}

fn find(uid: u64, pane: ws.Id) ?*Entry {
    for (entries.items) |e| if (e.uid == uid and e.pane == pane) return e;
    return null;
}

fn surfaceOf(e: *const Entry) ?*Surface {
    const w = window.byUid(e.uid) orelse return null;
    const s = w.surfaces.get(e.pane) orelse return null;
    return if (surface_view.isLive(s)) s else null;
}

/// The agent entry of a tab (its active pane first).
pub fn entryOfTab(w: *Win, tab: ws.Id) ?*Entry {
    const t = w.model.tab(tab) orelse return null;
    if (find(w.uid, t.active_pane)) |e| return e;
    for (entries.items) |e| if (e.uid == w.uid and e.tab == tab) return e;
    return null;
}

/// What the agent in pane `pane` is doing, or null for a plain pane.
pub fn paneState(w: *Win, pane: ws.Id) ?st.RowState {
    const e = find(w.uid, pane) orelse return null;
    if (e.reading() == null) return null;
    return st.rowState(e.state);
}

/// True when the agent in `pane` finished a turn lately and waits (the inbox's Done group).
pub fn paneDone(w: *Win, pane: ws.Id) bool {
    const e = find(w.uid, pane) orelse return false;
    const r = e.reading() orelse return false;
    return groups.classify(.{ .needs_you = r.needs_you, .working = r.working, .finished_at = e.state.finished_at }, fsutil.now()) == .done;
}

/// The agent running in pane `pane` of `w`, if there is one.
pub fn providerOfPane(w: *Win, pane: ws.Id) ?Provider {
    const e = find(w.uid, pane) orelse return null;
    const r = e.state.reading orelse return null;
    return r.provider;
}

pub fn entryOfActive(w: *Win) ?*Entry {
    return entryOfTab(w, w.model.active);
}

pub fn tabWorking(w: *Win, tab: ws.Id) bool {
    const e = entryOfTab(w, tab) orelse return false;
    return e.state.isWorking();
}

/// The most urgent state among the agents in a board's tiles: one that needs the
/// owner, else one that works. MeowTerm has no failed, stuck or unseen state for an agent.
pub const BoardState = enum { idle, working, waiting };

pub fn boardState(w: *Win, tab: ws.Id) BoardState {
    const t = w.model.tab(tab) orelse return .idle;
    if (!t.isBoard()) return .idle;
    var ids: std.ArrayList(ws.Id) = .empty;
    defer ids.deinit(std.heap.c_allocator);
    t.panes.leaves(&ids) catch return .idle;
    var out: BoardState = .idle;
    for (ids.items) |pid| {
        const e = find(w.uid, pid) orelse continue;
        const r = e.reading() orelse continue;
        if (r.needs_you) return .waiting;
        if (r.working) out = .working;
    }
    return out;
}

/// Tabs of `w` whose sidebar row has a detail line, so the row is two lines high.
pub fn tallTabs(w: *Win, out: []ws.Id) usize {
    if (!cfg().agent_sidebar_detail or rowsCompact()) return 0;
    var n: usize = 0;
    for (entries.items) |e| {
        if (e.uid != w.uid or n >= out.len) continue;
        if (e.reading() == null or w.model.tab(e.tab) == null) continue;
        out[n] = e.tab;
        n += 1;
    }
    return n;
}

/// True while any tab of the group works: a folded group shows a dot for it.
pub fn groupWorking(w: *Win, g: *const ws.Group) bool {
    for (g.tabs.items) |t| if (tabWorking(w, t.id)) return true;
    return false;
}

/// The urgent state among the tabs of a group: one that waits for an answer, else one that works.
pub fn groupState(w: *Win, g: *const ws.Group) BoardState {
    var out: BoardState = .idle;
    for (g.tabs.items) |t| {
        if (entryOfTab(w, t.id)) |e| if (e.reading()) |r| if (r.needs_you) return .waiting;
        if (tabWorking(w, t.id)) out = .working;
    }
    return out;
}

/// How many tabs of a group hold an agent that works and how many wait for the person (a folded group shows both).
pub const GroupCounts = struct { working: u32 = 0, waiting: u32 = 0 };

pub fn groupCounts(w: *Win, g: *const ws.Group) GroupCounts {
    var c = GroupCounts{};
    for (g.tabs.items) |t| {
        const e = entryOfTab(w, t.id) orelse continue;
        const r = e.reading() orelse continue;
        if (r.needs_you) c.waiting += 1 else if (r.working) c.working += 1;
    }
    return c;
}

/// The state of the agent in a tab, or null for a plain terminal.
pub fn agentState(w: *Win, tab: ws.Id) ?st.RowState {
    const e = entryOfTab(w, tab) orelse return null;
    if (e.reading() == null) return null;
    return st.rowState(e.state);
}

/// The inbox group of a tab's agent (needs you, working, done, idle); null for a tab with no agent reading.
pub fn tabGroup(w: *Win, tab: ws.Id) ?groups.Group {
    const e = entryOfTab(w, tab) orelse return null;
    const r = e.reading() orelse return null;
    if (!e.state.polled) return null;
    return groups.classify(.{ .needs_you = r.needs_you, .working = r.working, .finished_at = e.state.finished_at }, fsutil.now());
}

/// One line per agent row (the Settings option "Compact agent rows", or the UI build's "Compact rows by project").
pub fn rowsCompact() bool {
    return cfg().agent_row_compact or cfg().sidebar_compact;
}

/// The most urgent state among the running agents of kind `p` in any window: waiting for you, else working, else idle.
/// Null when none runs.
pub fn slotRowState(sl: Slot) ?st.RowState {
    var best: ?st.RowState = null;
    for (entries.items) |e| {
        const r = e.reading() orelse continue;
        if (r.provider != sl.p) continue;
        if (sl.p == .claude and e.acct != sl.a) continue;
        const s = st.rowState(e.state);
        if (s == .unknown) continue;
        if (best == null or s == .needs_you or (s == .working and best.? == .idle)) best = s;
    }
    return best;
}

pub fn providerRowState(p: Provider) ?st.RowState {
    var best: ?st.RowState = null;
    for (entries.items) |e| {
        const r = e.reading() orelse continue;
        if (r.provider != p) continue;
        const s = st.rowState(e.state);
        if (s == .unknown) continue;
        if (best == null or s == .needs_you or (s == .working and best.? == .idle)) best = s;
    }
    return best;
}

/// Agents of this window that wait for the person: how many, and the tab of the one that has waited longest.
pub const Waiting = struct { count: usize = 0, oldest: ?ws.Id = null };

pub fn waiting(w: *Win) Waiting {
    var out = Waiting{};
    var oldest_since: i64 = 0;
    for (entries.items) |e| {
        if (e.uid != w.uid or w.model.tab(e.tab) == null) continue;
        const r = e.reading() orelse continue;
        if (!r.needs_you) continue;
        out.count += 1;
        const since = e.state.needs_since;
        if (out.oldest == null or (since > 0 and since < oldest_since)) {
            out.oldest = e.tab;
            oldest_since = since;
        }
    }
    return out;
}

/// Running agents in every window: how many work and how many wait for the person. The title-row chip reads it.
pub fn census() groups.Counts {
    const Sink = struct {
        c: groups.Counts = .{},
        fn add(self: *@This(), it: InboxItem) void {
            if (it.group == .needs_you) self.c.needs_you += 1 else if (it.group == .working) self.c.working += 1;
        }
    };
    var sink = Sink{};
    eachItem(&sink);
    return sink.c;
}

fn liveTab(e: *const Entry) bool {
    const w = window.byUid(e.uid) orelse return false;
    return !w.dead and w.model.tab(e.tab) != null;
}

/// One agent for the inbox: where it is and what it is doing. `ref` locates the tab to jump to. A pane that only reports
/// a state over the socket (`meow status`) has no provider.
pub const InboxItem = struct {
    uid: u64,
    tab: ws.Id,
    pane: ws.Id,
    provider: ?Provider,
    group: groups.Group,
    /// When the state began; 0 when unknown.
    since: i64,
    /// Claude: the extra login the agent runs under (1 and up), 0 for the main login or another agent.
    acct: u8 = 0,
    /// The note from `meow status`, empty when none.
    note: [reported.max_text]u8 = undefined,
    note_len: u8 = 0,

    pub fn noteText(self: *const InboxItem) []const u8 {
        return self.note[0..self.note_len];
    }
};

fn itemBefore(_: void, a: InboxItem, b: InboxItem) bool {
    return groups.rowBefore({}, .{ .group = a.group, .since = a.since, .ref = 0 }, .{ .group = b.group, .since = b.since, .ref = 0 });
}

fn withNote(it: InboxItem, rp: ?*const reported.Report) InboxItem {
    var out = it;
    if (rp) |r| {
        out.note_len = r.len;
        @memcpy(out.note[0..r.len], r.note());
    }
    return out;
}

fn itemOf(e: *const Entry, r: anytype, now: i64) InboxItem {
    const g = groups.classify(.{ .needs_you = r.needs_you, .working = r.working, .finished_at = e.state.finished_at }, now);
    const since = switch (g) {
        .needs_you => e.state.needs_since,
        .working => e.state.turn_since,
        .done => e.state.finished_at,
        .idle => e.state.idle_since,
    };
    return withNote(.{ .uid = e.uid, .tab = e.tab, .pane = e.pane, .provider = r.provider, .group = g, .since = since, .acct = if (r.provider == .claude and e.acct <= logins.n) e.acct else 0 }, reports.get(e.uid, e.pane));
}

fn reportItem(rp: *const reported.Report, tab: ws.Id) InboxItem {
    const g: groups.Group = switch (rp.state) {
        .needs_you => .needs_you,
        .working => .working,
        .done => .done,
        .idle => .idle,
    };
    return withNote(.{ .uid = rp.uid, .tab = tab, .pane = rp.pane, .provider = null, .group = g, .since = rp.since }, rp);
}

/// Every agent and every pane that reports a state, once each: an agent with a reading stands for its pane (a report
/// already changed its reading in `pollPane`), and a report on a pane with no agent stands for itself.
fn eachItem(sink: anytype) void {
    const now = fsutil.now();
    for (entries.items) |e| {
        const r = e.reading() orelse continue;
        if (!e.state.polled or !liveTab(e)) continue;
        sink.add(itemOf(e, r, now));
    }
    for (reports.rows[0..reports.n]) |*rp| {
        if (find(rp.uid, rp.pane)) |e| if (e.reading() != null and e.state.polled) continue;
        const w = window.byUid(rp.uid) orelse continue;
        if (w.dead) continue;
        const tab = w.model.tabOfPane(rp.pane) orelse continue;
        sink.add(reportItem(rp, tab));
    }
}

/// Every running agent of every window, sorted by group (see `groups.rowBefore`). When there are more than
/// `out.len`, the ones that sort last are dropped, so a needs-you agent is never cut for a quieter one.
pub fn inboxItems(out: []InboxItem) usize {
    const Sink = struct {
        out: []InboxItem,
        n: usize = 0,
        fn add(self: *@This(), it: InboxItem) void {
            if (self.n < self.out.len) {
                self.out[self.n] = it;
                self.n += 1;
                return;
            }
            var worst: usize = 0;
            for (self.out[1..self.n], 1..) |o, k| if (itemBefore({}, self.out[worst], o)) {
                worst = k;
            };
            if (itemBefore({}, it, self.out[worst])) self.out[worst] = it;
        }
    };
    var sink = Sink{ .out = out };
    eachItem(&sink);
    std.mem.sort(InboxItem, out[0..sink.n], {}, itemBefore);
    return sink.n;
}

/// A hash of what the inbox and the count show (who, which group, since when, which note). Equal hashes mean nothing to redraw.
pub fn inboxSignature() u64 {
    const Sink = struct {
        h: std.hash.Wyhash,
        fn add(self: *@This(), it: InboxItem) void {
            const prov: u64 = if (it.provider) |p| @backingInt(p) + 1 else 0;
            self.h.update(std.mem.asBytes(&.{ it.uid, it.pane, @as(u64, @backingInt(it.group)), @as(u64, @bitCast(it.since)), prov, @as(u64, it.acct) }));
            self.h.update(it.noteText());
        }
    };
    var sink = Sink{ .h = std.hash.Wyhash.init(0x6d656f77) };
    eachItem(&sink);
    return sink.h.final();
}

/// An agent tab that has been idle long enough to offer closing.
pub const IdleAgent = struct { tab: ws.Id, secs: i64 };

/// The idle agents of this window, longest idle first. `limit_s` is the idle time that counts.
pub fn idleAgents(w: *Win, limit_s: i64, out: []IdleAgent) usize {
    const now = fsutil.now();
    var n: usize = 0;
    for (entries.items) |e| {
        if (e.uid != w.uid or n >= out.len or w.model.tab(e.tab) == null) continue;
        if (e.reading() == null or !st.idleLong(e.state, now, limit_s)) continue;
        out[n] = .{ .tab = e.tab, .secs = st.stateSecs(e.state, now) };
        n += 1;
    }
    std.mem.sort(IdleAgent, out[0..n], {}, struct {
        fn longer(_: void, a: IdleAgent, b: IdleAgent) bool {
            return a.secs > b.secs;
        }
    }.longer);
    return n;
}

/// What closing this tab loses, for the question: null for a plain terminal.
pub const CloseInfo = struct { provider: Provider, state: st.RowState, secs: i64, resumable: bool };

pub fn closeInfo(w: *Win, tab: ws.Id) ?CloseInfo {
    const e = entryOfTab(w, tab) orelse return null;
    const r = e.reading() orelse return null;
    return .{ .provider = r.provider, .state = st.rowState(e.state), .secs = st.stateSecs(e.state, fsutil.now()), .resumable = r.sessionId() != null };
}

pub fn windowWorking(w: *Win) bool {
    for (entries.items) |e| if (e.uid == w.uid and e.state.isWorking()) return true;
    return false;
}

/// Tabs with an agent attached, working or not.
pub fn entryCount() usize {
    return entries.items.len;
}

pub fn workingCount() usize {
    var n: usize = 0;
    for (entries.items) |e| if (e.state.isWorking()) {
        n += 1;
    };
    return n;
}

/// The agents that are working now, for a question before a restart: "Claude (api tab), Kiro (docs)". Empty when none works.
pub fn workingNames(buf: []u8) []const u8 {
    var n: usize = 0;
    var more: usize = 0;
    for (entries.items) |e| {
        if (!e.state.isWorking()) continue;
        const w = window.byUid(e.uid) orelse continue;
        const who: []const u8 = if (e.reading()) |r| st.nameOf(r.provider) else "An agent";
        const tab = w.model.displayTitle(e.tab);
        const part = std.fmt.bufPrint(buf[n..], "{s}{s} ({s})", .{ if (n > 0) ", " else "", who, tab }) catch {
            more += 1;
            continue;
        };
        n += part.len;
    }
    if (more > 0) if (std.fmt.bufPrint(buf[n..], " and {d} more", .{more})) |p| {
        n += p.len;
    } else |_| {};
    return buf[0..n];
}

pub fn windowClosed(w: *Win) void {
    var i: usize = 0;
    while (i < entries.items.len) {
        if (entries.items[i].uid == w.uid) {
            gpa.destroy(entries.items[i]);
            _ = entries.swapRemove(i);
        } else i += 1;
    }
}

/// `a` is "Claude · model" (tooltip, VoiceOver), `b` the row's second line ("Working · 4m · Edit view.zig").
pub const SidebarInfo = struct {
    a: []const u8,
    b: []const u8,
    /// The model's own name, drawn after the tab's name.
    model: ?[]const u8,
    state: st.RowState,
    /// How long the state has lasted, in seconds.
    secs: i64,
    working: bool,
    provider: Provider,
    needs_you: bool,
    /// Idle past the Settings limit: the row is drawn faded.
    dim: bool,
    compact: bool,
};

/// The detail under an agent tab's name, or null for a plain terminal (or when the detail is off).
/// `a` and `b` point into `buf` (at least 192 bytes); `model` points into the entry's reading.
pub fn sidebarInfo(w: *Win, tab: ws.Id, buf: []u8) ?SidebarInfo {
    if (!cfg().agent_sidebar_detail) return null;
    const e = entryOfTab(w, tab) orelse return null;
    const r = e.reading() orelse return null;
    const now = fsutil.now();
    var b1: [80]u8 = undefined;
    var b2: [96]u8 = undefined;
    const folder = if (w.model.paneRef(e.pane)) |p| (p.cwd orelse "") else "";
    const lines = st.detailLines(&b1, &b2, folder, e.state, now) orelse return null;
    const la = @min(lines.a.len, buf.len / 2);
    const lb = @min(lines.b.len, buf.len - la);
    @memcpy(buf[0..la], lines.a[0..la]);
    @memcpy(buf[la..][0..lb], lines.b[0..lb]);
    return .{
        .a = buf[0..la],
        .b = buf[la..][0..lb],
        .model = r.modelName(),
        .state = st.rowState(e.state),
        .secs = st.stateSecs(e.state, now),
        .working = r.working,
        .provider = r.provider,
        .needs_you = r.needs_you,
        .dim = st.idleLong(e.state, now, st.idleDimSecs(cfg().agent_idle_dim)),
        .compact = rowsCompact(),
    };
}

/// An agent turn finished, or an agent asks for you: one line for the notifications centre ("Claude · api").
/// A banner for a finished or waiting agent, only when the user is not looking at it. A click selects its tab and pane.
fn postBanner(w: *Win, e: *const Entry, bg: bool, what: []const u8) void {
    if (!bg or u.test_mode) return;
    const r = e.reading() orelse return;
    var buf: [96]u8 = undefined;
    const title = std.fmt.bufPrint(&buf, "{s} {s}", .{ st.nameOf(r.provider), what }) catch return;
    const folder = if (w.model.paneRef(e.pane)) |p| (if (p.cwd) |c| std.fs.path.basename(c) else "") else "";
    notify.post(title, folder, .{ .win = w.uid, .tab = e.tab, .pane = e.pane });
}

fn recordEvent(w: *Win, e: *const Entry, kind: inbox.Kind) void {
    const r = e.reading() orelse return;
    const folder = if (w.model.paneRef(e.pane)) |p| (if (p.cwd) |c| std.fs.path.basename(c) else "") else "";
    var buf: [96]u8 = undefined;
    const name: []const u8 = st.nameOf(r.provider);
    const text = if (folder.len > 0) (std.fmt.bufPrint(&buf, "{s} \u{b7} {s}", .{ name, folder }) catch name) else name;
    notifications.record(kind, w, e.tab, text);
}

// Starting the poll

pub fn start() void {
    if (started) return;
    started = true;
    loadStore();
    loadRestore();
    loadResumes();
    u.onMainAfter(2500, null, restoreCb);
    u.onMainAfter(2700, null, resumeRestoreCb);
    u.onMainAfter(1000, null, tickCb);
}

fn tickCb(_: ?*anyopaque) callconv(.c) void {
    tick();
    u.onMainAfter(1000, null, tickCb);
}

const media_nodes = [_][]const u8{ "node", "bun", "deno", "env" };

fn foregroundProvider(pid: i64) ?Provider {
    var pb: [1024]u8 = undefined;
    const exe = procinfo.exePath(pid, &pb) orelse return null;
    if (files.providerOfProcess(exe, null)) |p| return p;
    const base = std.fs.path.basename(exe);
    for (media_nodes) |n| if (std.mem.eql(u8, base, n)) {
        var ab: [8192]u8 = undefined;
        const a = procinfo.args(pid, &ab) orelse return null;
        return files.providerOfProcess(exe, a.argv1);
    };
    // `claude` can also show up as its version folder name; argv0 says what the user typed.
    var ab: [8192]u8 = undefined;
    if (procinfo.args(pid, &ab)) |a| return files.providerOfProcess(a.argv0, null);
    return null;
}

pub fn tick() void {
    tick_count += 1;
    if (tick_count % 60 == 0 and applog.verbose) {
        const c = applog.counters;
        applog.debug("perf", "per minute: screen_reads={d} session_scans={d} git_spawns={d} wakeups={d} wakeups_posted={d} chromes={d} session_saves={d} usage_reads={d}", .{
            c.screen_reads.swap(0, .monotonic),  c.session_scans.swap(0, .monotonic),  c.git_spawns.swap(0, .monotonic),
            c.wakeups.swap(0, .monotonic),       c.wakeups_posted.swap(0, .monotonic), c.chromes.swap(0, .monotonic),
            c.session_saves.swap(0, .monotonic), c.usage_reads.swap(0, .monotonic),
        });
    }
    @import("../ui/statusbar.zig").tick();
    const now = fsutil.now();
    for (window.wins.items) |w| {
        if (w.dead) continue;
        var it = w.surfaces.iterator();
        while (it.next()) |kv| {
            const s = kv.value_ptr.*;
            if (s.tab == 0 or !surface_view.isLive(s)) continue; // bottom panel shells are never agents
            pollPane(w, kv.key_ptr.*, s, now);
        }
    }
    // Entries of panes that no longer exist.
    var i: usize = 0;
    var gone = false;
    while (i < entries.items.len) {
        const e = entries.items[i];
        const alive = if (window.byUid(e.uid)) |w| w.surfaces.contains(e.pane) else false;
        if (!alive) {
            applog.info("agent", "exited: agent in tab {d} is gone (pane closed)", .{e.tab});
            freeTouches(e);
            gpa.destroy(e);
            _ = entries.swapRemove(i);
            gone = true;
        } else i += 1;
    }
    // The count, the inbox and the pulse baseline follow the entry list; tell one window (the callback dedupes by signature).
    if (pruneReports()) gone = true;
    if (gone) for (window.wins.items) |w| if (!w.dead) {
        if (on_change) |f| f(w);
        break;
    };
    pruneProgs();
    saveResumes();
    runQueues();
    saveAgentTabs();
    updateAwake(now);
    refreshUsageIfDue(now);
    discoverLoginsIfDue();
    authTick(now);
}

// The program in a plain terminal pane (nvim, docker, git), for the sidebar row. Kept only while one runs; the system is asked
// for the executable path only when the foreground pid changes, on the poll that already reads that pid.

const Prog = struct { uid: u64, pane: ws.Id, pid: i64, name: [24]u8 = undefined, len: u8 = 0 };
var progs: std.ArrayList(Prog) = .empty;

fn progIndex(uid: u64, pane: ws.Id) ?usize {
    for (progs.items, 0..) |p, i| if (p.uid == uid and p.pane == pane) return i;
    return null;
}

fn trackProgram(w: *Win, pane: ws.Id, fg: i64) void {
    const at = progIndex(w.uid, pane);
    if (at) |i| if (progs.items[i].pid == fg) return;
    if (at == null and fg <= 0) return;
    var name: ?[]const u8 = null;
    var pb: [1024]u8 = undefined;
    if (fg > 0) if (procinfo.exePath(fg, &pb)) |exe| {
        name = program.nameOf(exe);
    };
    // A shell (or unreadable) pid keeps a record with len 0, so the next poll with the same pid returns above without a syscall.
    var rec = Prog{ .uid = w.uid, .pane = pane, .pid = fg };
    if (name) |nm| {
        const n = @min(nm.len, rec.name.len);
        @memcpy(rec.name[0..n], nm[0..n]);
        rec.len = @intCast(n);
    }
    const had_name = if (at) |i| progs.items[i].len > 0 else false;
    if (at) |i| progs.items[i] = rec else progs.append(gpa, rec) catch return;
    if (rec.len > 0 or had_name) @import("../ui/sidebar.zig").redraw(w);
}

/// The program running in a tab's active pane when it is not a shell and not an agent.
pub fn programOf(w: *Win, tab: ws.Id) ?[]const u8 {
    const t = w.model.tab(tab) orelse return null;
    const i = progIndex(w.uid, t.active_pane) orelse return null;
    if (progs.items[i].len == 0) return null;
    return progs.items[i].name[0..progs.items[i].len];
}

fn pruneProgs() void {
    var i: usize = 0;
    while (i < progs.items.len) {
        const p = progs.items[i];
        const alive = if (window.byUid(p.uid)) |w| w.surfaces.contains(p.pane) else false;
        if (alive) i += 1 else _ = progs.swapRemove(i);
    }
}

fn pollPane(w: *Win, pane: ws.Id, s: *Surface, now: i64) void {
    const existing = find(w.uid, pane);
    const fg = s.foregroundPid();
    ports_agent.noteForeground(w, pane, fg);
    const cur: ?st.Attach = if (existing) |e| e.state.attach else null;
    const cur_alive = if (cur) |c| fsutil.alive(c.pid) else false;
    const fg_provider: ?Provider = if (cur != null and cur_alive) null else if (fg > 0) foregroundProvider(fg) else null;
    const att = st.nextAttach(cur, fg, fg_provider, cur_alive);
    trackProgram(w, pane, if (att == null) fg else 0);
    if (att == null) {
        if (existing) |e| {
            _ = st.step(&e.state, null, now);
            e.state.attach = null;
            removeEntry(e);
            if (on_change) |f| f(w);
        }
        return;
    }
    const e = existing orelse blk: {
        const ne = gpa.create(Entry) catch return;
        ne.* = .{ .uid = w.uid, .pane = pane, .tab = s.tab, .attached_at = now, .tail_gen = rules.nextTailGen() };
        takeLaunch(ne, att.?.provider);
        takeNotice(ne);
        applog.info("agent", "attached: {s} running in tab {d} (pid {d})", .{ @tagName(att.?.provider), s.tab, att.?.pid });
        entries.append(gpa, ne) catch {
            gpa.destroy(ne);
            return;
        };
        break :blk ne;
    };
    e.tab = s.tab;
    if (e.state.attach == null or e.state.attach.?.pid != att.?.pid) {
        // A different CLI took over: start clean.
        e.state = .{};
        e.attached_at = now;
        e.next_find = 0;
        e.kiro_dir_len = 0;
        e.transcript_len = 0;
        freeTouches(e);
        e.touch_sig = 0;
        e.tail_gen = rules.nextTailGen();
        e.snap = .{ .provider = .kiro };
        e.kiro_json_mtime = 0;
        e.kiro_json_size = 0;
        e.tl_read_at = 0;
        e.tail_failed = false;
        e.sub_count = 0;
        e.sub_rows_n = 0;
        e.sub_mtime = -1;
        e.pj_mtime = -1;
        e.pj_live = false;
        e.next_full = 0;
        e.last_search = 0;
        e.find_sig = 0;
        e.tail_model_len = 0;
        e.tail_ctx = null;
        e.tail_action_len = 0;
        e.checkpointed = false;
    }
    e.state.attach = att;
    e.tick_no +%= 1;
    const visible = w.model.active == s.tab;
    var r = read(e, w, s, att.?, visible);
    // A state the program reported for this pane wins over the file and screen reading while it is set.
    const rep = reports.get(w.uid, pane);
    if (rep) |rp| if (r) |*rr| applyReport(rr, rp);
    const before_working = e.state.isWorking();
    const ev = st.step(&e.state, r, now);
    if (rep) |rp| if (rp.state == .done) {
        e.state.finished_at = rp.since;
    };
    const bg = !visible or !(u.app().getProperty(bool, "isActive"));
    // A muted tab (round 2, 3h-A) keeps its row state and its line in the bell list, but posts nothing else.
    const muted = notifications.isMuted(w, e.tab);
    if (ev.finished) {
        recordEvent(w, e, .finished);
        if (!muted) {
            notify.alert(.finished, bg);
            postBanner(w, e, bg, "finished");
            toast.show(w, e.tab, .finished);
            webhook_send.send(w.uid, e.tab, .done, w.model.displayTitle(e.tab));
        }
        if (cfg().agent_kiro_checkpoint) checkpointIfDue(e, s);
    }
    if (ev.needs_you) {
        recordEvent(w, e, .needs_approval);
        if (!muted) {
            notify.alert(.approval, bg);
            postBanner(w, e, bg, "needs you");
            toast.show(w, e.tab, .needs_you);
            webhook_send.send(w.uid, e.tab, .needs_you, w.model.displayTitle(e.tab));
        }
    }
    if (e.reading()) |rd| {
        const high = if (rd.context) |c| c >= st.ctx_danger else false;
        if (high and !e.ctx_high and e.tick_no > 4) startCtxPulse(w, e);
        e.ctx_high = high;
    }
    if (ev.started or ev.finished or ev.needs_you or ev.detached or before_working != e.state.isWorking() or e.tick_no % 5 == 0 or e.touch_changed) {
        e.touch_changed = false;
        if (on_change) |f| f(w);
    }
}

/// The context meter pulses once for 400 ms when the reading crosses the danger line. The frames in between are
/// asked for here; a window under Reduce Motion draws no pulse (ui/agentbar.zig).
fn startCtxPulse(w: *Win, e: *Entry) void {
    e.ctx_pulse_ms = @as(i64, @intFromFloat(CFAbsoluteTimeGetCurrent() * 1000.0));
    if (on_change) |f| f(w);
    for ([_]u64{ 100, 200, 300, 420 }) |ms| u.onMainAfter(ms, @ptrFromInt(w.uid), pulseFrame);
}

fn pulseFrame(ctx: ?*anyopaque) callconv(.c) void {
    const w = window.byUid(@intFromPtr(ctx)) orelse return;
    if (!w.dead) if (on_change) |f| f(w);
}

extern fn CFAbsoluteTimeGetCurrent() f64;

fn removeEntry(e: *Entry) void {
    if (std.mem.indexOfScalar(*Entry, entries.items, e)) |i| _ = entries.swapRemove(i);
    freeTouches(e);
    gpa.destroy(e);
}

// Reading one agent

const Screen = struct {
    text: ?[]u8,
    fn deinit(self: Screen) void {
        if (self.text) |t| gpa.free(t);
    }
};

fn read(e: *Entry, w: *Win, s: *Surface, att: st.Attach, visible: bool) ?st.Reading {
    var r = st.Reading{ .provider = att.provider, .pid = att.pid };
    // A hidden tab keeps polling `working` so its alert fires, but skips the heavy reads.
    const heavy = visible and e.tick_no % 2 == 0;
    // The screen holds the mode line and the approval prompt. An approval can only follow work, so an agent that is idle
    // (and was not waiting on the user at the last poll) is read on heavy ticks only: half the copies under the terminal lock.
    const watching = e.state.isWorking() or (if (e.reading()) |lr| lr.needs_you else false) or e.tick_no < 3;
    const want_screen = visible and (heavy or watching);
    if (want_screen) applog.bump(&applog.counters.screen_reads);
    const screen = Screen{ .text = if (want_screen) s.readScreen(gpa) else null };
    defer screen.deinit();
    const folder = if (w.model.paneRef(e.pane)) |p| (p.cwd orelse "") else "";
    switch (att.provider) {
        .claude => readClaude(e, &r, att.pid, folder, screen.text, heavy),
        .kiro => readKiro(e, &r, folder, screen.text, heavy),
        .codex => readCodex(e, &r, folder, heavy),
    }
    if (!r.working and screen.text != null) r.needs_you = st.screenNeedsApproval(att.provider, screen.text.?);
    return r;
}

/// The config folder of login `a`: 0 is the main one (`CLAUDE_CONFIG_DIR` of MeowTerm's own environment, else `~/.claude`).
fn dirOfAcct(a: u8, buf: []u8) ?[]const u8 {
    if (a == 0) return fsutil.claudeDir(buf);
    if (a > logins.n) return null;
    const d = logins.items[a - 1].dirText();
    if (d.len > buf.len) return null;
    @memcpy(buf[0..d.len], d);
    return buf[0..d.len];
}

/// The folder this Claude process keeps its files in. The process writes `sessions/<pid>.json` in its own config folder,
/// so the login is the folder that has that file. Looked for once per process (a stat per login, no read); until it is
/// found the main folder is used and the look repeats at the next poll.
fn entryClaudeDir(e: *Entry, pid: i64, buf: []u8) ?[]const u8 {
    if (e.acct_pid != pid and logins.n > 0 and fsutil.now() >= e.acct_next) {
        var i: u8 = 0;
        while (i <= logins.n) : (i += 1) {
            const d = dirOfAcct(i, buf) orelse continue;
            var pb: [700]u8 = undefined;
            const p = fsutil.pathZ(&pb, "{s}/sessions/{d}.json", .{ d, pid }) orelse continue;
            if (fsutil.exists(p)) {
                e.acct = i;
                e.acct_pid = pid;
                return d;
            }
        }
        e.acct_next = fsutil.now() + 5; // not written yet: look again in 5 s, not on every poll
    }
    return dirOfAcct(if (e.acct <= logins.n) e.acct else 0, buf);
}

fn readClaude(e: *Entry, r: *st.Reading, pid: i64, folder: []const u8, screen: ?[]const u8, heavy: bool) void {
    var cb: [512]u8 = undefined;
    const cdir = entryClaudeDir(e, pid, &cb) orelse return;
    var pb: [700]u8 = undefined;
    if (fsutil.pathZ(&pb, "{s}/sessions/{d}.json", .{ cdir, pid })) |p| {
        if (fsutil.stat(p)) |ps| {
            // Read and parsed again only when the file's size or modification second changed (`rules.fileUnchanged`).
            if (!rules.fileUnchanged(e.pj_mtime, e.pj_size, ps.mtime, ps.size, e.pj_read_at)) {
                e.pj_mtime = ps.mtime;
                e.pj_size = ps.size;
                e.pj_read_at = fsutil.now();
                e.pj_live = false;
                if (fsutil.readFile(gpa, p, 64 * 1024)) |json| {
                    defer gpa.free(json);
                    var idb: [64]u8 = undefined;
                    if (files.claudeLiveBySessionPid(gpa, json, pid, &idb)) |live| {
                        e.pj_live = true;
                        e.pj_busy = live.busy;
                        e.pj_remote = live.remote;
                        @memcpy(e.pj_id[0..live.id.len], live.id);
                        e.pj_id_len = @intCast(live.id.len);
                    }
                }
            }
            if (e.pj_live) {
                r.working = e.pj_busy;
                r.remote = e.pj_remote;
                r.setSession(e.pj_id[0..e.pj_id_len]);
            }
        } else {
            e.pj_live = false;
            e.pj_mtime = -1; // a file that comes back with the same size and second is read again
        }
    }
    if (r.sessionId() == null) if (e.launchedId()) |id| r.setSession(id);
    if (screen) |sc| if (files.claudeScreenMode(sc)) |m| r.setMode(m.id());
    if (!heavy) return;
    const id = r.sessionId() orelse return;
    if (e.transcript_len > 0 and e.pj_live and rules.transcriptStale(e.transcript[0..e.transcript_len], id)) {
        // `/clear` or `/resume` in the same process: the transcript is the old session's. Look it up again.
        e.transcript_len = 0;
        freeTouches(e);
        e.touch_sig = 0;
        e.tail_gen = rules.nextTailGen();
        e.tail_model_len = 0;
        e.tail_ctx = null;
        e.tail_action_len = 0;
        e.tl_read_at = 0;
        e.tail_failed = false;
        e.next_find = 0;
        e.next_full = 0; // no folder mtime moves for an old session's file: force the full search now
        e.sub_count = 0;
        e.sub_rows_n = 0;
        e.sub_mtime = -1;
    }
    if (e.transcript_len == 0) startFind(e, .claude, folder, id);
    if (e.transcript_len > 0) {
        var tb: [701]u8 = undefined;
        const tp = fsutil.pathZ(&tb, "{s}", .{e.transcript[0..e.transcript_len]}) orelse return;
        // The tail is read and parsed on a worker (`tailWorker`); this tick uses what the last job found.
        if (!tailSkippable(e, tp, r.working)) startTail(e, .claude, tp, true);
        if (e.tail_model_len > 0) r.setModel(e.tail_model[0..e.tail_model_len]);
        if (e.tail_ctx) |c| {
            r.context = c.fraction;
            r.ctx_used = c.used orelse 0;
            r.ctx_window = c.window orelse 0;
        }
        if (e.tail_action_len > 0) r.setLastAction(e.tail_action[0..e.tail_action_len]);
        r.sub_agents = countSubAgents(e);
    }
    var sb: [700]u8 = undefined;
    if (fsutil.pathZ(&sb, "{s}/settings.json", .{cdir})) |sp| if (claudeSettingsCached(sp)) |cs| {
        if (r.modelName() == null) if (cs.model_len > 0) r.setModel(cs.model[0..cs.model_len]);
        if (cs.effort_len > 0) r.setEffort(cs.effort[0..cs.effort_len]);
    };
}

/// What `~/.claude/settings.json` says (model, effort), read again only when the file's size or modification second
/// changed. shortcut: a change inside the same second and of the same size is seen at the next change.
const SettingsCache = struct {
    valid: bool = false,
    mtime: i64 = 0,
    size: u64 = 0,
    model: [64]u8 = undefined,
    model_len: u8 = 0,
    effort: [16]u8 = undefined,
    effort_len: u8 = 0,
};
var settings_cache: SettingsCache = .{};

fn claudeSettingsCached(sp: [:0]const u8) ?*const SettingsCache {
    const sst = fsutil.stat(sp) orelse {
        settings_cache.valid = false;
        return null;
    };
    const c = &settings_cache;
    if (c.valid and c.mtime == sst.mtime and c.size == sst.size) return c;
    const json = fsutil.readFile(gpa, sp, 256 * 1024) orelse return null;
    defer gpa.free(json);
    var mb: [64]u8 = undefined;
    var eb: [16]u8 = undefined;
    const cs = files.claudeSettings(gpa, json, &mb, &eb);
    c.* = .{ .valid = true, .mtime = sst.mtime, .size = sst.size };
    if (cs.model) |m| {
        @memcpy(c.model[0..m.len], m);
        c.model_len = @intCast(m.len);
    }
    if (cs.effort) |ef| {
        @memcpy(c.effort[0..ef.len], ef);
        c.effort_len = @intCast(ef.len);
    }
    return c;
}

// Reading the session files off the main thread. The job holds copies only (never the entry): the entry may be gone
// when it ends, so the result is matched by window, pane and generation on the main thread (`rules.verdict`).

const JobKind = enum { claude, kiro, codex };

const TailJob = struct {
    kind: JobKind,
    uid: u64,
    pane: ws.Id,
    gen: u32,
    prev_sig: u64,
    /// Kiro: read `messages.jsonl` too (every second poll).
    heavy: bool,
    prev_json_mtime: i64,
    prev_json_size: u64,
    prev_json_read_at: i64,
    /// Claude: the transcript. Kiro: the session folder. Codex: the rollout file.
    path: [701:0]u8,
    res: *TailResult,
};

const TailResult = struct {
    uid: u64,
    pane: ws.Id,
    gen: u32,
    kind: JobKind,
    /// The tail is the one the entry already holds: nothing to apply.
    same: bool = false,
    /// A transcript tail (Claude) or `messages.jsonl` tail (Kiro) was read.
    ok: bool = false,
    /// Stat of that tail file, taken before the read.
    tl_mtime: i64 = 0,
    tl_size: u64 = 0,
    tl_read_at: i64 = 0,
    /// The job could not read the tail file at all.
    failed: bool = false,
    /// `snap` holds a fresh reading of the Kiro `session.json` or the Codex rollout.
    have_snap: bool = false,
    sig: u64 = 0,
    model: [64]u8 = undefined,
    model_len: u8 = 0,
    ctx: ?files.ContextUse = null,
    action: [48]u8 = undefined,
    action_len: u8 = 0,
    snap: st.Reading = .{ .provider = .kiro },
    json_mtime: i64 = 0,
    json_size: u64 = 0,
    json_read_at: i64 = 0,
    touches: []Touch = &.{},
    ms: u64 = 0,
};

/// Starts a read of the session files unless one is running.
fn startTail(e: *Entry, kind: JobKind, path: []const u8, heavy: bool) void {
    if (e.tail_busy or path.len > 700) return;
    const j = gpa.create(TailJob) catch return;
    const res = gpa.create(TailResult) catch {
        gpa.destroy(j);
        return;
    };
    res.* = .{ .uid = e.uid, .pane = e.pane, .gen = e.tail_gen, .kind = kind };
    j.* = .{
        .kind = kind,
        .uid = e.uid,
        .pane = e.pane,
        .gen = e.tail_gen,
        .prev_sig = e.touch_sig,
        .heavy = heavy,
        .prev_json_mtime = e.kiro_json_mtime,
        .prev_json_size = e.kiro_json_size,
        .prev_json_read_at = e.kiro_json_read_at,
        .path = undefined,
        .res = res,
    };
    @memcpy(j.path[0..path.len], path);
    j.path[path.len] = 0;
    const t = std.Thread.spawn(.{}, tailWorker, .{j}) catch {
        gpa.destroy(res);
        gpa.destroy(j);
        return;
    };
    e.tail_busy = true;
    e.tail_job_gen = e.tail_gen;
    t.detach();
}

fn tailWorker(j: *TailJob) void {
    defer gpa.destroy(j);
    const t0 = applog.nowMs();
    const res = j.res;
    switch (j.kind) {
        .claude => workClaude(j, res),
        .kiro => workKiro(j, res),
        .codex => workCodex(j, res),
    }
    res.ms = applog.nowMs() - t0;
    u.onMain(res, tailDone);
}

fn workClaude(j: *TailJob, res: *TailResult) void {
    const stt = fsutil.stat(&j.path);
    const read_at = fsutil.now(); // before the read: a write during it is seen by the next stat
    const tail = fsutil.tailOf(gpa, &j.path, 128 * 1024) orelse {
        res.failed = true;
        // shortcut: a file that exists but cannot be opened is retried only when its size or second changes, so a
        // permission fix alone is noticed on the next write; upgrade if that shows up in the log.
        if (stt) |s| setTailStat(res, s, read_at);
        return;
    };
    defer gpa.free(tail);
    res.ok = true;
    if (stt) |s| setTailStat(res, s, read_at);
    res.sig = std.hash.Wyhash.hash(0, tail);
    if (res.sig == j.prev_sig) {
        res.same = true;
        return;
    }
    res.touches = parseTouches(tail, false);
    if (files.claudeModel(tail)) |m| {
        const n = @min(m.len, res.model.len);
        @memcpy(res.model[0..n], m[0..n]);
        res.model_len = @intCast(n);
    }
    res.ctx = files.claudeContext(tail);
    if (files.claudeLastAction(tail, &res.action)) |a| res.action_len = @intCast(a.len);
}

fn setTailStat(res: *TailResult, s: anytype, read_at: i64) void {
    res.tl_mtime = s.mtime;
    res.tl_size = s.size;
    res.tl_read_at = read_at;
}

/// True when the tail file is as it was at the last read and the agent is not working (`rules.skipTail`).
fn tailSkippable(e: *const Entry, path: [:0]const u8, working: bool) bool {
    // A file that could not be read and still cannot be statted has nothing to read; one that appears is statted and read.
    const s = fsutil.stat(path) orelse return e.tail_failed and !working;
    if (rules.failedRetryDue(e.tail_failed, e.tail_failed_at, fsutil.now())) return false;
    return rules.skipTail(rules.fileUnchanged(e.tl_mtime, e.tl_size, s.mtime, s.size, e.tl_read_at), working);
}

/// Kiro: `session.json` (skipped while its size and modification second are those of the last parse) and, on heavy
/// polls, the `messages.jsonl` tail.
fn workKiro(j: *TailJob, res: *TailResult) void {
    const dir = std.mem.sliceTo(&j.path, 0);
    var jb: [800]u8 = undefined;
    if (fsutil.pathZ(&jb, "{s}/session.json", .{dir})) |jp| if (fsutil.stat(jp)) |js| {
        if (!rules.fileUnchanged(j.prev_json_mtime, j.prev_json_size, js.mtime, js.size, j.prev_json_read_at)) {
            res.json_mtime = js.mtime;
            res.json_size = js.size;
            res.json_read_at = fsutil.now();
            // Unreadable, too large or unparsable: no turn can be shown as running from it, as for a missing file.
            res.have_snap = true;
            res.snap.working = false;
            if (fsutil.readFile(gpa, jp, 1024 * 1024)) |json| {
                defer gpa.free(json);
                if (files.kiroSession(gpa, json, "", 0, "*")) |ks| {
                    res.snap.setSession(ks.id());
                    res.snap.working = ks.working;
                    if (ks.model()) |m| res.snap.setModel(m);
                    if (ks.mode) |m| res.snap.setMode(m);
                }
            }
        }
    } else {
        // The session file is gone (moved, deleted): the turn cannot still be running.
        res.have_snap = true;
        res.snap.working = false;
    };
    if (!j.heavy) return;
    var mb: [800]u8 = undefined;
    const mp = fsutil.pathZ(&mb, "{s}/messages.jsonl", .{dir}) orelse return;
    const stt = fsutil.stat(mp);
    const read_at = fsutil.now(); // before the read, as in `workClaude`
    const tail = fsutil.tailOf(gpa, mp, 128 * 1024) orelse {
        res.failed = true;
        if (stt) |s| setTailStat(res, s, read_at); // as in `workClaude`
        return;
    };
    defer gpa.free(tail);
    res.ok = true;
    if (stt) |s| setTailStat(res, s, read_at);
    res.sig = std.hash.Wyhash.hash(0, tail);
    if (res.sig == j.prev_sig) {
        res.same = true;
        return;
    }
    res.touches = parseTouches(tail, true);
    if (files.kiroContext(tail)) |c| res.snap.context = c.fraction;
    var ab: [48]u8 = undefined;
    if (files.kiroLastAction(tail, &ab)) |act| res.snap.setLastAction(act);
}

/// Codex: the rollout tail. The stat taken before the read goes into `json_*` (shared with Kiro's `session.json`), so
/// `readCodex` can skip the next job while size and modification second are the same (`rules.fileUnchanged`).
fn workCodex(j: *TailJob, res: *TailResult) void {
    const stt = fsutil.stat(&j.path);
    const read_at = fsutil.now(); // before the read, as in `workClaude`
    const tail = fsutil.tailOf(gpa, &j.path, 128 * 1024) orelse {
        // Unreadable (deleted, moved): the turn cannot still be running.
        res.have_snap = true;
        res.snap.working = false;
        res.failed = true;
        // A rollout that exists but cannot be read is tried again only when its size or second changes.
        if (stt) |s| {
            res.json_mtime = s.mtime;
            res.json_size = s.size;
            res.json_read_at = read_at;
        }
        return;
    };
    defer gpa.free(tail);
    const ct = files.codexTail(tail);
    var working = ct.working orelse false;
    if (stt) |s| {
        res.json_mtime = s.mtime;
        res.json_size = s.size;
        res.json_read_at = read_at;
        if (working and fsutil.now() - s.mtime > 600) working = false;
    }
    res.have_snap = true;
    res.snap.working = working;
    if (ct.model) |mo| res.snap.setModel(mo);
}

fn freeResTouches(res: *TailResult) void {
    for (res.touches) |t| gpa.free(t.path);
    if (res.touches.len > 0) gpa.free(res.touches);
}

fn tailDone(ctx: ?*anyopaque) callconv(.c) void {
    const res: *TailResult = @ptrCast(@alignCast(ctx.?));
    defer gpa.destroy(res);
    const e = for (entries.items) |x| {
        if (x.uid == res.uid and x.pane == res.pane) break x;
    } else {
        freeResTouches(res);
        return;
    };
    const v = rules.verdict(e.tail_job_gen, e.tail_gen, res.gen);
    if (v.clear_busy) e.tail_busy = false;
    applog.debug("agent", "tail read ms={d} same={} touches={d}", .{ res.ms, res.same, res.touches.len });
    if (!v.apply) {
        freeResTouches(res);
        return;
    }
    if (res.have_snap) {
        const s = &e.snap;
        s.working = res.snap.working;
        if (res.snap.sessionId()) |id| s.setSession(id);
        if (res.snap.modelName()) |m| s.setModel(m);
        if (res.snap.mode_len > 0) s.setMode(res.snap.mode[0..res.snap.mode_len]);
    }
    // The `session.json` stat is stored after every read attempt, also a failed one: an unreadable or unparsable file is
    // tried again only when its size or modification second changes, not on every poll. The old snap stays.
    if (res.json_read_at != 0) {
        e.kiro_json_mtime = res.json_mtime;
        e.kiro_json_size = res.json_size;
        e.kiro_json_read_at = res.json_read_at;
    }
    // Codex sets no `ok` (it has no touches to apply): a Codex job that did not fail read the rollout.
    if (res.failed) {
        e.tail_failed = true;
        e.tail_failed_at = fsutil.now();
    } else if (res.ok or res.kind == .codex) e.tail_failed = false;
    if (res.tl_read_at != 0) {
        e.tl_mtime = res.tl_mtime;
        e.tl_size = res.tl_size;
        e.tl_read_at = res.tl_read_at;
    }
    if (!res.ok or res.same) {
        freeResTouches(res);
        return;
    }
    e.touch_sig = res.sig;
    freeTouches(e);
    e.touches = res.touches;
    e.touch_changed = true;
    if (res.kind == .kiro) {
        if (res.snap.context) |c| e.snap.context = c;
        if (res.snap.lastAction()) |a| e.snap.setLastAction(a);
        return;
    }
    @memcpy(e.tail_model[0..res.model_len], res.model[0..res.model_len]);
    e.tail_model_len = res.model_len;
    e.tail_ctx = res.ctx;
    @memcpy(e.tail_action[0..res.action_len], res.action[0..res.action_len]);
    e.tail_action_len = res.action_len;
}

// Looking for a session file that is not there yet, also off the main thread. Every `find_poll_secs` a worker checks the
// modification seconds of the folders the file can appear in (cheap); the full search (list folders, read candidate
// files) runs when one changed, and in any case every `rules.findRetryDelay` seconds.

/// What a search found, and the facts it needs from the entry (copied: the worker never touches the entry).
const Found = struct {
    launched: ?[]const u8,
    attached_at: i64,
    buf: [700]u8 = undefined,
    len: u16 = 0,

    fn set(self: *Found, p: []const u8) void {
        if (p.len > self.buf.len) return;
        @memcpy(self.buf[0..p.len], p);
        self.len = @intCast(p.len);
    }
};

const FindResult = struct {
    uid: u64,
    pane: ws.Id,
    gen: u32,
    kind: JobKind,
    /// The full search ran (not only the folder check).
    searched: bool = false,
    sig: u64 = 0,
    path: [700]u8 = undefined,
    path_len: u16 = 0,
};

const FindJob = struct {
    kind: JobKind,
    force: bool,
    searched_recently: bool,
    prev_sig: u64,
    attached_at: i64,
    launched: [64]u8,
    launched_len: u8,
    folder: [700]u8,
    folder_len: u16,
    id: [64]u8,
    id_len: u8,
    /// Claude: the config folder of the login the process runs under.
    cdir: [300]u8 = undefined,
    cdir_len: u16 = 0,
    res: *FindResult,
};

fn startFind(e: *Entry, kind: JobKind, folder: []const u8, id: []const u8) void {
    const now = fsutil.now();
    if (e.find_busy or now < e.next_find) return;
    if (folder.len > 700 or id.len > 64) return;
    const j = gpa.create(FindJob) catch return;
    const res = gpa.create(FindResult) catch {
        gpa.destroy(j);
        return;
    };
    res.* = .{ .uid = e.uid, .pane = e.pane, .gen = e.tail_gen, .kind = kind };
    j.* = .{
        .kind = kind,
        .force = now >= e.next_full,
        .searched_recently = now - e.last_search < rules.change_search_gap,
        .prev_sig = e.find_sig,
        .attached_at = e.attached_at,
        .launched = e.launched_id,
        .launched_len = e.launched_len,
        .folder = undefined,
        .folder_len = @intCast(folder.len),
        .id = undefined,
        .id_len = @intCast(id.len),
        .res = res,
    };
    @memcpy(j.folder[0..folder.len], folder);
    @memcpy(j.id[0..id.len], id);
    if (kind == .claude) if (dirOfAcct(e.acct, &j.cdir)) |d| {
        j.cdir_len = @intCast(d.len);
    };
    const t = std.Thread.spawn(.{}, findWorker, .{j}) catch {
        gpa.destroy(res);
        gpa.destroy(j);
        return;
    };
    t.detach();
    e.find_busy = true;
    e.find_gen = e.tail_gen;
    e.next_find = now + rules.find_poll_secs;
}

fn findWorker(j: *FindJob) void {
    defer gpa.destroy(j);
    const res = j.res;
    const folder = j.folder[0..j.folder_len];
    res.sig = searchSig(j.kind, folder, j.attached_at, j.cdir[0..j.cdir_len]);
    if (rules.searchWanted(j.force, res.sig, j.prev_sig, j.searched_recently)) {
        res.searched = true;
        applog.bump(&applog.counters.session_scans);
        var f = Found{ .launched = if (j.launched_len == 0) null else j.launched[0..j.launched_len], .attached_at = j.attached_at };
        switch (j.kind) {
            .kiro => findKiroSession(&f, folder),
            .codex => findCodexRollout(&f, folder),
            .claude => {
                var cb: [512]u8 = undefined;
                if (j.cdir_len > 0) findTranscript(&f, j.cdir[0..j.cdir_len], folder, j.id[0..j.id_len]) else if (fsutil.claudeDir(&cb)) |cdir| findTranscript(&f, cdir, folder, j.id[0..j.id_len]);
            },
        }
        @memcpy(res.path[0..f.len], f.buf[0..f.len]);
        res.path_len = f.len;
    }
    u.onMain(res, findDone);
}

fn findDone(ctx: ?*anyopaque) callconv(.c) void {
    const res: *FindResult = @ptrCast(@alignCast(ctx.?));
    defer gpa.destroy(res);
    const e = for (entries.items) |x| {
        if (x.uid == res.uid and x.pane == res.pane) break x;
    } else return;
    const v = rules.verdict(e.find_gen, e.tail_gen, res.gen);
    if (v.clear_busy) e.find_busy = false;
    if (!v.apply) return;
    const pending = !res.searched and res.sig != e.find_sig;
    e.next_find = fsutil.now() + if (pending) rules.pendingDelay(fsutil.now() - e.last_search) else rules.pollDelay(fsutil.now() - e.attached_at, res.sig == e.find_sig);
    e.find_sig = rules.storedSig(res.searched, res.sig, e.find_sig);
    if (res.searched) {
        e.next_full = fsutil.now() + rules.findRetryDelay(fsutil.now() - e.attached_at);
        e.last_search = fsutil.now();
    }
    if (res.path_len == 0) return;
    const p = res.path[0..res.path_len];
    switch (res.kind) {
        .kiro => if (e.kiro_dir_len == 0) {
            @memcpy(e.kiro_dir[0..p.len], p);
            e.kiro_dir_len = @intCast(p.len);
        },
        else => if (e.transcript_len == 0) {
            @memcpy(e.transcript[0..p.len], p);
            e.transcript_len = @intCast(p.len);
        },
    }
}

/// A signature of the modification seconds of the folders a session file can appear in. Stats and one or two listings only.
fn searchSig(kind: JobKind, folder: []const u8, attached_at: i64, claude_dir: []const u8) u64 {
    var h = std.hash.Wyhash.init(0);
    var b: [900]u8 = undefined;
    switch (kind) {
        .kiro => {
            const root = fsutil.pathZ(&b, "{s}/.kiro/sessions", .{fsutil.home()}) orelse return 0;
            hashMtime(&h, root);
            var names = fsutil.listDir(gpa, root);
            defer fsutil.freeNames(gpa, &names);
            for (names.items) |n| {
                var cb: [900]u8 = undefined;
                const hp = fsutil.pathZ(&cb, "{s}/{s}", .{ root, n }) orelse continue;
                hashMtime(&h, hp);
                // Each session folder newer than the attach: the first write of its files (a rename of `session.json`) changes it.
                var subs = fsutil.listDir(gpa, hp);
                defer fsutil.freeNames(gpa, &subs);
                for (subs.items) |sn| {
                    if (!std.mem.startsWith(u8, sn, "sess_")) continue;
                    var sb: [1000]u8 = undefined;
                    const sp = fsutil.pathZ(&sb, "{s}/{s}", .{ hp, sn }) orelse continue;
                    const m: i64 = rules.kiroSessionSig(if (fsutil.stat(sp)) |s| s.mtime else -1, attached_at);
                    h.update(std.mem.asBytes(&m));
                }
            }
        },
        .codex => {
            var cb: [512]u8 = undefined;
            const cdir = fsutil.codexDir(&cb) orelse return 0;
            // The newest year, month and day folder: a new rollout file changes the day folder.
            var path_buf: [900]u8 = undefined;
            var cur = fsutil.pathZ(&b, "{s}/sessions", .{cdir}) orelse return 0;
            hashMtime(&h, cur);
            var level: usize = 0;
            while (level < 3) : (level += 1) {
                var names = fsutil.listDir(gpa, cur);
                defer fsutil.freeNames(gpa, &names);
                if (names.items.len == 0) break;
                std.mem.sort([]u8, names.items, {}, descending);
                const next = fsutil.pathZ(&path_buf, "{s}/{s}", .{ cur, names.items[0] }) orelse break;
                if (next.len >= b.len) break; // a path longer than the buffer: stop descending
                hashMtime(&h, next);
                @memcpy(b[0..next.len], next);
                b[next.len] = 0;
                cur = b[0..next.len :0];
            }
        },
        .claude => {
            var cb: [512]u8 = undefined;
            const cdir = (if (claude_dir.len > 0) claude_dir else fsutil.claudeDir(&cb)) orelse return 0;
            if (fsutil.pathZ(&b, "{s}/projects", .{cdir})) |p| hashMtime(&h, p);
            var kb: [700]u8 = undefined;
            var pb: [1100]u8 = undefined;
            if (folder.len > 0) if (files.claudeProjectKey(folder, &kb)) |key| {
                if (fsutil.pathZ(&pb, "{s}/projects/{s}", .{ cdir, key })) |p| hashMtime(&h, p);
            };
        },
    }
    return h.final();
}

fn hashMtime(h: *std.hash.Wyhash, p: [:0]const u8) void {
    const m: i64 = if (fsutil.stat(p)) |s| s.mtime else -1;
    h.update(std.mem.asBytes(&m));
}

/// What the worker last read from a Kiro or Codex session, put into this poll's reading.
fn applySnap(e: *const Entry, r: *st.Reading) void {
    const s = &e.snap;
    if (s.sessionId()) |id| r.setSession(id);
    r.working = s.working;
    if (s.modelName()) |m| r.setModel(m);
    if (s.mode_len > 0) r.setMode(s.mode[0..s.mode_len]);
    if (s.context) |c| r.context = c;
    if (s.lastAction()) |a| r.setLastAction(a);
}

/// `<claude>/projects/<key>/<id>.jsonl`, by the folder's key first, else by looking in every project folder.
fn findTranscript(e: *Found, cdir: []const u8, folder: []const u8, id: []const u8) void {
    var kb: [700]u8 = undefined;
    var pb: [1100]u8 = undefined;
    if (folder.len > 0) if (files.claudeProjectKey(folder, &kb)) |key| {
        if (fsutil.pathZ(&pb, "{s}/projects/{s}/{s}.jsonl", .{ cdir, key, id })) |p| if (fsutil.exists(p)) return setTranscript(e, p);
    };
    var rb: [700]u8 = undefined;
    const root = fsutil.pathZ(&rb, "{s}/projects", .{cdir}) orelse return;
    var dirs = fsutil.listDir(gpa, root);
    defer fsutil.freeNames(gpa, &dirs);
    for (dirs.items) |d| {
        if (fsutil.pathZ(&pb, "{s}/{s}/{s}.jsonl", .{ root, d, id })) |p| if (fsutil.exists(p)) return setTranscript(e, p);
    }
}

fn setTranscript(e: *Found, p: []const u8) void {
    e.set(p);
}

/// Sub-agent transcripts touched in the last 15 s: `<session>/subagents/agent-*.jsonl` beside the transcript. The folder
/// is listed only when its modification second changed or sub-agents were counted at the last look (`rules.subAgentsStale`).
fn countSubAgents(e: *Entry) u32 {
    const base = std.mem.trimEnd(u8, e.transcript[0..e.transcript_len], ".jsonl");
    var db: [800]u8 = undefined;
    const dir = fsutil.pathZ(&db, "{s}/subagents", .{base}) orelse return 0;
    const dir_mtime: i64 = if (fsutil.stat(dir)) |ds| ds.mtime else 0;
    if (!rules.subAgentsStale(e.sub_count, e.sub_mtime, dir_mtime)) return 0;
    var names = fsutil.listDir(gpa, dir);
    defer fsutil.freeNames(gpa, &names);
    var n: u32 = 0;
    const now = fsutil.now();
    e.sub_rows_n = 0;
    for (names.items) |name| {
        if (!std.mem.startsWith(u8, name, "agent-")) continue;
        var fb: [900]u8 = undefined;
        const p = fsutil.pathZ(&fb, "{s}/{s}", .{ dir, name }) orelse continue;
        if (fsutil.stat(p)) |fs| if (now - fs.mtime <= 15) {
            n += 1;
            if (e.sub_rows_n < e.sub_rows.len and subagents.validName(name) and name.len <= e.sub_rows[0].name.len) {
                const r = &e.sub_rows[e.sub_rows_n];
                @memcpy(r.name[0..name.len], name);
                r.len = @intCast(name.len);
                r.mtime = fs.mtime;
                e.sub_rows_n += 1;
            }
        };
    }
    e.sub_count = n;
    e.sub_mtime = dir_mtime;
    return n;
}

/// How many sub-agents of the tab were working in the last 15 seconds (the poll's cached count; no file is read here).
pub fn subCount(w: *Win, tab: ws.Id) u32 {
    const e = entryOfTab(w, tab) orelse return 0;
    return e.sub_count;
}

const SubRow = struct { name: [96]u8 = undefined, len: u8 = 0, mtime: i64 = 0 };

/// The working sub-agents the last poll saw (up to 5), as rows that point into the entry. No file is read.
pub fn subAgentCached(e: *const Entry, out: []subagents.Row) []subagents.Row {
    const n = @min(e.sub_rows_n, out.len);
    for (0..n) |i| out[i] = .{ .name = e.sub_rows[i].name[0..e.sub_rows[i].len], .mtime = e.sub_rows[i].mtime };
    subagents.newestFirst(out[0..n]);
    return out[0..n];
}

/// The sub-agent transcripts of an agent tab, newest first (Claude only). Names are owned by `a`.
pub fn subAgentList(a: std.mem.Allocator, e: *const Entry) []subagents.Row {
    if (e.transcript_len == 0) return &.{};
    const base = std.mem.trimEnd(u8, e.transcript[0..e.transcript_len], ".jsonl");
    var db: [800]u8 = undefined;
    const dir = fsutil.pathZ(&db, "{s}/subagents", .{base}) orelse return &.{};
    var names = fsutil.listDir(gpa, dir);
    defer fsutil.freeNames(gpa, &names);
    var rows: std.ArrayList(subagents.Row) = .empty;
    for (names.items) |name| {
        if (!subagents.validName(name)) continue;
        var fb: [900]u8 = undefined;
        const p = fsutil.pathZ(&fb, "{s}/{s}", .{ dir, name }) orelse continue;
        const s = fsutil.stat(p) orelse continue;
        rows.append(a, .{ .name = a.dupe(u8, name) catch continue, .mtime = s.mtime }) catch {};
    }
    subagents.newestFirst(rows.items);
    return rows.items[0..@min(rows.items.len, 20)];
}

/// Opens sub-agent number `index` of the tab as a new tab that shows its transcript in `less`.
pub fn openSubAgent(w: *Win, tab: ws.Id, index: usize) void {
    const e = entryOfTab(w, tab) orelse return;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const rows = subAgentList(arena.allocator(), e);
    if (index >= rows.len) return;
    const base = std.mem.trimEnd(u8, e.transcript[0..e.transcript_len], ".jsonl");
    var fb: [900]u8 = undefined;
    const file = fsutil.pathZ(&fb, "{s}/subagents/{s}", .{ base, rows[index].name }) orelse return;
    var sp: [600]u8 = undefined;
    const script_p = supportPath(&sp, "subagent-view.pl") orelse return;
    paths.makeParents(script_p);
    if (!fsutil.writeAtomic(script_p, subagents.script)) return;
    const cmd = subagents.viewCommand(gpa, script_p, file) catch return;
    defer gpa.free(cmd);
    const folder: ?[]const u8 = if (w.model.paneRef(e.pane)) |p| p.cwd else null;
    const made = w.model.newTab(.{ .cwd = folder, .focus = true, .where = .end }) catch return;
    var tb: [64]u8 = undefined;
    w.model.setUserTitle(made.tab, std.fmt.bufPrint(&tb, "Sub-agent {s}", .{rows[index].name["agent-".len..@min(rows[index].name.len - ".jsonl".len, "agent-".len + 8)]}) catch "Sub-agent") catch {};
    window.changed(w);
    typeLineLater(w.uid, made.pane, cmd, 450);
}

/// Codex: the rollout file is `e.transcript`, found by id when we resumed a session, else the newest rollout whose
/// `session_meta` cwd is the pane's folder and that changed since the agent attached. Working comes from the newest
/// turn event; a turn left open by a crash counts as idle once the file is 10 minutes old. "Needs you" is not derived.
fn readCodex(e: *Entry, r: *st.Reading, folder: []const u8, heavy: bool) void {
    if (e.transcript_len == 0 and (heavy or e.tick_no < 3)) startFind(e, .codex, folder, "");
    if (e.transcript_len == 0) {
        if (e.launchedId()) |id| r.setSession(id);
        return;
    }
    const path = e.transcript[0..e.transcript_len];
    if (files.codexRolloutId(std.fs.path.basename(path))) |id| r.setSession(id);
    // The rollout tail is read on a worker; this poll uses what the last job found.
    // No job while the rollout is as it was at the last read and no turn is open (an open turn is re-read, it ages out).
    var pz: [701]u8 = undefined;
    // A rollout that is gone (stat fails) with no turn open has nothing to read: the first job already cleared `working`.
    const unchanged = !e.snap.working and !rules.failedRetryDue(e.tail_failed, e.tail_failed_at, fsutil.now()) and if (fsutil.pathZ(&pz, "{s}", .{path})) |pp| (if (fsutil.stat(pp)) |s|
        rules.fileUnchanged(e.kiro_json_mtime, e.kiro_json_size, s.mtime, s.size, e.kiro_json_read_at)
    else
        e.kiro_json_read_at != 0 or e.tail_failed) else false;
    if (!unchanged) startTail(e, .codex, path, true);
    applySnap(e, r);
}

fn findCodexRollout(e: *Found, folder: []const u8) void {
    var cb: [512]u8 = undefined;
    const cdir = fsutil.codexDir(&cb) orelse return;
    var rb: [600]u8 = undefined;
    const root = fsutil.pathZ(&rb, "{s}/sessions", .{cdir}) orelse return;
    var best: i64 = 0;
    var years = fsutil.listDir(gpa, root);
    defer fsutil.freeNames(gpa, &years);
    std.mem.sort([]u8, years.items, {}, descending);
    for (years.items[0..@min(years.items.len, 2)]) |y| {
        var yb: [700]u8 = undefined;
        const yp = fsutil.pathZ(&yb, "{s}/{s}", .{ root, y }) orelse continue;
        var months = fsutil.listDir(gpa, yp);
        defer fsutil.freeNames(gpa, &months);
        std.mem.sort([]u8, months.items, {}, descending);
        for (months.items[0..@min(months.items.len, 2)]) |mo| {
            var mb: [800]u8 = undefined;
            const mp = fsutil.pathZ(&mb, "{s}/{s}", .{ yp, mo }) orelse continue;
            var days = fsutil.listDir(gpa, mp);
            defer fsutil.freeNames(gpa, &days);
            std.mem.sort([]u8, days.items, {}, descending);
            for (days.items[0..@min(days.items.len, 3)]) |d| {
                var db: [900]u8 = undefined;
                const dp = fsutil.pathZ(&db, "{s}/{s}", .{ mp, d }) orelse continue;
                var names = fsutil.listDir(gpa, dp);
                defer fsutil.freeNames(gpa, &names);
                for (names.items) |n| {
                    if (!std.mem.startsWith(u8, n, "rollout-")) continue;
                    const id = files.codexRolloutId(n) orelse continue;
                    var fb: [1100]u8 = undefined;
                    const fp = fsutil.pathZ(&fb, "{s}/{s}", .{ dp, n }) orelse continue;
                    if (e.launched) |want| {
                        if (std.mem.eql(u8, want, id)) return setTranscript(e, fp);
                        continue;
                    }
                    const stt = fsutil.stat(fp) orelse continue;
                    if (stt.mtime < e.attached_at - 5 or stt.mtime <= best) continue;
                    // Same folder as the pane: the first line (session_meta) names the cwd.
                    const head = fsutil.readFile(gpa, fp, 16 * 1024) orelse continue;
                    defer gpa.free(head);
                    const eol = std.mem.indexOfScalar(u8, head, '\n') orelse head.len;
                    const cwd_at = std.mem.indexOf(u8, head[0..eol], "\"cwd\":\"") orelse continue;
                    const cs = cwd_at + "\"cwd\":\"".len;
                    const ce = std.mem.indexOfScalarPos(u8, head[0..eol], cs, '"') orelse continue;
                    if (folder.len > 0 and !std.mem.eql(u8, head[cs..ce], folder)) continue;
                    best = stt.mtime;
                    setTranscript(e, fp);
                }
            }
        }
    }
}

fn descending(_: void, a: []u8, b: []u8) bool {
    return std.mem.order(u8, a, b) == .gt;
}

fn readKiro(e: *Entry, r: *st.Reading, folder: []const u8, screen: ?[]const u8, heavy: bool) void {
    if (e.kiro_dir_len == 0 and (heavy or e.tick_no < 3)) startFind(e, .kiro, folder, "");
    if (e.kiro_dir_len > 0) {
        // `session.json` and `messages.jsonl` are read on a worker; this poll uses what the last job found.
        // A light poll with an unchanged `session.json` has nothing to read: no job.
        // A heavy poll also needs `messages.jsonl` unchanged, and the agent idle (`rules.skipTail`).
        var jb: [800]u8 = undefined;
        const json_same = if (fsutil.pathZ(&jb, "{s}/session.json", .{e.kiro_dir[0..e.kiro_dir_len]})) |jp| (if (fsutil.stat(jp)) |s|
            rules.fileUnchanged(e.kiro_json_mtime, e.kiro_json_size, s.mtime, s.size, e.kiro_json_read_at)
        else
            !e.snap.working) else false; // missing file: one job clears `working`, then nothing to read
        var mb: [800]u8 = undefined;
        const msgs_same = !heavy or if (fsutil.pathZ(&mb, "{s}/messages.jsonl", .{e.kiro_dir[0..e.kiro_dir_len]})) |mp| tailSkippable(e, mp, e.snap.working) else false;
        if (!(json_same and msgs_same)) startTail(e, .kiro, e.kiro_dir[0..e.kiro_dir_len], heavy);
        applySnap(e, r);
    }
    if (screen) |sc| if (files.kiroFooter(sc)) |f| {
        if (f.mode) |m| r.setMode(m);
        if (f.model) |m| r.setModel(m);
        if (f.effort) |ef| r.setEffort(ef);
    };
}

/// The session folder `~/.kiro/sessions/<hash>/sess_<id>`: by id when we resumed one, else the newest
/// one created since this agent started in the folder.
fn findKiroSession(e: *Found, folder: []const u8) void {
    var rb: [600]u8 = undefined;
    const root = fsutil.pathZ(&rb, "{s}/.kiro/sessions", .{fsutil.home()}) orelse return;
    var hashes = fsutil.listDir(gpa, root);
    defer fsutil.freeNames(gpa, &hashes);
    var best: i64 = 0;
    for (hashes.items) |h| {
        var hb: [800]u8 = undefined;
        const hp = fsutil.pathZ(&hb, "{s}/{s}", .{ root, h }) orelse continue;
        if (e.launched) |id| {
            var db: [900]u8 = undefined;
            if (fsutil.pathZ(&db, "{s}/{s}", .{ hp, id })) |dp| if (fsutil.exists(dp)) return setKiroDir(e, dp);
            continue;
        }
        var names = fsutil.listDir(gpa, hp);
        defer fsutil.freeNames(gpa, &names);
        for (names.items) |n| {
            if (!std.mem.startsWith(u8, n, "sess_")) continue;
            var jb: [1000]u8 = undefined;
            const jp = fsutil.pathZ(&jb, "{s}/{s}/session.json", .{ hp, n }) orelse continue;
            // A session file untouched since before this agent started cannot be its session.
            if (fsutil.stat(jp)) |js| if (js.mtime < e.attached_at - 5) continue;
            const json = fsutil.readFile(gpa, jp, 1024 * 1024) orelse continue;
            defer gpa.free(json);
            const ks = files.kiroSession(gpa, json, folder, e.attached_at, null) orelse continue;
            if (ks.created_at > best) {
                best = ks.created_at;
                var db: [900]u8 = undefined;
                if (fsutil.pathZ(&db, "{s}/{s}", .{ hp, n })) |dp| setKiroDir(e, dp);
            }
        }
    }
}

fn setKiroDir(e: *Found, p: []const u8) void {
    e.set(p);
}

// What we typed at launch: the id we chose, until the live file shows it

const Launch = struct { uid: u64, pane: ws.Id, provider: Provider, id: [64]u8, len: u8, at: i64 };
var launches: [8]?Launch = @splat(null);

fn recordLaunch(uid: u64, pane: ws.Id, p: Provider, id: []const u8) void {
    if (id.len == 0 or id.len > 64) return;
    var l = Launch{ .uid = uid, .pane = pane, .provider = p, .id = undefined, .len = @intCast(id.len), .at = fsutil.now() };
    @memcpy(l.id[0..id.len], id);
    for (&launches) |*slot| if (slot.* == null or fsutil.now() - slot.*.?.at > 30) {
        slot.* = l;
        return;
    };
    launches[0] = l;
}

fn takeLaunch(e: *Entry, p: Provider) void {
    for (&launches) |*slot| if (slot.*) |l| {
        if (l.uid == e.uid and l.pane == e.pane and l.provider == p and fsutil.now() - l.at <= 30) {
            @memcpy(e.launched_id[0..l.len], l.id[0..l.len]);
            e.launched_len = l.len;
            slot.* = null;
            return;
        }
    };
}

// Typing into an agent. Text goes in with the terminal's text call and Return follows as a key 80 ms
// later: a carriage return inside a bracketed paste does not submit.

pub fn setNotice(e: *Entry, msg: []const u8) void {
    const n = @min(msg.len, e.notice.len);
    @memcpy(e.notice[0..n], msg[0..n]);
    e.notice_len = @intCast(n);
    e.notice_until = fsutil.now() + 6;
    if (window.byUid(e.uid)) |w| if (on_change) |f| f(w);
}

const PaneRef = struct { uid: u64, pane: ws.Id };

pub fn paneSurface(uid: u64, pane: ws.Id) ?*Surface {
    const w = window.byUid(uid) orelse return null;
    const s = w.surfaces.get(pane) orelse return null;
    return if (surface_view.isLive(s)) s else null;
}

fn returnCb(ctx: ?*anyopaque) callconv(.c) void {
    const r: *PaneRef = @ptrCast(@alignCast(ctx.?));
    defer gpa.destroy(r);
    if (paneSurface(r.uid, r.pane)) |s| s.pressKey(key_return, 0, '\r');
}

/// `text` then Return, into pane `pane` of window `uid`.
pub fn typeLine(uid: u64, pane: ws.Id, text: []const u8) void {
    const s = paneSurface(uid, pane) orelse return;
    s.sendText(text);
    const r = gpa.create(PaneRef) catch return;
    r.* = .{ .uid = uid, .pane = pane };
    u.onMainAfter(control.return_delay_ms, r, returnCb);
}

/// Types a line into a running agent when the screen allows it. False with a notice when it does not.
fn typeIntoAgent(e: *Entry, text: []const u8) bool {
    const s = surfaceOf(e) orelse return false;
    const r = e.reading() orelse return false;
    var draft: files.Draft = .empty;
    var screen: ?[]u8 = null;
    if (r.provider == .claude) {
        screen = s.readScreen(gpa);
        if (screen) |sc| draft = files.claudeDraft(sc);
    }
    defer if (screen) |sc| gpa.free(sc);
    switch (control.typePlan(r.provider, draft)) {
        .refuse => |why| {
            setNotice(e, why);
            return false;
        },
        .cut_then_type => {
            s.pressKey(key_e, mod_ctrl, 'e');
            s.pressKey(key_u, mod_ctrl, 'u');
            setNotice(e, "Your draft was cut. Ctrl+Y brings it back.");
        },
        .type => {},
    }
    typeLine(e.uid, e.pane, text);
    return true;
}

fn slash(e: *Entry, verb: []const u8, arg: []const u8) bool {
    const text = (control.slashCommand(gpa, verb, arg) catch return false) orelse {
        setNotice(e, "That value cannot be typed.");
        return false;
    };
    defer gpa.free(text);
    return typeIntoAgent(e, text);
}

// Picks from the bar. A pick made while the agent works is queued (control.Pending).

fn workingOf(e: *const Entry) bool {
    return e.state.isWorking();
}

pub fn pickModel(e: *Entry, id: []const u8) void {
    if (e.pending.pick(.model, id, workingOf(e), false)) _ = slash(e, "model", id);
    redraw(e);
}

pub fn pickEffort(e: *Entry, level: []const u8) void {
    if (e.pending.pick(.effort, level, workingOf(e), false)) _ = slash(e, "effort", level);
    redraw(e);
}

pub fn toggleRemote(e: *Entry) void {
    const r = e.reading() orelse return;
    if (r.provider != .claude or r.remote) return;
    if (e.pending.pick(.remote, "on", workingOf(e), false)) applyRemote(e);
    redraw(e);
}

fn applyRemote(e: *Entry) void {
    const w = window.byUid(e.uid) orelse return;
    _ = slash(e, "remote-control", w.model.displayTitle(e.tab));
}

pub fn pickMode(e: *Entry, target: []const u8) void {
    const r = e.reading() orelse return;
    const cur = r.modeId() orelse (if (r.provider == .claude) "default" else "vibe");
    const action = control.modeAction(r.provider, cur, target);
    switch (action) {
        .none => {},
        .unavailable => |why| setNotice(e, why),
        .shift_tab => {
            if (e.pending.pick(.mode, target, workingOf(e), true)) startModeJob(e, target);
        },
        .relaunch => {
            if (e.pending.pick(.mode, target, workingOf(e), false)) startRelaunch(e, target);
        },
    }
    redraw(e);
}

fn redraw(e: *Entry) void {
    if (window.byUid(e.uid)) |w| if (on_change) |f| f(w);
}

fn applyPending(e: *Entry, field: control.Field, v: []const u8) void {
    switch (field) {
        .model => _ = slash(e, "model", v),
        .effort => _ = slash(e, "effort", v),
        .remote => applyRemote(e),
        .mode => pickModeNow(e, v),
    }
}

fn pickModeNow(e: *Entry, target: []const u8) void {
    const r = e.reading() orelse return;
    const cur = r.modeId() orelse (if (r.provider == .claude) "default" else "vibe");
    switch (control.modeAction(r.provider, cur, target)) {
        .shift_tab => startModeJob(e, target),
        .relaunch => startRelaunch(e, target),
        else => {},
    }
}

fn runQueues() void {
    for (entries.items) |e| {
        if (e.busy_job) continue;
        if (e.pending.next(workingOf(e))) |n| {
            applyPending(e, n.field, n.buf[0..n.len]);
            redraw(e);
        }
    }
}

// Jobs: a mode change by Shift+Tab (closed loop on the footer) and a restart of the CLI

const ModeJob = struct { uid: u64, pane: ws.Id, target: [24]u8, target_len: u8, left: u32 };

fn startModeJob(e: *Entry, target: []const u8) void {
    const s = surfaceOf(e) orelse return;
    if (target.len > 24) return;
    const job = gpa.create(ModeJob) catch return;
    job.* = .{ .uid = e.uid, .pane = e.pane, .target = undefined, .target_len = @intCast(target.len), .left = 4 + 3 };
    @memcpy(job.target[0..target.len], target);
    e.busy_job = true;
    s.pressKey(key_tab, mod_shift, 0);
    job.left -= 1;
    u.onMainAfter(control.shift_tab_wait_ms, job, modeStep);
}

fn modeStep(ctx: ?*anyopaque) callconv(.c) void {
    const job: *ModeJob = @ptrCast(@alignCast(ctx.?));
    const e = find(job.uid, job.pane);
    const s = paneSurface(job.uid, job.pane);
    if (e == null or s == null) return gpa.destroy(job);
    const target = job.target[0..job.target_len];
    const screen = s.?.readScreen(gpa);
    defer if (screen) |sc| gpa.free(sc);
    const now_mode: ?files.ClaudeMode = if (screen) |sc| files.claudeScreenMode(sc) else null;
    if (now_mode) |m| if (std.mem.eql(u8, m.id(), target)) {
        if (std.mem.eql(u8, target, "default") or std.mem.eql(u8, target, "acceptEdits") or std.mem.eql(u8, target, "plan") or std.mem.eql(u8, target, "auto")) rememberClaudeMode(target);
        e.?.busy_job = false;
        redraw(e.?);
        return gpa.destroy(job);
    };
    if (job.left == 0) {
        e.?.busy_job = false;
        setNotice(e.?, "Could not reach that mode.");
        return gpa.destroy(job);
    }
    job.left -= 1;
    s.?.pressKey(key_tab, mod_shift, 0);
    u.onMainAfter(control.shift_tab_wait_ms, job, modeStep);
}

const RelaunchJob = struct {
    uid: u64,
    pane: ws.Id,
    provider: Provider,
    id: [64]u8,
    id_len: u8,
    kiro_mode: [8]u8,
    kiro_mode_len: u8,
    pid: i64,
    deadline: i64,
    stage: enum { wait_exit, typed },
    /// Claude: the config folder the resumed session runs under; empty is the main login.
    dir: [256]u8 = undefined,
    dir_len: u16 = 0,
};

/// Kiro mode change (`--mode`) or Reload: leave the CLI with its own exit command, wait for the shell to
/// have the terminal back, type the resume command. Only when the agent is idle (the queue waits otherwise).
/// Unverified: that `/quit` (Kiro) and `/exit` (Claude) end the CLI at once in every state.
fn startRelaunch(e: *Entry, kiro_mode: ?[]const u8) void {
    // A reload keeps the login the tab runs under; a move names another one (`moveYes`).
    startRelaunchAs(e, kiro_mode, if (e.reading()) |r| (if (r.provider == .claude) loginDirOf(e.acct) else null) else null);
}

fn startRelaunchAs(e: *Entry, kiro_mode: ?[]const u8, dir: ?[]const u8) void {
    const r = e.reading() orelse return;
    const id = r.sessionId() orelse {
        setNotice(e, "No session id yet. Try again in a moment.");
        return;
    };
    if (id.len > 64) return;
    const verb: []const u8 = if (r.provider == .claude) "exit" else "quit";
    const att = e.state.attach orelse return;
    if (!slash(e, verb, "")) return;
    const job = gpa.create(RelaunchJob) catch return;
    job.* = .{ .uid = e.uid, .pane = e.pane, .provider = r.provider, .id = undefined, .id_len = @intCast(id.len), .kiro_mode = undefined, .kiro_mode_len = 0, .pid = att.pid, .deadline = fsutil.now() + 10, .stage = .wait_exit };
    @memcpy(job.id[0..id.len], id);
    if (dir) |d| if (d.len <= job.dir.len) {
        @memcpy(job.dir[0..d.len], d);
        job.dir_len = @intCast(d.len);
    };
    if (kiro_mode) |m| if (m.len <= 8) {
        @memcpy(job.kiro_mode[0..m.len], m);
        job.kiro_mode_len = @intCast(m.len);
    };
    e.busy_job = true;
    u.onMainAfter(300, job, relaunchStep);
}

pub fn reload(e: *Entry) void {
    const r = e.reading() orelse return;
    if (workingOf(e)) {
        setNotice(e, "Reload waits until the turn ends.");
        return;
    }
    _ = r;
    startRelaunch(e, null);
}

fn relaunchStep(ctx: ?*anyopaque) callconv(.c) void {
    const job: *RelaunchJob = @ptrCast(@alignCast(ctx.?));
    const e = find(job.uid, job.pane);
    if (e == null) return gpa.destroy(job);
    if (fsutil.alive(job.pid)) {
        if (fsutil.now() > job.deadline) {
            e.?.busy_job = false;
            setNotice(e.?, "The CLI did not exit.");
            return gpa.destroy(job);
        }
        return u.onMainAfter(300, job, relaunchStep);
    }
    e.?.busy_job = false;
    const mode: ?[]const u8 = if (job.kiro_mode_len > 0) job.kiro_mode[0..job.kiro_mode_len] else null;
    const cmd = control.command(gpa, .{
        .provider = job.provider,
        .session_id = job.id[0..job.id_len],
        .resume_existing = true,
        .mode = if (job.provider == .claude) claudeStartMode() else null,
        .kiro_mode = mode,
        .config_dir = if (job.dir_len > 0) job.dir[0..job.dir_len] else null,
    }) catch return gpa.destroy(job);
    defer gpa.free(cmd);
    // The shell needs a moment to draw its prompt before the line goes in.
    const uid = job.uid;
    const pane = job.pane;
    gpa.destroy(job);
    typeLineLater(uid, pane, cmd, 400);
}

const LaterJob = struct { uid: u64, pane: ws.Id, text: []u8 };

fn typeLineLater(uid: u64, pane: ws.Id, text: []const u8, ms: u64) void {
    const j = gpa.create(LaterJob) catch return;
    j.* = .{ .uid = uid, .pane = pane, .text = gpa.dupe(u8, text) catch {
        gpa.destroy(j);
        return;
    } };
    u.onMainAfter(ms, j, laterCb);
}

fn laterCb(ctx: ?*anyopaque) callconv(.c) void {
    const j: *LaterJob = @ptrCast(@alignCast(ctx.?));
    defer {
        gpa.free(j.text);
        gpa.destroy(j);
    }
    typeLine(j.uid, j.pane, j.text);
}

/// Stop (⌘.): Escape for Claude, Ctrl+C for Kiro. Unverified against the live CLIs.
pub fn stop(e: *Entry) void {
    const s = surfaceOf(e) orelse return;
    const r = e.reading() orelse return;
    if (!workingOf(e)) return;
    switch (control.stopKey(r.provider)) {
        .escape => s.pressKey(key_escape, 0, 0),
        .ctrl_c => s.pressKey(key_c, mod_ctrl, 'c'),
    }
}

// Launch buttons, history open, copy

var last_claude_mode: [24]u8 = undefined;
var last_claude_mode_len: u8 = 0;

fn rememberClaudeMode(m: []const u8) void {
    if (m.len > last_claude_mode.len) return;
    @memcpy(last_claude_mode[0..m.len], m);
    last_claude_mode_len = @intCast(m.len);
    var pb: [600]u8 = undefined;
    if (supportPath(&pb, "agent-last-mode")) |p| _ = fsutil.writeAtomic(p, m);
}

/// The mode a new Claude starts in: the key, or the last one used when it says `last`.
fn claudeStartMode() []const u8 {
    const m = cfg().agent_claude_mode;
    if (std.mem.eql(u8, m, "manual")) return "default";
    if (!std.mem.eql(u8, m, "last")) return m;
    if (last_claude_mode_len == 0) {
        var pb: [600]u8 = undefined;
        if (supportPath(&pb, "agent-last-mode")) |p| if (fsutil.readFile(gpa, p, 64)) |b| {
            defer gpa.free(b);
            const t = std.mem.trim(u8, b, " \t\r\n");
            if (control.safeWord(t) and t.len <= last_claude_mode.len) {
                @memcpy(last_claude_mode[0..t.len], t);
                last_claude_mode_len = @intCast(t.len);
            }
        };
    }
    return if (last_claude_mode_len == 0) "default" else last_claude_mode[0..last_claude_mode_len];
}

/// The launch options of Settings > Agents for `p`: mode, model, effort and the CLI's own flags.
/// An empty value leaves the flag out, so the CLI keeps its own default. The caller adds the session.
pub fn defaultLaunch(p: Provider) control.Launch {
    const c = cfg();
    return switch (p) {
        .claude => .{
            .provider = .claude,
            .mode = claudeStartMode(),
            .model = if (c.agent_claude_model.len > 0) c.agent_claude_model else null,
            .effort = if (c.agent_claude_effort.len > 0) c.agent_claude_effort else null,
            .extra = c.agent_claude_args,
        },
        .kiro => .{
            .provider = .kiro,
            .kiro_mode = c.agent_kiro_mode,
            .model = if (c.agent_kiro_model.len > 0) c.agent_kiro_model else null,
            .effort = if (c.agent_kiro_effort.len > 0) c.agent_kiro_effort else null,
            .kiro_agent = if (c.agent_kiro_agent.len > 0) c.agent_kiro_agent else null,
            .trust_all = c.agent_kiro_trust_all,
            .trust_workspace = c.agent_kiro_trust_workspace,
            .extra = c.agent_kiro_args,
        },
        .codex => .{
            .provider = .codex,
            .model = if (c.agent_codex_model.len > 0) c.agent_codex_model else null,
            .effort = if (c.agent_codex_effort.len > 0) c.agent_codex_effort else null,
            .codex_approval = if (c.agent_codex_approval.len > 0) c.agent_codex_approval else null,
            .codex_sandbox = if (c.agent_codex_sandbox.len > 0) c.agent_codex_sandbox else null,
            .no_alt_screen = c.agent_codex_no_alt_screen,
            .extra = c.agent_codex_args,
        },
    };
}

/// Kiro keeps no folder trust, so a folder the user added in Settings > Agents > Trusted folders starts Kiro with its
/// documented `--trust-workspace` flag. Only that folder; Claude is never touched here.
fn applyFolderTrust(l: *control.Launch, folder: ?[]const u8) void {
    if (l.provider != .kiro) return;
    const f = folder orelse return;
    if (trustfile.kiroListed(f)) l.trust_workspace = true;
}

/// The same for a resume of session `id`. Kiro's `--mode` is not sent: the saved session has its own.
fn resumeLaunch(p: Provider, id: []const u8) control.Launch {
    var l = defaultLaunch(p);
    l.session_id = id;
    l.resume_existing = true;
    if (p == .kiro) l.kiro_mode = null;
    return l;
}

pub fn enabled(p: Provider) bool {
    return switch (p) {
        .claude => cfg().agent_enabled_claude,
        .kiro => cfg().agent_enabled_kiro,
        .codex => cfg().agent_enabled_codex,
    };
}

var installed_flags = [3]bool{ true, true, true };
/// When each CLI was last probed (seconds), so a missing one is not searched for on every redraw of the bar.
var probed_at = [3]i64{ 0, 0, 0 };

pub fn installed(p: Provider) bool {
    const i = @backingInt(p);
    if (installed_flags[i]) return true;
    // A CLI installed after start-up counts within a few seconds: about ten stat calls and a folder listing,
    // at most once per `control.probe_ttl_s` while the flag says no.
    const now = fsutil.now();
    if (!control.probeDue(probed_at[i], now)) return false;
    probed_at[i] = now;
    const found = cliExists(switch (p) {
        .claude => "claude",
        .kiro => "kiro-cli",
        .codex => "codex",
    });
    if (found) installed_flags[i] = true;
    return found;
}

// Starting agents is never refused: there is no limit and no confirm. Under low memory a note lands in the notifications
// centre, and the Memory guard only pauses background work (indexing, thumbnails, web fetches).

var gate_msg: [260]u8 = undefined;

fn mayStart(w: *Win) bool {
    const c = cfg();
    if (resources.paused(fsutil.now(), c.memory_guard, c.memory_floor_mb)) |why| {
        const m = std.fmt.bufPrint(&gate_msg, "{s}. The new chat started anyway; nothing that runs now is stopped.", .{why.text()}) catch "Memory is low.";
        notifications.recordNotice(w, w.model.active, "Memory is low", m);
    }
    return true;
}

/// Types the start command for `p` into the active pane of `w` (an empty shell prompt). The command
/// takes the mode, model and effort from the config; the reference design's badge ignored them.
pub fn launch(w: *Win, p: Provider) void {
    const t = w.model.tab(w.model.active) orelse return;
    const s = w.surfaces.get(t.active_pane) orelse return;
    if (entryOfTab(w, w.model.active) != null) return;
    if (!mayStart(w)) return;
    var uuid: [36]u8 = undefined;
    var bytes: [16]u8 = undefined;
    arc4random_buf(&bytes, 16);
    control.uuidFromBytes(&uuid, bytes);
    var l = defaultLaunch(p);
    applyFolderTrust(&l, w.model.activeCwd(w.model.active));
    if (p == .claude) {
        l.session_id = &uuid;
        l.name = if (t.user_title) |n| n else null;
    }
    const cmd = control.command(gpa, l) catch return;
    defer gpa.free(cmd);
    if (p == .claude) recordLaunch(w.uid, t.active_pane, .claude, &uuid);
    _ = s;
    applog.info("agent", "launch: {s} in the active tab", .{@tagName(p)});
    typeLine(w.uid, t.active_pane, cmd);
}

/// Types the command that resumes `s` into the active tab's shell, which must be in `s`'s folder.
/// The strip's "Continue" does this. Nothing happens when an agent already runs in the tab.
pub fn launchResume(w: *Win, s: history.Summary) void {
    const t = w.model.tab(w.model.active) orelse return;
    if (entryOfTab(w, w.model.active) != null) return;
    if (!control.safeWord(s.id)) return;
    if (!mayStart(w)) return;
    var rl = resumeLaunch(s.provider, s.id);
    applyFolderTrust(&rl, w.model.activeCwd(w.model.active));
    if (std.mem.eql(u8, cfg().agent_claude_mode, "last")) rl.mode = null;
    const cmd = control.command(gpa, rl) catch return;
    defer gpa.free(cmd);
    if (s.provider == .claude or s.provider == .codex) recordLaunch(w.uid, t.active_pane, s.provider, s.id);
    applog.info("agent", "launch: resume {s} in the active tab", .{@tagName(s.provider)});
    typeLine(w.uid, t.active_pane, cmd);
}

/// Starts `p` in tab `tab`'s active pane once its shell shows a prompt (a workspace preset opens its agent tabs this way).
pub fn startInTab(w: *Win, tab: ws.Id, p: Provider) void {
    const t = w.model.tab(tab) orelse return;
    if (entryOfTab(w, tab) != null) return;
    if (!mayStart(w)) return;
    var uuid: [36]u8 = undefined;
    var bytes: [16]u8 = undefined;
    arc4random_buf(&bytes, 16);
    control.uuidFromBytes(&uuid, bytes);
    var l = defaultLaunch(p);
    applyFolderTrust(&l, w.model.activeCwd(tab));
    if (p == .claude) {
        l.session_id = &uuid;
        l.name = if (t.user_title) |n| n else null;
    }
    const cmd = control.command(gpa, l) catch return;
    defer gpa.free(cmd);
    if (p == .claude) recordLaunch(w.uid, t.active_pane, .claude, &uuid);
    applog.info("agent", "launch: {s} when the shell is ready", .{@tagName(p)});
    typeWhenReady(w.uid, t.active_pane, cmd);
}

extern "c" fn arc4random_buf(buf: *anyopaque, n: usize) void;

/// Opens a history row: focus the tab already running it, else a new tab in its folder that types the resume command.
pub fn openSession(w: *Win, s: history.Summary) void {
    _ = openSessionIn(w, s);
}

fn openSessionIn(w: *Win, s: history.Summary) ?ws.Created {
    return openSessionImpl(w, s, false, null);
}

/// `fresh`: always a new tab (a tab already running the chat is left alone). `dir`: the login's config folder to resume under
/// (null with `fresh` means your own login); without `fresh` the chat's own login is used.
fn openSessionImpl(w: *Win, s: history.Summary, fresh: bool, dir: ?[]const u8) ?ws.Created {
    if (!fresh) {
        for (entries.items) |e| {
            if (e.uid != w.uid) continue;
            const r = e.reading() orelse continue;
            if (r.provider != s.provider) continue;
            if (r.sessionId()) |id| if (std.mem.eql(u8, id, s.id)) {
                w.model.select(e.tab);
                window.changed(w);
                return .{ .tab = e.tab, .pane = e.pane };
            };
        }
    }
    if (!control.safeWord(s.id)) return null;
    if (!mayStart(w)) return null;
    const folder: ?[]const u8 = if (s.folder.len > 0 and fsutil.exists(pathZStack(s.folder))) s.folder else (w.model.folder orelse runtime.defaultFolder());
    const created = w.model.newTab(.{ .cwd = folder, .focus = true }) catch return null;
    window.changed(w);
    var rl = resumeLaunch(s.provider, s.id);
    // A session of another Claude login is resumed under that login's folder.
    rl.config_dir = if (s.provider != .claude) null else if (fresh) dir else loginDirOf(s.account);
    applyFolderTrust(&rl, folder);
    // "Last used" keeps the mode the session had.
    if (std.mem.eql(u8, cfg().agent_claude_mode, "last")) rl.mode = null;
    const cmd = control.command(gpa, rl) catch return created;
    defer gpa.free(cmd);
    if (s.provider == .claude or s.provider == .codex) recordLaunch(w.uid, created.pane, s.provider, s.id);
    typeLineLater(w.uid, created.pane, cmd, 450);
    return created;
}

const LaunchJob = struct { uid: u64, tab: ws.Id, provider: Provider };

fn launchLaterCb(ctx: ?*anyopaque) callconv(.c) void {
    const j: *LaunchJob = @ptrCast(@alignCast(ctx.?));
    defer gpa.destroy(j);
    const w = window.byUid(j.uid) orelse return;
    if (w.model.active != j.tab) return;
    launch(w, j.provider);
}

/// `meow agent claude|kiro [--resume ID]`: a new tab that starts the agent, or resumes a session.
/// The folder is `cwd`, else the window's folder, else the default folder.
pub fn startInNewTab(w: *Win, p: Provider, cwd: ?[]const u8, resume_id: ?[]const u8) !ws.Created {
    if (resume_id) |id| {
        var folder: []const u8 = cwd orelse "";
        var acct: u8 = 0;
        for (sessions()) |s| if (s.provider == p and std.mem.eql(u8, s.id, id)) {
            if (cwd == null) folder = s.folder;
            acct = s.account;
        };
        return openSessionIn(w, .{ .provider = p, .id = id, .title = "", .folder = folder, .account = acct }) orelse error.CannotResume;
    }
    const folder = cwd orelse w.model.folder orelse runtime.defaultFolder();
    const created = try w.model.newTab(.{ .cwd = folder, .focus = true, .where = .end });
    window.changed(w);
    const j = try gpa.create(LaunchJob);
    j.* = .{ .uid = w.uid, .tab = created.tab, .provider = p };
    u.onMainAfter(450, j, launchLaterCb);
    return created;
}

/// The sessions for `meow history`: the last scan when there is one, else a scan of the CLIs' own
/// files now (no helper process). Newest first, at most 200.
pub fn historyNow(a: std.mem.Allocator) []history.Summary {
    var all: std.ArrayList(history.Summary) = .empty;
    if (current_listing != null) {
        all.appendSlice(a, sessions()) catch {};
    } else {
        all.appendSlice(a, listing.scanClaude(a, null, &logins)) catch {};
        if (cfg().agent_enabled_codex) all.appendSlice(a, listing.scanCodex(a)) catch {};
        var subs: std.ArrayList([]const u8) = .empty;
        all.appendSlice(a, listing.scanKiroFiles(a, &subs)) catch {};
    }
    std.mem.sort(history.Summary, all.items, {}, newer);
    return all.items[0..@min(all.items.len, 200)];
}

fn newer(_: void, x: history.Summary, y: history.Summary) bool {
    return x.updated > y.updated;
}

fn pathZStack(s: []const u8) [:0]const u8 {
    const B = struct {
        var buf: [1024]u8 = undefined;
    };
    return fsutil.pathZ(&B.buf, "{s}", .{s}) orelse "/nonexistent";
}

/// The text the Copy button puts on the pasteboard: `cd '<folder>' && claude --resume <id>`.
pub fn copyResume(e: *Entry) void {
    const r = e.reading() orelse return;
    const id = r.sessionId() orelse return;
    const w = window.byUid(e.uid) orelse return;
    const folder = if (w.model.paneRef(e.pane)) |p| (p.cwd orelse "") else "";
    const text = control.copyResume(gpa, r.provider, folder, id, if (r.provider == .claude) loginDirOf(e.acct) else null) catch return;
    defer gpa.free(text);
    copyText(text);
    e.copied_until = fsutil.now() + 2;
    redraw(e);
}

/// Kiro's 85 percent checkpoint (optional, off by default): after a turn, once per session.
fn checkpointIfDue(e: *Entry, s: *Surface) void {
    if (e.checkpointed) return;
    const r = e.reading() orelse return;
    if (r.provider != .kiro) return;
    const c = r.context orelse return;
    if (c < 0.85) return;
    const path = cfg().agent_kiro_checkpoint_prompt;
    if (path.len == 0) return;
    var pb: [1100]u8 = undefined;
    var eb: [1100]u8 = undefined;
    const exp = @import("../app/config.zig").expandHome(path, fsutil.home(), &eb) orelse return;
    const pz = fsutil.pathZ(&pb, "{s}", .{exp}) orelse return;
    const text = fsutil.readFile(gpa, pz, 16 * 1024) orelse return;
    defer gpa.free(text);
    const trimmed = std.mem.trim(u8, text, " \t\r\n");
    if (trimmed.len == 0) return;
    e.checkpointed = true;
    _ = s;
    typeLine(e.uid, e.pane, trimmed);
}

// The history store and the session list

var store: history.Store = history.Store.init(gpa);
var store_loaded = false;
/// Set once when a damaged `history.json` was moved aside; the panel shows one line about it.
pub var reset_notice = false;

pub fn storePtr() *history.Store {
    if (!store_loaded) loadStore();
    return &store;
}

fn loadStore() void {
    if (store_loaded) return;
    store_loaded = true;
    var pb: [600]u8 = undefined;
    const p = supportPath(&pb, "history.json") orelse return;
    const r = history.load(gpa, p, fsutil.now());
    store.deinit();
    store = r.store;
    reset_notice = r.reset;
}

pub fn saveStore() void {
    var pb: [600]u8 = undefined;
    const p = supportPath(&pb, "history.json") orelse return;
    paths.makeParents(p);
    if (!history.save(gpa, &store, p)) u.log("history: could not save history.json", .{});
}

const Listing = struct { arena: std.heap.ArenaAllocator, sums: []history.Summary };
var current_listing: ?*Listing = null;
var listing_busy = false;
var listing_at: i64 = 0;

/// Scans when no listing exists or the last one is older than `max_age` seconds. Cheap to call from a draw.
/// shortcut: the launch strip's "Continue" reads this listing, so a chat that ended a minute ago may be missing
/// for up to `max_age`; upgrade by scanning only the tab's own project folder when the strip opens.
pub fn ensureListing(max_age: i64) void {
    if (listing_busy) return;
    if (current_listing != null and fsutil.now() - listing_at < max_age) return;
    refreshListing();
}

/// The sessions of the last scan, with `running` set for the ones an agent tab works on right now.
pub fn sessions() []history.Summary {
    const l = current_listing orelse return &.{};
    for (l.sums) |*s| {
        s.running = false;
        for (entries.items) |e| {
            const r = e.reading() orelse continue;
            if (r.provider != s.provider or !r.working) continue;
            if (r.sessionId()) |id| if (std.mem.eql(u8, id, s.id)) {
                s.running = true;
            };
        }
    }
    return l.sums;
}

pub fn listingBusy() bool {
    return listing_busy;
}

/// Scans Claude's transcripts and Kiro's sessions on a worker thread; `on_history` runs when it is done.
pub fn refreshListing() void {
    if (listing_busy) return;
    listing_busy = true;
    const t = std.Thread.spawn(.{}, listingWorker, .{logins}) catch {
        listing_busy = false;
        return;
    };
    t.detach();
}

fn shellLine(comptime inner: []const u8) ?[:0]u8 {
    const sh = fsutil.env("SHELL") orelse "/bin/zsh";
    var q: std.ArrayList(u8) = .empty;
    defer q.deinit(gpa);
    control.quote(&q, gpa, sh) catch return null;
    // `agent-path` goes in front of PATH inside the login shell, so it wins over what the shell sets.
    const prefix = control.pathPrefix(gpa, cfg().agent_path) catch return null;
    defer gpa.free(prefix);
    var script: std.ArrayList(u8) = .empty;
    defer script.deinit(gpa);
    if (loginPath()) |lp| {
        script.appendSlice(gpa, "export PATH=") catch return null;
        control.quote(&script, gpa, lp) catch return null;
        script.appendSlice(gpa, "; ") catch return null;
    }
    script.appendSlice(gpa, prefix) catch return null;
    script.appendSlice(gpa, inner) catch return null;
    var qs: std.ArrayList(u8) = .empty;
    defer qs.deinit(gpa);
    control.quote(&qs, gpa, script.items) catch return null;
    return std.fmt.allocPrintSentinel(gpa, "{s} -lc {s} 2>/dev/null", .{ q.items, qs.items }, 0) catch null;
}

fn listingWorker(extra: accounts.List) void {
    var l = gpa.create(Listing) catch {
        u.onMain(null, listingDone);
        return;
    };
    l.arena = std.heap.ArenaAllocator.init(gpa);
    const a = l.arena.allocator();
    var all: std.ArrayList(history.Summary) = .empty;
    all.appendSlice(a, listing.scanClaude(a, null, &extra)) catch {};
    // Kiro: its own files first, then the CLI's list (newer titles), deduplicated by id.
    var kiro: std.ArrayList(history.Summary) = .empty;
    var kiro_subs: std.ArrayList([]const u8) = .empty;
    kiro.appendSlice(a, listing.scanKiroFiles(a, &kiro_subs)) catch {};
    if (shellLine("kiro-cli chat --list-sessions --format json")) |cmd| {
        defer gpa.free(cmd);
        if (fsutil.runShell(a, cmd, 8 * 1024 * 1024)) |out| {
            for (listing.kiroFromListSkipping(a, out, kiro_subs.items)) |s| {
                var found = false;
                for (kiro.items) |*k| if (std.mem.eql(u8, k.id, s.id)) {
                    if (s.title.len > 0) k.title = s.title;
                    if (s.updated > k.updated) k.updated = s.updated;
                    if (k.folder.len == 0) k.folder = s.folder;
                    found = true;
                };
                if (!found) kiro.append(a, s) catch {};
            }
        }
    }
    all.appendSlice(a, kiro.items) catch {};
    if (cfg().agent_enabled_codex) all.appendSlice(a, listing.scanCodex(a)) catch {};
    l.sums = all.items;
    u.onMain(l, listingDone);
}

fn listingDone(ctx: ?*anyopaque) callconv(.c) void {
    listing_busy = false;
    const l: *Listing = @ptrCast(@alignCast(ctx orelse return));
    if (current_listing) |old| {
        old.arena.deinit();
        gpa.destroy(old);
    }
    current_listing = l;
    listing_at = fsutil.now();
    // After the first scan, so each imported id is matched to its provider.
    autoImportKore();
    if (on_history) |f| f();
    if (on_listing) |f| f();
}

// Edits. Every one is written to history.json at once; the CLI's own files are never touched.

pub fn rename(s: history.Summary, title: []const u8) void {
    const st_ = storePtr();
    st_.setTitle(s.provider, s.id, title, fsutil.now()) catch return;
    saveStore();
    if (cfg().history_rename_in_cli and s.provider == .claude and title.len > 0) {
        // Only into an idle, open Claude prompt; otherwise "Renamed in History only".
        for (entries.items) |e| {
            const r = e.reading() orelse continue;
            if (r.provider != .claude or r.working) continue;
            if (r.sessionId()) |id| {
                if (std.mem.eql(u8, id, s.id)) _ = slash(e, "rename", title);
            }
        }
    }
}

pub fn toggleStar(s: history.Summary) void {
    const st_ = storePtr();
    st_.setStarred(s.provider, s.id, !st_.isStarred(s.provider, s.id), fsutil.now()) catch return;
    saveStore();
}

/// False when the session is running (archive skips it, like the reference design).
pub fn setArchived(s: history.Summary, on: bool) bool {
    if (on and s.running) return false;
    storePtr().setArchived(s.provider, s.id, on, fsutil.now()) catch return false;
    saveStore();
    return true;
}

pub fn bulk(sel: *const history.Selection, op: history.BulkOp) history.BulkResult {
    const r = history.bulk(storePtr(), sessions(), sel, op, fsutil.now());
    saveStore();
    return r;
}

pub fn bulkRename(sel: *const history.Selection, order: []const usize, pattern: []const u8) usize {
    const n = history.bulkRename(gpa, storePtr(), sessions(), sel, order, pattern, fsutil.now()) catch 0;
    saveStore();
    return n;
}

/// The agents' own files for the selected sessions (second delete confirmation). Owned by `arena`.
pub fn agentFilesOf(arena: std.mem.Allocator, sel: *const history.Selection) []const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (sessions()) |s| if (sel.has(s) and !s.running) {
        out.appendSlice(arena, listing.agentFiles(arena, s)) catch {};
    };
    return out.items;
}

/// Moves files to the Trash (never unlinks them). Returns how many moved.
pub fn trashFiles(list: []const []const u8) usize {
    var n: usize = 0;
    const fm = u.cls("NSFileManager").msgSend(objc.Object, "defaultManager", .{});
    for (list) |p| {
        const url = u.cls("NSURL").msgSend(objc.Object, "fileURLWithPath:", .{u.strn(p).value});
        if (fm.msgSend(bool, "trashItemAtURL:resultingItemURL:error:", .{ url.value, @as(?*anyopaque, null), @as(?*anyopaque, null) })) n += 1;
    }
    return n;
}

/// Settings, Agents, Import previous history: reads the earlier app's four files and writes MeowTerm's store.
pub fn importKoreHistory(buf: []u8) []const u8 {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var dir: [600]u8 = undefined;
    const base = fsutil.pathZ(&dir, "{s}/Library/Application Support/Kore/usage", .{fsutil.home()}) orelse return "Could not build the path.";
    const imp = readKore(a, base, "important.json");
    const del = readKore(a, base, "deleted-sessions.json");
    const titles = readKore(a, base, "session-titles.json");
    var archived: ?[]u8 = null;
    var plist: [600]u8 = undefined;
    if (fsutil.pathZ(&plist, "{s}/Library/Preferences/dev.kore.Kore.plist", .{fsutil.home()})) |pp| {
        var q: std.ArrayList(u8) = .empty;
        if (control.quote(&q, a, pp)) |_| {
            const cmd = std.fmt.allocPrintSentinel(a, "plutil -extract archivedClaudeSessions json -o - {s} 2>/dev/null", .{q.items}, 0) catch null;
            if (cmd) |c| archived = fsutil.runShell(a, c, 4 * 1024 * 1024);
        } else |_| {}
    }
    if (imp == null and del == null and titles == null and archived == null) return "No earlier history data was found.";
    const r = history.importKore(storePtr(), imp, del, titles, archived, sessions());
    saveStore();
    if (on_history) |f| f();
    return std.fmt.bufPrint(buf, "Imported {d} stars, {d} names, {d} archived and {d} deleted entries. The earlier files were not changed.", .{ r.starred, r.renamed, r.archived, r.deleted }) catch "Imported.";
}

/// First launch: imports the earlier app's stars, names, archive and delete lists once. A marker file in the
/// support folder records it, so later launches keep MeowTerm's own edits. Nothing is marked when
/// the earlier app left no data, so a later launch can still import.
pub fn autoImportKore() void {
    var mb: [600]u8 = undefined;
    const marker = supportPath(&mb, "kore-import-done") orelse return;
    if (fsutil.exists(marker)) return;
    var buf: [256]u8 = undefined;
    const msg = importKoreHistory(&buf);
    if (std.mem.startsWith(u8, msg, "Imported")) {
        paths.makeParents(marker);
        _ = fsutil.writeAtomic(marker, "1\n");
    }
}

fn readKore(a: std.mem.Allocator, base: [:0]const u8, name: []const u8) ?[]u8 {
    var pb: [800]u8 = undefined;
    const p = fsutil.pathZ(&pb, "{s}/{s}", .{ base, name }) orelse return null;
    return fsutil.readFile(a, p, 8 * 1024 * 1024);
}

// Stay Awake

extern "c" fn IOPSCopyPowerSourcesInfo() ?*anyopaque;
extern "c" fn IOPSCopyPowerSourcesList(blob: ?*anyopaque) ?*anyopaque;
extern "c" fn IOPSGetPowerSourceDescription(blob: ?*anyopaque, ps: ?*anyopaque) ?*anyopaque;

const Battery = struct { pct: u8, on_battery: bool };

fn battery() ?Battery {
    const blob = IOPSCopyPowerSourcesInfo() orelse return null;
    const list = IOPSCopyPowerSourcesList(blob) orelse return null;
    const arr = u.obj(@ptrCast(@alignCast(list)));
    defer {
        arr.msgSend(void, "release", .{});
        u.obj(@ptrCast(@alignCast(blob))).msgSend(void, "release", .{});
    }
    if (arr.msgSend(u64, "count", .{}) == 0) return null;
    const ps = arr.msgSend(u.Id, "objectAtIndex:", .{@as(u64, 0)});
    const d = IOPSGetPowerSourceDescription(blob, @ptrCast(ps)) orelse return null;
    const dict = u.obj(@ptrCast(@alignCast(d)));
    const cap = dict.msgSend(u.Id, "objectForKey:", .{u.str("Current Capacity").value});
    const state = dict.msgSend(u.Id, "objectForKey:", .{u.str("Power Source State").value});
    if (cap == null) return null;
    const pct: i64 = u.obj(cap).msgSend(i64, "integerValue", .{});
    const on_batt = state != null and std.mem.eql(u8, u.utf8(u.obj(state)), "Battery Power");
    return .{ .pct = @intCast(std.math.clamp(pct, 0, 100)), .on_battery = on_batt };
}

pub var awake_state: st.AwakeState = .off;
var awake_token: ?objc.Object = null;
var awake_mode_seen: st.AwakeMode = .off;
var awake_timer_until: i64 = 0;
var battery_cache: ?Battery = null;
var battery_at: i64 = 0;

pub fn awakeMode() st.AwakeMode {
    return st.parseAwake(cfg().agent_stay_awake) orelse .off;
}

fn updateAwake(now: i64) void {
    const mode = awakeMode();
    if (mode != awake_mode_seen) {
        awake_mode_seen = mode;
        awake_timer_until = st.timerEnd(mode, now);
    }
    var last: i64 = 0;
    for (entries.items) |e| last = @max(last, e.state.last_working);
    if (now - battery_at >= 30) {
        battery_cache = battery();
        battery_at = now;
    }
    const b = battery_cache;
    const s = st.awake(.{
        .mode = mode,
        .working = workingCount(),
        .last_working = last,
        .now = now,
        .timer_until = awake_timer_until,
        .battery_pct = if (b) |x| x.pct else null,
        .on_battery = if (b) |x| x.on_battery else false,
    });
    awake_state = s;
    const hold = s == .holding;
    if (hold and awake_token == null) {
        const info = u.cls("NSProcessInfo").msgSend(objc.Object, "processInfo", .{});
        const t = info.msgSend(u.Id, "beginActivityWithOptions:reason:", .{ @as(u64, 0x00FFFFFF), u.str("MeowTerm Stay Awake").value });
        if (t != null) {
            const tok = u.obj(t);
            _ = tok.msgSend(objc.Object, "retain", .{});
            awake_token = tok;
        }
    } else if (!hold) if (awake_token) |t| {
        u.cls("NSProcessInfo").msgSend(objc.Object, "processInfo", .{}).msgSend(void, "endActivity:", .{t.value});
        t.msgSend(void, "release", .{});
        awake_token = null;
    };
    if (now - lid_closed_at >= 5) setLidClosed(readLidClosed(), now);
}

// Stay Awake with the lid closed (`pmset -a disablesleep`). The activity above keeps the Mac awake only while the
// lid is open; this system setting keeps it awake with the lid shut too. It outlives MeowTerm and can be changed
// from a shell, so it is read from the system rather than remembered.

extern "c" fn IOPMCopySystemPowerSettings() ?*anyopaque;

/// Sleep is off for the whole Mac: it stays awake with the lid closed.
pub var lid_closed = false;
var lid_closed_at: i64 = 0;
var lid_closed_busy = false;

/// `SleepDisabled` in the system power settings, the value `pmset -g` prints.
fn readLidClosed() bool {
    const d = IOPMCopySystemPowerSettings() orelse return false;
    const dict = u.obj(@ptrCast(@alignCast(d)));
    defer dict.msgSend(void, "release", .{});
    const v = dict.msgSend(u.Id, "objectForKey:", .{u.str("SleepDisabled").value});
    return v != null and u.obj(v).msgSend(bool, "boolValue", .{});
}

fn setLidClosed(on: bool, now: i64) void {
    lid_closed_at = now;
    if (on == lid_closed) return;
    lid_closed = on;
    for (window.wins.items) |w| if (!w.dead) w.title_view.msgSend(void, "setNeedsDisplay:", .{true});
}

/// The title-row cup's Lid Closed row: turns sleep off for the whole Mac, or back on. The password prompt waits
/// on a worker thread so the windows keep drawing.
pub fn toggleLidClosed() void {
    if (lid_closed_busy) return;
    lid_closed_busy = true;
    const t = std.Thread.spawn(.{}, lidClosedWorker, .{!lid_closed}) catch {
        lid_closed_busy = false;
        return;
    };
    t.detach();
}

fn lidClosedWorker(on: bool) void {
    if (fsutil.runShell(gpa, st.lidClosedCmd(on), 512)) |out| gpa.free(out);
    u.onMain(null, lidClosedDone);
}

fn lidClosedDone(_: ?*anyopaque) callconv(.c) void {
    lid_closed_busy = false;
    setLidClosed(readLidClosed(), fsutil.now());
}

// Usage meters: one reading per agent for the notch at the bottom right of the bar (ui/notch.zig).

const meter = @import("meter.zig");

pub const MeterState = struct {
    reading: ?meter.Reading = null,
    /// The latest read failed. With no earlier good reading the ring shows a dash.
    failed: bool = false,
    /// When `reading` was taken (epoch seconds); older than `meter.stale_secs` it is drawn dimmed.
    at: i64 = 0,
    /// Not before this time (epoch seconds) is the next read started.
    next: i64 = 0,
    busy: bool = false,
    fails: u32 = 0,
    /// When the last read was started (epoch seconds). Kiro's read can spend credits: `requestUsage` keeps 15 minutes between two.
    started: i64 = 0,
};

/// Kiro's `/usage` can spend credits: at most one read per 15 minutes, automatic or asked for.
pub const kiro_min_gap: i64 = 15 * 60;

var meters = [3]MeterState{ .{}, .{}, .{} };
/// The extra Claude logins' readings, one per entry of `logins`.
var extra_meters: [accounts.max_extra]MeterState = @splat(.{});

pub fn meterOf(p: Provider) *const MeterState {
    return &meters[@backingInt(p)];
}

fn meterPtr(p: Provider, a: u8) *MeterState {
    return if (a > 0 and p == .claude and a <= accounts.max_extra) &extra_meters[a - 1] else &meters[@backingInt(p)];
}

/// Whether the notch shows a ring for `p`: the agent is switched on and the rings are on. Kiro's ring is always shown
/// then (a dash until its first read); `agent-usage-kiro` only adds the automatic read.
pub fn meterShown(p: Provider) bool {
    const c = cfg();
    if (!c.agent_bar_meters or !enabled(p)) return false;
    return switch (p) {
        .claude => c.agent_usage_claude,
        .codex => c.agent_usage_codex,
        .kiro => true,
    };
}

/// A read on request (hover on a ring, the card's refresh). Claude and Codex wait one minute between two; Kiro 15.
pub fn requestUsage(p: Provider) void {
    requestUsageFor(.{ .p = p });
}

/// The same for one slot: a login of Claude other than the main one is read only when its sign-in state is signed in
/// (checked with `claude auth status` on that folder first), so nothing but a status call touches a login that is out.
pub fn requestUsageFor(s: Slot) void {
    if (u.test_mode) return; // no reads of the real accounts from a test build
    if (!slotShown(s) or !installed(s.p)) return;
    const m = meterPtr(s.p, s.a);
    const now = fsutil.now();
    const gap: i64 = if (s.p == .kiro) kiro_min_gap else 60;
    if (m.busy or now - m.started < gap) return;
    if (s.a > 0) {
        const a = &extra_auth[s.a - 1];
        if (a.status != .signed_in) {
            authRefreshFor(s, false);
            return;
        }
    }
    startRead(s.p, s.a, now);
}

fn startRead(p: Provider, a: u8, now: i64) void {
    const m = meterPtr(p, a);
    m.busy = true;
    m.started = now;
    applog.bump(&applog.counters.usage_reads);
    if (std.Thread.spawn(.{}, usageWorker, .{ p, a, snapDir(a) })) |t| t.detach() else |_| m.busy = false;
}

fn hasEntry(p: Provider) bool {
    for (entries.items) |e| if (e.reading()) |r| if (r.provider == p) return true;
    return false;
}

/// A Claude agent of login `a` runs now.
fn hasEntryAcct(a: u8) bool {
    for (entries.items) |e| if (e.reading()) |r| if (r.provider == .claude and e.acct == a) return true;
    return false;
}

fn refreshUsageIfDue(now: i64) void {
    if (u.test_mode) return;
    if (!cfg().agent_bar) return;
    // Background work: the Memory guard pauses it, never a chat.
    if (resources.paused(now, cfg().memory_guard, cfg().memory_floor_mb) != null) return;
    inline for (.{ Provider.claude, Provider.codex, Provider.kiro }) |p| {
        const m = &meters[@backingInt(p)];
        // Kiro is read on request only, unless Settings turns the automatic read on.
        const auto_ok = p != .kiro or cfg().agent_usage_kiro;
        if (auto_ok and meterShown(p) and !m.busy and now >= m.next and installed(p) and (p != .kiro or now - m.started >= kiro_min_gap)) {
            // A reading is kept fresh while an agent of that kind runs; with none running it is only renewed rarely.
            const floor: i64 = usageFloor(p);
            m.next = now + (if (hasEntry(p)) floor else @max(floor, 900));
            startRead(p, 0, now);
        }
    }
    // Extra Claude logins are read on their own only while one of their agents runs (and is signed in); otherwise only on
    // request (the Usage window, a hover), so a login that is not in use is not asked every few minutes.
    var a: u8 = 1;
    while (a <= logins.n) : (a += 1) {
        const m = &extra_meters[a - 1];
        if (!meterShown(.claude) or m.busy or now < m.next or extra_auth[a - 1].status != .signed_in) continue;
        if (!hasEntryAcct(a) or !installed(.claude)) continue;
        m.next = now + usageFloor(.claude);
        startRead(.claude, a, now);
    }
}

fn usageFloor(p: Provider) i64 {
    return switch (p) {
        // 300 like Codex: each read starts a shell and a `claude -p` process (it was 180).
        .claude => 300,
        .codex => 300,
        .kiro => kiro_min_gap,
    };
}

/// The folder of login `a` copied on the main thread, so a worker never reads `logins` while the list is replaced.
const DirSnap = struct {
    buf: [256]u8 = undefined,
    n: u16 = 0,
    fn text(self: *const DirSnap) []const u8 {
        return self.buf[0..self.n];
    }
};

fn snapDir(a: u8) DirSnap {
    var d: DirSnap = .{};
    if (a == 0 or a > logins.n) return d;
    const t = logins.items[a - 1].dirText();
    @memcpy(d.buf[0..t.len], t);
    d.n = @intCast(t.len);
    return d;
}

/// A result still belongs to slot `a` only when the folder it was read for is still that slot's folder.
fn snapMatches(a: u8, d: *const DirSnap) bool {
    if (a == 0) return true;
    if (a > logins.n) return false;
    return std.mem.eql(u8, logins.items[a - 1].dirText(), d.text());
}

const UsageResult = struct { provider: Provider, acct: u8 = 0, dir: DirSnap = .{}, reading: ?meter.Reading, ms: u64 = 0 };

fn usageWorker(p: Provider, a: u8, snap: DirSnap) void {
    const res = gpa.create(UsageResult) catch {
        u.onMain(null, usageDone);
        return;
    };
    res.* = .{ .provider = p, .acct = a, .dir = snap, .reading = null };
    defer u.onMain(res, usageDone);
    const t0 = applog.nowMs();
    defer {
        res.ms = applog.nowMs() - t0;
        applog.info("usage", "{s}: read {s} in {d} ms", .{ @tagName(p), if (res.reading != null) "ok" else "failed (no reading)", res.ms });
    }
    var sp: [600]u8 = undefined;
    var rp: [600]u8 = undefined;
    var op: [600]u8 = undefined;
    const script_p = (switch (p) {
        .claude => supportPath(&sp, "usage.sh"),
        .codex => supportPath(&sp, "usage-codex.sh"),
        .kiro => supportPath(&sp, "usage-kiro.sh"),
    }) orelse return;
    const req_p = (switch (p) {
        .claude => supportPath(&rp, "usage-request.txt"),
        .codex => supportPath(&rp, "usage-codex-request.txt"),
        .kiro => supportPath(&rp, "usage-kiro-request.txt"),
    }) orelse return;
    var an: [40]u8 = undefined;
    const out_p = (switch (p) {
        .claude => if (a == 0) supportPath(&op, "usage-answer.txt") else blk: {
            // One answer file per login, so two reads never share one.
            const nm = std.fmt.bufPrint(&an, "usage-answer-{d}.txt", .{a}) catch break :blk null;
            var sb: [500]u8 = undefined;
            const dir = paths.supportDir(&sb) orelse break :blk null;
            break :blk fsutil.pathZ(&op, "{s}/{s}", .{ dir, nm });
        },
        .codex => supportPath(&op, "usage-codex-answer.txt"),
        .kiro => supportPath(&op, "usage-kiro-answer.txt"),
    }) orelse return;
    paths.makeParents(script_p);
    const script_text: []const u8 = switch (p) {
        .claude => usage.script,
        .codex => meter.codex_script,
        .kiro => meter.kiro_script,
    };
    const req_text: []const u8 = switch (p) {
        .claude => usage.request_file,
        .codex => meter.codex_request_file,
        .kiro => "\n",
    };
    if (!fsutil.writeAtomic(script_p, script_text) or !fsutil.writeAtomic(req_p, req_text)) return;
    var q1: std.ArrayList(u8) = .empty;
    defer q1.deinit(gpa);
    const prefix0 = control.pathPrefix(gpa, cfg().agent_path) catch return;
    defer gpa.free(prefix0);
    const prefix = loginPrefix(prefix0, a, snap.text()) orelse return;
    defer gpa.free(prefix);
    const inner = usage.shellLine(gpa, loginPath(), fsutil.home(), prefix, script_p, req_p, out_p) catch return;
    defer gpa.free(inner);
    control.quote(&q1, gpa, inner) catch return;
    var q2: std.ArrayList(u8) = .empty;
    defer q2.deinit(gpa);
    control.quote(&q2, gpa, fsutil.env("SHELL") orelse "/bin/zsh") catch return;
    const cmd = std.fmt.allocPrintSentinel(gpa, "perl -e 'alarm 30; exec @ARGV' {s} -lc {s} 2>/dev/null", .{ q2.items, q1.items }, 0) catch return;
    defer gpa.free(cmd);
    const out = fsutil.runShell(gpa, cmd, 4 * 1024 * 1024) orelse return;
    defer gpa.free(out);
    res.reading = switch (p) {
        .claude => if (usage.parse(gpa, out)) |r| meter.fromClaude(r) else null,
        .codex => meter.parseCodex(gpa, out),
        .kiro => meter.parseKiro(out, fsutil.now()),
    };
}

fn usageDone(ctx: ?*anyopaque) callconv(.c) void {
    const res: *UsageResult = @ptrCast(@alignCast(ctx orelse return));
    defer gpa.destroy(res);
    const m = meterPtr(res.provider, res.acct);
    // The login list was rebuilt while this read ran: the reading belongs to another folder, drop it.
    // `busy` then belongs to the login that holds the slot now (loginsDone resets it), so leave it.
    if (res.provider == .claude and !snapMatches(res.acct, &res.dir)) return;
    m.busy = false;
    applog.debug("usage", "{s}: applied, {d} failed read(s) in a row", .{ @tagName(res.provider), if (res.reading == null) m.fails + 1 else 0 });
    const now = fsutil.now();
    const floor: i64 = usageFloor(res.provider);
    // A failed read keeps the last good one and backs off: a minute, then doubling up to half an hour.
    if (res.reading) |r| {
        m.reading = r;
        m.failed = false;
        m.at = now;
        m.fails = 0;
    } else {
        m.failed = m.reading == null;
        m.fails += 1;
        m.next = now + meter.nextDelay(floor, m.fails);
    }
    for (window.wins.items) |w| if (on_change) |f| f(w);
}

// Sign-in state per agent (agent/auth.zig): each CLI's own status command, run in the background with a 20 second limit.
// Re-read when the account window opens, when a login tab closes, and every 15 minutes. Only exit codes and an account
// name are kept.

const auth = @import("auth.zig");

pub const AuthState = struct {
    status: auth.Status = .unknown,
    account: [96]u8 = undefined,
    account_len: u8 = 0,
    plan: [24]u8 = undefined,
    plan_len: u8 = 0,
    checked_at: i64 = 0,
    busy: bool = false,
    /// A check ended without a usable answer (CLI missing, timeout): the chip says unknown.
    failed: bool = false,

    pub fn accountText(self: *const AuthState) []const u8 {
        return self.account[0..self.account_len];
    }
};

var auth_states = [3]AuthState{ .{}, .{}, .{} };
/// Sign-in state of each extra Claude login, from `claude auth status` run on its own folder (never a login command).
var extra_auth: [accounts.max_extra]AuthState = @splat(.{});

fn authPtr(p: Provider, a: u8) *AuthState {
    return if (a > 0 and p == .claude and a <= accounts.max_extra) &extra_auth[a - 1] else &auth_states[@backingInt(p)];
}

/// The shell prefix for a Claude helper: `prefix` and, for an extra login, the export that points Claude at its folder.
/// Owned by the caller. The folder comes from `accounts` (a path with no `$`), and is quoted.
fn loginPrefix(prefix: []const u8, a: u8, dir: []const u8) ?[]u8 {
    if (a == 0 or dir.len == 0) return gpa.dupe(u8, prefix) catch null;
    var out: std.ArrayList(u8) = .empty;
    out.appendSlice(gpa, prefix) catch return null;
    out.appendSlice(gpa, "export CLAUDE_CONFIG_DIR=") catch return null;
    control.quote(&out, gpa, dir) catch return null;
    out.appendSlice(gpa, "; ") catch return null;
    return out.toOwnedSlice(gpa) catch null;
}

/// The plan an agent's own answers named, or empty: Claude from `claude auth status`, Codex and Kiro from the usage reading
/// they already give. Nothing is read for it and nothing is guessed. The text is valid until the next read finishes.
pub fn planOf(p: Provider) []const u8 {
    if (p == .claude) {
        const a = &auth_states[@backingInt(p)];
        return if (a.status == .signed_in) a.plan[0..a.plan_len] else "";
    }
    const rd = if (meters[@backingInt(p)].reading) |*r| r else return "";
    return if (rd.signed_out) "" else rd.planText();
}

/// The agent whose account chip is the `i`-th in the title row: the ones that are switched on, Claude, Codex, Kiro.
pub fn chipProvider(i: usize) ?Provider {
    var k: usize = 0;
    for ([_]Provider{ .claude, .codex, .kiro }) |p| {
        if (!enabled(p)) continue;
        if (k == i) return p;
        k += 1;
    }
    return null;
}

pub fn chipCount() usize {
    var n: usize = 0;
    for ([_]Provider{ .claude, .codex, .kiro }) |p| {
        if (enabled(p)) n += 1;
    }
    return n;
}

pub fn authOf(p: Provider) *const AuthState {
    return &auth_states[@backingInt(p)];
}

/// Starts a check unless one runs. `force` ignores the 15 minute cache.
pub fn authRefresh(p: Provider, force: bool) void {
    authRefreshFor(.{ .p = p }, force);
}

pub fn authRefreshFor(sl: Slot, force: bool) void {
    const p = sl.p;
    const s = authPtr(p, sl.a);
    if (s.busy or u.test_mode) return; // test build: no CLI status calls
    if (sl.a > logins.n and sl.a != 0) return;
    if (!force and s.checked_at != 0 and fsutil.now() - s.checked_at < 900) return;
    if (!installed(p)) {
        s.status = .unknown;
        s.failed = true;
        s.checked_at = fsutil.now();
        return;
    }
    s.busy = true;
    s.status = .checking;
    if (std.Thread.spawn(.{}, authWorker, .{ p, sl.a, snapDir(sl.a) })) |t| t.detach() else |_| {
        s.busy = false;
        s.status = .unknown;
    }
}

const AuthResult = struct { provider: Provider, acct: u8 = 0, dir: DirSnap = .{}, result: ?auth.Result };

fn authWorker(p: Provider, a: u8, dir: DirSnap) void {
    const res = gpa.create(AuthResult) catch {
        u.onMain(null, authDone);
        return;
    };
    res.* = .{ .provider = p, .acct = a, .dir = dir, .result = null };
    defer u.onMain(res, authDone);
    var sp: [600]u8 = undefined;
    var rp: [600]u8 = undefined;
    var op: [600]u8 = undefined;
    const script_p = (switch (p) {
        .claude => supportPath(&sp, "auth-claude.sh"),
        .codex => supportPath(&sp, "auth-codex.sh"),
        .kiro => supportPath(&sp, "auth-kiro.sh"),
    }) orelse return;
    const req_p = supportPath(&rp, "auth-unused.txt") orelse return;
    const out_p = supportPath(&op, "auth-unused-out.txt") orelse return;
    paths.makeParents(script_p);
    if (!fsutil.writeAtomic(script_p, auth.script(p))) return;
    const prefix0 = control.pathPrefix(gpa, cfg().agent_path) catch return;
    defer gpa.free(prefix0);
    const prefix = loginPrefix(prefix0, a, dir.text()) orelse return;
    defer gpa.free(prefix);
    const inner = usage.shellLine(gpa, loginPath(), fsutil.home(), prefix, script_p, req_p, out_p) catch return;
    defer gpa.free(inner);
    var q1: std.ArrayList(u8) = .empty;
    defer q1.deinit(gpa);
    control.quote(&q1, gpa, inner) catch return;
    var q2: std.ArrayList(u8) = .empty;
    defer q2.deinit(gpa);
    control.quote(&q2, gpa, fsutil.env("SHELL") orelse "/bin/zsh") catch return;
    const cmd = std.fmt.allocPrintSentinel(gpa, "perl -e 'alarm 20; exec @ARGV' {s} -lc {s} 2>/dev/null", .{ q2.items, q1.items }, 0) catch return;
    defer gpa.free(cmd);
    const out = fsutil.runShell(gpa, cmd, 256 * 1024) orelse return;
    defer gpa.free(out);
    const r = auth.parse(out);
    // A status of unknown with no exit code means the command never answered.
    if (auth.exitCode(out) != null) res.result = r;
}

fn authDone(ctx: ?*anyopaque) callconv(.c) void {
    const res: *AuthResult = @ptrCast(@alignCast(ctx orelse return));
    defer gpa.destroy(res);
    const s = authPtr(res.provider, res.acct);
    if (res.provider == .claude and !snapMatches(res.acct, &res.dir)) {
        // The slot holds another login now; its status and `busy` are its own. Leave both.
        return;
    }
    s.busy = false;
    s.checked_at = fsutil.now();
    if (res.result) |r| {
        s.status = r.status;
        s.failed = r.status == .unknown;
        s.account_len = r.account_len;
        @memcpy(s.account[0..r.account_len], r.account[0..r.account_len]);
        s.plan_len = r.plan_len;
        @memcpy(s.plan[0..r.plan_len], r.plan[0..r.plan_len]);
    } else {
        s.status = .unknown;
        s.failed = true;
        s.account_len = 0;
        s.plan_len = 0;
    }
    for (window.wins.items) |w| if (!w.dead) {
        if (on_change) |f| f(w);
        @import("../ui/titlerow.zig").redraw(w);
    };
    @import("../ui/accountui.zig").refresh();
    @import("../ui/onboarding.zig").refresh();
    @import("../ui/settings.zig").accountsChanged();
    // A login of another account that is signed in gets its first usage reading now.
    if (res.acct > 0 and s.status == .signed_in and extra_meters[res.acct - 1].reading == null) requestUsageFor(.{ .p = .claude, .a = res.acct });
    @import("../ui/usageui.zig").refresh();
}

const LoginTab = struct { uid: u64, tab: ws.Id, provider: Provider, since: i64, last: i64, acct: u8 = 0, name: [24]u8 = undefined, name_len: u8 = 0 };
var login_tabs: [4]?LoginTab = @splat(null);

/// Opens a terminal tab and types the agent's own login command; the CLI opens the system browser. The state is read
/// again every few seconds while the tab is open and once more when it closes.
pub fn openLoginTab(w: *Win, p: Provider) void {
    const made = w.model.newTab(.{ .cwd = runtime.defaultFolder(), .focus = true, .where = .end }) catch return;
    var tb: [48]u8 = undefined;
    w.model.setUserTitle(made.tab, std.fmt.bufPrint(&tb, "{s} sign-in", .{control.providerName(p)}) catch "Sign-in") catch {};
    window.changed(w);
    typeLineLater(w.uid, made.pane, auth.loginCommand(p), 450);
    const l = LoginTab{ .uid = w.uid, .tab = made.tab, .provider = p, .since = fsutil.now(), .last = fsutil.now() };
    for (&login_tabs) |*slot| if (slot.* == null) {
        slot.* = l;
        return;
    };
    login_tabs[0] = l;
}

fn authTick(now: i64) void {
    inline for (.{ Provider.claude, Provider.codex, Provider.kiro }) |p| {
        if (enabled(p)) authRefresh(p, false);
    }
    for (&login_tabs) |*slot| if (slot.*) |*lt| {
        // An account that did not exist when its tab opened (Add account) is found by name once the list has it.
        if (lt.acct == 0 and lt.name_len > 0) {
            for (logins.list(), 1..) |*lg, i| if (std.mem.eql(u8, lg.nameText(), lt.name[0..lt.name_len])) {
                lt.acct = @intCast(i);
            };
            if (lt.acct == 0) rediscoverLogins(false);
        }
        const l = lt.*;
        const w = window.byUid(l.uid);
        const open = if (w) |x| x.model.tab(l.tab) != null else false;
        const sl = Slot{ .p = l.provider, .a = if (l.acct <= logins.n) l.acct else 0 };
        if (!open) {
            authRefreshFor(sl, true);
            slot.* = null;
        } else if (now - l.last >= 8 and authOfSlot(sl).status != .signed_in and now - l.since < 600) {
            authRefreshFor(sl, true);
            slot.*.?.last = now;
        }
    };
}

// Kiro's model list (`kiro-cli chat --list-models --format json`), once per run

var kiro_arena: ?std.heap.ArenaAllocator = null;
var kiro_models: []const control.ModelEntry = &.{};
var kiro_models_state: enum { none, loading, done } = .none;

pub fn kiroModels() []const control.ModelEntry {
    if (kiro_models_state == .none) {
        kiro_models_state = .loading;
        if (std.Thread.spawn(.{}, kiroModelsWorker, .{})) |t| t.detach() else |_| kiro_models_state = .done;
    }
    return kiro_models;
}

const ModelsResult = struct { arena: std.heap.ArenaAllocator, list: []const control.ModelEntry };

fn kiroModelsWorker() void {
    const res = gpa.create(ModelsResult) catch return;
    res.arena = std.heap.ArenaAllocator.init(gpa);
    res.list = &.{};
    if (shellLine("kiro-cli chat --list-models --format json")) |cmd| {
        defer gpa.free(cmd);
        if (fsutil.runShell(res.arena.allocator(), cmd, 1024 * 1024)) |out| res.list = control.kiroModels(res.arena.allocator(), out);
    }
    u.onMain(res, kiroModelsDone);
}

fn kiroModelsDone(ctx: ?*anyopaque) callconv(.c) void {
    const res: *ModelsResult = @ptrCast(@alignCast(ctx orelse return));
    if (kiro_arena) |*old| old.deinit();
    kiro_arena = res.arena;
    kiro_models = res.list;
    kiro_models_state = .done;
    gpa.destroy(res);
}

/// Claude's `/model` picker lists a default and the aliases; the CLI offers no list to read.
pub const claude_models = [_]control.ModelEntry{
    .{ .id = "default", .name = "Default (recommended)" },
    .{ .id = "opus", .name = "Opus" },
    .{ .id = "sonnet", .name = "Sonnet" },
    .{ .id = "haiku", .name = "Haiku" },
};

// Is each CLI installed? Asked once through the login shell, like Terminal would.

pub fn checkInstalled() void {
    const t = std.Thread.spawn(.{}, installedWorker, .{}) catch return;
    t.detach();
}

extern "c" fn access(path: [*:0]const u8, mode: c_int) c_int;

fn isExecutable(path: [:0]const u8) bool {
    return access(path.ptr, 1) == 0;
}

/// The PATH of the user's interactive login shell, read once by `installedWorker`. nvm and friends
/// put their folders on PATH from `.zshrc`, which a non-interactive login shell never reads (the reference design's
/// `CLIExecutable.loginShellPATH` runs `-ilc` for the same reason).
var login_path_buf: [8192]u8 = undefined;
var login_path_len = std.atomic.Value(usize).init(0);

fn loginPath() ?[]const u8 {
    const n = login_path_len.load(.acquire);
    return if (n == 0) null else login_path_buf[0..n];
}

fn readLoginPath() void {
    // Read once: a second call would overwrite the buffer a reader on the main thread may be looking at.
    if (login_path_len.load(.acquire) != 0) return;
    var q: std.ArrayList(u8) = .empty;
    defer q.deinit(gpa);
    control.quote(&q, gpa, fsutil.env("SHELL") orelse "/bin/zsh") catch return;
    // 10 s ceiling so a broken rc file cannot hang; no stdin, so -i never waits on a terminal.
    const cmd = std.fmt.allocPrintSentinel(gpa, "perl -e 'alarm 10; exec @ARGV' {s} -ilc 'printf \"{s}%s{s}\" \"$PATH\"' </dev/null 2>/dev/null", .{ q.items, control.path_marker, control.path_marker }, 0) catch return;
    defer gpa.free(cmd);
    const out = fsutil.runShell(gpa, cmd, 64 * 1024) orelse return;
    defer gpa.free(out);
    const p = control.markedPath(out) orelse return;
    if (p.len > login_path_buf.len) return;
    @memcpy(login_path_buf[0..p.len], p);
    login_path_len.store(p.len, .release);
}

/// Whether `name` sits in the shell's PATH, the app's own PATH, or a folder installers use.
pub fn cliExists(name: []const u8) bool {
    if (loginPath()) |p| if (control.pathHas(p, name, isExecutable)) return true;
    if (fsutil.env("PATH")) |p| if (control.pathHas(p, name, isExecutable)) return true;
    const home = fsutil.home();
    var db: [700]u8 = undefined;
    const usual = [_][]const u8{ "/opt/homebrew/bin", "/usr/local/bin", "{h}/.local/bin", "{h}/.claude/local", "{h}/.bun/bin", "{h}/.npm-global/bin", "{h}/.volta/bin", "{h}/.kiro/bin" };
    for (usual) |d| {
        const dir = if (std.mem.startsWith(u8, d, "{h}")) (std.fmt.bufPrint(&db, "{s}{s}", .{ home, d[3..] }) catch continue) else d;
        if (control.pathHas(dir, name, isExecutable)) return true;
    }
    var nb: [700]u8 = undefined;
    if (fsutil.pathZ(&nb, "{s}/.nvm/versions/node", .{home})) |nvm| {
        var vs = fsutil.listDir(gpa, nvm);
        defer fsutil.freeNames(gpa, &vs);
        for (vs.items) |v| {
            const dir = std.fmt.bufPrint(&db, "{s}/{s}/bin", .{ nvm, v }) catch continue;
            if (control.pathHas(dir, name, isExecutable)) return true;
        }
    }
    return false;
}

fn installedWorker() void {
    readLoginPath();
    // A shell that never answered tells nothing: assume installed, so a launch that would work is never blocked.
    const known = loginPath() != null;
    const now = fsutil.now();
    probed_at = .{ now, now, now };
    installed_flags = .{ !known or cliExists("claude"), !known or cliExists("kiro-cli"), !known or cliExists("codex") };
    u.onMain(null, installedDone);
}

fn installedDone(_: ?*anyopaque) callconv(.c) void {
    for (window.wins.items) |w| if (on_change) |f| f(w);
    // The shell's PATH is known now, so the first scan can find `kiro-cli` too.
    refreshListing();
}

/// Types a bare line (such as `/model`) into the agent, with the same screen checks as any other.
pub fn typeBare(e: *Entry, text: []const u8) void {
    _ = typeIntoAgent(e, text);
}

/// Pastes `text` into the prompt of the agent in `e` without sending it, when the screen allows it. Returns
/// why not (also shown on the target's bar) or null when it went in. The user presses Return.
pub fn pasteIntoAgent(e: *Entry, text: []const u8) ?[]const u8 {
    const s = surfaceOf(e) orelse return "That tab is not available.";
    const r = e.reading() orelse return "No agent runs in that tab.";
    var draft: files.Draft = .empty;
    var screen: ?[]u8 = null;
    if (r.provider == .claude) {
        screen = s.readScreen(gpa);
        if (screen) |sc| draft = files.claudeDraft(sc);
    }
    defer if (screen) |sc| gpa.free(sc);
    const rs = st.rowState(e.state);
    switch (control.pastePlan(r.provider, draft, rs == .working, rs == .needs_you)) {
        .refuse => |why| {
            setNotice(e, why);
            return why;
        },
        .paste => {},
    }
    const clean = (control.sanitizePaste(gpa, text) catch return "Out of memory.") orelse return "There is nothing to paste.";
    defer gpa.free(clean);
    s.sendText(clean);
    setNotice(e, "Pasted. Press Return to send.");
    return null;
}

/// One agent tab as the "Send selection to" menu lists it.
pub const Target = struct {
    uid: u64,
    pane: ws.Id,
    tab: ws.Id,
    provider: Provider,
    state: st.RowState,
    name: [64]u8 = undefined,
    name_len: u8 = 0,

    pub fn title(self: *const Target) []const u8 {
        return self.name[0..self.name_len];
    }
};

/// The agent tabs of every window, up to `out.len`, the ones of window `first_uid` first.
pub fn agentTargets(first_uid: u64, out: []Target) usize {
    var n: usize = 0;
    var pass: u8 = 0;
    while (pass < 2) : (pass += 1) {
        for (entries.items) |e| {
            if (n >= out.len) return n;
            if ((e.uid == first_uid) != (pass == 0)) continue;
            const r = e.reading() orelse continue;
            const w = window.byUid(e.uid) orelse continue;
            if (w.model.tab(e.tab) == null) continue;
            const name = w.model.displayTitle(e.tab);
            const len: u8 = @intCast(@min(name.len, 64));
            out[n] = .{ .uid = e.uid, .pane = e.pane, .tab = e.tab, .provider = r.provider, .state = st.rowState(e.state), .name_len = len };
            @memcpy(out[n].name[0..len], name[0..len]);
            n += 1;
        }
    }
    return n;
}

var flash: struct { uid: u64 = 0, tab: ws.Id = 0, until_ms: i64 = 0 } = .{};
pub const flash_ms: i64 = 700;

/// The row of this tab was just pasted into: the sidebar draws a ring while this holds.
pub fn flashing(uid: u64, tab: ws.Id, now_ms: i64) bool {
    return flash.uid == uid and flash.tab == tab and now_ms < flash.until_ms;
}

fn flashEnded(_: ?*anyopaque) callconv(.c) void {
    for (window.wins.items) |w| if (!w.dead) @import("../ui/sidebar.zig").redraw(w);
}

/// "Send selection to": pastes `text` into the prompt of one agent tab (never sends it). The row flashes;
/// the tab is selected (and its window brought forward) only with `select`. Null when it went in, else why not.
pub fn sendTo(t: Target, text: []const u8, select: bool) ?[]const u8 {
    const e = find(t.uid, t.pane) orelse return "That agent tab is gone.";
    if (pasteIntoAgent(e, text)) |why| return why;
    const w = window.byUid(e.uid) orelse return null;
    flash = .{ .uid = e.uid, .tab = e.tab, .until_ms = u.nowMs() + flash_ms };
    u.onMainAfter(@intCast(flash_ms + 50), null, flashEnded);
    if (select) {
        w.model.select(e.tab);
        window.changed(w);
        w.ns.msgSend(void, "makeKeyAndOrderFront:", .{@as(?*anyopaque, null)});
    } else @import("../ui/sidebar.zig").redraw(w);
    return null;
}

pub fn copyText(text: []const u8) void {
    const pb = u.cls("NSPasteboard").msgSend(objc.Object, "generalPasteboard", .{});
    pb.msgSend(void, "clearContents", .{});
    _ = pb.msgSend(bool, "setString:forType:", .{ u.strn(text).value, u.str("public.utf8-plain-text").value });
}

/// The mode a click turns Stay Awake on in: the last one picked, a timer only while it runs.
var awake_last: st.AwakeMode = .agents;

/// The title-row cup and ⌥⌘A: on in the last mode, or off. Written to the config.
pub fn cycleAwake() void {
    const cur = awakeMode();
    if (cur != .off) {
        if (cur == .agents or cur == .always) awake_last = cur;
        return @import("../ui/settings.zig").commit("agent-stay-awake", "off");
    }
    @import("../ui/settings.zig").commit("agent-stay-awake", st.awakeName(awake_last));
}

/// The cup's tooltip.
pub fn awakeLine(buf: []u8) []const u8 {
    const now = fsutil.now();
    const mode = awakeMode();
    var last: i64 = 0;
    for (entries.items) |e| last = @max(last, e.state.last_working);
    return st.awakeLine(buf, awake_state, mode, workingCount(), awake_timer_until - now, last + st.grace_s - now, if (battery_cache) |b| b.pct else null);
}

/// Seconds a running timer mode has left, or null when the mode is no timer.
pub fn awakeTimerLeft() ?i64 {
    return switch (awakeMode()) {
        .hour1, .hour4 => awake_timer_until - fsutil.now(),
        else => null,
    };
}

// Agent tabs across a restart. The reference design forgets them; MeowTerm records for each agent tab
// its window number, its place in the tab order, the provider and the session id, in `agent-tabs.json`.
// After the windows are back, `agent-restore = resume` (the default since fix round S) types
// the resume command and Return once the tab's shell shows its prompt, `ask` types it without Return (the
// user presses it), `off` does nothing. Ids are not kept across a restart, so the tab order and folder are
// the key (`restore_match`): a tab whose folder does not match gets nothing.

const Rec = struct { win: usize, tab: usize, provider: Provider, id: [64]u8, id_len: u8, acct: [24]u8 = undefined, acct_len: u8 = 0, cwd: [300]u8 = undefined, cwd_len: u16 = 0, wfolder: [300]u8 = undefined, wfolder_len: u16 = 0 };
var restore_recs: std.ArrayList(Rec) = .empty;
var restore_done = false;
var last_saved: [16384]u8 = undefined;
var last_saved_len: usize = 0;
/// Hash of the tab list the file on disk holds (`saved_hash_valid`), so an unchanged list builds no string.
var saved_hash: u64 = 0;
var saved_hash_valid = false;

fn flatIndex(w: *Win, tab: ws.Id) ?usize {
    var n: usize = 0;
    for (w.model.items.items) |it| switch (it) {
        .tab => |t| {
            if (t.id == tab) return n;
            n += 1;
        },
        .group => |g| for (g.tabs.items) |t| {
            if (t.id == tab) return n;
            n += 1;
        },
    };
    return null;
}

fn tabAtFlat(w: *Win, idx: usize) ?*ws.Tab {
    var n: usize = 0;
    for (w.model.items.items) |*it| switch (it.*) {
        .tab => |*t| {
            if (n == idx) return t;
            n += 1;
        },
        .group => |*g| for (g.tabs.items) |*t| {
            if (n == idx) return t;
            n += 1;
        },
    };
    return null;
}

fn loadRestore() void {
    var pb: [600]u8 = undefined;
    const p = supportPath(&pb, "agent-tabs.json") orelse return;
    const bytes = fsutil.readFile(gpa, p, 256 * 1024) orelse return;
    defer gpa.free(bytes);
    const parsed = std.json.parseFromSlice(std.json.Value, gpa, bytes, .{}) catch return;
    defer parsed.deinit();
    const arr = switch (parsed.value) {
        .array => |a| a,
        else => return,
    };
    for (arr.items) |item| {
        if (item != .object) continue;
        const o = item.object;
        const win = switch (o.get("window") orelse continue) {
            .integer => |i| i,
            else => continue,
        };
        const tab = switch (o.get("tab") orelse continue) {
            .integer => |i| i,
            else => continue,
        };
        const prov = switch (o.get("provider") orelse continue) {
            .string => |s| std.meta.stringToEnum(Provider, s) orelse continue,
            else => continue,
        };
        // A borrowed claude-multi account is kept with the session; a record of one may lack the id (not known yet).
        const acct: ?[]const u8 = if (prov == .claude) multiresume.readField(o) else null;
        const id: []const u8 = if (o.get("session")) |v| (if (v == .string) v.string else continue) else (if (acct != null) "" else continue);
        if (win < 0 or tab < 0 or id.len > 64 or (id.len == 0 and acct == null) or (id.len > 0 and !control.safeWord(id))) continue;
        var r = Rec{ .win = @intCast(win), .tab = @intCast(tab), .provider = prov, .id = undefined, .id_len = @intCast(id.len) };
        @memcpy(r.id[0..id.len], id);
        if (acct) |a| {
            @memcpy(r.acct[0..a.len], a);
            r.acct_len = @intCast(a.len);
        }
        if (o.get("cwd")) |v| if (v == .string and v.string.len <= r.cwd.len) {
            @memcpy(r.cwd[0..v.string.len], v.string);
            r.cwd_len = @intCast(v.string.len);
        };
        if (o.get("wfolder")) |v| if (v == .string and v.string.len <= r.wfolder.len) {
            @memcpy(r.wfolder[0..v.string.len], v.string);
            r.wfolder_len = @intCast(v.string.len);
        };
        restore_recs.append(gpa, r) catch {};
    }
}

var restore_waits: u8 = 0;

/// The claude-multi account list is read on a worker after launch. A record of a borrowed account waits for it (at most
/// 8 more seconds, one check a second) so "the account is gone" is never decided from an empty list.
fn restoreNeedsLogins() bool {
    if (u.test_mode or logins_loaded or restore_waits >= 8) return false;
    for (restore_recs.items) |r| if (r.acct_len > 0) return true;
    return false;
}

fn restoreCb(_: ?*anyopaque) callconv(.c) void {
    if (restoreNeedsLogins()) {
        restore_waits += 1;
        u.onMainAfter(1000, null, restoreCb);
        return;
    }
    defer {
        restore_done = true;
        restore_recs.clearAndFree(gpa);
    }
    const mode = cfg().agent_restore;
    if (mode == .off) return;
    // Tabs that took a command in this pass, per window uid and pane, so two records never share one.
    var claimed: std.ArrayList(ws.Id) = .empty;
    defer claimed.deinit(gpa);
    for (restore_recs.items) |r| {
        const w = restoreWindow(r) orelse continue;
        const t = restoreTab(w, r, claimed.items) orelse {
            u.log("agent restore: no safe tab for a {s} session, nothing typed", .{@tagName(r.provider)});
            continue;
        };
        claimed.append(gpa, t.active_pane) catch {};
        // A borrowed claude-multi account resumes through `claude-multi <name> --resume <id>`; anything it cannot do falls
        // back to the own-account resume below. The `agent-restore` mode (resume or ask) applies to both.
        if (r.acct_len > 0) {
            var lb: [500]u8 = undefined;
            const name = r.acct[0..r.acct_len];
            const idv: ?[]const u8 = if (r.id_len > 0) r.id[0..r.id_len] else null;
            const pl = multiresume.plan(&lb, .{ .name = name, .id = idv, .bin = multiBin(), .listed = multiListed(name) });
            if (pl.line) |line| {
                u.log("agent restore: borrowed account {s}", .{name});
                if (idv) |id| recordLaunch(w.uid, t.active_pane, .claude, id);
                if (mode == .resume_) typeWhenReady(w.uid, t.active_pane, line) else if (paneSurface(w.uid, t.active_pane)) |s| s.sendText(line);
                continue;
            }
            u.log("agent restore: account {s} unavailable, resuming under the own login", .{name});
            queueNotice(w.uid, t.active_pane, pl.fallback, name);
            if (r.id_len == 0) continue;
        }
        // A restart keeps each tab's own model and effort: only the mode and the CLI's flags are added.
        var rl = resumeLaunch(r.provider, r.id[0..r.id_len]);
        rl.model = null;
        rl.effort = null;
        const cmd = control.command(gpa, rl) catch continue;
        defer gpa.free(cmd);
        if (r.provider == .claude or r.provider == .codex) recordLaunch(w.uid, t.active_pane, r.provider, r.id[0..r.id_len]);
        if (mode == .resume_) typeWhenReady(w.uid, t.active_pane, cmd) else if (paneSurface(w.uid, t.active_pane)) |s| s.sendText(cmd);
    }
}

/// A restored pane's resume command, waiting for the shell: every tab's shell starts at launch, so a
/// fixed delay can land before the prompt. The command and Return go in once the screen shows text
/// (the prompt), checked every `control.ready_poll_ms`; after `control.ready_wait_ms` they go in anyway,
/// since the terminal keeps typed input until the shell reads it. Each job types once, then is freed.
const ReadyJob = struct { uid: u64, pane: ws.Id, text: []u8, waited: u64 = 0 };

fn typeWhenReady(uid: u64, pane: ws.Id, text: []const u8) void {
    const j = gpa.create(ReadyJob) catch return;
    j.* = .{ .uid = uid, .pane = pane, .text = gpa.dupe(u8, text) catch {
        gpa.destroy(j);
        return;
    } };
    u.onMainAfter(control.ready_poll_ms, j, readyCb);
}

fn readyCb(ctx: ?*anyopaque) callconv(.c) void {
    const j: *ReadyJob = @ptrCast(@alignCast(ctx.?));
    const s = paneSurface(j.uid, j.pane);
    const alive = if (s) |sf| !sf.processExited() else false;
    if (alive) {
        const screen = s.?.readScreen(gpa);
        defer if (screen) |sc| gpa.free(sc);
        const ready = if (screen) |sc| control.shellReady(sc) else false;
        if (!ready and j.waited < control.ready_wait_ms) {
            j.waited += control.ready_poll_ms;
            u.onMainAfter(control.ready_poll_ms, j, readyCb);
            return;
        }
        typeLine(j.uid, j.pane, j.text);
    }
    gpa.free(j.text);
    gpa.destroy(j);
}

/// The window of a record: the one with the saved folder, else the one at the saved place.
fn restoreWindow(r: Rec) ?*Win {
    if (r.wfolder_len > 0) {
        for (window.wins.items) |w| if (w.model.folder) |f| if (std.mem.eql(u8, f, r.wfolder[0..r.wfolder_len])) return w;
        return null;
    }
    return if (r.win < window.wins.items.len) window.wins.items[r.win] else null;
}

fn restoreTab(w: *Win, r: Rec, claimed: []const ws.Id) ?*ws.Tab {
    var cands: [64]restore_match.Candidate = undefined;
    var n: usize = 0;
    var idx: usize = 0;
    while (tabAtFlat(w, idx)) |t| : (idx += 1) {
        if (n >= cands.len) return null;
        cands[n] = .{
            .cwd = if (w.model.paneRef(t.active_pane)) |p| p.cwd else null,
            .taken = find(w.uid, t.active_pane) != null or std.mem.indexOfScalar(ws.Id, claimed, t.active_pane) != null,
        };
        n += 1;
    }
    return switch (restore_match.pick(r.tab, r.cwd[0..r.cwd_len], cands[0..n])) {
        .tab => |i| tabAtFlat(w, i),
        .none => null,
    };
}

/// `,"name":"<value>"` with the JSON escapes; nothing for a missing value.
fn appendField(out: *std.ArrayList(u8), name: []const u8, value: ?[]const u8) void {
    const v = value orelse return;
    var o = proto.Out.init(gpa);
    defer o.deinit();
    o.raw(",") catch return;
    o.str(name) catch return;
    o.raw(":") catch return;
    o.str(v) catch return;
    out.appendSlice(gpa, o.bytes()) catch {};
}

fn saveAgentTabs() void {
    if (!restore_done) return;
    // The same fields the string below holds, hashed: an unchanged list (every poll but a few) builds nothing.
    var h = std.hash.Wyhash.init(0);
    for (entries.items) |e| {
        const r = e.reading() orelse continue;
        const acct = entryMultiName(e);
        const id = r.sessionId() orelse (if (acct != null) "" else continue);
        const w = window.byUid(e.uid) orelse continue;
        const wi = std.mem.indexOfScalar(*Win, window.wins.items, w) orelse continue;
        const ti = flatIndex(w, e.tab) orelse continue;
        h.update(std.mem.asBytes(&wi));
        h.update(std.mem.asBytes(&ti));
        h.update(@tagName(r.provider));
        h.update(id);
        h.update("\x00");
        h.update(acct orelse "");
        h.update("\x00");
        if (w.model.paneRef(e.pane)) |p| if (p.cwd) |c| h.update(c);
        h.update("\x00");
        if (w.model.folder) |f| h.update(f);
        h.update("\x01");
    }
    const hash = h.final();
    if (saved_hash_valid and hash == saved_hash) return;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    out.append(gpa, '[') catch return;
    var first = true;
    for (entries.items) |e| {
        const r = e.reading() orelse continue;
        const acct = entryMultiName(e);
        const id_opt = r.sessionId();
        if (id_opt == null and acct == null) continue;
        const w = window.byUid(e.uid) orelse continue;
        const wi = std.mem.indexOfScalar(*Win, window.wins.items, w) orelse continue;
        const ti = flatIndex(w, e.tab) orelse continue;
        if (!first) out.append(gpa, ',') catch return;
        first = false;
        out.print(gpa, "{{\"window\":{d},\"tab\":{d},\"provider\":\"{s}\"", .{ wi, ti, @tagName(r.provider) }) catch return;
        if (id_opt) |id| out.print(gpa, ",\"session\":\"{s}\"", .{id}) catch return;
        multiresume.writeField(&out, gpa, acct);
        const cwd: ?[]const u8 = if (w.model.paneRef(e.pane)) |p| p.cwd else null;
        appendField(&out, "cwd", cwd);
        appendField(&out, "wfolder", w.model.folder);
        out.append(gpa, '}') catch return;
    }
    out.append(gpa, ']') catch return;
    if (out.items.len <= last_saved.len and std.mem.eql(u8, out.items, last_saved[0..last_saved_len])) {
        saved_hash = hash;
        saved_hash_valid = true;
        return;
    }
    var pb: [600]u8 = undefined;
    const p = supportPath(&pb, "agent-tabs.json") orelse return;
    paths.makeParents(p);
    if (fsutil.writeAtomic(p, out.items) and out.items.len <= last_saved.len) {
        @memcpy(last_saved[0..out.items.len], out.items);
        last_saved_len = out.items.len;
        saved_hash = hash;
        saved_hash_valid = true;
    }
}

// Reports from programs (`meow status`, `meow resume`). The tables live in reported.zig; this is the wiring.
//
// A state reported for a pane wins over the file and screen detection for that pane only, while it is set (until
// `meow status clear` or the pane closes). For an agent pane it replaces working and needs-you in the reading before
// `st.step`, so the sidebar, the inbox, the count and the alerts all follow it. A pane with no agent is listed on its own.
// Nothing here owns a timer: a changed report asks the UI to redraw once, and `onAgentChange` compares signatures.

var reports = reported.Reports{};
var resumes = reported.Resumes{};

pub const ReportError = error{ NoSuchWindow, TableFull };

/// Sets (`state` given) or clears (null) the state a pane reports. A repeated identical report does nothing.
pub fn reportStatus(uid: u64, pane: ws.Id, state: ?reported.State, text: []const u8) ReportError!void {
    const w = window.byUid(uid) orelse return error.NoSuchWindow;
    const changed = if (state) |s| try reports.set(uid, pane, s, text, fsutil.now()) else reports.clear(uid, pane);
    if (!changed) return;
    @import("../ui/sidebar.zig").redraw(w);
    if (on_change) |f| f(w);
}

/// What the pane in the active position of `tab` reported, when no agent runs there (the sidebar dot for plain tabs).
pub fn reportedTabState(w: *Win, tab: ws.Id) ?reported.State {
    const t = w.model.tab(tab) orelse return null;
    if (find(w.uid, t.active_pane)) |e| if (e.reading() != null) return null;
    const r = reports.get(w.uid, t.active_pane) orelse return null;
    return r.state;
}

/// Puts a reported state into a reading: working and needs-you follow it; done and idle mean neither.
fn applyReport(r: *st.Reading, rp: *const reported.Report) void {
    r.working = rp.state == .working;
    r.needs_you = rp.state == .needs_you;
}

/// Drops reports and resume commands of panes that are gone. True when a report went (the count may change).
fn pruneReports() bool {
    var gone = false;
    var i: usize = 0;
    while (i < reports.n) {
        const r = reports.rows[i];
        const alive = if (window.byUid(r.uid)) |w| w.surfaces.contains(r.pane) else false;
        if (alive) i += 1 else {
            _ = reports.clear(r.uid, r.pane);
            gone = true;
        }
    }
    i = 0;
    while (i < resumes.n) {
        const r = resumes.rows[i];
        const alive = if (window.byUid(r.uid)) |w| w.surfaces.contains(r.pane) else false;
        if (alive) i += 1 else _ = resumes.clear(r.uid, r.pane);
    }
    return gone;
}

// Program resume. `meow resume set CMD` records the command a pane's program wants after a restart; the records are kept in
// `program-resume.json` (window and tab place, folder, command). After the next launch each record is matched to its tab the
// way agent tabs are (`restore_match`). A command runs only after the person confirmed it once; the confirmed commands are
// kept in `resume-approved.txt`, and a command not in it asks first. Nothing is typed without that answer.

const ResumeRec = struct { win: usize, tab: usize, cwd: [300]u8 = undefined, cwd_len: u16 = 0, wfolder: [300]u8 = undefined, wfolder_len: u16 = 0, cmd: [reported.max_command]u8 = undefined, cmd_len: u16 = 0 };
var resume_recs: std.ArrayList(ResumeRec) = .empty;
var resume_restore_done = false;
var resume_saved_hash: u64 = 0;

pub fn reportResume(uid: u64, pane: ws.Id, cmd: ?[]const u8) ReportError!void {
    _ = window.byUid(uid) orelse return error.NoSuchWindow;
    if (cmd) |c| {
        _ = try resumes.set(uid, pane, c);
    } else _ = resumes.clear(uid, pane);
}

fn resumeFile(buf: []u8) ?[:0]const u8 {
    return supportPath(buf, "program-resume.json");
}

fn saveResumes() void {
    if (!resume_restore_done) return;
    var h = std.hash.Wyhash.init(1);
    for (resumes.rows[0..resumes.n]) |r| {
        const w = window.byUid(r.uid) orelse continue;
        const t = w.model.tabOfPane(r.pane) orelse continue;
        const ti = flatIndex(w, t) orelse continue;
        const wi = std.mem.indexOfScalar(*Win, window.wins.items, w) orelse continue;
        h.update(std.mem.asBytes(&wi));
        h.update(std.mem.asBytes(&ti));
        h.update(r.command());
        h.update("\x00");
        if (w.model.paneRef(r.pane)) |p| if (p.cwd) |c| h.update(c);
        h.update("\x01");
    }
    const hash = h.final();
    if (hash == resume_saved_hash) return;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    out.append(gpa, '[') catch return;
    var first = true;
    for (resumes.rows[0..resumes.n]) |r| {
        const w = window.byUid(r.uid) orelse continue;
        const t = w.model.tabOfPane(r.pane) orelse continue;
        const ti = flatIndex(w, t) orelse continue;
        const wi = std.mem.indexOfScalar(*Win, window.wins.items, w) orelse continue;
        if (!first) out.append(gpa, ',') catch return;
        first = false;
        out.print(gpa, "{{\"window\":{d},\"tab\":{d}", .{ wi, ti }) catch return;
        appendField(&out, "command", r.command());
        appendField(&out, "cwd", if (w.model.paneRef(r.pane)) |p| p.cwd else null);
        appendField(&out, "wfolder", w.model.folder);
        out.append(gpa, '}') catch return;
    }
    out.append(gpa, ']') catch return;
    var pb: [600]u8 = undefined;
    const p = resumeFile(&pb) orelse return;
    paths.makeParents(p);
    if (fsutil.writeAtomic(p, out.items)) resume_saved_hash = hash;
}

fn loadResumes() void {
    var pb: [600]u8 = undefined;
    const p = resumeFile(&pb) orelse return;
    const bytes = fsutil.readFile(gpa, p, 256 * 1024) orelse return;
    defer gpa.free(bytes);
    const parsed = std.json.parseFromSlice(std.json.Value, gpa, bytes, .{}) catch return;
    defer parsed.deinit();
    const arr = switch (parsed.value) {
        .array => |a| a,
        else => return,
    };
    for (arr.items) |item| {
        if (item != .object) continue;
        const o = item.object;
        const win = switch (o.get("window") orelse continue) {
            .integer => |i| i,
            else => continue,
        };
        const tab = switch (o.get("tab") orelse continue) {
            .integer => |i| i,
            else => continue,
        };
        const cmd = switch (o.get("command") orelse continue) {
            .string => |s| s,
            else => continue,
        };
        // The file is the person's, but a hand edit must not put a line break into the shell.
        if (win < 0 or tab < 0 or !reported.validCommand(cmd)) continue;
        var r = ResumeRec{ .win = @intCast(win), .tab = @intCast(tab) };
        @memcpy(r.cmd[0..cmd.len], cmd);
        r.cmd_len = @intCast(cmd.len);
        if (o.get("cwd")) |v| if (v == .string and v.string.len <= r.cwd.len) {
            @memcpy(r.cwd[0..v.string.len], v.string);
            r.cwd_len = @intCast(v.string.len);
        };
        if (o.get("wfolder")) |v| if (v == .string and v.string.len <= r.wfolder.len) {
            @memcpy(r.wfolder[0..v.string.len], v.string);
            r.wfolder_len = @intCast(v.string.len);
        };
        resume_recs.append(gpa, r) catch {};
    }
}

fn approvedPath(buf: []u8) ?[:0]const u8 {
    return supportPath(buf, "resume-approved.txt");
}

fn commandApproved(cmd: []const u8) bool {
    var pb: [600]u8 = undefined;
    const p = approvedPath(&pb) orelse return false;
    const bytes = fsutil.readFile(gpa, p, 64 * 1024) orelse return false;
    defer gpa.free(bytes);
    return reported.isApproved(bytes, cmd);
}

fn approveCommand(cmd: []const u8) void {
    var pb: [600]u8 = undefined;
    const p = approvedPath(&pb) orelse return;
    const old = fsutil.readFile(gpa, p, 64 * 1024) orelse gpa.alloc(u8, 0) catch return;
    defer gpa.free(old);
    if (reported.isApproved(old, cmd)) return;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    out.appendSlice(gpa, old) catch return;
    if (old.len > 0 and old[old.len - 1] != '\n') out.append(gpa, '\n') catch return;
    out.appendSlice(gpa, cmd) catch return;
    out.append(gpa, '\n') catch return;
    paths.makeParents(p);
    _ = fsutil.writeAtomic(p, out.items);
}

/// One command waiting for the person's answer. Freed by `resumeYes`, `resumeNo` or `askNextResume` on every path.
const ResumeJob = struct { uid: u64, pane: ws.Id, cmd: [reported.max_command]u8, len: u16 };
var resume_queue: std.ArrayList(*ResumeJob) = .empty;
var resume_dialog_open = false;

fn resumeRestoreCb(_: ?*anyopaque) callconv(.c) void {
    defer {
        resume_restore_done = true;
        resume_recs.clearAndFree(gpa);
    }
    var claimed: std.ArrayList(ws.Id) = .empty;
    defer claimed.deinit(gpa);
    for (resume_recs.items) |rr| {
        // The same record shape as an agent tab, so the tab is matched by the same rules.
        var r = Rec{ .win = rr.win, .tab = rr.tab, .provider = .claude, .id = undefined, .id_len = 0, .cwd = rr.cwd, .cwd_len = rr.cwd_len, .wfolder = rr.wfolder, .wfolder_len = rr.wfolder_len };
        _ = &r;
        const w = restoreWindow(r) orelse continue;
        const t = restoreTab(w, r, claimed.items) orelse {
            u.log("program resume: no safe tab for a recorded command, nothing typed", .{});
            continue;
        };
        claimed.append(gpa, t.active_pane) catch {};
        const cmd = rr.cmd[0..rr.cmd_len];
        // Kept for the next restart, whatever the answer; a "no" removes it.
        _ = resumes.set(w.uid, t.active_pane, cmd) catch continue;
        if (commandApproved(cmd)) {
            typeWhenReady(w.uid, t.active_pane, cmd);
            continue;
        }
        const j = gpa.create(ResumeJob) catch continue;
        j.* = .{ .uid = w.uid, .pane = t.active_pane, .cmd = undefined, .len = rr.cmd_len };
        @memcpy(j.cmd[0..rr.cmd_len], cmd);
        resume_queue.append(gpa, j) catch gpa.destroy(j);
    }
    askNextResume(null);
}

/// Shows the next question, one at a time (a new dialog replaces an open one). Jobs whose window is gone are dropped.
fn askNextResume(_: ?*anyopaque) callconv(.c) void {
    if (resume_dialog_open) return;
    while (resume_queue.items.len > 0) {
        const j = resume_queue.orderedRemove(0);
        const w = window.byUid(j.uid) orelse {
            gpa.destroy(j);
            continue;
        };
        var body: [reported.max_command + 260]u8 = undefined;
        const text = std.fmt.bufPrint(&body, "A program in the tab \"{s}\" asked to be started again with this line:\n\n{s}\n\nMeowTerm types it into that tab's shell and presses Return. Run only commands you recognise. The answer is remembered for this exact command.", .{ w.model.displayTitle(w.model.tabOfPane(j.pane) orelse 0), j.cmd[0..j.len] }) catch "A program asked to be started again.";
        resume_dialog_open = true;
        overlay.confirm(w.ns, "Run this command again?", text, "Run", false, j, resumeYes, resumeNo);
        return;
    }
}

fn resumeNext() void {
    resume_dialog_open = false;
    // Deferred: this runs inside the dialog's own close, and a dialog opened now would be replaced.
    u.onMainAfter(250, null, askNextResume);
}

fn resumeYes(ctx: ?*anyopaque) void {
    const j: *ResumeJob = @ptrCast(@alignCast(ctx.?));
    defer gpa.destroy(j);
    approveCommand(j.cmd[0..j.len]);
    typeWhenReady(j.uid, j.pane, j.cmd[0..j.len]);
    resumeNext();
}

fn resumeNo(ctx: ?*anyopaque) void {
    const j: *ResumeJob = @ptrCast(@alignCast(ctx.?));
    defer gpa.destroy(j);
    _ = resumes.clear(j.uid, j.pane);
    resumeNext();
}

// Extra Claude logins and per-login usage (agent/accounts.zig, agent/tally.zig)

/// The extra Claude logins, discovered on a worker thread. Replaced only on the main thread.
var logins: accounts.List = .{};
var logins_busy = false;
var logins_key: u64 = 0;
var logins_started = false;
/// Set when `logins` changed: the next tally pass starts from nothing (a source's files belong to a folder).
var tally_reset = false;

/// Set by `rediscoverLogins`: the next poll looks again even when the settings did not change.
var logins_force = false;
var logins_force_at: i64 = 0;
/// What claude-multi last listed (all of its accounts, up to `multi.max_accounts`), and where it is installed.
var multi_all: multi.List = .{};
var multi_bin_buf: [300]u8 = undefined;
var multi_bin_len: u16 = 0;

/// Set once the first look for logins (and `claude-multi list`) has come back.
var logins_loaded = false;

/// The claude-multi account name of the agent entry, for the saved tab list: only a Claude under a borrowed login.
fn entryMultiName(e: *const Entry) ?[]const u8 {
    const r = e.reading() orelse return null;
    if (r.provider != .claude or e.acct == 0 or e.acct > logins.n) return null;
    const l = &logins.items[e.acct - 1];
    return if (l.multi) l.nameText() else null;
}

/// `name` is in the last `claude-multi list` and its folder exists. Main thread only.
fn multiListed(name: []const u8) bool {
    for (multi_all.list()) |*a| if (std.mem.eql(u8, a.nameText(), name)) return fsutil.exists(pathZStack(a.dirText()));
    return false;
}

/// The quiet note of a restore that fell back to your own login. It is shown when the agent in that pane attaches.
const PendingNote = struct { uid: u64, pane: ws.Id, text: [120]u8, len: u8, at: i64 };
var pending_notes: [4]?PendingNote = @splat(null);

fn queueNotice(uid: u64, pane: ws.Id, f: multiresume.Fallback, name: []const u8) void {
    var nb: [120]u8 = undefined;
    const t = multiresume.noteText(&nb, f, name);
    var n = PendingNote{ .uid = uid, .pane = pane, .text = undefined, .len = @intCast(@min(t.len, 120)), .at = fsutil.now() };
    @memcpy(n.text[0..n.len], t[0..n.len]);
    for (&pending_notes) |*slot| if (slot.* == null) {
        slot.* = n;
        return;
    };
    pending_notes[0] = n;
}

fn takeNotice(e: *Entry) void {
    for (&pending_notes) |*slot| if (slot.*) |n| {
        if (n.uid == e.uid and n.pane == e.pane) {
            if (fsutil.now() - n.at <= 120) setNotice(e, n.text[0..n.len]);
            slot.* = null;
        }
    };
}

/// The accounts claude-multi listed. Main thread only.
pub fn multiAccounts() []const multi.Account {
    return multi_all.list();
}

/// Where claude-multi is installed, null when it is not.
pub fn multiBin() ?[]const u8 {
    return if (multi_bin_len == 0) null else multi_bin_buf[0..multi_bin_len];
}

/// The slot number (1 and up) of the extra login that has folder `dir`, 0 when it is not one of `logins`.
pub fn loginOfDir(dir: []const u8) u8 {
    for (logins.list(), 0..) |*l, i| if (std.mem.eql(u8, l.dirText(), dir)) return @intCast(i + 1);
    return 0;
}

/// The extra login `a` (1 and up), or null.
pub fn loginInfo(a: u8) ?*const accounts.Login {
    if (a == 0 or a > logins.n) return null;
    return &logins.items[a - 1];
}

/// Look for logins again at the next poll (an account was added, removed or signed in, or the app came to the front).
/// An app activation (`immediately` false) at most once in 60 seconds: the look runs a shell and `claude-multi list`.
pub fn rediscoverLogins(immediately: bool) void {
    const now = fsutil.now();
    if (!immediately and now - logins_force_at < 60) return;
    logins_force_at = now;
    logins_force = true;
    // The sign-in states are asked again only on a forced look (an account was added or removed); otherwise at their usual
    // 15 minute gap, so coming back to the app starts no CLI by itself.
    var a: u8 = 1;
    while (a <= logins.n) : (a += 1) authRefreshFor(.{ .p = .claude, .a = a }, immediately);
}

/// C5: the name of the extra Claude login the agent in `tab` runs under, for the name chip; null for the main login, a
/// non-Claude agent, or with the setting off. The slice is valid until the logins change.
pub fn accountChip(w: *Win, tab: ws.Id) ?[]const u8 {
    return accountChipOf(entryOfTab(w, tab) orelse return null);
}

/// The same for an agent entry (the agent bar).
pub fn accountChipOf(e: *const Entry) ?[]const u8 {
    if (!cfg().account_chip) return null;
    const r = e.reading() orelse return null;
    if (r.provider != .claude) return null;
    // With extra logins and a move or switch setting on, your own login gets a chip too, as the place to open that menu.
    if (e.acct == 0) return if (cfg().account_everywhere and logins.n > 0 and (cfg().account_move or cfg().account_switch)) "main" else null;
    if (e.acct > logins.n) return null;
    return logins.items[e.acct - 1].nameText();
}

/// The name of the extra login the agent entry runs under, for the surfaces that carry no chip (status bar, palette, inbox);
/// null for the main login, another agent, or with "Show logins everywhere" off.
pub fn accountLabelOf(e: *const Entry) ?[]const u8 {
    if (!cfg().account_everywhere) return null;
    const r = e.reading() orelse return null;
    if (r.provider != .claude or e.acct == 0 or e.acct > logins.n) return null;
    return logins.items[e.acct - 1].nameText();
}

/// The same for a History row's login number (0 is the main login).
pub fn accountLabelOfSlot(a: u8) ?[]const u8 {
    if (!cfg().account_everywhere or a == 0 or a > logins.n) return null;
    return logins.items[a - 1].nameText();
}

/// C8: the agent entry runs under a borrowed login and the badge setting is on.
pub fn entryBorrowed(e: *const Entry) bool {
    return cfg().borrowed_badge and e.acct > 0 and loginBorrowed(e.acct);
}

/// The login `a` is a borrowed one (listed by claude-multi).
pub fn loginBorrowed(a: u8) bool {
    return if (loginInfo(a)) |l| l.multi else false;
}

/// A new tab that runs `claude-multi NAME`. The tab's own Claude is found by its `sessions/<pid>.json` as for any login. When
/// `sign_in` is set the tab is watched, and the account's state is read again every 8 seconds until it is signed in.
pub fn openAccountTab(w: *Win, name: []const u8, sign_in: bool, create: bool) bool {
    const bin = multiBin() orelse return false;
    var lb: [400]u8 = undefined;
    const line = multi.startLine(&lb, bin, if (create) "new" else "", name) orelse return false;
    const made = w.model.newTab(.{ .cwd = w.model.folder orelse runtime.defaultFolder(), .focus = true, .where = .end }) catch return false;
    if (sign_in) {
        var tb: [64]u8 = undefined;
        w.model.setUserTitle(made.tab, std.fmt.bufPrint(&tb, "{s} sign-in", .{name}) catch "Sign-in") catch {};
    }
    window.changed(w);
    typeLineLater(w.uid, made.pane, line, 450);
    if (sign_in) {
        var acct: u8 = 0;
        for (logins.list(), 1..) |*l, i| if (std.mem.eql(u8, l.nameText(), name)) {
            acct = @intCast(i);
        };
        var l = LoginTab{ .uid = w.uid, .tab = made.tab, .provider = .claude, .since = fsutil.now(), .last = fsutil.now(), .acct = acct };
        if (name.len <= l.name.len) {
            @memcpy(l.name[0..name.len], name);
            l.name_len = @intCast(name.len);
        }
        for (&login_tabs) |*slot| if (slot.* == null) {
            slot.* = l;
            return true;
        };
        login_tabs[0] = l;
    }
    return true;
}

/// The folder of extra login `a` (1 and up); null for the main login or an unknown number. Main thread only.
pub fn loginDirOf(a: u8) ?[]const u8 {
    if (a == 0 or a > logins.n) return null;
    return logins.items[a - 1].dirText();
}

/// A login a tab can move to or start on: your own (empty `dir`) or an extra one.
pub const LoginTarget = struct {
    name: [24]u8 = undefined,
    name_len: u8 = 0,
    dir: [256]u8 = undefined,
    dir_len: u16 = 0,
    multi: bool = false,

    pub fn nameText(self: *const LoginTarget) []const u8 {
        return self.name[0..self.name_len];
    }
    pub fn dirOpt(self: *const LoginTarget) ?[]const u8 {
        return if (self.dir_len == 0) null else self.dir[0..self.dir_len];
    }
};

const max_targets = multi.max_accounts + 1;
var target_buf: [max_targets]LoginTarget = @splat(.{});
var target_n: usize = 0;

fn pushTarget(name: []const u8, dir: []const u8, is_multi: bool) void {
    if (target_n >= max_targets or name.len > 24 or dir.len > 256) return;
    const t = &target_buf[target_n];
    @memcpy(t.name[0..name.len], name);
    t.name_len = @intCast(name.len);
    @memcpy(t.dir[0..dir.len], dir);
    t.dir_len = @intCast(dir.len);
    t.multi = is_multi;
    target_n += 1;
}

/// Your own login first, then every extra login (the discovered ones, then claude-multi accounts not among them). Main thread
/// only; the slice is valid until the next call.
pub fn accountTargets() []const LoginTarget {
    target_n = 0;
    pushTarget("Your own login", "", false);
    for (logins.list()) |*l| pushTarget(l.nameText(), l.dirText(), l.multi);
    for (multi_all.list()) |*a| {
        if (loginOfDir(a.dirText()) != 0) continue;
        pushTarget(a.nameText(), a.dirText(), true);
    }
    return target_buf[0..target_n];
}

/// Where the tab's Claude stands for `acctswitch`: null when the tab has no Claude.
pub fn accountTabState(e: *const Entry) ?acctswitch.Tab {
    const r = e.reading() orelse return null;
    if (r.provider != .claude) return null;
    const signed_out = authOfSlot(.{ .p = .claude, .a = if (e.acct <= logins.n) e.acct else 0 }).status == .signed_out;
    return .{ .claude = true, .has_session = r.sessionId() != null, .working = e.state.isWorking(), .signed_out = signed_out, .busy_job = e.busy_job };
}

/// The login of the tab's Claude is `t`.
pub fn accountIsCurrent(e: *const Entry, t: *const LoginTarget) bool {
    return acctswitch.sameLogin(loginDirOf(e.acct), t.dirOpt());
}

fn loginLabel(a: u8) []const u8 {
    if (a == 0 or a > logins.n) return acctswitch.own_login_label;
    return logins.items[a - 1].nameText();
}

const MoveReq = struct {
    uid: u64,
    pane: ws.Id,
    dir: [256]u8 = undefined,
    dir_len: u16 = 0,
    title_buf: [96]u8 = undefined,
    body_buf: [520]u8 = undefined,
    btn_buf: [64]u8 = undefined,
    title: []const u8 = "",
    body: []const u8 = "",
    btn: []const u8 = "",
};

/// "Continue this chat with another account": asks first (naming both logins), then restarts the tab's Claude under the target with
/// `claude --resume <id>`, through the Reload path. Only when the agent is idle: a running turn is never cut short.
pub fn moveToAccount(w: *Win, tab: ws.Id, k: usize) void {
    if (!cfg().account_move) return;
    const e = entryOfTab(w, tab) orelse return;
    const ts = accountTargets();
    if (k >= ts.len) return;
    const t = accountTabState(e) orelse return;
    const v = acctswitch.moveVerdict(t, loginDirOf(e.acct), ts[k].dirOpt());
    if (v != .ok) return setNotice(e, acctswitch.moveNotice(v));
    const req = gpa.create(MoveReq) catch return;
    req.* = .{ .uid = e.uid, .pane = e.pane };
    if (ts[k].dir_len > 0) {
        @memcpy(req.dir[0..ts[k].dir_len], ts[k].dir[0..ts[k].dir_len]);
        req.dir_len = ts[k].dir_len;
    }
    const from = loginLabel(e.acct);
    const to = ts[k].nameText();
    req.title = acctswitch.confirmTitle(&req.title_buf, from, to);
    req.body = acctswitch.confirmBody(&req.body_buf, from, to);
    req.btn = acctswitch.confirmButton(&req.btn_buf, to);
    overlay.confirm(w.ns, req.title, req.body, req.btn, false, req, moveYes, moveNo);
}

fn moveNo(ctx: ?*anyopaque) void {
    const req: *MoveReq = @ptrCast(@alignCast(ctx.?));
    gpa.destroy(req);
}

fn moveYes(ctx: ?*anyopaque) void {
    const req: *MoveReq = @ptrCast(@alignCast(ctx.?));
    defer gpa.destroy(req);
    const e = find(req.uid, req.pane) orelse return;
    const dir: ?[]const u8 = if (req.dir_len == 0) null else req.dir[0..req.dir_len];
    // The question stayed open for a while: look again before ending anything.
    const t = accountTabState(e) orelse return;
    const v = acctswitch.moveVerdict(t, loginDirOf(e.acct), dir);
    if (v != .ok) return setNotice(e, acctswitch.moveNotice(v));
    applog.info("agent", "account: move restart started (to {s})", .{if (dir == null) "own login" else "extra login"});
    setNotice(e, "Restarting under the other account.");
    startRelaunchAs(e, null, dir);
}

const OpenReq = struct {
    uid: u64,
    provider: Provider,
    id: [96]u8 = undefined,
    id_len: u8 = 0,
    folder: [600]u8 = undefined,
    folder_len: u16 = 0,
    dir: [256]u8 = undefined,
    dir_len: u16 = 0,
    title_buf: [96]u8 = undefined,
    body_buf: [520]u8 = undefined,
    btn_buf: [64]u8 = undefined,
    title: []const u8 = "",
    body: []const u8 = "",
    btn: []const u8 = "",
};

/// Whether History offers "Open this chat with another account" for `s`: a Claude chat, two or more logins, both settings on.
pub fn openAsOffered(s: history.Summary) bool {
    const c = cfg();
    if (!acctswitch.openAsAllowed(s.provider == .claude, s.running, c.account_move, c.acct_entry_history)) return false;
    return acctswitch.entriesOffered(accountTargets().len);
}

/// History: "Open this chat with another account". Asks first (naming both logins), then opens a NEW tab that runs
/// `claude --resume <id>` under login `k` of `accountTargets()`. The original tab, if any, is not touched.
pub fn openChatAs(w: *Win, s: history.Summary, k: usize) void {
    if (!openAsOffered(s)) return;
    const ts = accountTargets();
    if (k >= ts.len or s.id.len > 96 or s.folder.len > 600 or ts[k].dir_len > 256) return;
    if (acctswitch.sameLogin(loginDirOf(s.account), ts[k].dirOpt())) return;
    const req = gpa.create(OpenReq) catch return;
    req.* = .{ .uid = w.uid, .provider = s.provider };
    @memcpy(req.id[0..s.id.len], s.id);
    req.id_len = @intCast(s.id.len);
    @memcpy(req.folder[0..s.folder.len], s.folder);
    req.folder_len = @intCast(s.folder.len);
    @memcpy(req.dir[0..ts[k].dir_len], ts[k].dir[0..ts[k].dir_len]);
    req.dir_len = ts[k].dir_len;
    const from = loginLabel(s.account);
    const to = ts[k].nameText();
    req.title = acctswitch.openTitle();
    req.body = acctswitch.openBody(&req.body_buf, from, to);
    req.btn = acctswitch.openButton(&req.btn_buf, to);
    overlay.confirm(w.ns, req.title, req.body, req.btn, false, req, openAsYes, openAsNo);
}

fn openAsNo(ctx: ?*anyopaque) void {
    gpa.destroy(@as(*OpenReq, @ptrCast(@alignCast(ctx.?))));
}

fn openAsYes(ctx: ?*anyopaque) void {
    const req: *OpenReq = @ptrCast(@alignCast(ctx.?));
    defer gpa.destroy(req);
    const w = window.byUid(req.uid) orelse return;
    const dir: ?[]const u8 = if (req.dir_len == 0) null else req.dir[0..req.dir_len];
    applog.info("agent", "account: history chat opened in a new tab under {s}", .{if (dir == null) "own login" else "extra login"});
    _ = openSessionImpl(w, .{ .provider = req.provider, .id = req.id[0..req.id_len], .title = "", .folder = req.folder[0..req.folder_len], .account = 0 }, true, dir);
}

/// "Switch account": a new tab on login `k`, for a tab that is signed out or has no session. Starts nothing in the old tab.
pub fn switchToAccount(w: *Win, tab: ws.Id, k: usize) void {
    if (!cfg().account_switch) return;
    const ts = accountTargets();
    if (k >= ts.len) return;
    const t = &ts[k];
    applog.info("agent", "account: new tab on {s}", .{if (t.dir_len == 0) "own login" else "extra login"});
    if (t.dir_len == 0) {
        _ = startInNewTab(w, .claude, w.model.activeCwd(tab), null) catch {};
        return;
    }
    if (t.multi and multiBin() != null) {
        _ = openAccountTab(w, t.nameText(), false, false);
        return;
    }
    if (!mayStart(w)) return;
    const created = w.model.newTab(.{ .cwd = w.model.activeCwd(tab) orelse w.model.folder orelse runtime.defaultFolder(), .focus = true, .where = .end }) catch return;
    window.changed(w);
    var l = defaultLaunch(.claude);
    l.config_dir = t.dirOpt();
    const cmd = control.command(gpa, l) catch return;
    defer gpa.free(cmd);
    typeLineLater(w.uid, created.pane, cmd, 450);
}

pub fn loginCount() u8 {
    return logins.n;
}

/// The shell function that starts login `a` ("claude-friend"), empty when it came from the setting.
pub fn loginCmd(a: u8) []const u8 {
    if (a == 0 or a > logins.n) return "";
    return logins.items[a - 1].cmdText();
}

/// "Claude" for the main login, "Claude (friend)" for an extra one.
pub fn accountName(buf: []u8, a: u8) []const u8 {
    if (a == 0 or a > logins.n) return "Claude";
    return std.fmt.bufPrint(buf, "Claude ({s})", .{logins.items[a - 1].nameText()}) catch "Claude";
}

const LoginsJob = struct {
    setting: [704]u8 = undefined,
    setting_len: u16 = 0,
    shell: bool = true,
    multi_on: bool = false,
    result: accounts.List = .{},
    multi_all: multi.List = .{},
    multi_bin: [300]u8 = undefined,
    multi_bin_len: u16 = 0,
};

/// Looks for extra logins when MeowTerm starts and when the two settings change. The work runs on a worker.
fn discoverLoginsIfDue() void {
    if (u.test_mode or logins_busy) return;
    const c = cfg();
    var h = std.hash.Wyhash.init(1);
    h.update(c.claude_logins);
    h.update(&.{ @intFromBool(c.claude_logins_shell), @intFromBool(c.claude_multi) });
    const key = h.final();
    if (logins_started and key == logins_key and !logins_force) return;
    logins_force = false;
    logins_started = true;
    logins_key = key;
    const j = gpa.create(LoginsJob) catch return;
    j.* = .{ .shell = c.claude_logins_shell, .multi_on = c.claude_multi };
    const n = @min(c.claude_logins.len, j.setting.len);
    @memcpy(j.setting[0..n], c.claude_logins[0..n]);
    j.setting_len = @intCast(n);
    logins_busy = true;
    const t = std.Thread.spawn(.{}, loginsWorker, .{j}) catch {
        gpa.destroy(j);
        logins_busy = false;
        return;
    };
    t.detach();
}

fn loginsWorker(j: *LoginsJob) void {
    defer u.onMain(j, loginsDone);
    var mb: [512]u8 = undefined;
    const main = fsutil.claudeDir(&mb) orelse return;
    const home = fsutil.home();
    // claude-multi first: it names its accounts. Then the setting, so a folder named there keeps its own short name.
    if (multiBinary(&j.multi_bin)) |bin| {
        j.multi_bin_len = @intCast(bin.len);
        if (j.multi_on) multiList(j, bin, main);
    }
    accounts.parseSetting(j.setting[0..j.setting_len], home, main, &j.result);
    if (!j.shell) return;
    var pb: [700]u8 = undefined;
    const rc = fsutil.pathZ(&pb, "{s}/.zshrc", .{home}) orelse return;
    const text = fsutil.readFile(gpa, rc, 512 * 1024) orelse return;
    defer gpa.free(text);
    accounts.parseShellRc(text, home, main, &j.result);
}

/// The installed claude-multi: `~/.local/bin` first, then the usual folders. Writes the path into `buf`.
fn multiBinary(buf: *[300]u8) ?[]const u8 {
    const home = fsutil.home();
    const dirs = [_][]const u8{ "{h}/.local/bin", "/opt/homebrew/bin", "/usr/local/bin" };
    for (dirs) |d| {
        var pb: [320]u8 = undefined;
        const dir = if (std.mem.startsWith(u8, d, "{h}")) (std.fmt.bufPrint(&pb, "{s}{s}", .{ home, d[3..] }) catch continue) else d;
        const full = std.fmt.bufPrintSentinel(buf, "{s}/claude-multi", .{dir}, 0) catch continue;
        if (isExecutable(full)) return full;
    }
    return null;
}

/// `claude-multi list --json` (read only; no --check, so no `claude` process runs). A worker thread only.
fn multiList(j: *LoginsJob, bin: []const u8, main: []const u8) void {
    var q: std.ArrayList(u8) = .empty;
    defer q.deinit(gpa);
    control.quote(&q, gpa, bin) catch return;
    const cmd = std.fmt.allocPrintSentinel(gpa, "perl -e 'alarm 10; exec @ARGV' {s} list --json </dev/null 2>/dev/null", .{q.items}, 0) catch return;
    defer gpa.free(cmd);
    const out = fsutil.runShell(gpa, cmd, 256 * 1024) orelse return;
    defer gpa.free(out);
    const l = multi.parse(gpa, out) orelse {
        applog.info("accounts", "claude-multi: list answered something other than schema 1", .{});
        return;
    };
    j.multi_all = l;
    for (l.list()) |*a| j.result.addMulti(main, a);
}

fn loginsDone(ctx: ?*anyopaque) callconv(.c) void {
    const j: *LoginsJob = @ptrCast(@alignCast(ctx orelse return));
    defer gpa.destroy(j);
    logins_busy = false;
    logins_loaded = true;
    multi_all = j.multi_all;
    multi_bin_len = j.multi_bin_len;
    @memcpy(multi_bin_buf[0..j.multi_bin_len], j.multi_bin[0..j.multi_bin_len]);
    @import("../ui/settings.zig").accountsChanged();
    var changed = j.result.n != logins.n;
    if (!changed) for (j.result.list(), 0..) |*l, i| {
        if (!std.mem.eql(u8, l.dirText(), logins.items[i].dirText()) or !std.mem.eql(u8, l.nameText(), logins.items[i].nameText())) changed = true;
    };
    if (!changed) return;
    // A login whose folder is the same keeps its state; the others start over.
    const old_meters = extra_meters;
    const old_auth = extra_auth;
    const old = logins;
    logins = j.result;
    extra_meters = @splat(.{});
    extra_auth = @splat(.{});
    for (logins.list(), 0..) |*l, i| for (old.list(), 0..) |*o, k| if (std.mem.eql(u8, l.dirText(), o.dirText())) {
        extra_meters[i] = acctmap.carry(MeterState, old_meters[k], i, k);
        extra_auth[i] = acctmap.carry(AuthState, old_auth[k], i, k);
    };
    tally_reset = true;
    // An open History popover re-reads the login count (second chip row) and resizes.
    if (on_history) |f| f();
    applog.info("accounts", "extra Claude logins: {d} found", .{logins.n});
    if (!u.test_mode) for (logins.list(), 0..) |_, i| {
        if (extra_auth[i].checked_at == 0) authRefreshFor(.{ .p = .claude, .a = @intCast(i + 1) }, false);
    };
    for (window.wins.items) |w| if (!w.dead) {
        if (on_change) |f| f(w);
        @import("../ui/titlerow.zig").redraw(w);
    };
    @import("../ui/usageui.zig").refresh();
}

/// One usage reading's owner: an agent, and for Claude which login (0 the main one).
pub const Slot = struct { p: Provider, a: u8 = 0 };

pub fn slotShown(s: Slot) bool {
    if (s.a == 0) return meterShown(s.p);
    return s.p == .claude and s.a <= logins.n and meterShown(.claude);
}

/// The slots in the order the notch and the Usage window list them: Claude, its extra logins, Codex, Kiro.
pub fn slotAt(i: usize) ?Slot {
    var k: usize = 0;
    const all = [_]Slot{ .{ .p = .claude }, .{ .p = .claude, .a = 1 }, .{ .p = .claude, .a = 2 }, .{ .p = .claude, .a = 3 }, .{ .p = .codex }, .{ .p = .kiro } };
    for (all) |s| {
        if (!slotShown(s)) continue;
        if (k == i) return s;
        k += 1;
    }
    return null;
}

pub fn slotCount() usize {
    var n: usize = 0;
    while (slotAt(n) != null) n += 1;
    return n;
}

pub fn slotName(buf: []u8, s: Slot) []const u8 {
    if (s.p == .claude) return accountName(buf, s.a);
    return control.providerName(s.p);
}

pub fn meterOfSlot(s: Slot) *const MeterState {
    return meterPtr(s.p, s.a);
}

pub fn authOfSlot(s: Slot) *const AuthState {
    return authPtr(s.p, s.a);
}

pub fn planOfSlot(s: Slot) []const u8 {
    if (s.a == 0) return planOf(s.p);
    const a = authPtr(s.p, s.a);
    return if (a.status == .signed_in) a.plan[0..a.plan_len] else "";
}

/// The login an agent entry runs under, as a slot.
pub fn slotOfEntry(e: *const Entry) Slot {
    const r = e.reading() orelse return .{ .p = .claude };
    return .{ .p = r.provider, .a = if (r.provider == .claude and e.acct <= logins.n) e.acct else 0 };
}

// Transcript tally: what this Mac's sessions used in the current windows. One worker at a time, started when the Usage
// window opens or refreshes (never on a timer); it reads only the bytes the files gained since the last pass.

const tally_slots = 6;
/// Worker-owned: touched only by `tallyWorker`, one at a time (`tally_busy`).
var tally_src: [tally_slots]?tally.Source = @splat(null);
var tally_snaps: [tally_slots]?tally.Snapshot = @splat(null);
var tally_busy = false;
var tally_at: i64 = 0;

fn tallyIndex(s: Slot) usize {
    return switch (s.p) {
        .claude => s.a,
        .codex => 4,
        .kiro => 5,
    };
}

pub fn tallyOf(s: Slot) ?*const tally.Snapshot {
    return if (tally_snaps[tallyIndex(s)]) |*x| x else null;
}

pub fn tallyBusy() bool {
    return tally_busy;
}

const TallyJob = struct {
    now: i64,
    reset: bool,
    want: [tally_slots]bool = @splat(false),
    dirs: [accounts.max_extra + 1][300]u8 = undefined,
    dir_len: [accounts.max_extra + 1]u16 = @splat(0),
    five_reset: [tally_slots]i64 = @splat(0),
    week_reset: [tally_slots]i64 = @splat(0),
    out: [tally_slots]?tally.Snapshot = @splat(null),
};

const Resets = struct { five: i64, week: i64 };

fn resetsOf(m: *const MeterState) Resets {
    var out = Resets{ .five = 0, .week = 0 };
    const rd = m.reading orelse return out;
    for (rd.list()) |*w| {
        const l = w.text();
        if (std.mem.eql(u8, l, "Current session") or std.mem.eql(u8, l, "5-hour")) out.five = w.resets_at;
        if (std.mem.eql(u8, l, "All models") or std.mem.eql(u8, l, "Weekly")) out.week = w.resets_at;
    }
    return out;
}

/// Starts a pass over the transcript files unless one runs or the last one was under 20 seconds ago (`force`: under 5).
pub fn requestTally(force: bool) void {
    if (u.test_mode or tally_busy) return;
    const now = fsutil.now();
    if (now - tally_at < (if (force) @as(i64, 5) else 20)) return;
    const j = gpa.create(TallyJob) catch return;
    j.* = .{ .now = now, .reset = tally_reset };
    tally_reset = false;
    var i: u8 = 0;
    while (i <= logins.n) : (i += 1) {
        if (i > 0 and !cfg().agent_enabled_claude) break;
        if (i == 0 and !cfg().agent_enabled_claude) break;
        if (dirOfAcct(i, &j.dirs[i])) |d| {
            j.dir_len[i] = @intCast(d.len);
            j.want[i] = true;
        }
        const r = resetsOf(meterPtr(.claude, i));
        j.five_reset[i] = r.five;
        j.week_reset[i] = r.week;
    }
    if (cfg().agent_enabled_codex) {
        j.want[4] = true;
        const r = resetsOf(&meters[@backingInt(Provider.codex)]);
        j.five_reset[4] = r.five;
        j.week_reset[4] = r.week;
    }
    if (cfg().agent_enabled_kiro) j.want[5] = true;
    tally_busy = true;
    tally_at = now;
    const t = std.Thread.spawn(.{}, tallyWorker, .{j}) catch {
        gpa.destroy(j);
        tally_busy = false;
        return;
    };
    t.detach();
}

const Owners = struct { map: acctmap.Map = .{}, shared: [tally_slots]bool = @splat(false) };

fn tallyWorker(j: *TallyJob) void {
    defer u.onMain(j, tallyDone);
    if (j.reset) for (&tally_src) |*sp| if (sp.*) |*src| {
        src.deinit(gpa);
        sp.* = null;
    };
    const cutoff = j.now - tally.week_secs - tally.bucket_secs;
    // Logins that share the main login's transcripts count only their own sessions (agent/acctmap.zig).
    var owners_arena = std.heap.ArenaAllocator.init(gpa);
    defer owners_arena.deinit();
    var owners = Owners{};
    if (j.want[0]) {
        var xd: [accounts.max_extra][]const u8 = undefined;
        var xn: usize = 0;
        var k: usize = 1;
        while (k <= accounts.max_extra) : (k += 1) {
            if (!j.want[k]) break;
            xd[xn] = j.dirs[k][0..j.dir_len[k]];
            xn += 1;
        }
        owners.map = acctmap.build(owners_arena.allocator(), xd[0..xn]);
        const main = j.dirs[0][0..j.dir_len[0]];
        for (xd[0..xn], 1..) |d, k2| if (acctmap.sharesProjects(main, d)) {
            owners.shared[k2] = true;
            owners.shared[0] = true;
        };
    }
    var idx: usize = 0;
    while (idx < tally_slots) : (idx += 1) {
        if (!j.want[idx]) continue;
        const kind: tally.Kind = if (idx < 4) .claude else if (idx == 4) .codex else .kiro;
        if (tally_src[idx] == null) tally_src[idx] = .{ .kind = kind };
        const src = &tally_src[idx].?;
        src.markAllUnseen();
        switch (kind) {
            .claude => scanClaudeTree(src, j.dirs[idx][0..j.dir_len[idx]], cutoff, if (owners.shared[idx]) Owner{ .map = &owners.map, .idx = @intCast(idx) } else null),
            .codex => {
                var cb: [512]u8 = undefined;
                if (fsutil.codexDir(&cb)) |d| {
                    var pb: [700]u8 = undefined;
                    if (fsutil.pathZ(&pb, "{s}/sessions", .{d})) |root| walkRollouts(src, root, 0, cutoff);
                }
            },
            .kiro => scanKiroTree(src, cutoff),
        }
        src.dropUnseen(gpa);
        const st0 = tally.windowStarts(j.five_reset[idx], j.week_reset[idx], j.now);
        var snap = tally.summarize(src, st0.five, st0.week, j.now);
        snap.five_exact = st0.five_exact;
        snap.week_exact = st0.week_exact;
        j.out[idx] = snap;
    }
}

fn statNewer(path: [:0]const u8, cutoff: i64) ?fsutil.Stat {
    const st1 = fsutil.stat(path) orelse return null;
    return if (st1.mtime >= cutoff) st1 else null;
}

/// `projects/<project>/<session>.jsonl` and `projects/<project>/<session>/subagents/*.jsonl` of one Claude folder.
/// `owner`: with a shared `projects` folder, only the transcripts of login `idx` count (`map` says whose each is).
const Owner = struct { map: *const acctmap.Map, idx: u8 };

fn ownedBy(o: ?Owner, session_id: []const u8) bool {
    const x = o orelse return true;
    return x.map.ownerOf(session_id) == x.idx;
}

fn scanClaudeTree(src: *tally.Source, cdir: []const u8, cutoff: i64, owner: ?Owner) void {
    if (cdir.len == 0) return;
    var rb: [700]u8 = undefined;
    const root = fsutil.pathZ(&rb, "{s}/projects", .{cdir}) orelse return;
    var projects = fsutil.listDir(gpa, root);
    defer fsutil.freeNames(gpa, &projects);
    for (projects.items) |pn| {
        var pb: [900]u8 = undefined;
        const pdir = fsutil.pathZ(&pb, "{s}/{s}", .{ root, pn }) orelse continue;
        if (statNewer(pdir, cutoff) == null) continue;
        var names = fsutil.listDir(gpa, pdir);
        defer fsutil.freeNames(gpa, &names);
        for (names.items) |n| {
            var fb: [1100]u8 = undefined;
            const fp = fsutil.pathZ(&fb, "{s}/{s}", .{ pdir, n }) orelse continue;
            if (std.mem.endsWith(u8, n, ".jsonl")) {
                if (!ownedBy(owner, n[0 .. n.len - ".jsonl".len])) continue;
                if (statNewer(fp, cutoff)) |fs| src.update(gpa, fp, fs.size, cutoff);
            } else {
                if (!ownedBy(owner, n)) continue;
                // A session folder: its sub-agents' transcripts.
                var sb: [1200]u8 = undefined;
                const sdir = fsutil.pathZ(&sb, "{s}/subagents", .{fp}) orelse continue;
                if (statNewer(sdir, cutoff) == null) continue;
                var subs = fsutil.listDir(gpa, sdir);
                defer fsutil.freeNames(gpa, &subs);
                for (subs.items) |sn| {
                    if (!std.mem.endsWith(u8, sn, ".jsonl")) continue;
                    var xb: [1300]u8 = undefined;
                    const xp = fsutil.pathZ(&xb, "{s}/{s}", .{ sdir, sn }) orelse continue;
                    if (statNewer(xp, cutoff)) |fs| src.update(gpa, xp, fs.size, cutoff);
                }
            }
        }
    }
}

/// Codex: `sessions/YYYY/MM/DD/rollout-*.jsonl`. A folder is entered only when it changed inside the window.
fn walkRollouts(src: *tally.Source, dir: [:0]const u8, depth: u8, cutoff: i64) void {
    var names = fsutil.listDir(gpa, dir);
    defer fsutil.freeNames(gpa, &names);
    for (names.items) |n| {
        var pb: [1000]u8 = undefined;
        const p = fsutil.pathZ(&pb, "{s}/{s}", .{ dir, n }) orelse continue;
        if (depth < 3) {
            if (statNewer(p, cutoff) != null) walkRollouts(src, p, depth + 1, cutoff);
        } else if (std.mem.startsWith(u8, n, "rollout-") and std.mem.endsWith(u8, n, ".jsonl")) {
            if (statNewer(p, cutoff)) |fs| src.update(gpa, p, fs.size, cutoff);
        }
    }
}

/// Kiro: `~/.kiro/sessions/<hash>/sess_*/messages.jsonl`; the folder's name comes from the neighbouring `session.json`.
fn scanKiroTree(src: *tally.Source, cutoff: i64) void {
    var rb: [600]u8 = undefined;
    const root = fsutil.pathZ(&rb, "{s}/.kiro/sessions", .{fsutil.home()}) orelse return;
    var hashes = fsutil.listDir(gpa, root);
    defer fsutil.freeNames(gpa, &hashes);
    for (hashes.items) |h| {
        var hb: [800]u8 = undefined;
        const hdir = fsutil.pathZ(&hb, "{s}/{s}", .{ root, h }) orelse continue;
        if (statNewer(hdir, cutoff) == null) continue;
        var sess = fsutil.listDir(gpa, hdir);
        defer fsutil.freeNames(gpa, &sess);
        for (sess.items) |sn| {
            if (!std.mem.startsWith(u8, sn, "sess_")) continue;
            var mb: [1000]u8 = undefined;
            const mp = fsutil.pathZ(&mb, "{s}/{s}/messages.jsonl", .{ hdir, sn }) orelse continue;
            const fs = statNewer(mp, cutoff) orelse continue;
            src.update(gpa, mp, fs.size, cutoff);
            const f = src.find(mp) orelse continue;
            if (f.project_len == 0) {
                var jb: [1000]u8 = undefined;
                if (fsutil.pathZ(&jb, "{s}/{s}/session.json", .{ hdir, sn })) |jp| if (fsutil.readFile(gpa, jp, 64 * 1024)) |json| {
                    defer gpa.free(json);
                    if (tally.kiroWorkspace(json)) |w| f.setProject(w);
                };
            }
        }
    }
}

fn tallyDone(ctx: ?*anyopaque) callconv(.c) void {
    const j: *TallyJob = @ptrCast(@alignCast(ctx orelse return));
    defer gpa.destroy(j);
    tally_busy = false;
    for (j.out, 0..) |o, i| tally_snaps[i] = o;
    @import("../ui/usageui.zig").refresh();
}
