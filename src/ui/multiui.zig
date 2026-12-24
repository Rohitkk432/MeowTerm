//! The claude-multi flows behind Settings > Plugins (see agent/multi.zig): install the bundled copy after a question that says
//! exactly what is written, update or remove that copy, add a login (a tab runs `claude-multi new NAME`), sign in (a tab runs
//! `claude-multi NAME`; the user types /login), and remove one after typing its name. MeowTerm never creates or deletes a
//! login's folder itself; it only runs claude-multi for the user, on a click, and never reads a token.
//! Allocations: `Job` and `Rm` are freed on every path. The sign-in card is the only view made here (`placeCard`).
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
const ws = @import("../model/workspace.zig");
const look = @import("look.zig");
const draw = @import("draw.zig");
const tiles = @import("tiles.zig");
const setctl = @import("setctl.zig");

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
        .not_included => return overlay.alert(ns, "Not included in this build", "This copy of MeowTerm carries no claude-multi, so there is nothing to install."),
        .already_installed => return overlay.alert(ns, "claude-multi is already installed", "MeowTerm found it, so nothing is copied."),
        .refuse => return overlay.alert(ns, "Something is already there", "~/.local/bin/claude-multi is a link or a folder, and MeowTerm never replaces those. Move it away, then install again."),
        else => {},
    }
    const j = jobOf(bundled.?, dst) orelse return;
    var mb: [24]u8 = undefined;
    const size = sizeText(&mb);
    if (plan == .replace) {
        const text = std.fmt.bufPrint(&j.body, "A file is already at ~/.local/bin/claude-multi. It is overwritten with the program that comes with MeowTerm ({s}). Nothing else changes.", .{size}) catch return gpa.destroy(j);
        // Return cancels: the file is not MeowTerm's.
        return overlay.dialog(ns, .{ .title = "Replace claude-multi?", .body = text, .buttons = &.{ .{ .label = "Cancel" }, .{ .label = "Replace", .role = .danger } } }, j, installAnswered);
    }
    const folder = if (plan == .create_folder) " The folder ~/.local/bin is made, since it does not exist yet." else "";
    const text = std.fmt.bufPrint(&j.body, "MeowTerm copies one program ({s}) to:\n~/.local/bin/claude-multi\n\nNothing else is written, and PATH is not changed.{s} If a file is already there, MeowTerm asks first.", .{ size, folder }) catch return gpa.destroy(j);
    overlay.dialog(ns, .{ .title = "Install claude-multi?", .body = text, .buttons = &.{ .{ .label = "Cancel" }, .{ .label = "Install", .role = .default } } }, j, installAnswered);
}

fn jobOf(src: []const u8, dst: []const u8) ?*Job {
    const j = gpa.create(Job) catch return null;
    j.* = .{};
    @memcpy(j.src[0..src.len], src);
    j.src_len = @intCast(src.len);
    @memcpy(j.dst[0..dst.len], dst);
    j.dst_len = @intCast(dst.len);
    return j;
}

/// "6.6 MB": the size of the program in the app; "" when this build has none.
pub fn sizeText(buf: []u8) []const u8 {
    var sb: [700]u8 = undefined;
    const st = fsutil.stat(bundledPath(&sb) orelse return "") orelse return "";
    return std.fmt.bufPrint(buf, "{d:.1} MB", .{@as(f64, @floatFromInt(st.size)) / 1048576.0}) catch "";
}

/// The last copy could not be written; the page says so until the next try.
pub var failed = false;

/// The copy MeowTerm made is not the one in this app: a newer MeowTerm brought another. Reads both files only when their
/// sizes are the same, and remembers the answer until something is copied or removed.
var stale: ?bool = null;

pub fn updateWaits() bool {
    if (!copyRemovable()) return false;
    if (stale) |s| return s;
    var sb: [700]u8 = undefined;
    var db: [700]u8 = undefined;
    if (bundledPath(&sb) == null) return false;
    stale = !sameAsBundled(destPath(&db) orelse return false);
    return stale.?;
}

fn sameAsBundled(dst: [:0]const u8) bool {
    var sb: [700]u8 = undefined;
    const src = bundledPath(&sb) orelse return false;
    const a = fsutil.stat(src) orelse return false;
    const b = fsutil.stat(dst) orelse return false;
    if (a.size != b.size) return false;
    const x = fsutil.readFile(gpa, src, 64 * 1024 * 1024) orelse return false;
    defer gpa.free(x);
    const y = fsutil.readFile(gpa, dst, 64 * 1024 * 1024) orelse return false;
    defer gpa.free(y);
    return std.mem.eql(u8, x, y);
}

/// Replaces MeowTerm's own copy with the one in this app. No question: the button says it, and nothing else is written.
pub fn update() void {
    var sb: [700]u8 = undefined;
    var db: [700]u8 = undefined;
    if (!copyRemovable()) return;
    installAnswered(jobOf(bundledPath(&sb) orelse return, destPath(&db) orelse return) orelse return, 1, "");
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
        const st = fsutil.stat(dst) orelse return;
        var nb: [800]u8 = undefined;
        if (plugins.copyNote(&nb, dst, @intCast(st.size), @intCast(st.mtime))) |note| _ = paths.writeAll(m, note);
    }
}

fn installDone(ctx: ?*anyopaque) callconv(.c) void {
    const j: *Job = @ptrCast(@alignCast(ctx.?));
    defer gpa.destroy(j);
    applog.info("accounts", "claude-multi install: {s}", .{if (j.ok) "done" else "failed"});
    failed = !j.ok;
    stale = null;
    if (j.ok) manager.rediscoverLogins(true);
    @import("settings.zig").accountsChanged();
}

// Remove copy: only the file MeowTerm copied (see `markerPath`).

/// The installed file is the copy MeowTerm made: the marker names the install path and the file
/// is the one that was written (`plugins.isCopy`).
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
    const st = fsutil.stat(dst) orelse return false;
    if (plugins.isCopy(text, dst_s, @intCast(st.size), @intCast(st.mtime))) return true;
    // The note of 0.8 names only the path: that file is ours when it is the program this app carries.
    if (!std.mem.eql(u8, std.mem.trim(u8, text, " \n"), dst_s) or !sameAsBundled(dst)) return false;
    var nb: [800]u8 = undefined;
    if (plugins.copyNote(&nb, dst_s, @intCast(st.size), @intCast(st.mtime))) |note| _ = paths.writeAll(m, note);
    return true;
}

pub fn removeCopy(ns: objc.Object) void {
    if (!copyRemovable()) return overlay.alert(ns, "Nothing to remove", "MeowTerm did not copy claude-multi here, so it leaves the file alone.");
    overlay.confirm(ns, "Remove the claude-multi program?", "Only the file MeowTerm copied is deleted. Your logins and their chats stay. You can install it again.", "Remove program", true, null, removeCopyYes, null);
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
    stale = null;
    manager.rediscoverLogins(true);
    @import("settings.zig").accountsChanged();
}

// Add and sign in: a tab runs claude-multi; the user does the rest in the terminal.

pub fn add(ns: objc.Object) void {
    overlay.dialog(ns, .{
        .title = "Add a Claude login",
        .body = "A short name, so you can tell them apart. A tab then opens where you sign in.",
        .input = "",
        .placeholder = "work",
        .check = nameProblem,
        .buttons = &.{ .{ .label = "Cancel" }, .{ .label = "Open sign-in tab", .role = .default } },
    }, null, addNamed);
}

/// Why `text` cannot name a new login, "" when it can.
fn nameProblem(_: ?*anyopaque, text: []const u8) []const u8 {
    var names: [multi.max_accounts][]const u8 = undefined;
    const list = manager.multiAccounts();
    const n = @min(list.len, names.len);
    for (list[0..n], 0..) |*a, i| names[i] = a.nameText();
    return multi.nameProblem(text, names[0..n]);
}

fn addNamed(_: ?*anyopaque, button: usize, text: []const u8) void {
    if (button == 1) run(std.mem.trim(u8, text, " "), true, true);
}

/// A tab running `claude-multi NAME`; with `sign_in` the login is watched until it is signed in.
pub fn open(name: []const u8, sign_in: bool) void {
    run(name, sign_in, false);
}

fn run(name: []const u8, sign_in: bool, create: bool) void {
    const settings = @import("settings.zig");
    const w = wnd.current() orelse {
        if (settings.windowObj()) |ns| overlay.alert(ns, "No terminal window", "Open a terminal window first; the tab opens in it.");
        return;
    };
    if (!manager.openAccountTab(w, name, sign_in, create)) return overlay.alert(settings.windowObj() orelse w.ns, "claude-multi was not found", "Install it on the Plugins page first.");
    w.ns.msgSend(void, "makeKeyAndOrderFront:", .{@as(?*anyopaque, null)});
    if (sign_in) startWait(w, name);
}

// Signing in: which tab waits for which login, and the card over that tab.

const Wait = struct { name: [24]u8 = undefined, len: u8 = 0, uid: u64, tab: ws.Id, since: i64, card: ?objc.Object = null, pressed: bool = false, was_in: bool = false };
var waits: [4]?Wait = @splat(null);
var wait_armed = false;
/// After ten minutes nobody is signing in any more.
const wait_secs = 600;

fn startWait(w: *wnd.Win, name: []const u8) void {
    if (name.len > 24) return;
    endWait(name);
    var wt = Wait{ .uid = w.uid, .tab = w.model.active, .since = fsutil.now(), .len = @intCast(name.len), .was_in = signedIn(name) };
    @memcpy(wt.name[0..name.len], name);
    const at = for (&waits, 0..) |*s, i| {
        if (s.* == null) break i;
    } else 0;
    drop(&waits[at]);
    waits[at] = wt;
    placeCard(&waits[at].?);
    armWait();
    settingsChanged();
}

fn settingsChanged() void {
    @import("settings.zig").accountsChanged();
}

fn drop(slot: *?Wait) void {
    if (slot.*) |*wt| removeCard(wt);
    slot.* = null;
}

fn endWait(name: []const u8) void {
    for (&waits) |*s| if (s.*) |*wt| if (std.mem.eql(u8, wt.name[0..wt.len], name)) drop(s);
}

fn waitOf(name: []const u8) ?*Wait {
    for (&waits) |*s| if (s.*) |*wt| if (std.mem.eql(u8, wt.name[0..wt.len], name)) return wt;
    return null;
}

/// A tab is open where the user signs in to `name`.
pub fn waitingFor(name: []const u8) bool {
    return waitOf(name) != null;
}

/// The names that wait and that claude-multi does not list yet.
pub fn waitingNew(i: usize) ?[]const u8 {
    var n: usize = 0;
    for (&waits) |*s| if (s.*) |*wt| {
        const listed = for (manager.multiAccounts()) |*a| {
            if (std.mem.eql(u8, a.nameText(), wt.name[0..wt.len])) break true;
        } else false;
        if (listed) continue;
        if (n == i) return wt.name[0..wt.len];
        n += 1;
    };
    return null;
}

pub fn showWaiting(name: []const u8) void {
    const wt = waitOf(name) orelse return;
    const w = wnd.byUid(wt.uid) orelse return;
    @import("commands.zig").selectTab(w, wt.tab);
    w.ns.msgSend(void, "makeKeyAndOrderFront:", .{@as(?*anyopaque, null)});
}

fn armWait() void {
    if (wait_armed) return;
    wait_armed = true;
    u.onMainAfter(1000, null, waitTick);
}

/// Once a second while somebody signs in: the card shows over its own tab only, and goes when the login is ready, the tab is
/// closed or nobody finished. The sign-in state itself is read by the manager.
fn waitTick(_: ?*anyopaque) callconv(.c) void {
    wait_armed = false;
    var left = false;
    for (&waits) |*s| if (s.*) |*wt| {
        const w = wnd.byUid(wt.uid);
        const gone = w == null or w.?.model.tab(wt.tab) == null or fsutil.now() - wt.since > wait_secs;
        // Signing in again to a login that still works: only the person knows when it is done.
        if (gone or (signedIn(wt.name[0..wt.len]) and (!wt.was_in or wt.pressed))) {
            drop(s);
            settingsChanged();
            continue;
        }
        left = true;
        if (wt.card) |c| c.msgSend(void, "setHidden:", .{w.?.model.active != wt.tab});
    };
    if (left) armWait();
}

fn signedIn(name: []const u8) bool {
    for (manager.multiAccounts()) |*a| if (std.mem.eql(u8, a.nameText(), name)) {
        const slot = manager.loginOfDir(a.dirText());
        return slot != 0 and manager.authOfSlot(.{ .p = .claude, .a = slot }).status == .signed_in;
    };
    return false;
}

const card_w: f64 = 330;
const card_h: f64 = 100;
var card_class: ?objc.Class = null;

fn cardFlipped(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn cardDraw(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const v = u.obj(self);
    const p = wnd.palette;
    const r = v.getProperty(u.Rect, "bounds");
    draw.fillRound(r, look.popup.cardR(), p.surface_raised, 1);
    draw.strokeRound(r, look.popup.cardR(), p.text, look.popup.edge(), look.stroke.hairline);
    tiles.agent(.claude, 30, 30, 28, true);
    for (&waits) |*s| if (s.*) |*wt| if (wt.card) |c| if (c.value == v.value) {
        var b: [64]u8 = undefined;
        draw.textMid(std.fmt.bufPrint(&b, "Sign in to \u{201c}{s}\u{201d}", .{wt.name[0..wt.len]}) catch "Sign in", 56, 22, r.w - 70, look.font.body, p.text, .semibold);
        draw.textMid(if (wt.pressed) "Checking\u{2026} This card closes by itself." else "Type /login, then follow your browser.", 56, 40, r.w - 70, look.font.label, p.secondary, .regular);
    };
}

/// A card at the top right of the tab's window, over the terminal, which stays free for typing.
fn placeCard(wt: *Wait) void {
    const w = wnd.byUid(wt.uid) orelse return;
    if (card_class == null) card_class = u.defineClass("NSView", "MTSignInCard", null, .{ .{ "isFlipped", cardFlipped }, .{ "drawRect:", cardDraw } }, null);
    const s = look.scale;
    const b = w.root.getProperty(u.Rect, "bounds");
    const top = look.z(look.title_row.h) + 14 + (if (@import("../ghostty/runtime.zig").settings.vertical_tabs) 0 else look.z(look.tab.top_joined_h));
    const v = card_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = b.w - card_w * s - 18, .y = b.h - top - card_h * s, .w = card_w * s, .h = card_h * s }});
    v.msgSend(void, "setBounds:", .{u.Rect{ .x = 0, .y = 0, .w = card_w, .h = card_h }});
    v.msgSend(void, "setAutoresizingMask:", .{@as(u64, 1 | 8)}); // it keeps its distance from the right and top edges
    const bw = setctl.buttonWidth("I\u{2019}m signed in");
    v.msgSend(void, "addSubview:", .{setctl.button(.{ .x = 56, .y = 58, .w = bw, .h = 28 }, "", "I\u{2019}m signed in", .primary, null, cbSigned).value});
    v.msgSend(void, "addSubview:", .{setctl.button(.{ .x = 56 + bw + 8, .y = 58, .w = setctl.buttonWidth("Hide"), .h = 28 }, "Hide this card", "Hide", .normal, null, cbHideCard).value});
    w.root.msgSend(void, "addSubview:", .{v.value});
    v.msgSend(void, "release", .{}); // the root keeps its own reference
    wt.card = v;
}

fn removeCard(wt: *Wait) void {
    const c = wt.card orelse return;
    wt.card = null;
    if (wnd.byUid(wt.uid) == null) return; // the window took its views with it
    // It can go inside its own button's click: keep it until the event is done.
    c.msgSend(void, "retain", .{});
    c.msgSend(void, "removeFromSuperview", .{});
    c.msgSend(void, "autorelease", .{});
}

/// The card of the tab in front.
fn frontWait() ?*Wait {
    const w = wnd.current() orelse return null;
    for (&waits) |*s| if (s.*) |*wt| if (wt.uid == w.uid and wt.tab == w.model.active) return wt;
    return null;
}

fn cbSigned(_: ?*anyopaque, _: f64, _: bool) void {
    const wt = frontWait() orelse return;
    wt.pressed = true;
    if (wt.card) |c| c.msgSend(void, "setNeedsDisplay:", .{true});
    manager.rediscoverLogins(true);
}

fn cbHideCard(_: ?*anyopaque, _: f64, _: bool) void {
    removeCard(frontWait() orelse return);
}

// Remove: typed confirm, then claude-multi remove NAME with the name on its standard input (its own retype prompt).

const Rm = struct { name: [24]u8 = undefined, name_len: u8 = 0, bin: [300]u8 = undefined, bin_len: u16 = 0, dir: [256]u8 = undefined, dir_len: u16 = 0 };

pub fn remove(ns: objc.Object, name: []const u8) void {
    if (!multi.validName(name)) return;
    const r = gpa.create(Rm) catch return;
    r.* = .{};
    @memcpy(r.name[0..name.len], name);
    r.name_len = @intCast(name.len);
    const bin = manager.multiBin() orelse return gpa.destroy(r);
    @memcpy(r.bin[0..bin.len], bin);
    r.bin_len = @intCast(bin.len);
    for (manager.multiAccounts()) |*a| if (std.mem.eql(u8, a.nameText(), name) and a.dirText().len <= r.dir.len) {
        r.dir_len = @intCast(a.dirText().len);
        @memcpy(r.dir[0..r.dir_len], a.dirText());
    };
    var title: [64]u8 = undefined;
    var body: [300]u8 = undefined;
    const text = std.fmt.bufPrint(&body, "This signs {s} out and deletes its folder from this Mac. It cannot be undone. Chats it shares with your own login stay. Type {s} to confirm.", .{ name, name }) catch return gpa.destroy(r);
    overlay.dialog(ns, .{
        .title = std.fmt.bufPrint(&title, "Remove \u{201c}{s}\u{201d}?", .{name}) catch "Remove this login?",
        .body = text,
        .input = "",
        .placeholder = name,
        .check = notTyped,
        .buttons = &.{ .{ .label = "Cancel" }, .{ .label = "Remove login", .role = .danger } },
    }, r, removeAnswered);
}

fn notTyped(ctx: ?*anyopaque, typed: []const u8) []const u8 {
    const r: *Rm = @ptrCast(@alignCast(ctx.?));
    return if (std.mem.eql(u8, std.mem.trim(u8, typed, " "), r.name[0..r.name_len])) "" else "Type the name of the login exactly.";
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
    endWait(r.name[0..r.name_len]);
    var pb: [300]u8 = undefined;
    const left = r.dir_len > 0 and if (fsutil.pathZ(&pb, "{s}", .{r.dir[0..r.dir_len]})) |d| fsutil.exists(d) else false;
    if (left) if (@import("settings.zig").windowObj()) |ns| overlay.alert(ns, "The login was not removed", "claude-multi could not delete its folder. Close the tabs that use it, then try again.");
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

/// The menu of a login's row, under `rect` of `view`.
pub fn rowMenu(ns: objc.Object, view: objc.Object, rect: u.Rect, name: []const u8) void {
    if (name.len > menu_name.len) return;
    @memcpy(menu_name[0..name.len], name);
    menu_len = @intCast(name.len);
    menu_ns = ns;
    const items = [_]overlay.Item{
        .{ .title = "Open a tab", .tag = T_OPEN, .glyph = "plus" },
        .{ .title = "Sign in again", .tag = T_SIGNIN, .glyph = "arrow.clockwise" },
        .{ .rule = true },
        .{ .title = "Remove login\u{2026}", .glyph = "trash", .tag = T_REMOVE, .destructive = true },
    };
    overlay.showMenuBelow(ns, view, rect, true, &items, null, rowPicked);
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
