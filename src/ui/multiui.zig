//! The claude-multi flows behind Settings > Agents > Claude (see agent/multi.zig): install the bundled copy after a confirm
//! that lists exactly what is written, add an account (a tab runs `claude-multi new NAME`), sign in (a tab runs
//! `claude-multi NAME`; the user types /login), and remove one after typing its name. MeowTerm never creates or deletes an
//! account folder itself; it only runs claude-multi for the user, on a click, and never reads a token.
//! Allocations: `Job` and `Rm` are freed on every path; no view is created here (dialogs and menus belong to the overlay kit).
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const overlay = @import("overlay.zig");
const wnd = @import("window.zig");
const paths = @import("../app/paths.zig");
const fsutil = @import("../agent/fsutil.zig");
const manager = @import("../agent/manager.zig");
const multi = @import("../agent/multi.zig");
const control = @import("../agent/control.zig");
const applog = @import("../app/log.zig");
const plugins = @import("../model/plugins.zig");

const gpa = std.heap.c_allocator;

extern "c" fn chmod(path: [*:0]const u8, mode: c_ushort) c_int;

/// The copy inside the app bundle (`Contents/Resources/claude-multi`), null when this build has none.
pub fn bundledPath(buf: []u8) ?[:0]const u8 {
    const res = u.cls("NSBundle").msgSend(objc.Object, "mainBundle", .{}).getProperty(objc.Object, "resourcePath");
    if (res.value == null) return null;
    const p = fsutil.pathZ(buf, "{s}/claude-multi", .{u.utf8(res)}) orelse return null;
    return if (fsutil.exists(p)) p else null;
}

pub fn destPath(buf: []u8) ?[:0]const u8 {
    return fsutil.pathZ(buf, "{s}/.local/bin/claude-multi", .{fsutil.home()});
}

pub fn bundledAvailable() bool {
    var b: [700]u8 = undefined;
    return bundledPath(&b) != null;
}

// Install

extern "c" fn lstat(path: [*:0]const u8, buf: *std.c.Stat) c_int;
extern "c" fn unlink(path: [*:0]const u8) c_int;
extern "c" fn access(path: [*:0]const u8, mode: c_int) c_int;

const Job = struct { src: [700]u8 = undefined, src_len: u16 = 0, dst: [700]u8 = undefined, dst_len: u16 = 0, ok: bool = false, body: [900]u8 = undefined };

/// The three folders claude-multi may be in besides none; the first with an executable is where it lives.
pub fn foundPath(buf: []u8) ?[:0]const u8 {
    const home = fsutil.home();
    const dirs = [_][]const u8{ "{h}/.local/bin", "/opt/homebrew/bin", "/usr/local/bin" };
    for (dirs) |d| {
        var pb: [320]u8 = undefined;
        const dir = if (std.mem.startsWith(u8, d, "{h}")) (std.fmt.bufPrint(&pb, "{s}{s}", .{ home, d[3..] }) catch continue) else d;
        const full = std.fmt.bufPrintSentinel(buf, "{s}/claude-multi", .{dir}, 0) catch continue;
        if (access(full.ptr, 1) == 0) return full;
    }
    return null;
}

fn targetOf(dst: [:0]const u8) plugins.Target {
    var lst: std.c.Stat = undefined;
    if (lstat(dst.ptr, &lst) != 0) return .absent;
    return if (std.c.S.ISREG(lst.mode)) .file else .other;
}

fn parentExists(dst: []const u8) bool {
    var pb: [700]u8 = undefined;
    const dir = std.fs.path.dirname(dst) orelse return false;
    const z = std.fmt.bufPrintSentinel(&pb, "{s}", .{dir}, 0) catch return false;
    return fsutil.exists(z);
}

/// Asks first. The card names the exact file that is written and everything that is not; an existing file is replaced only
/// after its own question (Cancel is the default there), and a link or folder is never replaced.
pub fn install(ns: objc.Object) void {
    var sb: [700]u8 = undefined;
    var db: [700]u8 = undefined;
    var fb: [700]u8 = undefined;
    const bundled = bundledPath(&sb);
    const dst_s = plugins.installPath(&db, fsutil.home(), "claude-multi") orelse return;
    db[dst_s.len] = 0;
    const dst: [:0]const u8 = db[0..dst_s.len :0];
    const plan = plugins.installPlan(bundled != null, foundPath(&fb) != null, targetOf(dst), parentExists(dst));
    switch (plan) {
        .not_included => return overlay.alert(ns, "claude-multi is not in this build", "This copy of MeowTerm was built without the claude-multi binary, so there is nothing to install."),
        .already_installed => return overlay.alert(ns, "claude-multi is already installed", "A claude-multi program is already on one of the paths MeowTerm checks, so nothing is copied."),
        .refuse => return overlay.alert(ns, "Something is already there", "A link or a folder exists at the install path. MeowTerm will not replace it. Remove or rename it yourself, then install again."),
        else => {},
    }
    const src = bundled.?;
    const size: u64 = if (fsutil.stat(src)) |s| @intCast(s.size) else 0;
    const j = gpa.create(Job) catch return;
    j.* = .{};
    @memcpy(j.src[0..src.len], src);
    j.src_len = @intCast(src.len);
    @memcpy(j.dst[0..dst.len], dst);
    j.dst_len = @intCast(dst.len);
    const mb = @as(f64, @floatFromInt(size)) / 1048576.0;
    const text = switch (plan) {
        .replace => std.fmt.bufPrint(&j.body, "A file is already at this path:\n{s}\n\nReplacing it overwrites that file with the {d:.1} MB copy that ships inside MeowTerm. Nothing else changes.", .{ dst, mb }),
        .create_folder => std.fmt.bufPrint(&j.body, "MeowTerm will copy the bundled program ({d:.1} MB) to this exact path:\n{s}\n\n~/.local/bin does not exist yet, so MeowTerm creates it. Nothing else is written. PATH is not changed.", .{ mb, dst }),
        else => std.fmt.bufPrint(&j.body, "MeowTerm will copy the bundled program ({d:.1} MB) to this exact path:\n{s}\n\nNothing else is written. PATH is not changed. If a file is already there, MeowTerm asks before replacing it.", .{ mb, dst }),
    } catch return gpa.destroy(j);
    const title: []const u8 = if (plan == .replace) "Replace claude-multi?" else "Install claude-multi?";
    const label: []const u8 = if (plan == .replace) "Replace" else "Install";
    // Replace: Cancel is the default (Return cancels). Install: the primary button is the default.
    if (plan == .replace) {
        overlay.dialog(ns, .{ .title = title, .body = text, .buttons = &.{ .{ .label = "Cancel", .role = .default }, .{ .label = label, .role = .danger } } }, j, installAnswered);
    } else {
        overlay.dialog(ns, .{ .title = title, .body = text, .buttons = &.{ .{ .label = "Cancel" }, .{ .label = label, .role = .default } } }, j, installAnswered);
    }
}

fn installAnswered(ctx: ?*anyopaque, button: usize, _: []const u8) void {
    const j: *Job = @ptrCast(@alignCast(ctx.?));
    if (button != 1) return gpa.destroy(j);
    const t = std.Thread.spawn(.{}, installWorker, .{j}) catch return gpa.destroy(j);
    t.detach();
}

/// The marker that says MeowTerm made this copy: `plugins/claude-multi.copy` in the support folder holds the install path.
/// Remove copy deletes the file only while the marker names it, so a program you put there yourself is never removed.
fn markerPath(buf: []u8) ?[:0]const u8 {
    var sb: [600]u8 = undefined;
    const dir = paths.supportDir(&sb) orelse return null;
    return fsutil.pathZ(buf, "{s}/plugins/claude-multi.copy", .{dir});
}

fn installWorker(j: *Job) void {
    defer u.onMain(j, installDone);
    j.src[j.src_len] = 0;
    j.dst[j.dst_len] = 0;
    const src: [:0]const u8 = j.src[0..j.src_len :0];
    const dst: [:0]const u8 = j.dst[0..j.dst_len :0];
    const bytes = fsutil.readFile(gpa, src, 64 * 1024 * 1024) orelse return;
    defer gpa.free(bytes);
    paths.makeParents(dst);
    if (!fsutil.writeAtomic(dst, bytes)) return;
    j.ok = chmod(dst.ptr, 0o755) == 0;
    if (!j.ok) return;
    var mb: [700]u8 = undefined;
    if (markerPath(&mb)) |m| {
        paths.makeParents(m);
        _ = paths.writeAll(m, dst);
    }
}

fn installDone(ctx: ?*anyopaque) callconv(.c) void {
    const j: *Job = @ptrCast(@alignCast(ctx.?));
    defer gpa.destroy(j);
    applog.info("accounts", "claude-multi install: {s}", .{if (j.ok) "done" else "failed"});
    if (j.ok) manager.rediscoverLogins(true);
    if (!j.ok) if (wnd.current()) |w| overlay.alert(w.ns, "Could not install claude-multi", "The file could not be written. Nothing was changed.");
    @import("settings.zig").accountsChanged();
}

// Remove copy: only the file MeowTerm copied (see `markerPath`).

/// The installed file is the copy MeowTerm made: the marker exists and names the install path, and the file is a regular file.
pub fn copyRemovable() bool {
    var mb: [700]u8 = undefined;
    var db: [700]u8 = undefined;
    const m = markerPath(&mb) orelse return false;
    const dst_s = plugins.installPath(&db, fsutil.home(), "claude-multi") orelse return false;
    db[dst_s.len] = 0;
    const dst: [:0]const u8 = db[0..dst_s.len :0];
    if (targetOf(dst) != .file) return false;
    const text = paths.readAll(gpa, m) orelse return false;
    defer gpa.free(text);
    return std.mem.eql(u8, std.mem.trim(u8, text, " \n"), dst_s);
}

pub fn removeCopy(ns: objc.Object) void {
    if (!copyRemovable()) return overlay.alert(ns, "Nothing to remove", "MeowTerm did not copy claude-multi here, so it leaves the file alone.");
    overlay.confirm(ns, "Remove the claude-multi copy?", "MeowTerm deletes only the program it copied to ~/.local/bin/claude-multi. Your accounts and their data stay.", "Remove copy", true, null, removeCopyYes, null);
}

fn removeCopyYes(_: ?*anyopaque) void {
    const t = std.Thread.spawn(.{}, removeCopyWorker, .{}) catch return;
    t.detach();
}

fn removeCopyWorker() void {
    defer u.onMain(null, removeCopyDone);
    if (!copyRemovable()) return;
    var db: [700]u8 = undefined;
    var mb: [700]u8 = undefined;
    const dst_s = plugins.installPath(&db, fsutil.home(), "claude-multi") orelse return;
    db[dst_s.len] = 0;
    _ = unlink(@ptrCast(db[0..dst_s.len :0].ptr));
    if (markerPath(&mb)) |m| _ = unlink(m.ptr);
}

fn removeCopyDone(_: ?*anyopaque) callconv(.c) void {
    applog.info("accounts", "claude-multi copy removed", .{});
    manager.rediscoverLogins(true);
    @import("settings.zig").accountsChanged();
}

// Add and sign in: a tab runs claude-multi; the user does the rest in the terminal.

pub fn add(ns: objc.Object) void {
    overlay.prompt(ns, "Add a Claude account", "A name for it: letters, digits, - and _. A new tab runs claude-multi new NAME; type /login there to sign in.", "", null, addNamed);
}

fn addNamed(_: ?*anyopaque, text: ?[]const u8) void {
    const name = std.mem.trim(u8, text orelse return, " ");
    const w = wnd.current() orelse return;
    if (!multi.validName(name)) return overlay.alert(w.ns, "Not a valid name", "Use 1 to 24 letters, digits, - or _, not starting with -.");
    if (!manager.openAccountTab(w, name, true, true)) overlay.alert(w.ns, "claude-multi is not installed", "Install it first from the claude-multi card.");
}

/// A tab running `claude-multi NAME`; with `sign_in` the account's state is read again until it is signed in.
pub fn open(name: []const u8, sign_in: bool) void {
    const w = wnd.current() orelse return;
    if (!manager.openAccountTab(w, name, sign_in, false)) overlay.alert(w.ns, "claude-multi is not installed", "Install it first from the claude-multi card.");
}

// Remove: typed confirm, then claude-multi remove NAME with the name on its standard input (its own retype prompt).

const Rm = struct { name: [24]u8 = undefined, name_len: u8 = 0, bin: [300]u8 = undefined, bin_len: u16 = 0 };

pub fn remove(ns: objc.Object, name: []const u8) void {
    if (!multi.validName(name)) return;
    const r = gpa.create(Rm) catch return;
    r.* = .{};
    @memcpy(r.name[0..name.len], name);
    r.name_len = @intCast(name.len);
    const bin = manager.multiBin() orelse return gpa.destroy(r);
    @memcpy(r.bin[0..bin.len], bin);
    r.bin_len = @intCast(bin.len);
    var body: [400]u8 = undefined;
    const text = std.fmt.bufPrint(&body, "This runs claude-multi remove {s}. It deletes that account's folder, including its sign-in and its history files. Type the name to confirm.", .{name}) catch return gpa.destroy(r);
    overlay.dialog(ns, .{ .title = "Remove this account?", .body = text, .input = "", .placeholder = name, .buttons = &.{ .{ .label = "Cancel" }, .{ .label = "Remove", .role = .danger } } }, r, removeAnswered);
}

fn removeAnswered(ctx: ?*anyopaque, button: usize, typed: []const u8) void {
    const r: *Rm = @ptrCast(@alignCast(ctx.?));
    const name = r.name[0..r.name_len];
    if (button != 1 or !std.mem.eql(u8, std.mem.trim(u8, typed, " "), name)) return gpa.destroy(r);
    const t = std.Thread.spawn(.{}, removeWorker, .{r}) catch return gpa.destroy(r);
    t.detach();
}

fn removeWorker(r: *Rm) void {
    defer u.onMain(r, removeDone);
    const bin = r.bin[0..r.bin_len];
    var q: std.ArrayList(u8) = .empty;
    defer q.deinit(gpa);
    control.quote(&q, gpa, bin) catch return;
    const cmd = std.fmt.allocPrintSentinel(gpa, "printf '%s\\n' {s} | perl -e 'alarm 20; exec @ARGV' {s} remove {s} 2>&1", .{ r.name[0..r.name_len], q.items, r.name[0..r.name_len] }, 0) catch return;
    defer gpa.free(cmd);
    if (fsutil.runShell(gpa, cmd, 16 * 1024)) |out| gpa.free(out);
}

fn removeDone(ctx: ?*anyopaque) callconv(.c) void {
    const r: *Rm = @ptrCast(@alignCast(ctx.?));
    gpa.destroy(r);
    applog.info("accounts", "claude-multi remove: asked, listing again", .{});
    manager.rediscoverLogins(true);
}

// The row menu

var menu_name: [24]u8 = undefined;
var menu_len: u8 = 0;
const T_OPEN = 1;
const T_SIGNIN = 2;
const T_REMOVE = 3;
var menu_ns: ?objc.Object = null;

pub fn rowMenu(ns: objc.Object, view: objc.Object, p: u.Point, name: []const u8) void {
    if (name.len > menu_name.len) return;
    @memcpy(menu_name[0..name.len], name);
    menu_len = @intCast(name.len);
    menu_ns = ns;
    const items = [_]overlay.Item{
        .{ .title = "Open a tab on this account", .tag = T_OPEN },
        .{ .title = "Sign in (opens a tab, then type /login)", .tag = T_SIGNIN },
        .{ .rule = true },
        .{ .title = "Remove\u{2026}", .tag = T_REMOVE, .destructive = true },
    };
    overlay.showMenu(ns, view, p, &items, null, rowPicked);
}

fn rowPicked(_: ?*anyopaque, tag: i64) void {
    const name = menu_name[0..menu_len];
    switch (tag) {
        T_OPEN => open(name, false),
        T_SIGNIN => open(name, true),
        T_REMOVE => if (menu_ns) |ns| remove(ns, name),
        else => {},
    }
}
