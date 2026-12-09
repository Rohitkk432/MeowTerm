//! The global drop-down terminal (round 2, 3d-B). With `quick-terminal = true`, Ctrl+Opt+Space shows a MeowTerm window at
//! the top of the screen over any app, and the same keys hide it again. Off by default: while the setting is off nothing is
//! registered with macOS. The hotkey is one Carbon hot key (no permission asks for it) and its event arrives on the main thread.
//! shortcut: the "drop-down" is a normal MeowTerm window moved to the top of the screen at a floating level, shown and hidden
//! at once (no slide); it is a window of the session like any other. Upgrade: a borderless panel with a single terminal.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const window = @import("window.zig");
const runtime = @import("../ghostty/runtime.zig");
const applog = @import("../app/log.zig");

const EventTypeSpec = extern struct { eventClass: u32, eventKind: u32 };
const EventHotKeyID = extern struct { signature: u32, id: u32 };
extern "c" fn RegisterEventHotKey(key_code: u32, modifiers: u32, id: EventHotKeyID, target: ?*anyopaque, options: u32, out: *?*anyopaque) i32;
extern "c" fn UnregisterEventHotKey(ref: ?*anyopaque) i32;
extern "c" fn GetApplicationEventTarget() ?*anyopaque;
extern "c" fn InstallEventHandler(target: ?*anyopaque, handler: *const fn (?*anyopaque, ?*anyopaque, ?*anyopaque) callconv(.c) i32, num: u32, list: *const EventTypeSpec, user: ?*anyopaque, out: ?*?*anyopaque) i32;

const k_event_class_keyboard: u32 = 0x6B657962; // 'keyb'
const k_event_hotkey_pressed: u32 = 5;
const control_key: u32 = 0x1000;
const option_key: u32 = 0x0800;
const key_space: u32 = 49;
const signature: u32 = 0x4D454F57; // 'MEOW'

var hotkey: ?*anyopaque = null;
var handler_installed = false;
var quick_uid: u64 = 0;
/// The window's collection behaviour before `place` changed it; restored when the setting goes off.
var orig_behavior: ?u64 = null;

/// At launch and after every reload: registers or drops the hotkey to match the setting.
pub fn apply() void {
    if (u.test_mode) return;
    const want = runtime.settings.quick_terminal;
    if (want and hotkey == null) {
        if (!handler_installed) {
            const spec = EventTypeSpec{ .eventClass = k_event_class_keyboard, .eventKind = k_event_hotkey_pressed };
            if (InstallEventHandler(GetApplicationEventTarget(), onHotKey, 1, &spec, null, null) != 0) return applog.warn("quick", "the hotkey handler could not be installed", .{});
            handler_installed = true;
        }
        var ref: ?*anyopaque = null;
        if (RegisterEventHotKey(key_space, control_key | option_key, .{ .signature = signature, .id = 1 }, GetApplicationEventTarget(), 0, &ref) != 0) {
            return applog.warn("quick", "Ctrl+Opt+Space is taken by another app", .{});
        }
        hotkey = ref;
        applog.info("quick", "drop-down hotkey registered", .{});
    } else if (!want and hotkey != null) {
        _ = UnregisterEventHotKey(hotkey);
        hotkey = null;
        applog.info("quick", "drop-down hotkey removed", .{});
        // The window stays (it is a normal window of the session) but stops floating over other apps and Spaces.
        if (window.byUid(quick_uid)) |w| {
            w.ns.msgSend(void, "setLevel:", .{@as(i64, 0)});
            if (orig_behavior) |b| w.ns.msgSend(void, "setCollectionBehavior:", .{b});
        }
        quick_uid = 0;
        orig_behavior = null;
    }
}

fn onHotKey(_: ?*anyopaque, _: ?*anyopaque, _: ?*anyopaque) callconv(.c) i32 {
    toggle();
    return 0;
}

fn toggle() void {
    if (window.byUid(quick_uid)) |w| {
        const visible = w.ns.getProperty(bool, "isVisible");
        const key = w.ns.getProperty(bool, "isKeyWindow") and u.app().getProperty(bool, "isActive");
        if (visible and key) return w.ns.msgSend(void, "orderOut:", .{@as(?*anyopaque, null)});
        return place(w);
    }
    const w = window.open(null) catch |e| return applog.warn("quick", "the window could not be made: {s}", .{@errorName(e)});
    quick_uid = w.uid;
    place(w);
}

/// The top 45 percent of the main screen, 90 percent as wide, above other apps' windows, on every Space.
fn place(w: *window.Win) void {
    const screen = u.cls("NSScreen").msgSend(objc.Object, "mainScreen", .{});
    const vf = screen.getProperty(u.Rect, "visibleFrame");
    const fw = vf.w * 0.9;
    const fh = vf.h * 0.45;
    const frame = u.Rect{ .x = vf.x + (vf.w - fw) / 2, .y = vf.y + vf.h - fh, .w = fw, .h = fh };
    w.ns.msgSend(void, "setFrame:display:", .{ frame, true });
    w.ns.msgSend(void, "setLevel:", .{@as(i64, 3)}); // NSFloatingWindowLevel
    if (orig_behavior == null) orig_behavior = w.ns.getProperty(u64, "collectionBehavior");
    w.ns.msgSend(void, "setCollectionBehavior:", .{@as(u64, 1 | 256)}); // can join all Spaces, full screen auxiliary
    w.ns.msgSend(void, "makeKeyAndOrderFront:", .{@as(?*anyopaque, null)});
    u.activate();
}
