//! Desktop notifications (OSC 9 / OSC 777) through UNUserNotificationCenter.
//! Needs the app bundle (scripts/bundle.sh): the center refuses an unbundled process.
const std = @import("std");
const u = @import("objc_util.zig");
const objc = u.objc;
const runtime = @import("../ghostty/runtime.zig");

const policy = @import("alert_policy.zig");
const nid = @import("notify_id.zig");
pub const Target = nid.Target;

/// Called on the main thread when a notification of ours is clicked: select that tab and pane.
pub var on_click: ?*const fn (win: u64, tab: u64, pane: u64) void = null;
pub const Kind = policy.Kind;

/// Plays a system sound by name, for the settings preview and for alerts. False when there is none of that name.
pub fn playSound(name: []const u8) bool {
    var buf: [64]u8 = undefined;
    if (name.len >= buf.len) return false;
    @memcpy(buf[0..name.len], name);
    buf[name.len] = 0;
    const sound = u.cls("NSSound").msgSend(u.Id, "soundNamed:", .{u.str(buf[0..name.len :0]).value});
    if (sound == null) return false;
    _ = u.obj(sound).msgSend(bool, "stop", .{});
    return u.obj(sound).msgSend(bool, "play", .{});
}

/// N1 and N2: the sound and the Dock bounce, only when the user is not looking at that terminal.
pub fn alert(kind: Kind, background_tab: bool) void {
    if (u.test_mode) return;
    const active = u.app().getProperty(bool, "isActive");
    if (!policy.shouldAlert(active, background_tab)) {
        u.log("alert {s}: skipped, the terminal is in front", .{@tagName(kind)});
        return;
    }
    const cfg = &runtime.settings;
    const chosen = policy.pair(kind, .{
        .finished_sound = cfg.notify_finished_sound,
        .finished_bounce = cfg.notify_finished_bounce,
        .command_sound_set = cfg.notify_command_sound_set,
        .command_sound = cfg.notify_command_sound,
        .command_bounce = cfg.notify_command_bounce,
        .alert_sound = cfg.notify_alert_sound,
        .alert_bounce = cfg.notify_alert_bounce,
        .approval_sound_set = cfg.notify_approval_sound_set,
        .approval_sound = cfg.notify_approval_sound,
        .approval_bounce = cfg.notify_approval_bounce,
    });
    const sound_name = chosen.sound;
    const bounce_on = chosen.bounce;
    var played = false;
    if (sound_name) |name| {
        var buf: [64]u8 = undefined;
        if (name.len < buf.len) {
            @memcpy(buf[0..name.len], name);
            buf[name.len] = 0;
            const sound = u.cls("NSSound").msgSend(u.Id, "soundNamed:", .{u.str(buf[0..name.len :0]).value});
            if (sound != null) {
                _ = u.obj(sound).msgSend(bool, "stop", .{});
                played = u.obj(sound).msgSend(bool, "play", .{});
            }
        }
    }
    var request: i64 = -1;
    if (bounce_on) request = u.app().msgSend(i64, "requestUserAttention:", .{policy.bounceCode(policy.bounce(kind))});
    u.log("alert {s}: sound={s} played={} dock-bounce={s} request={d} (app active={}, background tab={})", .{
        @tagName(kind),
        sound_name orelse "none",
        played,
        if (bounce_on) "on" else "off",
        request,
        active,
        background_tab,
    });
}

// A block literal with no captures, so no copy or dispose helpers are needed.
const BlockDesc = extern struct { reserved: c_ulong = 0, size: c_ulong };
fn Block(comptime Fn: type) type {
    return extern struct {
        isa: *const anyopaque,
        flags: c_int,
        reserved: c_int = 0,
        invoke: *const Fn,
        desc: *const BlockDesc,
    };
}
extern var _NSConcreteGlobalBlock: anyopaque;
const BLOCK_IS_GLOBAL: c_int = 1 << 28;

const AuthFn = fn (*anyopaque, bool, u.Id) callconv(.c) void;
const desc: BlockDesc = .{ .size = @sizeOf(Block(AuthFn)) };
var auth_block: Block(AuthFn) = undefined;

fn authAnsweredCb(_: ?*anyopaque) callconv(.c) void {
    @import("perms.zig").notificationsAnswered();
}

fn authDone(_: *anyopaque, granted: bool, err: u.Id) callconv(.c) void {
    u.onMain(null, authAnsweredCb);
    if (err != null) {
        const e = u.obj(err);
        u.log("notification authorization granted={} error {s} {d}: {s}", .{ granted, u.utf8(e.msgSend(objc.Object, "domain", .{})), e.msgSend(i64, "code", .{}), u.utf8(e.msgSend(objc.Object, "localizedDescription", .{})) });
    } else u.log("notification authorization granted={}", .{granted});
}

const PresentFn = fn (*anyopaque, u64) callconv(.c) void;
const PresentBlock = extern struct { isa: *const anyopaque, flags: c_int, reserved: c_int, invoke: *const PresentFn };

// userNotificationCenter:willPresentNotification:withCompletionHandler:
// Shows the banner even while MeowTerm is frontmost. Options: banner (1<<4) | list (1<<3) | sound (1<<1).
fn willPresent(_: u.Id, _: u.Sel, _: u.Id, _: u.Id, handler: *PresentBlock) callconv(.c) void {
    handler.invoke(handler, (1 << 4) | (1 << 3) | (1 << 1));
}

const DoneFn = fn (*anyopaque) callconv(.c) void;
const DoneBlock = extern struct { isa: *const anyopaque, flags: c_int, reserved: c_int, invoke: *const DoneFn };

/// What a click carries to the main thread: the target and the request identifier (to clear it).
const Click = struct { t: Target, ident: [160:0]u8 };

fn clickCb(ctx: ?*anyopaque) callconv(.c) void {
    const c: *Click = @ptrCast(@alignCast(ctx.?));
    defer std.heap.c_allocator.destroy(c);
    u.activate();
    if (on_click) |f| f(c.t.win, c.t.tab, c.t.pane);
    // Clear the clicked notification from the Notification Center.
    const arr = u.cls("NSArray").msgSend(objc.Object, "arrayWithObject:", .{u.str(&c.ident).value});
    center().msgSend(void, "removeDeliveredNotificationsWithIdentifiers:", .{arr.value});
}

// userNotificationCenter:didReceiveNotificationResponse:withCompletionHandler:
fn didReceive(_: u.Id, _: u.Sel, _: u.Id, response: u.Id, handler: *DoneBlock) callconv(.c) void {
    defer handler.invoke(handler);
    const ident = u.obj(response).msgSend(objc.Object, "notification", .{}).msgSend(objc.Object, "request", .{}).msgSend(objc.Object, "identifier", .{});
    const t = nid.parse(u.utf8(ident)) orelse return;
    const id = u.utf8(ident);
    const box = std.heap.c_allocator.create(Click) catch return;
    box.* = .{ .t = t, .ident = @splat(0) };
    if (id.len >= box.ident.len) return std.heap.c_allocator.destroy(box);
    @memcpy(box.ident[0..id.len], id);
    u.onMain(box, clickCb);
}

var available = false;

fn center() objc.Object {
    return u.cls("UNUserNotificationCenter").msgSend(objc.Object, "currentNotificationCenter", .{});
}

/// Call once at launch: installs the click handler. Does nothing outside a bundle. It asks for no permission.
pub fn setup() void {
    // Test mode asks for no permission and shows no banner.
    if (u.test_mode) return;
    const bundle = u.cls("NSBundle").msgSend(objc.Object, "mainBundle", .{});
    if (bundle.msgSend(u.Id, "bundleIdentifier", .{}) == null) {
        u.log("notifications unavailable: not running from an app bundle", .{});
        return;
    }
    const class = u.defineClass("NSObject", "MTNotificationDelegate", null, .{
        .{ "userNotificationCenter:willPresentNotification:withCompletionHandler:", willPresent },
        .{ "userNotificationCenter:didReceiveNotificationResponse:withCompletionHandler:", didReceive },
    }, null);
    const delegate = class.msgSend(objc.Object, "new", .{});
    const ctr = center();
    ctr.msgSend(void, "setDelegate:", .{delegate.value});
    auth_block = .{ .isa = &_NSConcreteGlobalBlock, .flags = BLOCK_IS_GLOBAL, .invoke = &authDone, .desc = &desc };
    // No permission question at launch. The system's question comes from the Welcome permissions step or from Settings >
    // Permissions (`requestAuth`), once, when the user presses Ask or Grant all.
    available = true;
}

/// Asks the system for permission again (alert and sound). The question appears only while it has not been answered.
pub fn requestAuth() void {
    if (!available) return;
    center().msgSend(void, "requestAuthorizationWithOptions:completionHandler:", .{ @as(u64, 6), &auth_block });
}

pub fn post(title: []const u8, body: []const u8, target: ?Target) void {
    if (!available) {
        u.log("notification dropped (no bundle): {s} / {s}", .{ title, body });
        return;
    }
    const gpa = std.heap.c_allocator;
    const t = gpa.dupeSentinel(u8, title, 0) catch return;
    defer gpa.free(t);
    const b = gpa.dupeSentinel(u8, body, 0) catch return;
    defer gpa.free(b);
    const content = u.cls("UNMutableNotificationContent").msgSend(objc.Object, "new", .{});
    content.msgSend(void, "setTitle:", .{u.str(if (t.len == 0) "MeowTerm" else t).value});
    content.msgSend(void, "setBody:", .{u.str(b).value});
    const uuid = u.cls("NSUUID").msgSend(objc.Object, "UUID", .{}).msgSend(objc.Object, "UUIDString", .{});
    var idb: [160]u8 = undefined;
    var idz: [161]u8 = undefined;
    const ident = nid.format(&idb, target, u.utf8(uuid)) orelse u.utf8(uuid);
    @memcpy(idz[0..ident.len], ident);
    idz[ident.len] = 0;
    const idns = u.str(idz[0..ident.len :0]);
    const req = u.cls("UNNotificationRequest").msgSend(objc.Object, "requestWithIdentifier:content:trigger:", .{ idns.value, content.value, @as(?*anyopaque, null) });
    center().msgSend(void, "addNotificationRequest:withCompletionHandler:", .{ req.value, @as(?*anyopaque, null) });
    u.log("notification posted", .{});
}
