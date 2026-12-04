//! Runs the transfers of the download manager (model/download.zig). Everything MeowTerm downloads
//! goes through `enqueue`: update disk images and group icon images. A transfer is one `curl` process
//! on a worker thread, started with the same limits the old icon fetch had (https, redirects capped,
//! size and time caps, a stall limit). Progress is read on the main thread from the size of the part
//! file and the Content-Length header, so the workers share no state with the UI. Agent CLIs (claude,
//! kiro-cli) are only detected, never downloaded.
//! shortcut: a retried transfer starts over (no `-C -` resume); add resume when disk images grow large.
const std = @import("std");
const u = @import("objc_util.zig");
const dl = @import("../model/download.zig");
const update = @import("../model/update.zig");
const fsutil = @import("../agent/fsutil.zig");
const control = @import("../agent/control.zig");
const paths = @import("paths.zig");
const gpa = std.heap.c_allocator;

pub var mgr: dl.Manager = dl.Manager.init(gpa);
pub const max_active = 2;
const tick_ms = 250;

/// The main thread calls this after the model changed: the indicator and the modal redraw.
pub var on_change: ?*const fn () void = null;
/// One handler per owner, called on the main thread when a transfer ended: `it.state` is `.verifying` (the
/// file is at `it.dest`; the owner checks it and calls `complete`) `.failed` (the message is set) or `.cancelled`.
pub var handlers: [std.enums.values(dl.Owner).len]?*const fn (it: *const dl.Item) void = @splat(null);

const Job = struct {
    id: u32,
    cmd: [:0]u8,
    part: [:0]u8,
    hdr: [:0]u8,
    pid_file: [:0]u8,
    code_file: [:0]u8,
    exit: i32 = -1,
    http: u16 = 0,

    fn deinit(self: *Job) void {
        for ([_][:0]u8{ self.cmd, self.part, self.hdr, self.pid_file, self.code_file }) |s| gpa.free(s);
        gpa.destroy(self);
    }
};

var jobs: std.ArrayList(*Job) = .empty;
var ticking = false;

fn changed() void {
    if (on_change) |f| f();
}

fn jobOf(id: u32) ?*Job {
    for (jobs.items) |j| if (j.id == id) return j;
    return null;
}

/// Adds a transfer and starts it when a slot is free. Returns its id.
pub fn enqueue(o: dl.AddOpts) !u32 {
    const id = try mgr.add(o);
    pump();
    changed();
    return id;
}

fn pump() void {
    while (mgr.nextToStart(max_active)) |id| {
        mgr.start(id, u.nowMs());
        if (!spawn(id)) mgr.fail(id, "Could not start the transfer", u.nowMs());
    }
}

fn spawn(id: u32) bool {
    const it = mgr.get(id) orelse return false;
    const job = buildJob(it) catch return false;
    const t = std.Thread.spawn(.{}, work, .{job}) catch {
        job.deinit();
        return false;
    };
    t.detach();
    jobs.append(gpa, job) catch {};
    startTick();
    return true;
}

fn zdup(s: []const u8) ![:0]u8 {
    return gpa.dupeSentinel(u8, s, 0);
}

fn buildJob(it: *const dl.Item) !*Job {
    const job = try gpa.create(Job);
    errdefer gpa.destroy(job);
    var b: [800]u8 = undefined;
    job.* = .{ .id = it.id, .cmd = undefined, .part = undefined, .hdr = undefined, .pid_file = undefined, .code_file = undefined };
    job.part = try zdup(try std.fmt.bufPrint(&b, "{s}.part", .{it.dest}));
    errdefer gpa.free(job.part);
    job.hdr = try zdup(try std.fmt.bufPrint(&b, "{s}.hdr", .{it.dest}));
    errdefer gpa.free(job.hdr);
    job.pid_file = try zdup(try std.fmt.bufPrint(&b, "{s}.pid", .{it.dest}));
    errdefer gpa.free(job.pid_file);
    job.code_file = try zdup(try std.fmt.bufPrint(&b, "{s}.code", .{it.dest}));
    errdefer gpa.free(job.code_file);
    paths.makeParents(it.dest);
    var c: std.ArrayList(u8) = .empty;
    defer c.deinit(gpa);
    try c.appendSlice(gpa, "rm -f ");
    for ([_][]const u8{ job.part, job.hdr, job.pid_file, job.code_file }) |p| {
        try control.quote(&c, gpa, p);
        try c.append(gpa, ' ');
    }
    const proto = if (it.allow_http) "'=http,https'" else "'=https'";
    try c.print(gpa, "; curl -sS -L -f --max-redirs 5 --proto {s} --proto-redir {s} --max-filesize {d} --max-time {d} --connect-timeout 15 --speed-limit 1024 --speed-time 30 -D ", .{ proto, proto, it.max_bytes, it.max_secs });
    try control.quote(&c, gpa, job.hdr);
    try c.appendSlice(gpa, " -o ");
    try control.quote(&c, gpa, job.part);
    try c.appendSlice(gpa, " -w '%{http_code}' ");
    try control.quote(&c, gpa, it.url);
    try c.appendSlice(gpa, " > ");
    try control.quote(&c, gpa, job.code_file);
    try c.appendSlice(gpa, " 2>/dev/null & echo $! > ");
    try control.quote(&c, gpa, job.pid_file);
    try c.appendSlice(gpa, "; wait $!; echo $?");
    job.cmd = try gpa.dupeSentinel(u8, c.items, 0);
    return job;
}

/// Worker thread: runs curl to its end. Touches nothing but its own job.
fn work(job: *Job) void {
    if (fsutil.runShell(gpa, job.cmd, 32)) |out| {
        defer gpa.free(out);
        job.exit = std.fmt.parseInt(i32, std.mem.trim(u8, out, " \r\n"), 10) catch -1;
    }
    if (fsutil.readFile(gpa, job.code_file, 16)) |code| {
        defer gpa.free(code);
        job.http = std.fmt.parseInt(u16, std.mem.trim(u8, code, " \r\n"), 10) catch 0;
    }
    u.onMain(job, jobDone);
}

/// The words for a curl exit status.
pub fn failText(buf: []u8, exit: i32, http: u16) []const u8 {
    return switch (exit) {
        6, 7 => "No connection to the server",
        28 => "The transfer timed out",
        22 => std.fmt.bufPrint(buf, "The server answered with an error (HTTP {d})", .{http}) catch "The server answered with an error",
        63 => "The file is larger than allowed",
        23 => "Could not write the file",
        35, 51, 58, 60 => "The secure connection failed",
        else => std.fmt.bufPrint(buf, "The transfer failed (code {d})", .{exit}) catch "The transfer failed",
    };
}

fn removeJob(job: *Job) void {
    for (jobs.items, 0..) |j, i| if (j == job) {
        _ = jobs.orderedRemove(i);
        break;
    };
    job.deinit();
}

fn unlinkZ(p: [:0]const u8) void {
    _ = std.c.unlink(p.ptr);
}

extern "c" fn rename(a: [*:0]const u8, b: [*:0]const u8) c_int;

fn jobDone(ctx: ?*anyopaque) callconv(.c) void {
    const job: *Job = @ptrCast(@alignCast(ctx.?));
    const now = u.nowMs();
    const id = job.id;
    defer {
        removeJob(job);
        pump();
        changed();
    }
    defer unlinkZ(job.pid_file);
    defer unlinkZ(job.code_file);
    defer unlinkZ(job.hdr);
    const it = mgr.get(id) orelse {
        unlinkZ(job.part);
        return;
    };
    if (it.state == .cancelled) {
        unlinkZ(job.part);
        return;
    }
    var eb: [96]u8 = undefined;
    if (job.exit != 0 or job.http != 200) {
        unlinkZ(job.part);
        mgr.fail(id, if (job.exit == 0) failText(&eb, 22, job.http) else failText(&eb, job.exit, job.http), now);
        notifyOwner(id);
        return;
    }
    const st = fsutil.stat(job.part) orelse {
        mgr.fail(id, "The file was not written", now);
        notifyOwner(id);
        return;
    };
    const dest_z = zdup(it.dest) catch {
        unlinkZ(job.part);
        mgr.fail(id, "Out of memory", now);
        notifyOwner(id);
        return;
    };
    defer gpa.free(dest_z);
    if (rename(job.part.ptr, dest_z.ptr) != 0) {
        unlinkZ(job.part);
        mgr.fail(id, "Could not move the file into place", now);
        notifyOwner(id);
        return;
    }
    mgr.progress(id, st.size, st.size, now);
    mgr.transferred(id);
    notifyOwner(id);
}

fn notifyOwner(id: u32) void {
    const it = mgr.get(id) orelse return;
    if (handlers[@intFromEnum(it.owner)]) |h| h(it);
}

/// The owner is done with a transferred file: it passed (`ok`) or it did not (`msg` says why; the file is the owner's to remove).
pub fn complete(id: u32, ok: bool, msg: []const u8) void {
    const now = u.nowMs();
    if (ok) mgr.finish(id, now) else mgr.fail(id, msg, now);
    changed();
    scheduleSweep();
}

pub fn cancel(id: u32) void {
    const it = mgr.get(id) orelse return;
    const owner = it.owner;
    const stop = mgr.cancel(id, u.nowMs());
    if (stop) if (jobOf(id)) |j| killPid(j.pid_file);
    if (handlers[@intFromEnum(owner)]) |h| if (mgr.get(id)) |x| h(x);
    pump();
    changed();
    scheduleSweep();
}

pub fn retry(id: u32) void {
    if (!mgr.retry(id)) return;
    pump();
    changed();
}

pub fn dismiss(id: u32) void {
    mgr.dismiss(id);
    changed();
}

fn killPid(pid_file: [:0]const u8) void {
    const txt = fsutil.readFile(gpa, pid_file, 32) orelse return;
    defer gpa.free(txt);
    const pid = std.fmt.parseInt(i32, std.mem.trim(u8, txt, " \r\n"), 10) catch return;
    if (pid > 1) _ = std.c.kill(pid, @enumFromInt(15));
}

/// Quit: stop every running transfer so no curl outlives the app.
pub fn shutdown() void {
    for (jobs.items) |j| killPid(j.pid_file);
}

// Progress, read on the main thread

fn startTick() void {
    if (ticking) return;
    ticking = true;
    u.onMainAfter(tick_ms, null, tick);
}

fn tick(_: ?*anyopaque) callconv(.c) void {
    ticking = false;
    const now = u.nowMs();
    var any = false;
    for (mgr.items.items) |*it| {
        if (it.state != .downloading) continue;
        any = true;
        const j = jobOf(it.id) orelse continue;
        const size: u64 = if (fsutil.stat(j.part)) |s| s.size else 0;
        var total: u64 = 0;
        if (fsutil.readFile(gpa, j.hdr, 16384)) |h| {
            defer gpa.free(h);
            total = update.contentLength(h);
        }
        mgr.progress(it.id, size, total, now);
    }
    if (any) {
        changed();
        startTick();
    }
}

/// A finished item stays in the list a few seconds; this runs the prune after that.
fn scheduleSweep() void {
    u.onMainAfter(@intCast(dl.keep_done_ms + 100), null, sweep);
}

fn sweep(_: ?*anyopaque) callconv(.c) void {
    mgr.prune(u.nowMs());
    changed();
}
