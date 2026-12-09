//! Branch, dirty state and pull request of a tab's folder, for the rows of the sidebar. Reads happen on one
//! worker thread (never on the main thread, never while drawing): `git status` per distinct folder, at most once
//! every 5 seconds, and `gh pr view` once a minute when the setting asks for it. A folder that is not a
//! repository is looked at once a minute. Results land in a small cache the rows read.
//! shortcut: `git status -uno` leaves out untracked files so a big repository answers fast; `gh` needs the
//! user's own sign-in and a network, so the pull request chip is off unless the setting turns it on.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const fsutil = @import("fsutil.zig");
const control = @import("control.zig");
const gs = @import("../model/gitstatus.zig");
const spin = @import("spin.zig");
const applog = @import("../app/log.zig");

const gpa = std.heap.c_allocator;

pub const git_every_ms: i64 = 5_000;
pub const none_every_ms: i64 = 60_000;
pub const pr_every_ms: i64 = 60_000;
const max_entries = 4096;
const max_jobs = 16;

/// Runs on the main thread after the cache changed; the sidebar redraws.
pub var on_change: ?*const fn () void = null;

pub const Info = struct {
    branch: []const u8,
    dirty: bool,
    ahead: u32 = 0,
    behind: u32 = 0,
    pr: u32 = 0,
    pr_title: []const u8 = "",
    ci: gs.Ci = .none,
};

const Entry = struct {
    folder: []u8,
    repo: ?bool = null,
    branch: [96]u8 = undefined,
    blen: u8 = 0,
    dirty: bool = false,
    ahead: u32 = 0,
    behind: u32 = 0,
    pr: u32 = 0,
    ptitle: [100]u8 = undefined,
    tlen: u8 = 0,
    ci: gs.Ci = .none,
    git_ms: i64 = 0,
    pr_ms: i64 = 0,
    busy: bool = false,
};

var entries: std.ArrayList(*Entry) = .empty;

fn find(folder: []const u8) ?*Entry {
    for (entries.items) |e| if (std.mem.eql(u8, e.folder, folder)) return e;
    return null;
}

/// What is known about `folder`, or null while unknown and for a folder outside any repository.
pub fn lookup(folder: []const u8) ?Info {
    const e = find(folder) orelse return null;
    if (e.repo != true) return null;
    return .{ .branch = e.branch[0..e.blen], .dirty = e.dirty, .ahead = e.ahead, .behind = e.behind, .pr = e.pr, .pr_title = e.ptitle[0..e.tlen], .ci = e.ci };
}

// Jobs

const Job = struct { folder: []u8, want_pr: bool };

var lk: spin.Lock = .{};
var queue: [max_jobs]?*Job = @splat(null);
var running = false;

/// Asks for a fresh read of `folder` when the last one is older than the interval. Cheap: call it while
/// drawing a row. `want_pr` adds the pull request lookup.
pub fn touch(folder: []const u8, want_pr: bool) void {
    if (folder.len == 0 or folder.len > 900) return;
    const now = u.nowMs();
    const e = find(folder) orelse blk: {
        if (entries.items.len >= max_entries) return;
        const ne = gpa.create(Entry) catch return;
        ne.* = .{ .folder = gpa.dupe(u8, folder) catch {
            gpa.destroy(ne);
            return;
        } };
        entries.append(gpa, ne) catch {
            gpa.free(ne.folder);
            gpa.destroy(ne);
            return;
        };
        break :blk ne;
    };
    if (e.busy) return;
    const every = if (e.repo == false) none_every_ms else git_every_ms;
    if (e.git_ms != 0 and now - e.git_ms < every) return;
    const pr_due = want_pr and e.repo == true and now - e.pr_ms >= pr_every_ms;
    const j = gpa.create(Job) catch return;
    j.* = .{ .folder = gpa.dupe(u8, folder) catch {
        gpa.destroy(j);
        return;
    }, .want_pr = pr_due };
    lk.lock();
    var placed = false;
    for (&queue) |*slot| if (slot.* == null) {
        slot.* = j;
        placed = true;
        break;
    };
    const spawn = placed and !running;
    if (spawn) running = true;
    lk.unlock();
    if (!placed) {
        gpa.free(j.folder);
        gpa.destroy(j);
        return;
    }
    e.busy = true;
    e.git_ms = now;
    if (spawn) {
        const t = std.Thread.spawn(.{}, worker, .{}) catch {
            lk.lock();
            running = false;
            lk.unlock();
            e.busy = false;
            return;
        };
        t.detach();
    }
}

fn worker() void {
    while (true) {
        lk.lock();
        var job: ?*Job = null;
        for (&queue) |*slot| if (slot.*) |j| {
            job = j;
            slot.* = null;
            break;
        };
        if (job == null) running = false;
        lk.unlock();
        const j = job orelse return;
        run(j);
    }
}

const Result = struct {
    folder: []u8,
    repo: bool,
    branch: [96]u8 = undefined,
    blen: u8 = 0,
    dirty: bool = false,
    ahead: u32 = 0,
    behind: u32 = 0,
    with_pr: bool = false,
    pr: u32 = 0,
    ptitle: [100]u8 = undefined,
    tlen: u8 = 0,
    ci: gs.Ci = .none,
};

fn shellQuoted(a: std.mem.Allocator, comptime fmt_head: []const u8, folder: []const u8, comptime fmt_tail: []const u8) ?[:0]u8 {
    var q: std.ArrayList(u8) = .empty;
    defer q.deinit(a);
    control.quote(&q, a, folder) catch return null;
    return std.fmt.allocPrintSentinel(a, fmt_head ++ "{s}" ++ fmt_tail, .{q.items}, 0) catch null;
}

fn run(j: *Job) void {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const r = gpa.create(Result) catch {
        gpa.free(j.folder);
        gpa.destroy(j);
        return;
    };
    r.* = .{ .folder = j.folder, .repo = false };
    const want_pr = j.want_pr;
    gpa.destroy(j);
    applog.bump(&applog.counters.git_spawns);
    if (shellQuoted(a, "/usr/bin/git --no-optional-locks -C ", r.folder, " status --porcelain=v1 -b -uno 2>/dev/null")) |cmd| {
        if (fsutil.runShell(a, cmd, 256 * 1024)) |out| if (gs.parseStatus(out)) |st| {
            r.repo = true;
            r.dirty = st.dirty;
            r.ahead = st.ahead;
            r.behind = st.behind;
            r.blen = @intCast(@min(st.branch.len, r.branch.len));
            @memcpy(r.branch[0..r.blen], st.branch[0..r.blen]);
        };
    }
    if (r.repo and want_pr and !gs.isDefaultBranch(r.branch[0..r.blen])) {
        r.with_pr = true;
        if (shellQuoted(a, "cd ", r.folder, " && PATH=/opt/homebrew/bin:/usr/local/bin:$PATH gh pr view --json number,title,statusCheckRollup 2>/dev/null")) |cmd| {
            if (fsutil.runShell(a, cmd, 512 * 1024)) |out| if (gs.parsePr(a, out)) |pr| {
                r.pr = pr.number;
                r.ci = pr.ci;
                r.tlen = @intCast(@min(pr.title.len, r.ptitle.len));
                @memcpy(r.ptitle[0..r.tlen], pr.title[0..r.tlen]);
            };
        }
    }
    u.onMain(r, delivered);
}

fn delivered(ctx: ?*anyopaque) callconv(.c) void {
    const r: *Result = @ptrCast(@alignCast(ctx orelse return));
    defer {
        gpa.free(r.folder);
        gpa.destroy(r);
    }
    const e = find(r.folder) orelse return;
    e.busy = false;
    const was = lookup(r.folder);
    e.repo = r.repo;
    e.git_ms = u.nowMs();
    if (r.repo) {
        e.blen = r.blen;
        @memcpy(e.branch[0..r.blen], r.branch[0..r.blen]);
        e.dirty = r.dirty;
        e.ahead = r.ahead;
        e.behind = r.behind;
        if (r.with_pr) {
            e.pr = r.pr;
            e.ci = r.ci;
            e.tlen = r.tlen;
            @memcpy(e.ptitle[0..r.tlen], r.ptitle[0..r.tlen]);
            e.pr_ms = e.git_ms;
        }
    } else {
        e.blen = 0;
        e.pr = 0;
    }
    const now_info = lookup(r.folder);
    const same = if (was) |w| (if (now_info) |n| std.mem.eql(u8, w.branch, n.branch) and w.dirty == n.dirty and w.ahead == n.ahead and w.behind == n.behind and w.pr == n.pr and w.ci == n.ci else false) else now_info == null;
    if (!same) if (on_change) |f| f();
}

/// Forget everything (the setting was turned off).
pub fn reset() void {
    for (entries.items) |e| {
        e.repo = null;
        e.pr = 0;
        e.git_ms = 0;
    }
}
