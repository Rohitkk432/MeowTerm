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

const Job = struct { src: [700]u8 = undefined, src_len: u16 = 0, dst: [700]u8 = undefined, dst_len: u16 = 0, ok: bool = false };

/// Asks first. The question names the file that is written and everything that is not.
pub fn install(ns: objc.Object) void {
    var sb: [700]u8 = undefined;
    var db: [700]u8 = undefined;
    const src = bundledPath(&sb) orelse return overlay.alert(ns, "claude-multi is not in this build", "This copy of MeowTerm was built without the claude-multi binary, so there is nothing to install.");
    const dst = destPath(&db) orelse return;
    // writeAtomic would replace any file or link here; the card promises one new file, so an existing path stops the install.
    var lst: std.c.Stat = undefined;
    if (lstat(dst.ptr, &lst) == 0) return overlay.alert(ns, "A file is already there", "Something already exists at ~/.local/bin/claude-multi (a file or a link). MeowTerm will not replace it. Remove or rename it yourself, then install again.");
    const size: u64 = if (fsutil.stat(src)) |s| @intCast(s.size) else 0;
    var body: [1100]u8 = undefined;
    const text = std.fmt.bufPrint(&body, "This writes one file:\n{s}\n\nIt is a copy of the {d:.1} MB claude-multi program inside MeowTerm, marked executable (mode 755). ~/.local/bin is created when it is missing.\n\nNothing else changes: no PATH or shell file edit, no account folder, no sign-in.", .{ dst, @as(f64, @floatFromInt(size)) / 1048576.0 }) catch return;
    const j = gpa.create(Job) catch return;
    j.* = .{};
    @memcpy(j.src[0..src.len], src);
    j.src_len = @intCast(src.len);
    @memcpy(j.dst[0..dst.len], dst);
    j.dst_len = @intCast(dst.len);
    overlay.dialog(ns, .{ .title = "Install claude-multi?", .body = text, .buttons = &.{ .{ .label = "Cancel" }, .{ .label = "Install", .role = .default } } }, j, installAnswered);
}

fn installAnswered(ctx: ?*anyopaque, button: usize, _: []const u8) void {
    const j: *Job = @ptrCast(@alignCast(ctx.?));
    if (button != 1) return gpa.destroy(j);
    const t = std.Thread.spawn(.{}, installWorker, .{j}) catch return gpa.destroy(j);
    t.detach();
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
}

fn installDone(ctx: ?*anyopaque) callconv(.c) void {
    const j: *Job = @ptrCast(@alignCast(ctx.?));
    defer gpa.destroy(j);
    applog.info("accounts", "claude-multi install: {s}", .{if (j.ok) "done" else "failed"});
    if (j.ok) manager.rediscoverLogins(true);
    if (!j.ok) if (wnd.current()) |w| overlay.alert(w.ns, "Could not install claude-multi", "The file could not be written. Nothing was changed.");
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
