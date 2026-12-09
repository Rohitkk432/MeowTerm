//! The "Install the MeowTerm skill" flow (round 2, 3n-A): a question that lists exactly what will be written
//! (model/skillinstall.zig `plan`), then the writes. Off by default: nothing is written until the user confirms.
//! A file that MeowTerm did not write is never replaced, and a settings.json that does not parse is left alone.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const window = @import("window.zig");
const overlay = @import("overlay.zig");
const paths = @import("../app/paths.zig");
const fsutil = @import("../agent/fsutil.zig");
const si = @import("../model/skillinstall.zig");
const applog = @import("../app/log.zig");

const gpa = std.heap.c_allocator;
const Agent = si.Agent;

fn skillPath(buf: []u8, a: Agent) ?[:0]const u8 {
    return switch (a) {
        .claude => fsutil.pathZ(buf, "{s}/.claude/skills/meowterm/SKILL.md", .{fsutil.home()}),
        .kiro => fsutil.pathZ(buf, "{s}/.kiro/steering/meowterm.md", .{fsutil.home()}),
    };
}

fn settingsPath(buf: []u8) ?[:0]const u8 {
    return fsutil.pathZ(buf, "{s}/.claude/settings.json", .{fsutil.home()});
}

/// "Installed", "Not installed" or "Partly installed", for the Settings row.
pub fn status(a: Agent) []const u8 {
    var pb: [700]u8 = undefined;
    const p = skillPath(&pb, a) orelse return "Not installed";
    const text = paths.readAll(gpa, p) orelse return "Not installed";
    defer gpa.free(text);
    if (!si.isOurs(text)) return "A file of yours is in the way";
    if (a == .kiro) return "Installed";
    var sb: [700]u8 = undefined;
    const sp = settingsPath(&sb) orelse return "Installed";
    const st = paths.readAll(gpa, sp) orelse return "Skill only";
    defer gpa.free(st);
    return if (si.isOurs(st)) "Installed" else "Skill only";
}

const Ask = struct { agent: Agent, remove: bool };

/// Palette entry: Claude's flow (the Settings page has one row per agent).
pub fn show(w: *window.Win) void {
    start(w, .claude);
}

/// Shows what would be written (or removed) and waits for the answer.
pub fn start(w: *window.Win, a: Agent) void {
    const st = status(a);
    if (std.mem.eql(u8, st, "A file of yours is in the way")) {
        // Nothing of ours to install over or to remove: say so, and leave the file alone.
        overlay.alert(w.ns, "MeowTerm skill", "A file that MeowTerm did not write is at the skill's path. It was left alone: move it away to install.");
        return;
    }
    const installed = !std.mem.eql(u8, st, "Not installed");
    var pb: [1100]u8 = undefined;
    const plan = si.plan(&pb, a);
    var body: [1300]u8 = undefined;
    const name = if (a == .claude) "Claude" else "Kiro";
    const text = if (installed)
        std.fmt.bufPrint(&body, "Removes what MeowTerm added for {s}: the skill file it wrote and, for Claude, its one SessionStart hook. Files you wrote yourself stay.", .{name}) catch return
    else
        std.fmt.bufPrint(&body, "{s}", .{plan}) catch return;
    const ask = gpa.create(Ask) catch return;
    ask.* = .{ .agent = a, .remove = installed };
    var tb: [64]u8 = undefined;
    const title = std.fmt.bufPrint(&tb, "{s} the MeowTerm skill for {s}", .{ if (installed) "Remove" else "Install", name }) catch "MeowTerm skill";
    overlay.confirm(w.ns, title, text, if (installed) "Remove" else "Install", installed, ask, yes, no);
}

fn no(ctx: ?*anyopaque) void {
    gpa.destroy(@as(*Ask, @ptrCast(@alignCast(ctx.?))));
}

fn yes(ctx: ?*anyopaque) void {
    const ask: *Ask = @ptrCast(@alignCast(ctx.?));
    defer gpa.destroy(ask);
    const ok = if (ask.remove) remove(ask.agent) else install(ask.agent);
    const w = window.current() orelse return;
    var mb: [200]u8 = undefined;
    const msg = std.fmt.bufPrint(&mb, "{s}", .{if (ok) "Done." else "Not finished. Part of it may be done (the skill file); the status row shows what is there. See the log (Settings > General > Advanced)."}) catch "";
    overlay.alert(w.ns, "MeowTerm skill", msg);
    @import("settings.zig").refreshInfo();
}

fn install(a: Agent) bool {
    var pb: [700]u8 = undefined;
    const p = skillPath(&pb, a) orelse return false;
    if (paths.readAll(gpa, p)) |old| {
        defer gpa.free(old);
        if (!si.isOurs(old)) {
            applog.warn("skill", "install: a file that MeowTerm did not write is at the target; left alone", .{});
            return false;
        }
    }
    var tb: [2048]u8 = undefined;
    const text = if (a == .claude) si.claudeSkillText(&tb) else si.kiroSteeringText(&tb);
    if (text.len == 0) return false;
    // The hook first for Claude, so that a settings.json that does not parse stops everything before a file is written.
    var new_settings: ?[]u8 = null;
    defer if (new_settings) |s| gpa.free(s);
    var sb: [700]u8 = undefined;
    const sp = settingsPath(&sb);
    var old_settings: ?[]u8 = null;
    defer if (old_settings) |s| gpa.free(s);
    if (a == .claude) {
        const spath = sp orelse return false;
        old_settings = paths.readAll(gpa, spath);
        new_settings = si.addHook(gpa, old_settings orelse "") catch |e| {
            applog.warn("skill", "install: settings.json was not changed: {s}", .{@errorName(e)});
            return false;
        };
    }
    if (!paths.writeAll(p, text)) return false;
    if (new_settings) |ns| {
        const spath0 = sp orelse return false;
        // Write through a symlink and keep the file's mode; the backup gets the same mode (it holds the same secrets).
        var rb: [1100]u8 = undefined;
        const spath = paths.resolveLink(&rb, spath0);
        const mode = paths.modeOf(spath);
        if (old_settings) |old| {
            var bb: [1200]u8 = undefined;
            const bp = fsutil.pathZ(&bb, "{s}.meowterm-backup", .{spath}) orelse return false;
            if (!fsutil.exists(bp)) _ = paths.writeAllPreserving(bp, old, mode orelse 0o600);
        }
        // A settings.json that did not exist yet is created private (0600), like the backup.
        if (!paths.writeAllPreserving(spath, ns, mode orelse 0o600)) {
            applog.warn("skill", "install: the skill file is written but settings.json could not be", .{});
            return false;
        }
    }
    applog.info("skill", "installed for {s}", .{@tagName(a)});
    return true;
}

fn remove(a: Agent) bool {
    var pb: [700]u8 = undefined;
    const p = skillPath(&pb, a) orelse return false;
    if (paths.readAll(gpa, p)) |old| {
        defer gpa.free(old);
        if (si.isOurs(old)) _ = std.c.unlink(p);
    }
    if (a == .claude) {
        var sb: [700]u8 = undefined;
        const sp = settingsPath(&sb) orelse return true;
        const st = paths.readAll(gpa, sp) orelse return true;
        defer gpa.free(st);
        const out = si.removeHook(gpa, st) catch return false;
        if (out) |text| {
            defer gpa.free(text);
            if (!paths.writeAllPreserving(sp, text, null)) return false;
        }
    }
    applog.info("skill", "removed for {s}", .{@tagName(a)});
    return true;
}
