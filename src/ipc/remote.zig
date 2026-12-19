//! The app's side of the phone remote: it gives the server core (remote_core.zig) the real windows, agents and Settings, and
//! re-exports what the rest of the app calls. Off by default; `sync` starts or stops the server from the settings.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const core = @import("remote_core.zig");
const types = @import("remote_types.zig");
const view = @import("remote_view.zig");
const proto = @import("protocol.zig");
const runtime = @import("../ghostty/runtime.zig");
const agents = @import("../agent/manager.zig");
const config = @import("../app/config.zig");

pub const Snapshot = core.Snapshot;
pub const DeviceView = core.DeviceView;
pub const Pair = core.Pair;
pub const Bang = core.Bang;
pub const BangState = core.BangState;
pub fn snapshot() Snapshot {
    ensureInit();
    return core.snapshot();
}

pub fn deviceList(out: []DeviceView) usize {
    ensureInit();
    return core.deviceList(out);
}

pub const welcomeSeen = core.welcomeSeen;
pub const revokeDevice = core.revokeDevice;
pub const setDeviceInput = core.setDeviceInput;
pub const toggleDeviceInput = core.toggleDeviceInput;
pub const nextWaiting = core.nextWaiting;
pub const killSwitch = core.killSwitch;
pub const issuePairing = core.issuePairing;
pub const pairingCancel = core.pairingCancel;
pub const qrOf = core.qrOf;
pub const serveCommand = core.serveCommand;
pub const refreshTailscale = core.refreshTailscale;
pub const tsAction = core.tsAction;
pub const TsAction = core.TsAction;
pub const tsCancel = core.tsCancel;
pub const tsShutdown = core.tsShutdown;
pub const tsClearServe = core.tsClearServe;
pub const httpsPort = core.httpsPort;
pub fn chipNow() @TypeOf(core.chipNow()) {
    ensureInit();
    return core.chipNow();
}

pub fn chipLabelNow(buf: []u8) []const u8 {
    ensureInit();
    return core.chipLabelNow(buf);
}
pub const updateChip = core.updateChip;
pub const decide = core.decide;
pub const bangOf = core.bangOf;
pub const defaultPort = core.defaultPort;

var inited = false;

fn cfg() *const config.Config {
    return &runtime.settings;
}

fn onMain(ctx: ?*anyopaque, work: *const fn (?*anyopaque) callconv(.c) void) void {
    u.onMain(ctx, work);
}

fn onMainAfter(ms: u64, ctx: ?*anyopaque, work: *const fn (?*anyopaque) callconv(.c) void) void {
    u.onMainAfter(ms, ctx, work);
}

fn log(msg: []const u8) void {
    u.log("remote: {s}", .{msg});
}

fn setOutputHook(hook: ?*const fn () void) void {
    runtime.setOutputHook(hook);
}

fn commit(key: []const u8, value: []const u8) void {
    @import("../ui/settings.zig").commit(key, value);
}

fn askBang(id: u32) void {
    @import("../ui/remoteui.zig").askBang(id);
}

fn uiChanged() void {
    const ui = @import("../ui/remoteui.zig");
    ui.changed();
    ui.bangChanged();
}

/// A new tab in the window the Mac's commands act on: a shell, or the agent started in it (the same call as `meow agent start`).
fn newSession(agent: types.Agent, cwd: []const u8) bool {
    const window = @import("../ui/window.zig");
    const w = window.current() orelse return false;
    switch (agent) {
        .shell => {
            _ = w.model.newTab(.{ .cwd = cwd, .focus = true, .where = .end }) catch return false;
            window.changed(w);
        },
        .claude => _ = agents.startInNewTab(w, .claude, cwd, null) catch return false,
        .codex => _ = agents.startInNewTab(w, .codex, cwd, null) catch return false,
        .kiro => _ = agents.startInNewTab(w, .kiro, cwd, null) catch return false,
    }
    return true;
}

/// The Mac's recent folders (state.json), newest first, as JSON strings.
fn foldersJson(a: std.mem.Allocator, o: *proto.Out) void {
    const recents = @import("../model/recents.zig");
    o.raw("[") catch return;
    var db: [600]u8 = undefined;
    var pb: [700]u8 = undefined;
    const dir = paths.supportDir(&db) orelse return o.raw("]") catch {};
    const p = std.fmt.bufPrintSentinel(&pb, "{s}/state.json", .{dir}, 0) catch return o.raw("]") catch {};
    const text = paths.readAll(std.heap.page_allocator, p);
    defer if (text) |t| std.heap.page_allocator.free(t);
    for (recents.list(a, text orelse ""), 0..) |f, i| {
        if (i > 0) o.raw(",") catch return;
        o.str(f) catch return;
    }
    o.raw("]") catch {};
}

/// The accounts screen: the logins MeowTerm knows (masked emails only) and which Claude tab runs under which.
fn accountsJson(a: std.mem.Allocator, o: *proto.Out) void {
    o.raw("{\"accounts\":[") catch return;
    const tg = agents.accountTargets();
    const multi_list = agents.multiAccounts();
    for (tg, 0..) |t, i| {
        if (i > 0) o.raw(",") catch return;
        o.raw("{\"name\":") catch return;
        o.str(t.nameText()) catch return;
        o.raw(",\"borrowed\":") catch return;
        o.boolean(t.multi) catch return;
        var email: []const u8 = "";
        var signed: ?bool = null;
        for (multi_list) |m| if (std.mem.eql(u8, m.nameText(), t.nameText())) {
            email = m.emailText();
            signed = m.signed_in;
        };
        o.raw(",\"email\":") catch return;
        o.str(email) catch return;
        o.raw(",\"signed_in\":") catch return;
        if (signed) |s| o.boolean(s) catch return else o.raw("null") catch return;
        o.raw("}") catch return;
    }
    o.raw("],\"sessions\":[") catch return;
    const rows = view.collect(a, false);
    var first = true;
    for (rows) |*r| {
        if (r.agent != .claude) continue;
        if (!first) o.raw(",") catch return;
        first = false;
        var kb: [48]u8 = undefined;
        o.raw("{\"key\":") catch return;
        o.str(types.keyText(&kb, r.uid, r.tab)) catch return;
        o.raw(",\"title\":") catch return;
        o.str(r.titleText()) catch return;
        o.raw(",\"login\":") catch return;
        o.str(r.loginText()) catch return;
        o.raw("}") catch return;
    }
    var ab: [160]u8 = undefined;
    o.raw("],\"awake\":") catch return;
    o.str(agents.awakeLine(&ab)) catch return;
    o.raw("}") catch return;
}

fn ensureInit() void {
    if (inited) return;
    inited = true;
    core.init(.{
        .cfg = cfg,
        .test_mode = u.test_mode,
        .onMain = onMain,
        .onMainAfter = onMainAfter,
        .log = log,
        .setOutputHook = setOutputHook,
        .collect = view.collect,
        .rowFor = view.rowFor,
        .screenRaw = view.screenRaw,
        .typeInto = view.typeInto,
        .pressKey = view.pressKey,
        .wheel = view.wheel,
        .answerApproval = view.answerApproval,
        .accountsJson = accountsJson,
        .askBang = askBang,
        .uiChanged = uiChanged,
        .newSession = newSession,
        .foldersJson = foldersJson,
        .commit = commit,
    });
}

/// Brings the server in line with the settings. Called at launch and after every settings reload (main thread).
pub fn sync() void {
    ensureInit();
    core.sync();
}

// The Tailscale installer: download, signature check, open (spec 5.4 and 6, C6 to C8). The transfer is the shared download
// manager's (app/downloader.zig); the card reads its progress from there.

const downloader = @import("../app/downloader.zig");
const dlm = @import("../model/download.zig");
const rs = @import("../model/remote_setup.zig");
const ts = @import("remote_ts.zig");
const paths = @import("../app/paths.zig");
const fsutil = @import("../agent/fsutil.zig");
const objc = u.objc;

pub const pkg_url = "https://pkgs.tailscale.com/stable/Tailscale-latest-macos.pkg";
/// The package has no published hash for "latest", so its signature is the check: Tailscale's Team ID, as read on the real file.
const pkg_signer = "Developer ID Installer: Tailscale Inc. (W5364U7YZB)";
const pkg_signed = "signed by a developer certificate issued by Apple";
pub const app_path = "/Applications/Tailscale.app";

fn pkgPath(buf: []u8) ?[]const u8 {
    var db: [500]u8 = undefined;
    const dir = paths.supportDir(&db) orelse return null;
    return std.fmt.bufPrint(buf, "{s}/Updates/tailscale/Tailscale-latest-macos.pkg", .{dir}) catch null;
}

/// The download item of the installer, if one is in the manager (any state).
pub fn downloadItem() ?*const dlm.Item {
    for (downloader.mgr.items.items) |*it| if (it.owner == .tailscale) return it;
    return null;
}

pub fn startDownload() void {
    if (!cfg().remote_tailscale_run) return;
    if (downloadItem()) |it| {
        if (it.state.isLive()) return;
        downloader.dismiss(it.id);
    }
    var pb: [700]u8 = undefined;
    const dest = pkgPath(&pb) orelse return core.setDownload(.failed, "Could not find a place to save the installer.");
    downloader.handlers[@backingInt(dlm.Owner.tailscale)] = onTransfer;
    _ = downloader.enqueue(.{
        .owner = .tailscale,
        .name = "Tailscale",
        .url = pkg_url,
        .dest = dest,
        .expected_total = 0,
        .max_bytes = 100 * 1024 * 1024,
        .max_secs = 900,
    }) catch return core.setDownload(.failed, "Could not start the download.");
    core.setDownload(.running, "");
}

pub fn cancelDownload() void {
    if (downloadItem()) |it| downloader.cancel(it.id);
    core.setDownload(.none, "");
}

const Verify = struct { id: u32, ok: bool, path: [700]u8, len: usize };

fn onTransfer(it: *const dlm.Item) void {
    switch (it.state) {
        .failed => core.setDownload(.failed, it.err()),
        .cancelled => core.setDownload(.none, ""),
        .verifying => {
            const job = std.heap.c_allocator.create(Verify) catch return failVerify(it.id, "Out of memory.");
            job.* = .{ .id = it.id, .ok = false, .path = undefined, .len = @min(it.dest.len, 700) };
            @memcpy(job.path[0..job.len], it.dest[0..job.len]);
            const t = std.Thread.spawn(.{}, verifyWork, .{job}) catch {
                std.heap.c_allocator.destroy(job);
                return failVerify(it.id, "Could not check the installer.");
            };
            t.detach();
        },
        else => {},
    }
}

fn failVerify(id: u32, msg: []const u8) void {
    downloader.complete(id, false, msg);
    core.setDownload(.failed, msg);
}

/// Worker: `pkgutil --check-signature`. Reads only the file the manager wrote.
fn verifyWork(job: *Verify) void {
    var out: [8192]u8 = undefined;
    job.path[job.len] = 0;
    const r = ts.run("/usr/sbin/pkgutil", &.{ "--check-signature", job.path[0..job.len] }, false, true, 30_000, &out, null, null, null);
    job.ok = r.started and r.exit == 0 and std.mem.indexOf(u8, out[0..r.len], pkg_signer) != null and std.mem.indexOf(u8, out[0..r.len], pkg_signed) != null;
    u.onMain(job, verifyDone);
}

fn verifyDone(ctx: ?*anyopaque) callconv(.c) void {
    const job: *Verify = @ptrCast(@alignCast(ctx.?));
    defer std.heap.c_allocator.destroy(job);
    if (!job.ok) {
        var zb: [701]u8 = undefined;
        @memcpy(zb[0..job.len], job.path[0..job.len]);
        zb[job.len] = 0;
        _ = std.c.unlink(@ptrCast(&zb));
        return failVerify(job.id, "The installer failed its signature check. Download it in your browser.");
    }
    downloader.complete(job.id, true, "");
    core.setDownload(.installer_opened, "");
    openPath(job.path[0..job.len]);
}

/// Opens the installer again (it stays on disk), or downloads it when it is gone.
pub fn openInstaller() void {
    var pb: [700]u8 = undefined;
    const p = pkgPath(&pb) orelse return;
    var zb: [701]u8 = undefined;
    const z = std.fmt.bufPrintSentinel(&zb, "{s}", .{p}, 0) catch return;
    if (fsutil.exists(z)) {
        core.setDownload(.installer_opened, "");
        openPath(p);
    } else startDownload();
}

pub fn openPath(path: []const u8) void {
    const url = u.cls("NSURL").msgSend(objc.Object, "fileURLWithPath:", .{u.strn(path).value});
    _ = u.cls("NSWorkspace").msgSend(objc.Object, "sharedWorkspace", .{}).msgSend(bool, "openURL:", .{url.value});
}

pub fn openUrl(s: []const u8) bool {
    const url = u.cls("NSURL").msgSend(objc.Object, "URLWithString:", .{u.strn(s).value});
    if (url.value == null) return false;
    return u.cls("NSWorkspace").msgSend(objc.Object, "sharedWorkspace", .{}).msgSend(bool, "openURL:", .{url.value});
}

/// The Tailscale app itself (spec U1 to U3 fallbacks): opens it so the person can use its own window.
pub fn openTailscaleApp() void {
    openPath(app_path);
}

pub fn openPrivacy() void {
    if (!openUrl("x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension")) _ = openUrl("x-apple.systempreferences:com.apple.preference.security");
}

/// Only Tailscale's own sign-in page (spec 9): any other link is refused here as well as where it is read.
pub fn openSignIn(url: []const u8) void {
    if (rs.signInUrlOk(url)) _ = openUrl(url);
}

pub fn openAdmin(url: []const u8) void {
    const dns_admin = "https://login.tailscale.com/admin/dns";
    _ = openUrl(if (rs.adminUrlOk(url)) url else dns_admin);
}

pub fn openDownloadPage() void {
    if (!openUrl("https://tailscale.com/download/mac")) _ = openUrl("https://tailscale.com/download");
}
