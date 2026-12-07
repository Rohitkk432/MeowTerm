//! Trusting a folder from the UI: the confirm that names the file and the key, then the change (agent/trustfile.zig). It
//! is only ever started by a click on a folder the user chose; nothing trusts a folder by itself.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const overlay = @import("overlay.zig");
const trustfile = @import("../agent/trustfile.zig");
const trust = @import("../model/trust.zig");
const manager = @import("../agent/manager.zig");
const fsutil = @import("../agent/fsutil.zig");

const gpa = std.heap.c_allocator;

const Job = struct {
    ns: objc.Object,
    provider: manager.Provider,
    folder: [1100]u8,
    len: usize,
    done: ?*const fn () void,
};

/// Whether the agent would ask about `folder` (any path form) when it starts there. Unknown counts as not trusted.
pub fn needsTrust(p: manager.Provider, folder: []const u8) bool {
    var nb: [1100]u8 = undefined;
    const f = trustfile.physical(&nb, folder) orelse return false;
    return switch (p) {
        .claude => trust.writable(f, fsutil.home()) and trustfile.claudeStatus(f) == .not_trusted,
        .kiro => !trustfile.kiroListed(f),
        .codex => false,
    };
}

/// Asks, then trusts `folder` for `provider`. `done` runs after a change so a page can redraw.
pub fn trustFolder(ns: objc.Object, provider: manager.Provider, folder: []const u8, done: ?*const fn () void) void {
    var nb: [1100]u8 = undefined;
    const f = trustfile.physical(&nb, folder) orelse return overlay.alert(ns, "Trust folder", "That folder does not exist.");
    if (provider == .codex) return;
    if (!trust.writable(f, fsutil.home())) return overlay.alert(ns, "Trust folder", trustfile.errorText(error.Refused));
    const job = gpa.create(Job) catch return;
    job.* = .{ .ns = ns, .provider = provider, .folder = undefined, .len = f.len, .done = done };
    @memcpy(job.folder[0..f.len], f);
    var body: [1500]u8 = undefined;
    const text: []const u8 = switch (provider) {
        .claude => blk: {
            var db: [1300]u8 = undefined;
            break :blk std.fmt.bufPrint(&body, "Claude will stop asking about {s}.\n\n{s}", .{ f, trustfile.describeClaude(&db, f) }) catch "Trust this folder in Claude's config?";
        },
        else => std.fmt.bufPrint(&body, "MeowTerm will add {s} to its trusted folders. Kiro then starts there with --trust-workspace, which skips its trust prompt for that launch. Only this folder is added.", .{f}) catch "Add this folder?",
    };
    overlay.confirm(ns, if (provider == .claude) "Trust folder in Claude" else "Trust folder for Kiro", text, "Trust folder", false, job, yes, no);
}

fn no(ctx: ?*anyopaque) void {
    const j: *Job = @ptrCast(@alignCast(ctx.?));
    gpa.destroy(j);
}

fn yes(ctx: ?*anyopaque) void {
    const j: *Job = @ptrCast(@alignCast(ctx.?));
    defer gpa.destroy(j);
    const f = j.folder[0..j.len];
    switch (j.provider) {
        .claude => trustfile.trustClaude(f) catch |e| return overlay.alert(j.ns, "Trust folder", trustfile.errorText(e)),
        else => if (!trustfile.listAdd(f)) return overlay.alert(j.ns, "Trust folder", "The list could not be saved."),
    }
    // Claude and Kiro both: the folder is on MeowTerm's list so Settings shows it.
    _ = trustfile.listAdd(f);
    if (j.done) |d| d();
}

/// The folder picker for "Add folder": the chosen folder is added to the list (after a confirm) for Kiro and shown with
/// its Claude status. Claude's file is not touched until its own button is pressed.
pub fn addFolder(ns: objc.Object, done: ?*const fn () void) void {
    const dlg = u.cls("NSOpenPanel").msgSend(objc.Object, "openPanel", .{});
    dlg.msgSend(void, "setCanChooseFiles:", .{false});
    dlg.msgSend(void, "setCanChooseDirectories:", .{true});
    dlg.msgSend(void, "setAllowsMultipleSelection:", .{false});
    dlg.msgSend(void, "setPrompt:", .{u.str("Add").value});
    if (dlg.msgSend(i64, "runModal", .{}) != 1) return;
    const url = dlg.getProperty(u.Id, "URL");
    if (url == null) return;
    trustFolder(ns, .kiro, u.utf8(u.obj(url).getProperty(objc.Object, "path")), done);
}

pub fn remove(folder: []const u8) void {
    _ = trustfile.listRemove(folder);
}
