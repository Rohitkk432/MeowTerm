//! First-run welcome (see agent/firstrun.zig for the pure part). One small dialog of the overlay kit: the agents found
//! on this Mac and two buttons, "Skip" and "Enable". The look-around runs on a worker thread (read-only: a PATH search and
//! three folder checks), the dialog on the main thread. Every way out (a button, Escape, a click outside) writes the
//! flag file, so the sheet never comes back by itself. Menu "Welcome to Agents..." opens it again.
//! The dialog and its strings belong to the overlay kit, which frees them on every close path; this file allocates
//! only `Job` (freed in `shown`) and `Ask` (freed in `answered`).
const std = @import("std");
const u = @import("../app/objc_util.zig");
const overlay = @import("overlay.zig");
const wnd = @import("window.zig");
const paths = @import("../app/paths.zig");
const fsutil = @import("../agent/fsutil.zig");
const manager = @import("../agent/manager.zig");
const fr = @import("../agent/firstrun.zig");

const gpa = std.heap.c_allocator;

/// What the worker hands to the main thread.
const Job = struct { force: bool, found: fr.Found, dismissed: bool };
const Ask = struct { found: fr.Found };

var running = std.atomic.Value(bool).init(false);

/// At launch: shows the sheet when it was never dismissed and an agent is found. Never in test mode.
pub fn start() void {
    look(false);
}

/// "Welcome to Agents...": always shows, even after a dismiss.
pub fn reopen() void {
    look(true);
}

fn look(force: bool) void {
    if (u.test_mode) return;
    if (running.swap(true, .acq_rel)) return;
    const job = gpa.create(Job) catch {
        running.store(false, .release);
        return;
    };
    job.* = .{ .force = force, .found = .{}, .dismissed = false };
    const t = std.Thread.spawn(.{}, worker, .{job}) catch {
        gpa.destroy(job);
        running.store(false, .release);
        return;
    };
    t.detach();
}

fn dirThere(comptime fmt: []const u8, args: anytype) bool {
    var b: [700]u8 = undefined;
    const p = fsutil.pathZ(&b, fmt, args) orelse return false;
    return fsutil.exists(p);
}

fn worker(job: *Job) void {
    var fb: [700]u8 = undefined;
    job.dismissed = if (paths.firstRunFile(&fb)) |p| fsutil.exists(p) else false;
    if (job.force or !job.dismissed) {
        var cb: [700]u8 = undefined;
        var xb: [700]u8 = undefined;
        const cdir = fsutil.claudeDir(&cb);
        const xdir = fsutil.codexDir(&xb);
        job.found = .{
            .claude = fr.present(manager.cliExists("claude"), if (cdir) |d| dirThere("{s}/projects", .{d}) else false),
            .kiro = fr.present(manager.cliExists("kiro-cli"), dirThere("{s}/.kiro/sessions", .{fsutil.home()})),
            .codex = fr.present(manager.cliExists("codex"), if (xdir) |d| dirThere("{s}/sessions", .{d}) else false),
        };
    }
    u.onMain(job, shown);
}

fn shown(ctx: ?*anyopaque) callconv(.c) void {
    const job: *Job = @ptrCast(@alignCast(ctx.?));
    const force = job.force;
    const found = job.found;
    const dismissed = job.dismissed;
    gpa.destroy(job);
    running.store(false, .release);
    if (!force and !fr.shouldShow(dismissed, found)) return;
    const w = wnd.current() orelse return;
    // Another dialog or menu is open: leave it alone; the sheet comes at the next launch.
    if (!force and overlay.isBlocking(w.ns)) return;
    var nb: [64]u8 = undefined;
    var bb: [160]u8 = undefined;
    if (!fr.any(found)) {
        overlay.alert(w.ns, "No agents found", "MeowTerm found no Claude, Kiro or Codex CLI or session folder on this Mac.");
        return;
    }
    const body = std.fmt.bufPrint(&bb, "Found {s}. Turn on History and the agent bar for them? You can change this later in Settings > Agents.", .{fr.names(&nb, found)}) catch return;
    const ask = gpa.create(Ask) catch return;
    ask.* = .{ .found = found };
    // `dialog` copies the strings and calls `answered` once on every close path, so `ask` is freed there.
    overlay.dialog(w.ns, .{
        .title = "Welcome to MeowTerm",
        .body = body,
        .buttons = &.{ .{ .label = "Skip" }, .{ .label = "Enable", .role = .default } },
    }, ask, answered);
}

fn answered(ctx: ?*anyopaque, button: usize, _: []const u8) void {
    const ask: *Ask = @ptrCast(@alignCast(ctx.?));
    const found = ask.found;
    gpa.destroy(ask);
    if (button == 1) enable(found);
    markDone();
}

fn enable(found: fr.Found) void {
    var pb: [700]u8 = undefined;
    const p = paths.meowtermConfig(&pb) orelse return;
    const old: []u8 = paths.readAll(gpa, p) orelse gpa.alloc(u8, 0) catch return;
    defer gpa.free(old);
    const fresh = fr.enableLines(gpa, old, found) catch return;
    defer gpa.free(fresh);
    if (!paths.writeAll(p, fresh)) u.log("first run: config not written", .{});
}

/// The flag file: one line, in MeowTerm's own config folder.
fn markDone() void {
    var fb: [700]u8 = undefined;
    const p = paths.firstRunFile(&fb) orelse return;
    paths.makeParents(p);
    if (!paths.writeAll(p, "1\n")) u.log("first run: flag not written", .{});
}
