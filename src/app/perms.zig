//! The macOS permissions MeowTerm really needs, and what the system says about each (Settings > Permissions).
//! Found by searching src, scripts/bundle.sh (Info.plist, no entitlements) and the code:
//!  - Notifications: UNUserNotificationCenter (app/notify.zig) for finished and waiting agents and terminal notifications.
//!  - Desktop, Documents, Downloads: the shells and agents in the tabs read and write there. macOS asks per folder the
//!    first time a program started by the app touches it.
//!  - Full Disk Access (optional): lets commands in a tab read data macOS protects (Mail, Safari, Messages).
//! Not listed on purpose: Accessibility, Automation, Microphone, Camera, Screen Recording, Local Network and a login item.
//! The code uses none of them (no AXIsProcessTrusted, no Apple events, no capture, no `tell application`; Stay Awake with
//! the lid closed asks for the administrator password through `osascript`, which is not a privacy permission), and
//! Info.plist has no usage text for them.
//! Status: notifications from `UNUserNotificationCenter` settings; Full Disk Access from opening a protected folder
//! (never prompts); folders from opening the folder for reading (names only, never a file, never a write). macOS has no
//! status call for folders, so the first probe of a folder is run only when the user presses its button, and the answer
//! is then re-read whenever this page opens or the app comes to the front.
const std = @import("std");
const u = @import("objc_util.zig");
const objc = u.objc;
const paths = @import("paths.zig");
const fsutil = @import("../agent/fsutil.zig");

pub const Kind = enum { notifications, desktop, documents, downloads, full_disk };
pub const all = [_]Kind{ .notifications, .desktop, .documents, .downloads, .full_disk };

pub const Status = enum {
    granted,
    not_granted,
    not_asked,
    unknown,

    pub fn text(self: Status) []const u8 {
        return switch (self) {
            .granted => "Granted",
            .not_granted => "Not granted",
            .not_asked => "Not asked yet",
            .unknown => "Unknown",
        };
    }
};

pub fn title(k: Kind) []const u8 {
    return switch (k) {
        .notifications => "Notifications",
        .desktop => "Desktop folder",
        .documents => "Documents folder",
        .downloads => "Downloads folder",
        .full_disk => "Full Disk Access",
    };
}

pub fn why(k: Kind) []const u8 {
    return switch (k) {
        .notifications => "Tells you when an agent finishes or needs you, and shows terminal notifications.",
        .desktop => "Shells and agents in your tabs work in folders on the Desktop.",
        .documents => "Shells and agents in your tabs work in folders in Documents.",
        .downloads => "Shells and agents in your tabs read and write files in Downloads.",
        .full_disk => "Optional. Lets commands in a tab read protected data such as Mail and Safari.",
    };
}

/// What to say when the status is unknown, or how it was found.
pub fn how(k: Kind) []const u8 {
    return switch (k) {
        .notifications => "Read from the system's notification settings.",
        .full_disk => "Read by opening a protected folder for listing. It never asks and never reads a file.",
        else => "macOS has no status call for folders. Read by opening the folder for listing; names only, nothing is read or written.",
    };
}

pub fn pane(k: Kind) [:0]const u8 {
    return switch (k) {
        .notifications => "x-apple.systempreferences:com.apple.Notifications-Settings.extension",
        .full_disk => "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles",
        else => "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders",
    };
}

// Notifications: asked of the system, answered on another thread.

const BlockDesc = extern struct { reserved: c_ulong = 0, size: c_ulong };
const SettingsFn = fn (*anyopaque, u.Id) callconv(.c) void;
const SettingsBlock = extern struct { isa: *const anyopaque, flags: c_int, reserved: c_int = 0, invoke: *const SettingsFn, desc: *const BlockDesc };
extern var _NSConcreteGlobalBlock: anyopaque;
const settings_desc: BlockDesc = .{ .size = @sizeOf(SettingsBlock) };
var settings_block: SettingsBlock = undefined;

/// -1 not asked, 0 denied, 1 allowed; -2 not known yet.
var notif_state = std.atomic.Value(i32).init(-2);
pub var on_change: ?*const fn () void = null;
/// A second listener: the Welcome card (ui/onboarding.zig), set while its window is open.
pub var on_change_welcome: ?*const fn () void = null;

fn changedCb(_: ?*anyopaque) callconv(.c) void {
    if (on_change) |f| f();
    if (on_change_welcome) |f| f();
}

/// The system answered the notification question (called by notify.zig on the main thread): read the status again.
pub fn notificationsAnswered() void {
    refreshNotifications();
}

fn gotSettings(_: *anyopaque, settings: u.Id) callconv(.c) void {
    // UNAuthorizationStatus: 0 not determined, 1 denied, 2 authorized, 3 provisional, 4 ephemeral.
    const st = u.obj(settings).msgSend(i64, "authorizationStatus", .{});
    // Post only a real change: an unchanged answer would rebuild the page for nothing.
    if (setNotif(st)) u.onMain(null, changedCb);
}

/// Stores the status; true when it differs from the one held.
fn setNotif(st: i64) bool {
    const new: i32 = switch (st) {
        0 => -1,
        1 => 0,
        else => 1,
    };
    return notif_state.swap(new, .acq_rel) != new;
}

pub fn refreshNotifications() void {
    if (u.test_mode) return;
    const bundle = u.cls("NSBundle").msgSend(objc.Object, "mainBundle", .{});
    if (bundle.msgSend(u.Id, "bundleIdentifier", .{}) == null) {
        notif_state.store(-2, .release);
        return;
    }
    settings_block = .{ .isa = &_NSConcreteGlobalBlock, .flags = 1 << 28, .invoke = &gotSettings, .desc = &settings_desc };
    const ctr = u.cls("UNUserNotificationCenter").msgSend(objc.Object, "currentNotificationCenter", .{});
    ctr.msgSend(void, "getNotificationSettingsWithCompletionHandler:", .{&settings_block});
}

// Folders and Full Disk Access: a read probe that lists names only.

extern "c" fn opendir(path: [*:0]const u8) ?*anyopaque;
extern "c" fn closedir(d: *anyopaque) c_int;

const Probe = enum { ok, denied, missing, other };

fn probe(path: [:0]const u8) Probe {
    if (opendir(path.ptr)) |d| {
        _ = closedir(d);
        return .ok;
    }
    const e = std.c._errno().*;
    // EPERM 1 and EACCES 13: refused by the system. ENOENT 2: there is no such folder.
    if (e == 1 or e == 13) return .denied;
    if (e == 2) return .missing;
    return .other;
}

fn folderPath(buf: []u8, k: Kind) ?[:0]const u8 {
    const name = switch (k) {
        .desktop => "Desktop",
        .documents => "Documents",
        .downloads => "Downloads",
        else => return null,
    };
    return std.fmt.bufPrintSentinel(buf, "{s}/{s}", .{ fsutil.home(), name }, 0) catch null;
}

/// A marker that the user pressed the button of folder `k` once: only then is the folder probed by itself, so opening this
/// page never shows macOS's question.
fn markerPath(buf: []u8, k: Kind) ?[:0]const u8 {
    var sb: [500]u8 = undefined;
    const d = paths.supportDir(&sb) orelse return null;
    return std.fmt.bufPrintSentinel(buf, "{s}/perm-asked-{s}", .{ d, @tagName(k) }, 0) catch null;
}

fn asked(k: Kind) bool {
    var mb: [560]u8 = undefined;
    const m = markerPath(&mb, k) orelse return false;
    return fsutil.exists(m);
}

fn markAsked(k: Kind) void {
    var mb: [560]u8 = undefined;
    const m = markerPath(&mb, k) orelse return;
    paths.makeParents(m);
    _ = fsutil.writeAtomic(m, "1\n");
}

pub fn status(k: Kind) Status {
    switch (k) {
        .notifications => return switch (notif_state.load(.acquire)) {
            -1 => .not_asked,
            0 => .not_granted,
            1 => .granted,
            else => .unknown,
        },
        .full_disk => {
            var b: [700]u8 = undefined;
            const safari = std.fmt.bufPrintSentinel(&b, "{s}/Library/Safari", .{fsutil.home()}, 0) catch return .unknown;
            switch (probe(safari)) {
                .ok => return .granted,
                .denied => return .not_granted,
                else => {},
            }
            return switch (probe("/Library/Application Support/com.apple.TCC")) {
                .ok => .granted,
                .denied => .not_granted,
                else => .unknown,
            };
        },
        else => {
            if (!asked(k)) return .not_asked;
            var b: [700]u8 = undefined;
            const p = folderPath(&b, k) orelse return .unknown;
            return switch (probe(p)) {
                .ok => .granted,
                .denied => .not_granted,
                else => .unknown,
            };
        },
    }
}

fn openUrl(s: [:0]const u8) void {
    const url = u.cls("NSURL").msgSend(objc.Object, "URLWithString:", .{u.str(s).value});
    _ = u.cls("NSWorkspace").msgSend(objc.Object, "sharedWorkspace", .{}).msgSend(bool, "openURL:", .{url.value});
}

/// The row's button: what it says, and what it does. Not asked: the system's own question. Otherwise the matching
/// Privacy & Security pane.
pub fn buttonLabel(k: Kind, s: Status) []const u8 {
    return switch (s) {
        .not_asked => if (k == .notifications) "Ask" else "Check access",
        .granted => "Open Settings",
        .not_granted => "Open Settings",
        .unknown => if (k == .notifications or k == .full_disk) "Open Settings" else "Check access",
    };
}

/// The first probe of a folder may show macOS's question; it blocks until it is answered, so a caller on the main thread
/// should run it on a worker (the Welcome card does). Only called after a click.
pub fn askFolder(k: Kind) void {
    markAsked(k);
    var b: [700]u8 = undefined;
    if (folderPath(&b, k)) |p| _ = probe(p);
}

pub fn act(k: Kind, s: Status) void {
    switch (s) {
        .not_asked, .unknown => switch (k) {
            .notifications => {
                if (s == .not_asked) {
                    @import("notify.zig").requestAuth();
                } else openUrl(pane(k));
            },
            .full_disk => openUrl(pane(k)),
            else => askFolder(k),
        },
        .granted, .not_granted => openUrl(pane(k)),
    }
}

test "setNotif reports only a real change" {
    notif_state.store(-2, .release);
    try std.testing.expect(setNotif(2));
    try std.testing.expect(!setNotif(3));
    try std.testing.expect(setNotif(1));
    try std.testing.expect(!setNotif(1));
    try std.testing.expect(setNotif(0));
}

test "folders and statuses have text" {
    for (all) |k| {
        try std.testing.expect(title(k).len > 0 and why(k).len > 0 and how(k).len > 0);
        try std.testing.expect(std.mem.startsWith(u8, pane(k), "x-apple.systempreferences:"));
    }
    try std.testing.expectEqualStrings("Not asked yet", Status.not_asked.text());
    try std.testing.expectEqualStrings("Ask", buttonLabel(.notifications, .not_asked));
    try std.testing.expectEqualStrings("Open Settings", buttonLabel(.desktop, .not_granted));
}
